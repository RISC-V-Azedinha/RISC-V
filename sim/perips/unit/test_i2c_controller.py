# =====================================================================================================================
# File: test_i2c_controller.py
# =====================================================================================================================
#
# >>> Descrição: Testbench do controlador I²C. As linhas são de dreno aberto: o nível de cada uma é o E dos "solta" do
#       mestre e do escravo, com pull-up. O escravo é uma EEPROM em Python (endereço 0x50, 256 bytes, ponteiro de
#       registrador) que pode segurar o SCL depois de cada byte (clock stretching). Confere a varredura (ACK e NACK), a
#       escrita, a leitura com START repetido e NACK no último byte, o clock stretching, a frequência do SCL, a perda
#       de arbitragem e a interrupção.
#
# =====================================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles

from sim.soc.apb import ApbManager

REG_DATA, REG_CTRL, REG_DIV, REG_CMD, REG_STATUS, REG_IE = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14
START, STOP, WRITE, READ, NACK = 1, 2, 4, 8, 16
ST_BUSY, ST_NACK, ST_ARB, ST_BUS, ST_DONE = 1, 2, 4, 8, 16


class Eeprom:
    """Escravo I²C (EEPROM de 256 bytes) que roda a cada ciclo e também calcula o nível das linhas."""

    def __init__(self, dut, endereco=0x50):
        self.dut, self.end = dut, endereco
        self.mem = [0] * 256
        self.ptr = 0
        self.estica = 0                                  # ciclos que segura o SCL depois de cada byte
        self.forca_sda = False                           # outro mestre segurando o SDA (arbitragem)
        self.periodos = []                               # ciclos entre subidas do SCL
        self.s_scl_low = self.s_sda_low = 0
        cocotb.start_soon(self._roda())

    async def _roda(self):
        d = self.dut
        modo, cont, sh, rw, ack_mestre = 'livre', 0, 0, 0, True
        p_scl = p_sda = 1
        estica, ciclo, ultima_subida = 0, 0, None
        while True:
            m_scl = int(d.scl_low_o.value) if d.scl_low_o.value.is_resolvable else 0
            m_sda = int(d.sda_low_o.value) if d.sda_low_o.value.is_resolvable else 0
            if estica:
                estica -= 1
                self.s_scl_low = 1 if estica else 0
            scl = 0 if (m_scl or self.s_scl_low) else 1
            sda = 0 if (m_sda or self.s_sda_low or self.forca_sda) else 1
            d.scl_i.value, d.sda_i.value = scl, sda

            if p_scl and scl and p_sda and not sda:      # START
                modo, cont, sh = 'end', 0, 0
                self.s_sda_low = 0
            elif p_scl and scl and not p_sda and sda:    # STOP
                modo, cont = 'livre', 0
                self.s_sda_low = 0
            elif not p_scl and scl:                      # subida do SCL
                if ultima_subida is not None:
                    self.periodos.append(ciclo - ultima_subida)
                ultima_subida = ciclo
                if modo != 'livre':
                    if cont < 8 and modo != 'tx':
                        sh = ((sh << 1) | sda) & 0xFF
                    elif modo == 'tx':
                        ack_mestre = sda == 0
                    cont += 1
            elif p_scl and not scl and modo != 'livre':  # descida do SCL
                if cont == 8:
                    if modo == 'tx':
                        self.s_sda_low = 0               # solta para o reconhecimento do mestre
                    elif modo == 'end':
                        rw = sh & 1
                        if sh >> 1 == self.end:
                            self.s_sda_low = 1
                        else:
                            modo = 'livre'               # endereço de outro: NACK (SDA solto)
                    else:
                        if modo == 'reg':
                            self.ptr = sh
                        else:
                            self.mem[self.ptr] = sh
                            self.ptr = (self.ptr + 1) & 0xFF
                        self.s_sda_low = 1
                elif cont == 9:
                    cont = 0
                    self.s_sda_low = 0
                    if modo == 'end':
                        modo = 'tx' if rw else 'reg'
                    elif modo == 'reg':
                        modo = 'dado'
                    elif modo == 'tx':
                        if ack_mestre:
                            self.ptr = (self.ptr + 1) & 0xFF
                        else:
                            modo = 'livre'
                    if modo == 'tx':
                        sh = self.mem[self.ptr]
                        self.s_sda_low = 0 if sh & 0x80 else 1
                    if self.estica:
                        estica = self.estica
                        self.s_scl_low = 1
                elif modo == 'tx':
                    self.s_sda_low = 0 if (sh >> (7 - cont)) & 1 else 1
            p_scl, p_sda = scl, sda
            ciclo += 1
            await RisingEdge(d.clk_i)


async def inicia(dut):
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    apb = ApbManager(dut)
    apb.ocioso()
    dut.paddr_i.value = 0
    dut.pwdata_i.value = 0
    dut.scl_i.value = 1
    dut.sda_i.value = 1
    dut.rst_i.value = 1
    await ClockCycles(dut.clk_i, 3)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    ee = Eeprom(dut)
    await apb.write(REG_DIV, 9)                          # quarto de 10 ciclos: SCL de 40 ciclos
    await apb.write(REG_CTRL, 1)
    return apb, ee


