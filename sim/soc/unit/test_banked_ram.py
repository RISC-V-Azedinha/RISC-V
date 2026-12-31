"""
test_banked_ram.py - Testes da RAM em bancos (rtl/soc/banked_ram.vhd), pelo banked_ram_wrapper.

A RAM do teste tem 16 KB (G_ADDR_WIDTH = 12): 4 bancos de 1024 palavras, banco = addr[3:2]. Confere:
  - porta AXI4-Lite (cocotbext-axi): leitura, escrita e máscara de bytes;
  - porta D: escrita no mesmo ciclo, leitura no ciclo seguinte, pré-busca sequencial e máscara de bytes;
  - porta I em pipeline: um pedido por ciclo, resposta no ciclo seguinte;
  - paralelismo: D e AXI em bancos diferentes no mesmo ciclo; no mesmo banco, um por vez, em rodízio;
  - tráfego aleatório nas três portas ao mesmo tempo contra um modelo, com a espera máxima da porta D.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly, Timer, Combine
from cocotbext.axi import AxiLiteBus, AxiLiteMaster

BASE = 0x80000000
WORDS = 1 << 12
MASK32 = 0xFFFFFFFF


def addr_of(word):
    return BASE + 4 * word


async def setup(dut, axi_master=True):
    dut.rst_i.value = 1
    for sig in ('i_vld', 'd_vld', 'd_we', 'd_addr', 'd_wdata', 'i_addr'):
        getattr(dut, sig).value = 0
    if not axi_master:
        for sig in ('awvalid', 'wvalid', 'arvalid', 'awaddr', 'araddr', 'wdata', 'wstrb', 'awprot', 'arprot'):
            getattr(dut, 's_axil_' + sig).value = 0
        dut.s_axil_bready.value = 1
        dut.s_axil_rready.value = 1
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    master = None
    if axi_master:
        master = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk_i, dut.rst_i)
        logging.getLogger("cocotb.tb").setLevel(logging.WARNING)
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return master


class DPort:
    """Gerenciador da porta D: pedido estável até o rdy; devolve o dado e quantos ciclos esperou."""

    def __init__(self, dut):
        self.dut = dut
        self.max_wait = {'r': 0, 'w': 0}

    async def op(self, word, we=0, data=0):
        dut = self.dut
        dut.d_addr.value = addr_of(word)
        dut.d_we.value = we
        dut.d_wdata.value = data
        dut.d_vld.value = 1
        wait = 0
        while True:
            await ReadOnly()
            if int(dut.d_rdy.value) == 1:
                rdata = int(dut.d_rdata.value)
                break
            await RisingEdge(dut.clk_i)
            wait += 1
        await RisingEdge(dut.clk_i)              # O acesso termina nesta borda
        kind = 'w' if we else 'r'
        self.max_wait[kind] = max(self.max_wait[kind], wait)
        return rdata, wait

    def idle(self):
        self.dut.d_vld.value = 0
        self.dut.d_we.value = 0

    async def write(self, word, data, we=0xF):
        _, wait = await self.op(word, we, data)
        return wait

    async def read(self, word):
        return await self.op(word)


def apply_mask(old, new, we):
    for i in range(4):
        if we >> i & 1:
            old = (old & ~(0xFF << 8 * i)) | (new & (0xFF << 8 * i))
    return old


@cocotb.test()
async def test_axi_basico(dut):
    """Leitura e escrita pela porta AXI4-Lite, com máscara de bytes."""
    m = await setup(dut)
    for w in (0, 1, 2, 3, 4, 1023, 4095):
        await m.write_dword(addr_of(w), 0x1000 + w)
    for w in (0, 1, 2, 3, 4, 1023, 4095):
        assert await m.read_dword(addr_of(w)) == 0x1000 + w, f"palavra {w}"
    await m.write_dword(addr_of(8), 0xAABBCCDD)
    await m.write(addr_of(8) + 1, b'\x11')
    await m.write(addr_of(8) + 2, b'\x22\x33')
    assert await m.read_dword(addr_of(8)) == 0x332211DD


@cocotb.test()
async def test_porta_d(dut):
    """Escrita no mesmo ciclo, leitura no seguinte, pré-busca sequencial e máscara de bytes."""
    await setup(dut)
    d = DPort(dut)
    for w in range(16):
        assert await d.write(w, 0xC0DE0000 + w) == 0, "escrita sem disputa espera"
    # Leitura isolada: um ciclo de espera
    data, wait = await d.read(5)
    assert data == 0xC0DE0005 and wait == 1, f"leitura isolada: {data:#x}, {wait} ciclos"
    d.idle()
    await RisingEdge(dut.clk_i)
    # Leituras seguidas em endereços consecutivos: a primeira espera, as seguintes saem da pré-busca
    waits = []
    for w in range(8):
        data, wait = await d.read(w)
        assert data == 0xC0DE0000 + w, f"pré-busca: palavra {w} = {data:#x}"
        waits.append(wait)
    assert waits[0] == 1 and all(x == 0 for x in waits[1:]), f"esperas na sequência: {waits}"
    # Fora da sequência: volta a esperar um ciclo
    data, wait = await d.read(12)
    assert data == 0xC0DE000C and wait == 1
    # Máscara de bytes
    await d.write(20, 0x11223344)
    await d.write(20, 0x0000AA00, we=0b0010)
    await d.write(20, 0xBB000000, we=0b1000)
    data, _ = await d.read(20)
    assert data == 0xBB22AA44, f"máscara: {data:#x}"
    d.idle()


@cocotb.test()
async def test_porta_i(dut):
    """Busca em pipeline: um endereço por ciclo, resposta no ciclo seguinte, em qualquer banco."""
    await setup(dut)
    d = DPort(dut)
    for w in range(64):
        await d.write(w, 0x51000000 | w * 3)
    d.idle()
    seq = [0, 1, 2, 3, 7, 6, 63, 32, 33, 9, 9, 10]
    got = []
    await FallingEdge(dut.clk_i)
    for w in seq:                            # Um endereço por ciclo; a resposta é conferida no meio do seguinte
        dut.i_addr.value = addr_of(w)
        dut.i_vld.value = 1
        await RisingEdge(dut.clk_i)
        await FallingEdge(dut.clk_i)
        assert int(dut.i_rdy.value) == 1
        got.append(int(dut.i_rdata.value))
    dut.i_vld.value = 0
    assert got == [0x51000000 | w * 3 for w in seq], f"busca: {[hex(x) for x in got]}"


@cocotb.test()
async def test_paralelismo(dut):
    """D e AXI-E em bancos diferentes no mesmo ciclo; no mesmo banco, um por ciclo, em rodízio."""
    await setup(dut, axi_master=False)

    async def ciclo(d_word, e_word):
        dut.d_addr.value = addr_of(d_word)
        dut.d_we.value = 0xF
        dut.d_wdata.value = 0xD0000000 | d_word
        dut.d_vld.value = 1
        dut.s_axil_awaddr.value = addr_of(e_word)
        dut.s_axil_wdata.value = 0xE0000000 | e_word
        dut.s_axil_wstrb.value = 0xF
        dut.s_axil_awvalid.value = 1
        dut.s_axil_wvalid.value = 1
        await ReadOnly()
        r = (int(dut.d_rdy.value), int(dut.s_axil_awready.value))
        await RisingEdge(dut.clk_i)
        return r

    # Bancos diferentes (palavra 0 no banco 0, palavra 1 no banco 1): os dois no mesmo ciclo
    assert await ciclo(0, 1) == (1, 1), "bancos diferentes deveriam andar juntos"
    # Mesmo banco (palavras 4 e 8, banco 0): um por ciclo, alternando
    first = await ciclo(4, 8)
    assert sum(first) == 1, f"mesmo banco: {first}"
    if first == (1, 0):
        second = await ciclo(16, 8)          # D já foi atendido: agora vence o AXI
    else:
        second = await ciclo(4, 12)          # AXI já foi atendido: agora vence a D
    assert sum(second) == 1 and second != first, f"rodízio: {first} e depois {second}"
    dut.d_vld.value = 0
    dut.s_axil_awvalid.value = 0
    dut.s_axil_wvalid.value = 0
    await RisingEdge(dut.clk_i)


@cocotb.test()
async def test_aleatorio(dut):
    """D, AXI e I ao mesmo tempo, em regiões separadas, contra um modelo; espera da D limitada."""
    m = await setup(dut)
    d = DPort(dut)
    rnd = random.Random(1234)
    model = {}
    # Regiões: D nas palavras 0..1023, AXI em 1024..2047, I lê 2048..2111 (preenchida antes)
    # A memória não volta a zero entre os testes: preenche as três regiões antes (pela porta D, uma por ciclo)
    for w in range(2112):
        v = rnd.getrandbits(32)
        await d.write(w, v)
        model[w] = v
    d.idle()

    async def d_traffic():
        for _ in range(600):
            w = rnd.randrange(0, 1024)
            if rnd.random() < 0.5:
                we = rnd.choice([0xF, 0xF, 0x1, 0x2, 0x4, 0x8, 0x3, 0xC])
                v = rnd.getrandbits(32)
                await d.write(w, v, we)
                model[w] = apply_mask(model[w], v, we)
            else:
                if rnd.random() < 0.3:          # Às vezes, uma sequência (pré-busca)
                    for k in range(rnd.randrange(2, 6)):
                        ww = (w + k) % 1024
                        data, _ = await d.read(ww)
                        assert data == model[ww], f"D leu {data:#x} em {ww}, esperado {model[ww]:#x}"
                else:
                    data, _ = await d.read(w)
                    assert data == model[w], f"D leu {data:#x} em {w}, esperado {model[w]:#x}"
            if rnd.random() < 0.2:
                d.idle()
                await RisingEdge(dut.clk_i)
        d.idle()

    async def axi_traffic():
        local = {w: model[w] for w in range(1024, 2048)}
        for _ in range(300):
            w = rnd.randrange(1024, 2048)
            if rnd.random() < 0.5:
                v = rnd.getrandbits(32)
                await m.write_dword(addr_of(w), v)
                local[w] = v
            else:
                got = await m.read_dword(addr_of(w))
                assert got == local[w], f"AXI leu {got:#x} em {w}"
        model.update(local)

    async def i_traffic():
        await FallingEdge(dut.clk_i)
        for _ in range(1500):
            w = rnd.randrange(2048, 2112)
            dut.i_addr.value = addr_of(w)
            dut.i_vld.value = 1
            await RisingEdge(dut.clk_i)
            await FallingEdge(dut.clk_i)
            assert int(dut.i_rdy.value) == 1 and int(dut.i_rdata.value) == model[w], f"I em {w}"
        dut.i_vld.value = 0

    await Combine(cocotb.start_soon(d_traffic()), cocotb.start_soon(axi_traffic()), cocotb.start_soon(i_traffic()))

    # Conferência final pela porta AXI
    for w in rnd.sample(sorted(model), 200):
        assert await m.read_dword(addr_of(w)) == model[w], f"palavra {w} no fim"
    # Rodízio com 3 portas: no pior caso, 2 ciclos de espera pelo banco (+1 da leitura)
    assert d.max_wait['w'] <= 2, f"escrita da D esperou {d.max_wait['w']} ciclos"
    assert d.max_wait['r'] <= 3, f"leitura da D esperou {d.max_wait['r']} ciclos"
    dut._log.info(f"espera máxima da porta D: {d.max_wait}")
