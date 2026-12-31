"""
test_ddr2_ctrl.py - Testes do controlador da DDR2, lado do SoC (rtl/soc/ddr2_ctrl.vhd), pelo ddr2_ctrl_wrapper.

A porta AXI4 de 128 bits é atendida pelo modelo AxiRam do cocotbext-axi, no lugar do MIG (G_ADDR_WIDTH = 16: 64 KB,
para o teste ser rápido). Confere:
  - leitura e escrita de palavras nas quatro faixas dos 128 bits, com máscara de bytes;
  - cada acesso vira uma transação AXI4 de uma batida, alinhada a 16 bytes;
  - endereço além do tamanho: DECERR, sem transação no AXI4;
  - tráfego aleatório de leituras e escritas em paralelo, com pressão nos READY dos dois lados, contra um modelo.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer, Combine
from cocotbext.axi import AxiLiteBus, AxiLiteMaster, AxiBus, AxiRam, AxiResp

BASE = 0xC0000000
ADDR_W = 16
SIZE = 1 << ADDR_W
MASK32 = 0xFFFFFFFF


async def setup(dut, pausas=False):
    dut.rst_i.value = 1
    # Entradas em 0 antes dos modelos começarem: no instante 0 elas ainda valem U
    for n in ('awaddr', 'awprot', 'awvalid', 'wdata', 'wstrb', 'wvalid', 'bready', 'araddr', 'arprot', 'arvalid', 'rready'):
        getattr(dut, 's_axil_' + n).value = 0
    for n in ('awready', 'wready', 'bid', 'bresp', 'bvalid', 'arready', 'rid', 'rdata', 'rresp', 'rlast', 'rvalid'):
        getattr(dut, 'm_axi_' + n).value = 0
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    master = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk_i, dut.rst_i)
    ram = AxiRam(AxiBus.from_prefix(dut, "m_axi"), dut.clk_i, dut.rst_i, size=SIZE)
    if pausas:
        # Pressão de READY/VALID nos dois lados: o controlador precisa esperar sem perder nada
        def pausa():
            while True:
                yield random.random() < 0.4
        for ch in (master.write_if.aw_channel, master.write_if.w_channel, master.write_if.b_channel,
                   master.read_if.ar_channel, master.read_if.r_channel,
                   ram.write_if.aw_channel, ram.write_if.w_channel, ram.write_if.b_channel,
                   ram.read_if.ar_channel, ram.read_if.r_channel):
            ch.set_pause_generator(pausa())
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return master, ram


@cocotb.test()
async def test_faixas(dut):
    """Uma palavra em cada faixa dos 128 bits, ida e volta, e a palavra certa no AxiRam."""
    master, ram = await setup(dut)
    for i in range(8):
        await master.write_dword(BASE + 4 * i, 0x11111111 * (i + 1) & MASK32)
    for i in range(8):
        assert await master.read_dword(BASE + 4 * i) == 0x11111111 * (i + 1) & MASK32
        assert int.from_bytes(ram.read(4 * i, 4), 'little') == 0x11111111 * (i + 1) & MASK32
    # máscara de bytes: só o byte 2 da palavra 5
    await master.write(BASE + 4 * 5 + 2, b'\xAB')
    assert await master.read_dword(BASE + 4 * 5) == (0x66666666 & ~0x00FF0000) | 0x00AB0000
    # as vizinhas ficaram intactas
    assert await master.read_dword(BASE + 4 * 4) == 0x55555555
    assert await master.read_dword(BASE + 4 * 6) == 0x77777777


@cocotb.test()
async def test_transacao_unica(dut):
    """Cada acesso de 32 bits vira uma batida AXI4 de 16 bytes alinhada (len 0, size 4, INCR)."""
    master, ram = await setup(dut)
    vistos = []

    async def espia():
        while True:
            await RisingEdge(dut.clk_i)
            if dut.m_axi_arvalid.value == 1 and dut.m_axi_arready.value == 1:
                vistos.append(('r', int(dut.m_axi_araddr.value), int(dut.m_axi_arlen.value), int(dut.m_axi_arsize.value),
                               int(dut.m_axi_arburst.value)))
            if dut.m_axi_awvalid.value == 1 and dut.m_axi_awready.value == 1:
                vistos.append(('w', int(dut.m_axi_awaddr.value), int(dut.m_axi_awlen.value), int(dut.m_axi_awsize.value),
                               int(dut.m_axi_awburst.value)))
    cocotb.start_soon(espia())
    await master.write_dword(BASE + 0x1238, 0xCAFEBABE)
    await master.read_dword(BASE + 0x1234)
    await RisingEdge(dut.clk_i)
    assert vistos == [('w', 0x1230, 0, 4, 1), ('r', 0x1230, 0, 4, 1)], vistos


@cocotb.test()
async def test_fora(dut):
    """Endereço além do tamanho da memória: DECERR, sem transação no AXI4."""
    master, ram = await setup(dut)
    n = [0]

    async def conta():
        while True:
            await RisingEdge(dut.clk_i)
            if dut.m_axi_arvalid.value == 1 or dut.m_axi_awvalid.value == 1:
                n[0] += 1
    cocotb.start_soon(conta())
    r = await master.read(BASE + SIZE, 4)
    assert r.resp == AxiResp.DECERR
    w = await master.write(BASE + SIZE + 4, b'\x01\x02\x03\x04')
    assert w.resp == AxiResp.DECERR
    assert n[0] == 0
    # e um acesso válido depois continua funcionando
    await master.write_dword(BASE + 8, 0x12345678)
    assert await master.read_dword(BASE + 8) == 0x12345678


@cocotb.test()
async def test_aleatorio(dut):
    """Leituras e escritas aleatórias em paralelo, com pausas nos dois lados, contra um modelo."""
    random.seed(107)
    master, ram = await setup(dut, pausas=True)
    PALAVRAS = 256                                   # região pequena: as leituras acertam o que foi escrito
    modelo = {}
    for i in range(PALAVRAS):
        v = random.getrandbits(32)
        modelo[i] = v
        ram.write(4 * i, v.to_bytes(4, 'little'))

    async def escritor():
        for _ in range(300):
            i = random.randrange(PALAVRAS)
            v = random.getrandbits(32)
            modelo[i] = v
            await master.write_dword(BASE + 4 * i, v)

    lidos = []

    async def leitor():
        for _ in range(300):
            i = random.randrange(PALAVRAS)
            lidos.append((i, await master.read_dword(BASE + 4 * i)))

    await Combine(cocotb.start_soon(escritor()), cocotb.start_soon(leitor()))
    # As leituras correram junto com as escritas; no fim, tudo tem de bater com o modelo
    for i in range(PALAVRAS):
        assert await master.read_dword(BASE + 4 * i) == modelo[i], f"palavra {i}"
    assert len(lidos) == 300