async def cmd(apb, c, dado=None):
    if dado is not None:
        await apb.write(REG_DATA, dado)
    await apb.write(REG_CMD, c)
    while (st := await apb.read(REG_STATUS)) & ST_BUSY:
        pass
    return st


async def le(apb, end, reg, n):
    assert not (await cmd(apb, START | WRITE, end << 1)) & ST_NACK
    await cmd(apb, WRITE, reg)
    assert not (await cmd(apb, START | WRITE, end << 1 | 1)) & ST_NACK   # START repetido
    out = []
    for i in range(n):
        await cmd(apb, READ | ((NACK | STOP) if i == n - 1 else 0))
        out.append(await apb.read(REG_DATA))
    return out


@cocotb.test()
async def test_varredura(dut):
    """Só o endereço 0x50 responde com ACK; os outros dão NACK. Depois do STOP, o barramento fica livre."""
    apb, ee = await inicia(dut)
    achados = []
    for end in (0x10, 0x4B, 0x50, 0x51, 0x77):
        st = await cmd(apb, START | WRITE | STOP, end << 1)
        if not st & ST_NACK:
            achados.append(end)
        assert st & ST_DONE and not st & ST_BUS and not st & ST_ARB, f"STATUS 0x{st:X}"
    assert achados == [0x50], f"encontrados {achados}"
    assert int(dut.scl_low_o.value) == 0 and int(dut.sda_low_o.value) == 0, "linhas presas depois do STOP"


@cocotb.test()
async def test_escrita_e_leitura(dut):
    """Escreve 4 bytes a partir do registrador 0x10 e os lê de volta com START repetido e NACK no último."""
    apb, ee = await inicia(dut)
    dados = [0xDE, 0xAD, 0x5A, 0x01]
    await cmd(apb, START | WRITE, 0xA0)
    await cmd(apb, WRITE, 0x10)
    for i, b in enumerate(dados):
        st = await cmd(apb, WRITE | (STOP if i == len(dados) - 1 else 0), b)
        assert not st & ST_NACK
    assert ee.mem[0x10:0x14] == dados, f"memória {ee.mem[0x10:0x14]}"
    assert await le(apb, 0x50, 0x10, 4) == dados
    assert not (await apb.read(REG_STATUS)) & ST_BUS


@cocotb.test()
async def test_clock_stretching_e_frequencia(dut):
    """O SCL tem o período de 4 (DIV + 1) + 4 ciclos e, com o escravo segurando o SCL, o mestre espera sem perder bits."""
    apb, ee = await inicia(dut)
    ee.mem[0x20:0x23] = [1, 2, 3]
    assert await le(apb, 0x50, 0x20, 3) == [1, 2, 3]
    # 4 (DIV + 1) = 40 ciclos, mais 4 até o mestre ver o SCL subir pelo sincronizador (a mesma espera do stretching)
    assert min(ee.periodos) == 44 and max(set(ee.periodos), key=ee.periodos.count) == 44, f"períodos {ee.periodos}"
    ee.estica, ee.periodos = 200, []
    assert await le(apb, 0x50, 0x20, 3) == [1, 2, 3]
    assert max(ee.periodos) > 200, "o escravo não chegou a segurar o SCL"


@cocotb.test()
async def test_arbitragem(dut):
    """Outro mestre segura o SDA enquanto este manda um bit 1: ARB, comando abortado e linhas soltas."""
    apb, ee = await inicia(dut)
    await cmd(apb, START | WRITE | STOP, 0xA0)
    await apb.write(REG_DATA, 0xFF)
    await apb.write(REG_CMD, START | WRITE | STOP)
    await ClockCycles(dut.clk_i, 120)                    # depois do START, no meio do byte
    ee.forca_sda = True
    while (st := await apb.read(REG_STATUS)) & ST_BUSY:
        pass
    ee.forca_sda = False
    assert st & ST_ARB and st & ST_DONE, f"STATUS 0x{st:X}"
    assert int(dut.scl_low_o.value) == 0 and int(dut.sda_low_o.value) == 0
    await apb.write(REG_STATUS, ST_ARB | ST_DONE)
    assert not (await apb.read(REG_STATUS)) & (ST_ARB | ST_DONE)


@cocotb.test()
async def test_interrupcao(dut):
    """DONE levanta a interrupção ao fim de um comando; ERRO só quando há NACK."""
    apb, ee = await inicia(dut)
    await apb.write(REG_IE, 2)
    await cmd(apb, START | WRITE | STOP, 0xA0)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 0, "ERRO sem NACK"
    await cmd(apb, START | WRITE | STOP, 0x46)           # endereço 0x23: NACK
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 1, "NACK sem interrupção de erro"
    await apb.write(REG_STATUS, ST_DONE)
    await apb.write(REG_IE, 1)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 0
    await cmd(apb, START | WRITE | STOP, 0xA0)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 1
