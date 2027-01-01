# =====================================================================================================================
# File: test_spi_controller.py
# =====================================================================================================================
#
# >>> Descrição: Testbench do controlador SPI de uso geral. Um subordinado SPI em Python, configurável nos quatro modos
#       e nas duas ordens de bits, guarda os bytes recebidos e devolve uma fila programada. Confere:
#       - os quatro modos (CPOL, CPHA) e a ordem dos bits, bit a bit, com a frequência do SCK;
#       - as FIFOs (rajada de 16 bytes) e os estados de espera do DATA (FIFO cheia na escrita, vazia na leitura);
#       - o COUNT (só recepção), o RXOFF (só transmissão), o estouro da recepção, o FLUSH;
#       - os chip selects e a interrupção.
#
# =====================================================================================================================

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles, Edge, First
import cocotb.utils

from sim.soc.apb import ApbManager

REG_DATA, REG_CTRL, REG_DIV, REG_CS, REG_STATUS, REG_IE, REG_COUNT = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18
EN, CPOL, CPHA, LSB, RXOFF, PMOD, FLUSH = 1, 2, 4, 8, 16, 32, 256
ST_BUSY, ST_TXFULL, ST_TXEMPTY, ST_RXVALID, ST_RXFULL, ST_OVF = 1, 2, 4, 8, 16, 32


class SpiSubordinado:
    """Subordinado SPI do chip select `cs`: amostra e muda os bits conforme o modo, como um sensor real."""

    def __init__(self, dut, cs=0):
        self.dut, self.cs = dut, cs
        self.cpol = self.cpha = 0
        self.lsb = False
        self.respostas = []
        self.recebidos = []
        self.bordas = []                                # instantes (ns) das primeiras bordas de cada bit
        cocotb.start_soon(self._roda())

    def _selecionado(self):
        return (int(self.dut.cs_n_o.value) >> self.cs) & 1 == 0

    def _proximo(self):
        b = self.respostas.pop(0) if self.respostas else 0xA5
        bits = [(b >> i) & 1 for i in range(8)]
        return bits if self.lsb else bits[::-1]

    async def _roda(self):
        # Muda o MISO logo depois da borda do SCK, como um sensor real (atraso de saída de alguns ns)
        d = self.dut
        bits, rx, n = [], [], 0
        sck_ant = int(d.sck_o.value)
        while True:
            await First(Edge(d.sck_o), Edge(d.cs_n_o))
            sck = int(d.sck_o.value)
            if not self._selecionado():
                bits, rx, n, sck_ant = [], [], 0, sck
                continue
            if sck == sck_ant:                           # borda do CS: começa um byte
                bits, rx, n = self._proximo(), [], 0
                if self.cpha == 0:                       # CPHA 0: o primeiro bit sai com o CS
                    d.miso_i.value = bits[0]
                continue
            sck_ant = sck
            if not bits:
                bits, rx, n = self._proximo(), [], 0
            primeira = sck != self.cpol
            if primeira:
                self.bordas.append(cocotb.utils.get_sim_time('ns'))
            if primeira == (self.cpha == 0):             # borda de amostragem
                rx.append(int(d.mosi_o.value))
            else:                                        # borda de mudança
                idx = n if self.cpha == 1 else n + 1
                if idx < 8:
                    d.miso_i.value = bits[idx]
            if not primeira:
                n += 1
                if n == 8:
                    v = sum(b << i for i, b in enumerate(rx)) if self.lsb else sum(b << (7 - i) for i, b in enumerate(rx))
                    self.recebidos.append(v)
                    bits, rx, n = [], [], 0
                    if self.cpha == 0:                   # o próximo byte já põe o primeiro bit
                        bits = self._proximo()
                        d.miso_i.value = bits[0]


async def inicia(dut):
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    apb = ApbManager(dut)
    apb.ocioso()
    dut.paddr_i.value = 0
    dut.pwdata_i.value = 0
    dut.miso_i.value = 1
    dut.rst_i.value = 1
    await ClockCycles(dut.clk_i, 3)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return apb


async def espera_livre(apb):
    while await apb.read(REG_STATUS) & ST_BUSY:
        pass


