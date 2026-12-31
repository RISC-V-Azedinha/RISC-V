"""
test_ddr2_cache.py - Testes da cache da DDR2 (rtl/soc/ddr2_cache.vhd), pelo ddr2_cache_wrapper.

A porta AXI4 de 128 bits é atendida pelo modelo AxiRam do cocotbext-axi no lugar do MIG, com uma latência de
leitura parecida com a da placa (conversor de relógio + MIG). A cache tem 256 linhas de 32 bytes, mapeamento direto:
endereços a 8 KB de distância caem na mesma linha. Confere:
  - latência dos acertos da CPU (resposta no ciclo seguinte, leitura ou escrita) e máscara de bytes;
  - falta com escrita de volta: a linha suja expulsa chega à memória;
  - DMA: leitura que acerta (vê o dado sujo da CPU), leitura que falta pelo buffer de linha (sem alocar),
    escrita que acerta (a CPU vê), escrita que falta (direto na memória) e DECERR além de 128 MB;
  - acerto durante uma falta: a CPU continua acertando enquanto o DMA espera a memória, e o contrário;
  - busca de instruções como o núcleo pipeline faz: um pedido por ciclo, refeito quando fica sem resposta;
  - tráfego aleatório nas duas portas ao mesmo tempo, com conflitos de linha e pausas no AXI, contra um modelo.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, Timer, Combine
from cocotbext.axi import AxiLiteBus, AxiLiteMaster, AxiBus, AxiRam, AxiResp

BASE = 0xC0000000
SIZE = 1 << 20                     # O AxiRam só precisa cobrir os endereços usados (o controlador vê 27 bits)
WAY = 8 * 1024                     # Distância entre endereços da mesma linha da cache
MASK32 = 0xFFFFFFFF


class Cpu:
    """Lado do roteador: um pedido por vez, estável até rdy (amostrado antes da borda)."""

    def __init__(self, dut):
        self.dut = dut
        dut.cpu_vld.value = 0
        dut.cpu_addr.value = 0
        dut.cpu_wdata.value = 0
        dut.cpu_we.value = 0
        self.ciclos = 0            # ciclos do último acesso (borda do pedido até a borda do rdy)

    async def _acesso(self, addr, we, data):
        d = self.dut
        d.cpu_addr.value = addr
        d.cpu_we.value = we
        d.cpu_wdata.value = data
        d.cpu_vld.value = 1
        n = 0
        while True:
            await FallingEdge(d.clk_i)
            n += 1
            if d.cpu_rdy.value == 1:
                v = int(d.cpu_rdata.value)
                await RisingEdge(d.clk_i)
                break
            await RisingEdge(d.clk_i)
        d.cpu_vld.value = 0
        d.cpu_we.value = 0
        self.ciclos = n
        return v

    async def read(self, addr):
        return await self._acesso(addr, 0, 0)

    async def write(self, addr, data, we=0xF):
        await self._acesso(addr, we, data)


def pausas(*canais, p=0.3):
    def gen():
        while True:
            yield random.random() < p
    for ch in canais:
        ch.set_pause_generator(gen())


async def setup(dut, latencia=True, pausa=False):
    dut.rst_i.value = 1
    for n in ('awaddr', 'awprot', 'awvalid', 'wdata', 'wstrb', 'wvalid', 'bready', 'araddr', 'arprot', 'arvalid', 'rready'):
        getattr(dut, 's_axil_' + n).value = 0
    for n in ('awready', 'wready', 'bid', 'bresp', 'bvalid', 'arready', 'rid', 'rdata', 'rresp', 'rlast', 'rvalid'):
        getattr(dut, 'm_axi_' + n).value = 0
    dut.if_vld.value = 0
    dut.if_addr.value = 0
    cpu = Cpu(dut)
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    dma = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk_i, dut.rst_i)
    ram = AxiRam(AxiBus.from_prefix(dut, "m_axi"), dut.clk_i, dut.rst_i, size=SIZE)
    if latencia:
        # Latência de uns 20 ciclos na leitura, como o conversor de relógio e o MIG na placa
        def lat():
            while True:
                for _ in range(20):
                    yield True
                yield False
        ram.read_if.r_channel.set_pause_generator(lat())
    if pausa:
        pausas(dma.write_if.aw_channel, dma.write_if.w_channel, dma.write_if.b_channel,
               dma.read_if.ar_channel, dma.read_if.r_channel,
               ram.write_if.aw_channel, ram.write_if.w_channel, ram.write_if.b_channel, ram.read_if.ar_channel)
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return cpu, dma, ram


def mem(ram, addr):
    return int.from_bytes(ram.read(addr - BASE, 4), 'little')


@cocotb.test()
async def test_cpu_latencia(dut):
    """Falta, depois acertos: resposta no ciclo seguinte (leitura e escrita), máscara de bytes."""
    cpu, dma, ram = await setup(dut)
    ram.write(0x100, (0x11223344).to_bytes(4, 'little'))
    assert await cpu.read(BASE + 0x100) == 0x11223344          # falta: vem da memória
    falta = cpu.ciclos
    assert await cpu.read(BASE + 0x100) == 0x11223344
    assert cpu.ciclos == 2, f"leitura que acerta levou {cpu.ciclos} ciclos"
    await cpu.write(BASE + 0x104, 0xCAFEBABE)
    assert cpu.ciclos == 2, f"escrita que acerta levou {cpu.ciclos} ciclos"
    await cpu.write(BASE + 0x104, 0x000000AB, we=0x1)
    await cpu.write(BASE + 0x106, 0x00EF0000, we=0x4)
    assert await cpu.read(BASE + 0x104) == 0xCAEFBAAB
    assert mem(ram, BASE + 0x104) == 0, "write-back: a memória só muda quando a linha sai"
    dut._log.info(f"falta da CPU: {falta} ciclos; acerto: 2 (leitura e escrita)")


@cocotb.test()
async def test_escrita_de_volta(dut):
    """Linhas sujas expulsas por outras da mesma posição chegam à memória, com as duas batidas."""
    cpu, dma, ram = await setup(dut)
    for k in range(8):                                           # palavras das duas metades da linha
        await cpu.write(BASE + 0x40 + 4 * k, 0x1000 + k)
    await cpu.read(BASE + 0x40 + WAY)                            # mesma linha da cache: expulsa a suja
    for k in range(8):
        assert mem(ram, BASE + 0x40 + 4 * k) == 0x1000 + k
    for k in range(8):                                           # e volta para a cache inteira
        assert await cpu.read(BASE + 0x40 + 4 * k) == 0x1000 + k


@cocotb.test()
async def test_dma(dut):
    """DMA: acerto (vê o sujo da CPU), falta pelo buffer de linha, escrita que acerta e que falta, DECERR."""
    cpu, dma, ram = await setup(dut)
    await cpu.write(BASE + 0x200, 0xA1A1A1A1)                    # linha 0x200 na cache, suja
    assert await dma.read_dword(BASE + 0x200) == 0xA1A1A1A1      # acerto: o DMA vê o dado da CPU
    await dma.write_dword(BASE + 0x204, 0xB2B2B2B2)              # escrita que acerta
    assert await cpu.read(BASE + 0x204) == 0xB2B2B2B2
    assert mem(ram, BASE + 0x204) == 0

    for k in range(8):
        ram.write(0x3000 + 4 * k, (0x3000 + k).to_bytes(4, 'little'))
    for k in range(8):                                           # falta: uma rajada, o resto do buffer
        assert await dma.read_dword(BASE + 0x3000 + 4 * k) == 0x3000 + k
    await dma.write_dword(BASE + 0x3004, 0xD4D4D4D4)             # escrita que falta: direto na memória
    assert mem(ram, BASE + 0x3004) == 0xD4D4D4D4
    assert await dma.read_dword(BASE + 0x3004) == 0xD4D4D4D4     # o buffer foi descartado
    assert await cpu.read(BASE + 0x3004) == 0xD4D4D4D4           # a CPU traz a linha certa

    # A CPU escreve na linha que está no buffer do DMA: o buffer fica velho e é descartado
    ram.write(0x5000, (0x5000).to_bytes(4, 'little'))
    assert await dma.read_dword(BASE + 0x5000) == 0x5000
    await cpu.write(BASE + 0x5004, 0xE5E5E5E5)
    assert await dma.read_dword(BASE + 0x5004) == 0xE5E5E5E5

    r = await dma.read(BASE + (1 << 27), 4)
    assert r.resp == AxiResp.DECERR
    w = await dma.write(BASE + (1 << 27), b'\x00\x00\x00\x00')
    assert w.resp == AxiResp.DECERR


@cocotb.test()
async def test_acerto_durante_falta(dut):
    """A CPU continua acertando enquanto o DMA espera uma falta (e o contrário)."""
    cpu, dma, ram = await setup(dut)
    await cpu.write(BASE + 0x80, 1)                              # linha da CPU na cache
    fim = {}

    async def dma_falta():
        await dma.read_dword(BASE + 0x9000)                      # falta: ~20 ciclos de memória
        fim['dma'] = cocotb.utils.get_sim_time('ns')

    t = cocotb.start_soon(dma_falta())
    await RisingEdge(dut.clk_i)
    acertos = 0
    while 'dma' not in fim:
        await cpu.read(BASE + 0x80)
        assert cpu.ciclos == 2
        acertos += 1
    await t
    assert acertos >= 5, f"só {acertos} acertos da CPU durante a falta do DMA"

    await dma.read_dword(BASE + 0x80)                            # acerto do DMA na linha da CPU
    fim.clear()

    async def cpu_falta():
        await cpu.read(BASE + 0xA000)
        fim['cpu'] = True

    t = cocotb.start_soon(cpu_falta())
    n = 0
    while 'cpu' not in fim:
        await dma.read_dword(BASE + 0x80)
        n += 1
    await t
    assert n >= 2, f"só {n} acertos do DMA durante a falta da CPU"
    dut._log.info(f"durante uma falta: {acertos} acertos da CPU; {n} do DMA")


async def busca(dut, inicio, n, log):
    """Busca como o núcleo pipeline: um pedido por ciclo; sem resposta no ciclo seguinte, refaz o pedido."""
    pc = inicio
    pend = None
    ciclos = 0
    while len(log) < n:
        dut.if_vld.value = 1
        dut.if_addr.value = pc
        await FallingEdge(dut.clk_i)
        rdy = int(dut.if_rdy.value)
        dado = int(dut.if_rdata.value)
        await RisingEdge(dut.clk_i)
        ciclos += 1
        if pend is not None and rdy:
            log.append((pend, dado))
            pend = pc
            pc += 4
        elif pend is not None:
            pc = pend                                            # perdido: refaz
            pend = None
        else:
            pend = pc
            pc += 4
    dut.if_vld.value = 0
    return ciclos


@cocotb.test()
async def test_busca(dut):
    """Busca em sequência na DDR2: falta, depois uma instrução por ciclo; com dados da CPU, a busca espera."""
    cpu, dma, ram = await setup(dut)
    for k in range(64):
        ram.write(0x2000 + 4 * k, (0x13 + (k << 20)).to_bytes(4, 'little'))
    log = []
    c = await busca(dut, BASE + 0x2000, 64, log)
    for a, v in log:
        assert v == 0x13 + (((a - BASE - 0x2000) // 4) << 20), f"busca em {a:#x} leu {v:#x}"
    dut._log.info(f"64 instruções (8 linhas novas) em {c} ciclos")
    for _ in range(60):                                          # o último pedido abriu a falta da linha seguinte
        await RisingEdge(dut.clk_i)
    log = []
    c = await busca(dut, BASE + 0x2000, 64, log)
    assert c <= 66, f"64 acertos em {c} ciclos"

    # Dados e busca juntos: os dois chegam certos
    log = []
    t = cocotb.start_soon(busca(dut, BASE + 0x2000, 64, log))
    for k in range(16):
        await cpu.write(BASE + 0x6000 + 4 * k, k)
        assert await cpu.read(BASE + 0x6000 + 4 * k) == k
    await t
    for a, v in log:
        assert v == 0x13 + (((a - BASE - 0x2000) // 4) << 20)

    # A CPU escreve código (via dados) e a busca o vê, sem passar pela memória
    await cpu.write(BASE + 0x2100, 0xDEADBEEF)
    log = []
    await busca(dut, BASE + 0x2100, 1, log)
    assert log[0][1] == 0xDEADBEEF


@cocotb.test()
async def test_aleatorio(dut):
    """CPU e DMA ao mesmo tempo, com conflitos de linha e pausas, contra um modelo.

    Cada palavra tem um dono (CPU ou DMA) que escreve nela; os dois leem tudo. A leitura de uma palavra que o outro
    está escrevendo pode ver qualquer valor já escrito nela (a ordem entre os dois não é definida); no fim, todas
    têm de valer o último valor escrito.
    """
    random.seed(106)
    cpu, dma, ram = await setup(dut, pausa=True)
    # 4 vias × 16 linhas × 8 palavras: muitas expulsões e muitas linhas compartilhadas
    palavras = [BASE + v * WAY + 0x400 + 32 * l + 4 * w for v in range(4) for l in range(16) for w in range(8)]
    dono = {a: random.choice(('cpu', 'dma')) for a in palavras}
    historia = {a: {0} for a in palavras}
    final = {a: 0 for a in palavras}

    async def agente(nome, n):
        meus = [a for a in palavras if dono[a] == nome]
        for _ in range(n):
            a = random.choice(palavras)
            if dono[a] == nome and random.random() < 0.5:
                v = random.getrandbits(32)
                historia[a].add(v)
                final[a] = v
                if nome == 'cpu':
                    await cpu.write(a, v)
                else:
                    await dma.write_dword(a, v)
            else:
                v = await (cpu.read(a) if nome == 'cpu' else dma.read_dword(a))
                if dono[a] == nome:
                    assert v == final[a], f"{nome} leu {v:#x} em {a:#x}, escreveu {final[a]:#x}"
                else:
                    assert v in historia[a], f"{nome} leu {v:#x} em {a:#x}, nunca escrito"
        assert meus is not None

    await Combine(cocotb.start_soon(agente('cpu', 1500)), cocotb.start_soon(agente('dma', 600)))
    for a in palavras:
        assert await cpu.read(a) == final[a], f"CPU no fim, {a:#x}"
        assert await dma.read_dword(a) == final[a], f"DMA no fim, {a:#x}"
