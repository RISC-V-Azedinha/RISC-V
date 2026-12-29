"""
test_axil_crossbar.py - Testes do crossbar AXI4-Lite (rtl/soc/axil_crossbar.vhd).

Três mestres (cocotbext-axi AxiLiteMaster) e os cinco escravos do mapa (AxiLiteRam): ROM (0x0), RAM (0x8),
VGA (0x3), NPU (0x9) e a ponte APB (regiões dos periféricos de controle). Confere:
  - decodificação: cada região chega ao seu escravo, com o endereço completo;
  - DECERR em região sem escravo, para leitura e escrita, sem efeito nos escravos;
  - mestres em escravos diferentes ao mesmo tempo, e disputando o mesmo escravo;
  - transações pendentes: várias leituras e escritas emitidas sem esperar, com as respostas em ordem;
  - tráfego aleatório dos três mestres contra um modelo de referência.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Combine, Timer
from cocotbext.axi import AxiLiteBus, AxiLiteMaster, AxiLiteRam
from cocotbext.axi.constants import AxiResp

import sim.soc.soc_map as soc

# Base de cada escravo do crossbar (a ponte APB atende as regiões dos periféricos de controle)
SLAVES = {
    'rom': 0x00000000,
    'ram': 0x80000000,
    'vga': 0x30000000,
    'npu': 0x90000000,
    'apb': 0x10000000,      # UART; as demais regiões APB (APB_REGIONS) também vão à ponte
}
# Regiões da ponte e regiões livres, tiradas do soc_config.yml (via sim/soc/soc_map.py)
_BASES = {n: getattr(soc, n.upper() + '_BASE') for n in soc.BUS}
APB_REGIONS = sorted(_BASES[n] >> 28 for n, b in soc.BUS.items() if b == 'apb')
UNMAPPED = [r << 28 for r in range(16) if r not in {v >> 28 for v in _BASES.values()}]
REGION = 1 << 28


async def setup(dut):
    dut.rst_i.value = 1                                            # Antes dos modelos, que leem o reset
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    masters = [AxiLiteMaster(AxiLiteBus.from_prefix(dut, f"s{m}_axil"), dut.clk_i, dut.rst_i) for m in range(3)]
    rams = {name: AxiLiteRam(AxiLiteBus.from_prefix(dut, f"m_{name}_axil"), dut.clk_i, dut.rst_i, size=REGION)
            for name in SLAVES}
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)       # cocotbext-axi registra cada transação
    dut.rst_i.value = 1
    for _ in range(5):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    for _ in range(2):
        await RisingEdge(dut.clk_i)
    return masters, rams


def slave_of(addr):
    region = addr >> 28
    if region in APB_REGIONS:
        return 'apb'
    for name, base in SLAVES.items():
        if base >> 28 == region:
            return name
    return None


@cocotb.test()
async def test_decodificacao(dut):
    """Cada região vai ao seu escravo; a RAM do escravo recebe o offset dentro da região."""
    masters, rams = await setup(dut)
    m = masters[2]
    for name, base in SLAVES.items():
        addr = base + 0x1230
        data = (0xA0000000 | base >> 20 | 0x55).to_bytes(4, 'little')
        wr = await m.write(addr, data)
        assert wr.resp == AxiResp.OKAY, f"{name}: escrita com {wr.resp}"
        assert rams[name].read(0x1230, 4) == data, f"{name}: dado não chegou ao escravo"
        rd = await m.read(addr, 4)
        assert rd.resp == AxiResp.OKAY and rd.data == data, f"{name}: leitura {rd}"

    # Todas as regiões do APB chegam à ponte
    for i, region in enumerate(APB_REGIONS):
        await m.write((region << 28) + 0x40 + 4 * i, bytes([i, 0, 0, 0x7E]))
        assert rams['apb'].read(0x40 + 4 * i, 4) == bytes([i, 0, 0, 0x7E])


@cocotb.test()
async def test_decerr(dut):
    """Região sem escravo: DECERR, leitura com zero, escrita sem efeito em nenhum escravo."""
    masters, rams = await setup(dut)
    for name in rams:
        rams[name].write(0x100, b'\x11\x22\x33\x44')
    for mi, m in enumerate(masters):
        for addr in UNMAPPED:
            rd = await m.read(addr + 0x100, 4)
            assert rd.resp == AxiResp.DECERR, f"mestre {mi}, 0x{addr:08X}: leitura com {rd.resp}"
            assert rd.data == b'\x00\x00\x00\x00'
            wr = await m.write(addr + 0x100, b'\xde\xad\xbe\xef')
            assert wr.resp == AxiResp.DECERR, f"mestre {mi}, 0x{addr:08X}: escrita com {wr.resp}"
    for name in rams:
        assert rams[name].read(0x100, 4) == b'\x11\x22\x33\x44', f"{name} foi escrito por um DECERR"

    # Depois de um DECERR, o mestre volta a acessar escravos normalmente
    rd = await masters[0].read(SLAVES['ram'] + 0x100, 4)
    assert rd.resp == AxiResp.OKAY and rd.data == b'\x11\x22\x33\x44'


@cocotb.test()
async def test_pendentes_em_ordem(dut):
    """Várias leituras e escritas emitidas sem esperar: respostas em ordem, inclusive com troca de escravo."""
    masters, rams = await setup(dut)
    m = masters[0]
    for i in range(16):
        rams['ram'].write(4 * i, (0x1000 + i).to_bytes(4, 'little'))
        rams['npu'].write(4 * i, (0x2000 + i).to_bytes(4, 'little'))

    # Leituras alternando a cada 4 entre RAM e NPU: o mestre precisa esperar as pendentes antes de trocar
    addrs = [(SLAVES['ram'] if (i // 4) % 2 == 0 else SLAVES['npu']) + 4 * i for i in range(16)]
    evs = [m.init_read(a, 4) for a in addrs]
    for i, ev in enumerate(evs):
        await ev.wait()
        rd = ev.data
        base = 0x1000 if (i // 4) % 2 == 0 else 0x2000
        assert rd.data == (base + i).to_bytes(4, 'little'), f"leitura {i}: {rd.data.hex()}"

    # Escritas pendentes seguidas de leituras, misturando DECERR no meio
    evs = []
    for i in range(12):
        addr = SLAVES['vga'] + 4 * i if i != 6 else UNMAPPED[0]
        evs.append((i, m.init_write(addr, (0x3000 + i).to_bytes(4, 'little'))))
    for i, ev in evs:
        await ev.wait()
        assert ev.data.resp == (AxiResp.DECERR if i == 6 else AxiResp.OKAY), f"escrita {i}: {ev.data.resp}"
    for i in range(12):
        if i != 6:
            assert rams['vga'].read(4 * i, 4) == (0x3000 + i).to_bytes(4, 'little')


@cocotb.test()
async def test_concorrencia(dut):
    """Três mestres ao mesmo tempo: em escravos diferentes e todos no mesmo escravo."""
    masters, rams = await setup(dut)

    async def rajada(m, base, tag, n=24):
        for i in range(n):
            await m.write(base + 4 * i, ((tag << 24) | i).to_bytes(4, 'little'))
        for i in range(n):
            rd = await m.read(base + 4 * i, 4)
            assert rd.data == ((tag << 24) | i).to_bytes(4, 'little'), f"mestre {tag}, palavra {i}"

    # Escravos diferentes
    await Combine(*[cocotb.start_soon(rajada(masters[k], base, k))
                    for k, base in enumerate([SLAVES['ram'], SLAVES['npu'], SLAVES['apb']])])
    # O mesmo escravo, faixas diferentes
    await Combine(*[cocotb.start_soon(rajada(masters[k], SLAVES['ram'] + 0x1000 * (k + 1), 0x10 + k))
                    for k in range(3)])


@cocotb.test()
async def test_trafego_aleatorio(dut):
    """Três mestres com acessos aleatórios (máscara de bytes inclusive), comparados com um modelo."""
    masters, rams = await setup(dut)
    rng = random.Random(0x5EED)
    model = {}            # endereço de palavra -> bytes, por mestre (faixas disjuntas)

    def faixa(k):
        return 0x4000 * (k + 1)

    async def agente(k, n=150):
        m = masters[k]
        r = random.Random(rng.randrange(1 << 30) + k)
        pend = []
        for _ in range(n):
            name = r.choice(list(SLAVES) + ['none'])
            base = UNMAPPED[0] if name == 'none' else SLAVES[name]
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
                    cur = bytearray(model.get((name, word), rams[name].read(word, 4)))
                    cur[off:off + nbytes] = data
                    model[(name, word)] = bytes(cur)
            else:
                rd = await m.read(addr, 4)
                if name == 'none':
                    assert rd.resp == AxiResp.DECERR
                else:
                    exp = model.get((name, word), rams[name].read(word, 4))
                    assert rd.resp == AxiResp.OKAY and rd.data == exp, \
                        f"mestre {k}, {name}+0x{word:X}: {rd.data.hex()} != {exp.hex()}"
            if r.random() < 0.2:
                for _ in range(r.randrange(4)):
                    await RisingEdge(dut.clk_i)

    await Combine(*[cocotb.start_soon(agente(k)) for k in range(3)])
    for (name, word), data in model.items():
        assert rams[name].read(word, 4) == data, f"{name}+0x{word:X} diverge do modelo"
