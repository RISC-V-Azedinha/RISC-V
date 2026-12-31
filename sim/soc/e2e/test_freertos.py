# ============================================================================================================
# File: sim/soc/e2e/test_freertos.py
# ============================================================================================================
#
# >>> Descrição: FreeRTOS no SoC completo (núcleo multiciclo, CLINT, PLIC, UART, RAM), como na placa:
#
#     1. O bootloader real da FPGA (build/fpga/boot/bootloader.hex) roda da ROM e imprime "BOOT".
#     2. O testbench faz o papel do tools/upload.py pela UART: magic word, tamanho e o binário de um programa
#        de sw/rtos/ (rtos_teste ou rtos_hal; compilado com um tick mais rápido e -DRTOS_SIM, ver o alvo
#        test-rtos do makefile).
#     3. O programa sobe o escalonador e roda os seus testes (rtos_teste: preempção, tick, filas, mutex e
#        contexto; rtos_hal: UART e DMA compartilhados por várias tarefas).
#     4. Quando ele imprime "PRONTO", o testbench digita "ok": a interrupção da UART passa pela PLIC e pelo
#        tratador de traps do FreeRTOS com as tarefas rodando.
#     5. O teste passa com "RTOS PASS" e falha com "RTOS FAIL", erro fatal do port ou tempo esgotado.
#     6. Para os programas em FORMATOS, toda linha impressa depois do cabeçalho precisa ter um dos formatos
#        esperados: uma linha misturada com a de outra tarefa reprova o teste.
#
#     A UART roda acelerada (generic BAUD_RATE do soc_top), com 16 ciclos por bit.
#
#     Com DDR2_AXIRAM=1 (make test-sw-soc DDR2=1, que também passa -gG_DDR2=true), o modelo AxiRam do cocotbext-axi
#     atende a porta AXI4 da DDR2 (ddr_*) no lugar do MIG, e a calibração termina 2 µs depois do reset.
#
# ============================================================================================================

import os
import re

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer, with_timeout, SimTimeoutError

import sim.core.single_cycle.include.test_utils as tu

CLK_NS       = 10                                       # 100 MHz
BIT_NS       = int(os.environ.get("UART_BIT_NS", "160"))  # 16 ciclos por bit (BAUD_RATE = 6,25 Mbaud)
PROGRAMA     = os.environ["RTOS_BIN"]
TEMPO_MAX_MS = int(os.environ.get("RTOS_TIMEOUT_MS", "200"))
MARCA        = os.environ.get("MARCA", "RTOS")               # "<MARCA> PASS" / "<MARCA> FAIL" (make test-sw-soc: TESTE)
DDR2_AXIRAM  = os.environ.get("DDR2_AXIRAM", "0") == "1"     # DDR2 simulada pelo AxiRam (128 MB)

# Formatos de linha aceitos por programa (depois do cabeçalho "<programa>: FreeRTOS ...")
FORMATOS = {
    "rtos_hal": [
        r"PRONTO",
        r"trab [ABC] \d{4} dma ok abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ",
        r"eco .",
        r"[a-z_]+=\d{10}",
        r"RTOS (PASS|FAIL \d)",
    ],
}


