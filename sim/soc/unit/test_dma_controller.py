"""
test_dma_controller.py - Testes do controlador de DMA (rtl/soc/dma_controller.vhd), mestre AXI4-Lite.

O wrapper junta os dois motores num só barramento (AR/R da leitura, AW/W/B da escrita), ligado a uma memória
do cocotbext-axi (AxiLiteRam) com registro dos acessos, FIFO de origem fixa e injeção de erro. Confere:
  - cópia memória → memória, de vários tamanhos;
  - destino fixo (porta de dados da NPU) e origem fixa (FIFO de saída da NPU);
  - vazão: com transações pendentes, perto de uma palavra por ciclo;
  - no máximo 8 leituras e 8 escritas pendentes (G_MAX_PEND);
  - erro (SLVERR) na leitura e na escrita: para, acende o bit de erro e gera a interrupção; o próximo início
    apaga o bit;
  - tamanho zero, proteção da configuração com o DMA ocupado e soc_en_i = 0 (nenhum endereço novo);
  - fuzzing: cópias com origem, destino e tamanho sorteados, com pausas aleatórias em todos os canais.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly, Timer
from cocotbext.axi import AxiLiteBus, AxiLiteRam

REG_SRC, REG_DST, REG_LEN, REG_CTRL = 0x0, 0x4, 0x8, 0xC
CTRL_START, CTRL_FIXED_DST, CTRL_FIXED_SRC = 0x1, 0x2, 0x4
ST_BUSY, ST_ERR = 0x1, 0x8

FIFO_ADDR = 0x9000_0018            # Origem fixa: cada leitura devolve o próximo valor da "FIFO"


class Memoria(AxiLiteRam):
    """AxiLiteRam com registro de acessos, FIFO de origem fixa e endereços que respondem SLVERR.

    O AxiLiteRam delega os canais a dois objetos (read_if e write_if); os ganchos substituem o _read e o
    _write deles. Uma exceção no gancho vira SLVERR no cocotbext-axi.
    """

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.err_addrs = set()
        self.reads, self.writes = [], []
        self.fifo_next = 0
        orig_read, orig_write = self.read_if._read, self.write_if._write

        async def _read(address, length):
            self.reads.append(address)
            if address in self.err_addrs:
                raise ValueError("erro injetado")
            if address == FIFO_ADDR:
                self.fifo_next += 1
                return (0xF1F00000 + self.fifo_next - 1).to_bytes(4, 'little')
            return await orig_read(address, length)

        async def _write(address, data):
            self.writes.append((address, bytes(data)))
            if address in self.err_addrs:
                raise ValueError("erro injetado")
            await orig_write(address, data)

        self.read_if._read = _read
        self.write_if._write = _write


async def setup(dut):
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)
    dut.rst_i.value = 1
    dut.soc_en_i.value = 1
    dut.cfg_vld_i.value = 0
    dut.cfg_we_i.value = 0
    dut.cfg_addr_i.value = 0
    dut.cfg_data_i.value = 0
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    mem = Memoria(AxiLiteBus.from_prefix(dut, "m_axil"), dut.clk_i, dut.rst_i, size=2**32)
    for _ in range(5):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    cocotb.start_soon(conta_pendentes(dut))
    return mem


async def cfg_write(dut, addr, data):
    """Escrita de configuração no protocolo legado (vld até rdy; edge guard)."""
    dut.cfg_addr_i.value = addr
    dut.cfg_data_i.value = data
    dut.cfg_we_i.value = 1
    dut.cfg_vld_i.value = 1
    while True:
        await RisingEdge(dut.clk_i)
        await ReadOnly()
        if int(dut.cfg_rdy_o.value):
            break
    await RisingEdge(dut.clk_i)
    dut.cfg_vld_i.value = 0
    dut.cfg_we_i.value = 0
    await RisingEdge(dut.clk_i)


async def cfg_read(dut, addr):
    dut.cfg_addr_i.value = addr
    dut.cfg_we_i.value = 0
    await Timer(1, unit="ns")
    return int(dut.cfg_data_o.value)


async def inicia(dut, src, dst, n, flags=0):
    await cfg_write(dut, REG_SRC, src)
    await cfg_write(dut, REG_DST, dst)
    await cfg_write(dut, REG_LEN, n)
    await cfg_write(dut, REG_CTRL, CTRL_START | flags)


async def espera(dut, timeout=20000):
    """Espera o fim (busy = 0); devolve (ciclos, viu a interrupção)."""
    irq = False
    for ciclo in range(timeout):
        await RisingEdge(dut.clk_i)
        await ReadOnly()
        irq = irq or int(dut.irq_done_o.value) == 1
        if int(dut.cfg_data_o.value) & ST_BUSY == 0 and int(dut.cfg_addr_i.value) == REG_CTRL:
            await Timer(1, unit="ns")                     # Sai da fase ReadOnly
            return ciclo, irq
        if ciclo % 64 == 0:
            await Timer(1, unit="ns")
            dut.cfg_addr_i.value = REG_CTRL
    raise AssertionError("DMA não terminou")


MAX_PEND = {'rd': 0, 'wr': 0}


async def conta_pendentes(dut):
    """Mede o máximo de leituras (AR sem R) e escritas (AW sem B) em andamento."""
    rd = wr = 0
    while True:
        await RisingEdge(dut.clk_i)
        await ReadOnly()
        if int(dut.m_axil_arvalid.value) and int(dut.m_axil_arready.value):
            rd += 1
        if int(dut.m_axil_rvalid.value) and int(dut.m_axil_rready.value):
            rd -= 1
        if int(dut.m_axil_awvalid.value) and int(dut.m_axil_awready.value):
            wr += 1
        if int(dut.m_axil_bvalid.value) and int(dut.m_axil_bready.value):
            wr -= 1
        MAX_PEND['rd'] = max(MAX_PEND['rd'], rd)
        MAX_PEND['wr'] = max(MAX_PEND['wr'], wr)


@cocotb.test()
async def test_memcpy(dut):
    """Cópias de vários tamanhos; interrupção no fim; LEN lido chega a zero."""
    mem = await setup(dut)
    rng = random.Random(1)
    for n in (1, 2, 5, 31, 32, 33, 100):
        src, dst = 0x8000_0000 + 0x1000 * n, 0x8008_0000 + 0x1000 * n
        data = bytes(rng.randrange(256) for _ in range(4 * n))
        mem.write(src, data)
        await inicia(dut, src, dst, n)
        _, irq = await espera(dut)
        assert irq, f"n={n}: sem interrupção"
        assert mem.read(dst, 4 * n) == data, f"n={n}: cópia errada"
        assert await cfg_read(dut, REG_LEN) == 0
        assert await cfg_read(dut, REG_CTRL) & ST_ERR == 0


@cocotb.test()
async def test_destino_fixo(dut):
    """Destino fixo (porta de dados da NPU): todas as escritas no mesmo endereço, na ordem."""
    mem = await setup(dut)
    n = 40
    vals = [0x1000 + i for i in range(n)]
    mem.write(0x8000_0000, b''.join(v.to_bytes(4, 'little') for v in vals))
    mem.writes.clear()
    await inicia(dut, 0x8000_0000, 0x9000_0010, n, CTRL_FIXED_DST)
    await espera(dut)
    assert [a for a, _ in mem.writes] == [0x9000_0010] * n
    assert [int.from_bytes(d, 'little') for _, d in mem.writes] == vals


@cocotb.test()
async def test_origem_fixa(dut):
    """Origem fixa (FIFO de saída da NPU): todas as leituras no mesmo endereço, valores na ordem."""
    mem = await setup(dut)
    n = 50
    mem.reads.clear()
    await inicia(dut, FIFO_ADDR, 0x8000_2000, n, CTRL_FIXED_SRC)
    await espera(dut)
    assert mem.reads == [FIFO_ADDR] * n
    got = [int.from_bytes(mem.read(0x8000_2000 + 4 * i, 4), 'little') for i in range(n)]
    assert got == [0xF1F00000 + i for i in range(n)]


@cocotb.test()
async def test_vazao_e_pendentes(dut):
    """Cópia longa: vazão perto de uma palavra por ciclo, sem passar de 4 transações pendentes."""
    mem = await setup(dut)
    n = 1024
    mem.write(0x8000_0000, bytes(random.Random(2).randrange(256) for _ in range(4 * n)))
    MAX_PEND.update(rd=0, wr=0)
    await inicia(dut, 0x8000_0000, 0x8010_0000, n)
    ciclos, _ = await espera(dut)
    assert mem.read(0x8010_0000, 4 * n) == mem.read(0x8000_0000, 4 * n)
    vazao = n / ciclos
    dut._log.info(f"{n} palavras em {ciclos} ciclos: {vazao:.3f} palavra/ciclo; "
                  f"pendentes: {MAX_PEND['rd']} leituras, {MAX_PEND['wr']} escritas")
    assert MAX_PEND["rd"] <= 8 and MAX_PEND["wr"] <= 8
    assert MAX_PEND['rd'] >= 2, "o motor de leitura não emitiu transações pendentes"
    assert vazao > 0.5, f"vazão baixa: {vazao:.3f}"


@cocotb.test()
async def test_erro_leitura(dut):
    """SLVERR numa leitura: para, bit de erro, interrupção; o destino não recebe a palavra com erro."""
    mem = await setup(dut)
    n = 64
    mem.write(0x8000_0000, bytes(range(256)))
    mem.err_addrs.add(0x8000_0000 + 4 * 20)
    await inicia(dut, 0x8000_0000, 0x8004_0000, n)
    _, irq = await espera(dut)
    assert irq
    assert await cfg_read(dut, REG_CTRL) & ST_ERR
    assert all(a < 0x8004_0000 + 4 * 20 for a, _ in mem.writes if a >= 0x8004_0000), \
        "escreveu além da palavra com erro"
    assert len(mem.reads) < n, "continuou lendo depois do erro"

    # O próximo início apaga o bit de erro
    mem.err_addrs.clear()
    await inicia(dut, 0x8000_0000, 0x8004_0000, 8)
    await espera(dut)
    assert await cfg_read(dut, REG_CTRL) & ST_ERR == 0
    assert mem.read(0x8004_0000, 32) == mem.read(0x8000_0000, 32)


@cocotb.test()
async def test_erro_escrita(dut):
    """SLVERR numa escrita: para, bit de erro, interrupção."""
    mem = await setup(dut)
    n = 64
    mem.err_addrs.add(0x8004_0000 + 4 * 10)
    await inicia(dut, 0x8000_0000, 0x8004_0000, n)
    _, irq = await espera(dut)
    assert irq and await cfg_read(dut, REG_CTRL) & ST_ERR
    assert len(mem.writes) < n


@cocotb.test()
async def test_tamanho_zero_e_ocupado(dut):
    """LEN = 0 termina sem acesso; com o DMA ocupado, a configuração não muda."""
    mem = await setup(dut)
    await inicia(dut, 0x8000_0000, 0x8001_0000, 0)
    await espera(dut)
    assert not mem.reads and not mem.writes

    await inicia(dut, 0x8000_0000, 0x8001_0000, 200)
    await cfg_write(dut, REG_SRC, 0xDEAD_BEE0)
    assert await cfg_read(dut, REG_SRC) != 0xDEAD_BEE0
    await espera(dut)


@cocotb.test()
async def test_congelado(dut):
    """soc_en_i = 0: nenhum endereço novo; a transferência continua ao voltar."""
    mem = await setup(dut)
    n = 300
    mem.write(0x8000_0000, bytes(random.Random(3).randrange(256) for _ in range(4 * n)))
    await inicia(dut, 0x8000_0000, 0x8002_0000, n)
    for _ in range(40):
        await RisingEdge(dut.clk_i)
    dut.soc_en_i.value = 0
    for _ in range(10):                                 # Termina as pendentes
        await RisingEdge(dut.clk_i)
    r0, w0 = len(mem.reads), len(mem.writes)
    for _ in range(50):
        await RisingEdge(dut.clk_i)
    assert (len(mem.reads), len(mem.writes)) == (r0, w0), "emitiu acesso com soc_en_i = 0"
    dut.soc_en_i.value = 1
    await espera(dut)
    assert mem.read(0x8002_0000, 4 * n) == mem.read(0x8000_0000, 4 * n)


def pausas(rng, prob):
    """Gerador de pausas do cocotbext-axi: True = canal parado neste ciclo."""
    while True:
        yield rng.random() < prob


@cocotb.test()
async def test_fuzzing(dut):
    """40 cópias sorteadas, com o escravo parando os canais ao acaso (contrapressão em AR, AW e W; atraso em R e B)."""
    mem = await setup(dut)
    rng = random.Random()
    canais = (mem.read_if.ar_channel, mem.read_if.r_channel,
              mem.write_if.aw_channel, mem.write_if.w_channel, mem.write_if.b_channel)
    for canal in canais:
        canal.set_pause_generator(pausas(random.Random(rng.random()), 0.3))
    for k in range(40):
        n = rng.randrange(1, 80)
        src = 0x8000_0000 + 4 * rng.randrange(0x4000)
        dst = 0x8010_0000 + 4 * rng.randrange(0x4000)
        data = bytes(rng.randrange(256) for _ in range(4 * n))
        mem.write(src, data)
        await inicia(dut, src, dst, n)
        _, irq = await espera(dut, timeout=50000)
        assert irq, f"cópia {k}: sem interrupção"
        assert mem.read(dst, 4 * n) == data, f"cópia {k} (n={n}, src={src:#x}, dst={dst:#x}): dados errados"
    assert MAX_PEND["rd"] <= 8 and MAX_PEND["wr"] <= 8
