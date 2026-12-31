"""
test_axil_crossbar.py - Testes do crossbar AXI4-Lite (rtl/soc/axil_crossbar.vhd).

Três gerenciadores (cocotbext-axi AxiLiteMaster) e os subordinados AXI do mapa (AxiLiteRam): RAM, VGA, NPU e DDR2, e a
ponte APB (a região dos periféricos de controle inteira). As bases e as janelas vêm do soc_config.yml. A Boot ROM fica
fora do crossbar ("bus: cpu"), e a região dela responde DECERR. Confere:
  - decodificação: cada janela chega ao seu subordinado, com o endereço completo;
  - DECERR em região sem subordinado e nos espaços entre as janelas de uma região, sem efeito nos subordinados;
  - gerenciadores em subordinados diferentes ao mesmo tempo, e disputando o mesmo subordinado;
  - transações pendentes: várias leituras e escritas emitidas sem esperar, com as respostas em ordem;
  - tráfego aleatório dos três gerenciadores contra um modelo de referência;
  - troca de dono (rodízio): um gerenciador em fluxo contínuo não prende o subordinado.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Combine, Timer, with_timeout
from cocotb.utils import get_sim_time
from cocotbext.axi import AxiLiteBus, AxiLiteMaster, AxiLiteRam
from cocotbext.axi.constants import AxiResp

import sim.soc.soc_map as soc

REGION = 1 << 28
_BASES = {n: getattr(soc, n.upper() + '_BASE') for n in soc.BUS}
_AXI = [n for n, b in soc.BUS.items() if b == 'axi']
APB_REGIONS = sorted({_BASES[n] >> 28 for n, b in soc.BUS.items() if b == 'apb'})

# Base de cada subordinado do crossbar; a ponte APB atende a região dos periféricos de controle inteira
SUBORDINATES = {n: _BASES[n] for n in ('ram', 'vga', 'npu')}
SUBORDINATES['apb'] = soc.UART_BASE
# Deslocamento da base dentro da região: é o endereço que o modelo de memória do subordinado vê
OFF = {n: b % REGION for n, b in SUBORDINATES.items()}


def subordinate_of(addr):
    if addr >> 28 in APB_REGIONS:
        return 'apb'
    for n in _AXI:
        if _BASES[n] <= addr < _BASES[n] + soc.WINDOW[n]:
            return n
    return None


# Sem subordinado no crossbar: regiões livres, a da Boot ROM ("bus: cpu") e o espaço logo depois de cada janela AXI
UNMAPPED = [a for a in [r << 28 for r in range(16)] + [_BASES[n] + soc.WINDOW[n] for n in _AXI]
            if a < 1 << 32 and subordinate_of(a) is None and subordinate_of(a + 0xFFF) is None]


async def setup(dut):
    dut.rst_i.value = 1                                            # Antes dos modelos, que leem o reset
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    managers = [AxiLiteMaster(AxiLiteBus.from_prefix(dut, f"s{m}_axil"), dut.clk_i, dut.rst_i) for m in range(3)]
    rams = {name: AxiLiteRam(AxiLiteBus.from_prefix(dut, f"m_{name}_axil"), dut.clk_i, dut.rst_i, size=REGION)
            for name in SUBORDINATES}
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)       # cocotbext-axi registra cada transação
    dut.rst_i.value = 1
    for _ in range(5):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk_i)
    return managers, rams


@cocotb.test()
async def test_decodificacao(dut):
    """Cada janela vai ao seu subordinado; o subordinado recebe o endereço completo."""
    managers, rams = await setup(dut)
    m = managers[2]
    for name, base in SUBORDINATES.items():
        addr = base + 0x230
        data = (0xA0000000 | base >> 20 | 0x55).to_bytes(4, 'little')
        wr = await m.write(addr, data)
        assert wr.resp == AxiResp.OKAY, f"{name}: escrita com {wr.resp}"
        assert rams[name].read(OFF[name] + 0x230, 4) == data, f"{name}: dado não chegou ao subordinado"
        rd = await m.read(addr, 4)
        assert rd.resp == AxiResp.OKAY and rd.data == data, f"{name}: leitura {rd}"

    # Todas as janelas do APB chegam à ponte, e também um endereço livre da região (a ponte responde DECERR nele)
    apb = sorted(_BASES[n] for n, b in soc.BUS.items() if b == 'apb') + [soc.UART_BASE + 0xF000]
    for i, base in enumerate(apb):
        await m.write(base + 0x40 + 4 * i, bytes([i, 0, 0, 0x7E]))
        assert rams['apb'].read(base % REGION + 0x40 + 4 * i, 4) == bytes([i, 0, 0, 0x7E])


@cocotb.test()
async def test_decerr(dut):
    """Região sem subordinado: DECERR, leitura com zero, escrita sem efeito em nenhum subordinado."""
    managers, rams = await setup(dut)
    for name in rams:
        rams[name].write(OFF[name] + 0x100, b'\x11\x22\x33\x44')
    for mi, m in enumerate(managers):
        for addr in UNMAPPED:
            rd = await m.read(addr + 0x100, 4)
            assert rd.resp == AxiResp.DECERR, f"gerenciador {mi}, 0x{addr:08X}: leitura com {rd.resp}"
            assert rd.data == b'\x00\x00\x00\x00'
            wr = await m.write(addr + 0x100, b'\xde\xad\xbe\xef')
            assert wr.resp == AxiResp.DECERR, f"gerenciador {mi}, 0x{addr:08X}: escrita com {wr.resp}"
    for name in rams:
        assert rams[name].read(OFF[name] + 0x100, 4) == b'\x11\x22\x33\x44', f"{name} foi escrito por um DECERR"

    # Depois de um DECERR, o gerenciador volta a acessar subordinados normalmente
    rd = await managers[0].read(SUBORDINATES['ram'] + 0x100, 4)
    assert rd.resp == AxiResp.OKAY and rd.data == b'\x11\x22\x33\x44'


@cocotb.test()
async def test_pendentes_em_ordem(dut):
    """Várias leituras e escritas emitidas sem esperar: respostas em ordem, inclusive com troca de subordinado."""
    managers, rams = await setup(dut)
    m = managers[0]
    for i in range(16):
        rams['ram'].write(OFF['ram'] + 4 * i, (0x1000 + i).to_bytes(4, 'little'))
        rams['npu'].write(OFF['npu'] + 4 * i, (0x2000 + i).to_bytes(4, 'little'))

    # Leituras alternando a cada 4 entre RAM e NPU: o gerenciador precisa esperar as pendentes antes de trocar
    addrs = [(SUBORDINATES['ram'] if (i // 4) % 2 == 0 else SUBORDINATES['npu']) + 4 * i for i in range(16)]
    evs = [m.init_read(a, 4) for a in addrs]
    for i, ev in enumerate(evs):
        await ev.wait()
        rd = ev.data
        base = 0x1000 if (i // 4) % 2 == 0 else 0x2000
        assert rd.data == (base + i).to_bytes(4, 'little'), f"leitura {i}: {rd.data.hex()}"

    # Escritas pendentes seguidas de leituras, misturando DECERR no meio
    evs = []
    for i in range(12):
        addr = SUBORDINATES['vga'] + 4 * i if i != 6 else UNMAPPED[0]
        evs.append((i, m.init_write(addr, (0x3000 + i).to_bytes(4, 'little'))))
    for i, ev in evs:
        await ev.wait()
        assert ev.data.resp == (AxiResp.DECERR if i == 6 else AxiResp.OKAY), f"escrita {i}: {ev.data.resp}"
    for i in range(12):
        if i != 6:
            assert rams['vga'].read(OFF['vga'] + 4 * i, 4) == (0x3000 + i).to_bytes(4, 'little')


@cocotb.test()
async def test_concorrencia(dut):
    """Três gerenciadores ao mesmo tempo: em subordinados diferentes e todos no mesmo subordinado."""
    managers, rams = await setup(dut)

    async def rajada(m, base, tag, n=24):
        for i in range(n):
            await m.write(base + 4 * i, ((tag << 24) | i).to_bytes(4, 'little'))
        for i in range(n):
            rd = await m.read(base + 4 * i, 4)
            assert rd.data == ((tag << 24) | i).to_bytes(4, 'little'), f"gerenciador {tag}, palavra {i}"

    # Subordinados diferentes
    await Combine(*[cocotb.start_soon(rajada(managers[k], base, k))
                    for k, base in enumerate([SUBORDINATES['ram'], SUBORDINATES['npu'], SUBORDINATES['apb']])])
    # O mesmo subordinado, faixas diferentes
    await Combine(*[cocotb.start_soon(rajada(managers[k], SUBORDINATES['ram'] + 0x1000 * (k + 1), 0x10 + k))
                    for k in range(3)])


@cocotb.test()
async def test_trafego_aleatorio(dut):
    """Três gerenciadores com acessos aleatórios (máscara de bytes inclusive), comparados com um modelo."""
    managers, rams = await setup(dut)
    rng = random.Random(0x5EED)
    model = {}            # endereço de palavra -> bytes, por gerenciador (faixas disjuntas)

    def faixa(k):
        return 0x400 * (k + 1)          # dentro da menor janela (a da NPU, 4 KB)

    async def agente(k, n=150):
        m = managers[k]
        r = random.Random(rng.randrange(1 << 30) + k)
        pend = []
        for _ in range(n):
            name = r.choice(list(SUBORDINATES) + ['none'])
            base = UNMAPPED[0] if name == 'none' else SUBORDINATES[name]
            word = faixa(k) + 4 * r.randrange(32)
            addr = base + word
            if r.random() < 0.5:
                nbytes = r.choice([1, 2, 4])
                off = r.randrange(0, 4, nbytes)
                data = bytes(r.randrange(256) for _ in range(nbytes))
                wr = await m.write(addr + off, data)
                if name == 'none':
                    assert wr.resp == AxiResp.DECERR
                else:
                    assert wr.resp == AxiResp.OKAY
                    cur = bytearray(model.get((name, word), rams[name].read(OFF[name] + word, 4)))
                    cur[off:off + nbytes] = data
                    model[(name, word)] = bytes(cur)
            else:
                rd = await m.read(addr, 4)
                if name == 'none':
                    assert rd.resp == AxiResp.DECERR
                else:
                    exp = model.get((name, word), rams[name].read(OFF[name] + word, 4))
                    assert rd.resp == AxiResp.OKAY and rd.data == exp, \
                        f"gerenciador {k}, {name}+0x{word:X}: {rd.data.hex()} != {exp.hex()}"
            if r.random() < 0.2:
                for _ in range(r.randrange(4)):
                    await RisingEdge(dut.clk_i)

    await Combine(*[cocotb.start_soon(agente(k)) for k in range(3)])
    for (name, word), data in model.items():
        assert rams[name].read(OFF[name] + word, 4) == data, f"{name}+0x{word:X} diverge do modelo"


@cocotb.test()
async def test_troca_de_dono(dut):
    """Um gerenciador lendo sem parar (ARVALID sempre alto, como o DMA) não prende o subordinado: outro entra logo."""
    # O gerenciador 0 é dirigido à mão; o cocotbext-axi espera cada lote terminar e deixaria as pendências zerarem
    dut.rst_i.value = 1
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    for sig in ('awvalid', 'wvalid', 'bready', 'awaddr', 'wdata', 'wstrb', 'awprot', 'arprot'):
        getattr(dut, 's0_axil_' + sig).value = 0
    dut.s0_axil_araddr.value = SUBORDINATES['ram']
    dut.s0_axil_arvalid.value = 0
    dut.s0_axil_rready.value = 1
    outro = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s2_axil"), dut.clk_i, dut.rst_i)
    rams = {name: AxiLiteRam(AxiLiteBus.from_prefix(dut, f"m_{name}_axil"), dut.clk_i, dut.rst_i, size=REGION)
            for name in SUBORDINATES}
    for m in (1,):
        AxiLiteMaster(AxiLiteBus.from_prefix(dut, f"s{m}_axil"), dut.clk_i, dut.rst_i)
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)
    for _ in range(5):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)

    dut.s0_axil_arvalid.value = 1                        # Fluxo contínuo de leituras na RAM
    for _ in range(20):
        await RisingEdge(dut.clk_i)

    base = SUBORDINATES['ram']
    rams['ram'].write(OFF['ram'] + 0x400, b'\x11\x22\x33\x44')
    for i in range(4):
        inicio = get_sim_time('ns')
        rd = await with_timeout(outro.read(base + 0x400, 4), 2000, 'ns')
        ciclos = (get_sim_time('ns') - inicio) / 10
        assert rd.data == b'\x11\x22\x33\x44'
        assert ciclos < 40, f"o segundo gerenciador esperou {ciclos:.0f} ciclos com o fluxo rodando"
    dut.s0_axil_arvalid.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk_i)