class Uart:
    """Lado do computador: recebe o TX do SoC e envia bytes no RX."""

    def __init__(self, dut):
        self.dut = dut
        self.texto = ""
        self.linha = ""
        self.linhas = []
        dut.UART_RX_i.value = 1

    async def monitor(self):
        tx = self.dut.UART_TX_o
        while True:
            await FallingEdge(tx)                           # bit de início
            await Timer(BIT_NS * 3 // 2, unit="ns")         # meio do primeiro bit de dados
            byte = 0
            for i in range(8):
                byte |= int(tx.value) << i
                await Timer(BIT_NS, unit="ns")
            c = chr(byte)
            self.texto += c
            if c == "\n":
                if self.linha.strip():
                    tu.log_info(f"UART: {self.linha.strip()}")
                    self.linhas.append(self.linha.strip())
                self.linha = ""
            elif c != "\r":
                self.linha += c

    async def envia(self, dados: bytes, folga_bits: int = 4):
        rx = self.dut.UART_RX_i
        for b in dados:
            rx.value = 0
            await Timer(BIT_NS, unit="ns")
            for i in range(8):
                rx.value = (b >> i) & 1
                await Timer(BIT_NS, unit="ns")
            rx.value = 1
            await Timer(BIT_NS * (1 + folga_bits), unit="ns")

    async def espera(self, *alvos, inicio=0):
        """Espera um dos textos aparecer a partir da posição 'inicio'; devolve (alvo, posição final)."""
        while True:
            for alvo in alvos:
                pos = self.texto.find(alvo, inicio)
                if pos >= 0:
                    return alvo, pos + len(alvo)
            await Timer(2, unit="us")


@cocotb.test()
async def test_freertos(dut):
    nome = os.path.splitext(os.path.basename(PROGRAMA))[0]
    tu.log_header(f"FreeRTOS no SoC: bootloader, upload pela UART e {nome}")

    binario = open(PROGRAMA, "rb").read()
    tu.log_info(f"Programa: {PROGRAMA} ({len(binario)} bytes)")

    cocotb.start_soon(Clock(dut.CLK_i, CLK_NS, unit="ns").start())
    uart = Uart(dut)
    dut.UART_RTS_i.value = 0                                 # UART ligada ao SoC (não ao depurador)
    dut.GPIO_SW_i.value = 0
    dut.Reset_i.value = 1
    if DDR2_AXIRAM:
        dut.ddr_calib_i.value = 0
    for i in range(10):
        await RisingEdge(dut.CLK_i)
        if DDR2_AXIRAM and i == 2:
            # Depois das primeiras bordas: no instante 0 as saídas do SoC ainda valem U
            from cocotbext.axi import AxiBus, AxiRam
            AxiRam(AxiBus.from_prefix(dut, "ddr"), dut.CLK_i, dut.Reset_i, size=1 << 27)
    dut.Reset_i.value = 0
    cocotb.start_soon(uart.monitor())
    if DDR2_AXIRAM:
        async def calibra():
            await Timer(2, unit="us")
            dut.ddr_calib_i.value = 1
        cocotb.start_soon(calibra())

    async def fluxo():
        _, fim = await uart.espera("BOOT")
        tu.log_success("Bootloader no ar")
        await uart.envia(b"\xCA\xFE\xBA\xBE")
        _, fim = await uart.espera("!", inicio=fim)
        await uart.envia(len(binario).to_bytes(4, "little"))
        await uart.envia(binario)
        _, fim = await uart.espera(">", inicio=fim)
        tu.log_success("Upload confirmado pelo bootloader; executando o programa")

        alvo, fim = await uart.espera("PRONTO", f"{MARCA} PASS", f"{MARCA} FAIL", "*** FreeRTOS", inicio=fim)
        if alvo == "PRONTO":
            await uart.envia(b"ok", folga_bits=40)
            alvo, fim = await uart.espera(f"{MARCA} PASS", f"{MARCA} FAIL", "*** FreeRTOS", inicio=fim)
        await Timer(20, unit="us")                           # deixa a linha da falha (se houver) terminar
        return alvo

    try:
        alvo = await with_timeout(fluxo(), TEMPO_MAX_MS, "ms")
    except SimTimeoutError:
        assert False, f"Tempo esgotado ({TEMPO_MAX_MS} ms simulados). Saída até aqui:\n{uart.texto}"

    assert alvo == f"{MARCA} PASS", f"O programa não passou ({alvo}). Saída:\n{uart.texto}"

    if nome in FORMATOS:
        padroes = [re.compile(p) for p in FORMATOS[nome]]
        cabecalho = next(i for i, l in enumerate(uart.linhas) if l.startswith(f"{nome}: FreeRTOS"))
        ruins = [l for l in uart.linhas[cabecalho + 1:] if not any(p.fullmatch(l) for p in padroes)]
        assert not ruins, f"Linhas misturadas ou fora do formato: {ruins}"
        tu.log_success(f"{len(uart.linhas) - cabecalho - 1} linhas, todas inteiras")
    tu.log_success(f"{MARCA} PASS: {nome} rodando no SoC")
