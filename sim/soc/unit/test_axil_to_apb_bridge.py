"""
test_axil_to_apb_bridge.py - Testes da ponte AXI4-Lite → APB (rtl/soc/axil_to_apb_bridge.vhd).

Lado AXI4-Lite: AxiLiteMaster do cocotbext-axi. Lado APB: um modelo de periférico escrito aqui (o protocolo tem
duas fases), com memória própria, estados de espera e erro configuráveis. Confere:
  - leitura e escrita, com PSTRB = WSTRB byte a byte;
  - as duas fases do APB: PSEL sozinho na preparação, PENABLE no acesso, sinais estáveis até o PREADY;
  - PSEL só do periférico decodificado;
  - estados de espera (PREADY = 0) e PSLVERR virando SLVERR;
  - região sem periférico no APB: DECERR sem passar pelo APB;
  - AW e W em ciclos diferentes e leituras e escritas concorrentes.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly, Timer, Combine
from cocotbext.axi import AxiLiteBus, AxiLiteMaster
from cocotbext.axi.constants import AxiResp

import sim.soc.soc_map as soc

# Ordem de apb_subordinate_t (bit de apb_psel): a dos periféricos APB no soc_config.yml
APB_NAMES = [n for n, b in soc.BUS.items() if b == 'apb']
APB_BASE = {n: getattr(soc, n.upper() + '_BASE') for n in APB_NAMES}


class ApbSubordinate:
    """Periférico APB de teste: memória por endereço, espera aleatória e erro em endereços marcados."""

    def __init__(self, dut, max_wait=0, seed=1):
        self.dut = dut
        self.mem = {}
        self.max_wait = max_wait
        self.err_addrs = set()
        self.rng = random.Random(seed)
        self.accesses = []           # (nome do periférico, escrita?, endereço)
        dut.apb_pready.value = 0
        dut.apb_pslverr.value = 0
        dut.apb_prdata.value = 0
        cocotb.start_soon(self.run())

    async def run(self):
        dut = self.dut
        while True:
            await RisingEdge(dut.clk_i)
            await ReadOnly()
            psel = int(dut.apb_psel.value)
            if psel == 0:
                continue
            assert bin(psel).count('1') == 1, f"mais de um PSEL: {psel:07b}"
            assert int(dut.apb_penable.value) == 0, "PENABLE na fase de preparação"
            sel = APB_NAMES[psel.bit_length() - 1]
            addr = int(dut.apb_paddr.value)
            write = int(dut.apb_pwrite.value)
            wdata = int(dut.apb_pwdata.value)
            strb = int(dut.apb_pstrb.value)
            assert APB_BASE[sel] <= addr < APB_BASE[sel] + soc.WINDOW[sel], f"PSEL de {sel} para 0x{addr:08X}"

            # Fase de acesso: espera aleatória, sinais estáveis
            wait = self.rng.randrange(self.max_wait + 1)
            await RisingEdge(dut.clk_i)
            for k in range(wait + 1):
                await ReadOnly()
                assert int(dut.apb_penable.value) == 1 and int(dut.apb_psel.value) == psel
                assert int(dut.apb_paddr.value) == addr and int(dut.apb_pwrite.value) == write
                await Timer(1, unit="ns")
                last = k == wait
                dut.apb_pready.value = 1 if last else 0
                err = addr in self.err_addrs
                dut.apb_pslverr.value = 1 if (last and err) else 0
                word = addr & ~3
                cur = self.mem.get(word, 0)
                if last:
                    if write and not err:
                        for b in range(4):
                            if strb >> b & 1:
                                cur = (cur & ~(0xFF << 8 * b)) | (wdata & (0xFF << 8 * b))
                        self.mem[word] = cur
                    dut.apb_prdata.value = 0 if write else cur
                    self.accesses.append((sel, bool(write), addr))
                await RisingEdge(dut.clk_i)
            dut.apb_pready.value = 0
            dut.apb_pslverr.value = 0


async def setup(dut, max_wait=0):
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)
    dut.rst_i.value = 1
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    m = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk_i, dut.rst_i)
    apb = ApbSubordinate(dut, max_wait=max_wait)
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return m, apb


@cocotb.test()
async def test_leitura_escrita(dut):
    """Leitura e escrita em cada periférico, com o PSEL certo."""
    m, apb = await setup(dut)
    for i, name in enumerate(APB_NAMES):
        addr = APB_BASE[name] + 0x10 + 4 * i
        wr = await m.write(addr, (0xC0DE0000 + i).to_bytes(4, 'little'))
        assert wr.resp == AxiResp.OKAY
        rd = await m.read(addr, 4)
        assert rd.resp == AxiResp.OKAY and int.from_bytes(rd.data, 'little') == 0xC0DE0000 + i
    assert [a[0] for a in apb.accesses] == [n for n in APB_NAMES for _ in range(2)]


@cocotb.test()
async def test_pstrb(dut):
    """Escritas de 1 e 2 bytes: PSTRB = WSTRB, só os bytes marcados mudam."""
    m, apb = await setup(dut)
    base = APB_BASE['uart'] + 0x20
    await m.write(base, b'\x11\x22\x33\x44')
    await m.write(base + 1, b'\xAA')
    await m.write(base + 2, b'\xBB\xCC')
    rd = await m.read(base, 4)
    assert rd.data == b'\x11\xAA\xBB\xCC', rd.data.hex()


@cocotb.test()
async def test_espera_e_erro(dut):
    """PREADY atrasado e PSLVERR → SLVERR, para leitura e escrita."""
    m, apb = await setup(dut, max_wait=3)
    addr = APB_BASE['gpio'] + 0x8
    for i in range(10):
        await m.write(addr, i.to_bytes(4, 'little'))
        rd = await m.read(addr, 4)
        assert int.from_bytes(rd.data, 'little') == i
    apb.err_addrs.add(addr + 4)
    wr = await m.write(addr + 4, b'\x01\x02\x03\x04')
    assert wr.resp == AxiResp.SLVERR
    rd = await m.read(addr + 4, 4)
    assert rd.resp == AxiResp.SLVERR


@cocotb.test()
async def test_decerr_sem_periferico(dut):
    """Endereço sem periférico no APB (outra região, janela livre ou periférico desabilitado): DECERR sem acesso APB."""
    m, apb = await setup(dut)
    n = len(apb.accesses)
    livre = soc.UART_BASE + 0xF000                   # janela livre na região dos periféricos de controle
    for addr in (0x80000000, 0x00000010, 0x90000000, 0xF0000000, livre, soc.PLIC_BASE - 4):
        rd = await m.read(addr, 4)
        assert rd.resp == AxiResp.DECERR and rd.data == b'\x00' * 4
        wr = await m.write(addr, b'\xFF' * 4)
        assert wr.resp == AxiResp.DECERR
    assert len(apb.accesses) == n, "um DECERR passou pelo APB"


@cocotb.test()
async def test_concorrente(dut):
    """Leituras e escritas disparadas juntas: uma transação por vez no APB, todas corretas."""
    m, apb = await setup(dut, max_wait=2)
    base = APB_BASE['plic'] + 0x100
    evs = [m.init_write(base + 4 * i, (0x500 + i).to_bytes(4, 'little')) for i in range(8)]
    for ev in evs:
        await ev.wait()
    rds = [m.init_read(base + 4 * i, 4) for i in range(8)]
    wrs = [m.init_write(base + 0x40 + 4 * i, (0x900 + i).to_bytes(4, 'little')) for i in range(8)]
    for i, ev in enumerate(rds):
        await ev.wait()
        assert int.from_bytes(ev.data.data, 'little') == 0x500 + i
    for ev in wrs:
        await ev.wait()
    for i in range(8):
        assert apb.mem[base + 0x40 + 4 * i] == 0x900 + i