@cocotb.test()
async def test_modos(dut):
    """Quatro modos e as duas ordens de bits: os bytes chegam ao subordinado e voltam dele, e o SCK tem o período certo."""
    apb = await inicia(dut)
    sub = SpiSubordinado(dut)
    rng = random.Random(7)
    await apb.write(REG_DIV, 3)                          # meio período de 4 ciclos: SCK de 8 ciclos (80 ns)
    for modo in range(4):
        for lsb in (False, True):
            sub.cpol, sub.cpha, sub.lsb = modo >> 1, modo & 1, lsb
            ctrl = EN | (CPOL if sub.cpol else 0) | (CPHA if sub.cpha else 0) | (LSB if lsb else 0)
            await apb.write(REG_CTRL, ctrl)
            await ClockCycles(dut.clk_i, 4)
            assert int(dut.sck_o.value) == sub.cpol, f"modo {modo}: SCK em repouso errado"
            env = [rng.randrange(256) for _ in range(6)]
            sub.respostas = [rng.randrange(256) for _ in range(6)]
            esp = list(sub.respostas)
            sub.recebidos, sub.bordas = [], []
            await apb.write(REG_CS, 1)
            for b in env:
                await apb.write(REG_DATA, b)
            lidos = [await apb.read(REG_DATA) for _ in env]   # cada leitura espera o byte chegar
            await espera_livre(apb)
            await apb.write(REG_CS, 0)
            assert sub.recebidos == env, f"modo {modo} lsb={lsb}: enviado {env}, recebido {sub.recebidos}"
            assert [v & 0xFF for v in lidos] == esp, f"modo {modo} lsb={lsb}: esperado {esp}, lido {lidos}"
            assert all(v & 0x100 for v in lidos), "VALID em 0 numa leitura que esperou o byte"
            dif = {round(b - a) for a, b in zip(sub.bordas, sub.bordas[1:8])}
            assert dif == {80}, f"modo {modo}: período do SCK {dif} ns"


@cocotb.test()
async def test_fifo_e_espera(dut):
    """Escrever 40 bytes seguidos não perde nenhum: com a FIFO cheia, a escrita espera (PREADY em 0)."""
    apb = await inicia(dut)
    sub = SpiSubordinado(dut)
    await apb.write(REG_DIV, 1)
    await apb.write(REG_CTRL, EN | RXOFF)
    await apb.write(REG_CS, 1)
    env = list(range(40))
    esperas = 0
    for b in env:
        await apb.write(REG_DATA, b)
        esperas += apb.ciclos > 2
    await espera_livre(apb)
    assert sub.recebidos == env, f"recebido {sub.recebidos}"
    assert esperas > 0, "a FIFO nunca encheu: o teste não exercitou a espera"
    st = await apb.read(REG_STATUS)
    assert st & ST_TXEMPTY and not st & ST_RXVALID, f"STATUS 0x{st:X} (com RXOFF, nada na recepção)"


@cocotb.test()
async def test_count_so_recepcao(dut):
    """COUNT envia bytes 0xFF e recebe: 50 leituras seguidas do DATA, como o DMA de origem fixa, trazem a sequência."""
    apb = await inicia(dut)
    sub = SpiSubordinado(dut)
    await apb.write(REG_DIV, 1)
    await apb.write(REG_CTRL, EN)
    await apb.write(REG_CS, 1)
    sub.respostas = [(7 * i + 3) & 0xFF for i in range(50)]
    esp = list(sub.respostas)
    await apb.write(REG_COUNT, 50)
    lidos = [await apb.read(REG_DATA) & 0xFF for _ in range(50)]
    assert lidos == esp, f"lido {lidos}"
    assert sub.recebidos == [0xFF] * 50, "o enchimento não foi 0xFF"
    assert await apb.read(REG_COUNT) == 0
    v = await apb.read(REG_DATA)
    assert v == 0 and apb.ciclos == 2, "leitura sem byte pendente deveria voltar na hora, com VALID em 0"


@cocotb.test()
async def test_estouro_e_flush(dut):
    """Mais de 16 bytes recebidos sem ler: RX_OVF; o FLUSH esvazia as FIFOs."""
    apb = await inicia(dut)
    SpiSubordinado(dut)
    await apb.write(REG_DIV, 1)
    await apb.write(REG_CTRL, EN)
    for b in range(20):
        await apb.write(REG_DATA, b)
    await espera_livre(apb)
    st = await apb.read(REG_STATUS)
    assert st & ST_RXFULL and st & ST_OVF and (st >> 16) & 0x1F == 16, f"STATUS 0x{st:X}"
    await apb.write(REG_STATUS, ST_OVF)
    await apb.write(REG_CTRL, EN | FLUSH)
    st = await apb.read(REG_STATUS)
    assert not st & (ST_RXVALID | ST_OVF) and st & ST_TXEMPTY, f"STATUS 0x{st:X} depois do FLUSH"


@cocotb.test()
async def test_cs_e_interrupcao(dut):
    """Cada bit de CS liga o seu pino; DONE e RX_HALF levantam a interrupção; desligado, os pinos ficam em repouso."""
    apb = await inicia(dut)
    await apb.write(REG_CTRL, EN)
    for cs in range(4):
        await apb.write(REG_CS, 1 << cs)
        await RisingEdge(dut.clk_i)
        assert int(dut.cs_n_o.value) == 0xF ^ (1 << cs)
    await apb.write(REG_CS, 0)
    await apb.write(REG_IE, 1)                           # DONE: nada a transmitir
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 1
    await apb.write(REG_IE, 4)                           # RX_HALF
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 0
    await apb.write(REG_DIV, 1)
    for b in range(8):
        await apb.write(REG_DATA, b)
    await espera_livre(apb)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 1, "8 bytes recebidos (metade da FIFO) sem interrupção"
    await apb.write(REG_CS, 0xF)
    await apb.write(REG_CTRL, CPOL | PMOD)               # EN em 0
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.cs_n_o.value) == 0xF and int(dut.pmod_o.value) == 0 and int(dut.sck_o.value) == 1
