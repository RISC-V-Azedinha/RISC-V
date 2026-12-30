"""
test_axil_to_bus.py - Testes do adaptador AXI4-Lite → barramento legado (rtl/soc/axil_to_bus.vhd), com G_BUBBLE.

Lado AXI4-Lite: AxiLiteMaster do cocotbext-axi. Lado legado, dois modelos de subordinado:
  - rápido: rdy no mesmo ciclo do vld (portas de dados da NPU, escrita da RAM): uma transação por ciclo;
  - lento: rdy registrado que só cai quando o vld cai (registradores de controle da NPU). Sem a pausa de um
    ciclo depois de cada acesso, o pedido seguinte seria "respondido" sem ser executado.
Confere dados, máscara de bytes, um acesso por transação, a pausa depois de acesso lento e a vazão no rápido.
"""

import logging
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly, Timer
from cocotbext.axi import AxiLiteBus, AxiLiteMaster
from cocotbext.axi.constants import AxiResp


def val(sig):
    """Valor inteiro do sinal; bits ainda indefinidos (antes do primeiro pedido) contam como zero."""
    v = sig.value
    return int(v) if v.is_resolvable else 0


class Subordinado:
    def __init__(self, dut, modo):
        self.dut, self.modo = dut, modo
        self.mem = {}
        self.acessos = []
        self.vld_hist = []                 # (vld, rdy) amostrados a cada borda
        dut.bus_rdy.value = 0
        dut.bus_rdata.value = 0
        cocotb.start_soon(self.run())

    def executa(self, addr, we, wdata):
        word = addr & ~3
        cur = self.mem.get(word, 0)
        if we:
            for b in range(4):
                if we >> b & 1:
                    cur = (cur & ~(0xFF << 8 * b)) | (wdata & (0xFF << 8 * b))
            self.mem[word] = cur
        self.acessos.append((addr, we))
        return cur

    async def run(self):
        """Amostra o pedido no meio do ciclo (estável até a borda) e muda o rdy logo depois da borda."""
        dut = self.dut
        r_rdy = 0
        while True:
            await FallingEdge(dut.clk_i)
            vld = val(dut.bus_vld)
            addr, we, wdata = val(dut.bus_addr), val(dut.bus_we), val(dut.bus_wdata)
            if self.modo == 'rapido':
                # rdy combinacional: responde no mesmo ciclo; o acesso acontece na borda
                dut.bus_rdy.value = vld
                dut.bus_rdata.value = self.mem.get(addr & ~3, 0) if vld else 0
                self.vld_hist.append((vld, vld))
                if vld:
                    self.executa(addr, we, wdata)
                await RisingEdge(dut.clk_i)
            else:
                # rdy registrado com edge guard: sobe um ciclo depois do vld e só cai quando o vld cai
                self.vld_hist.append((vld, r_rdy))
                novo, dado = r_rdy, None
                if vld and not r_rdy:
                    novo = 1
                    dado = self.executa(addr, we, wdata)
                elif not vld:
                    novo = 0
                await RisingEdge(dut.clk_i)
                await Timer(1, unit="ns")
                r_rdy = novo
                dut.bus_rdy.value = r_rdy
                if dado is not None:
                    dut.bus_rdata.value = dado


async def setup(dut, modo):
    logging.getLogger("cocotb.tb").setLevel(logging.WARNING)
    dut.rst_i.value = 1
    await Timer(1, unit="ns")
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    m = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axil"), dut.clk_i, dut.rst_i)
    esc = Subordinado(dut, modo)
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return m, esc


async def roteiro(m, esc, rng, n=60):
    """Escritas (com máscara) e leituras aleatórias; confere contra o modelo e um acesso por transação."""
    ref = {}
    for _ in range(n):
        word = 4 * rng.randrange(16)
        if rng.random() < 0.5:
            nb = rng.choice([1, 2, 4])
            off = rng.randrange(0, 4, nb)
            data = bytes(rng.randrange(256) for _ in range(nb))
            antes = len(esc.acessos)
            wr = await m.write(word + off, data)
            assert wr.resp == AxiResp.OKAY
            assert len(esc.acessos) == antes + 1, "a escrita não executou exatamente uma vez"
            cur = bytearray(ref.get(word, bytes(4)))
            cur[off:off + nb] = data
            ref[word] = bytes(cur)
        else:
            antes = len(esc.acessos)
            rd = await m.read(word, 4)
            assert len(esc.acessos) == antes + 1, "a leitura não executou exatamente uma vez"
            assert rd.data == ref.get(word, bytes(4)), f"0x{word:X}: {rd.data.hex()}"


@cocotb.test()
async def test_subordinado_lento(dut):
    """Subordinado com rdy registrado: dados certos, um acesso por transação, pausa depois de cada acesso."""
    m, esc = await setup(dut, 'lento')
    await roteiro(m, esc, random.Random(7))
    # Pedidos encadeados: o vld precisa cair entre dois acessos lentos
    evs = [m.init_write(4 * i, (0x100 + i).to_bytes(4, 'little')) for i in range(8)]
    for ev in evs:
        await ev.wait()
    assert all(esc.mem[4 * i] == 0x100 + i for i in range(8))
    for (v0, r0), (v1, _) in zip(esc.vld_hist, esc.vld_hist[1:]):
        assert not (v0 and r0 and v1), "vld contínuo depois de um acesso lento (sem a pausa)"


@cocotb.test()
async def test_subordinado_rapido(dut):
    """Subordinado com rdy no mesmo ciclo: dados certos e escritas encadeadas perto de uma por ciclo."""
    m, esc = await setup(dut, 'rapido')
    await roteiro(m, esc, random.Random(8))
    n = 64
    inicio = len(esc.vld_hist)
    evs = [m.init_write(4 * (i % 16), i.to_bytes(4, 'little')) for i in range(n)]
    for ev in evs:
        await ev.wait()
    ciclos_vld = sum(1 for v, _ in esc.vld_hist[inicio:] if v)
    assert ciclos_vld == n, f"{ciclos_vld} ciclos com vld para {n} escritas (repetição ou perda)"
    janela = len(esc.vld_hist) - inicio
    dut._log.info(f"{n} escritas em {janela} ciclos")
    assert janela < 2 * n, f"escritas encadeadas lentas demais: {janela} ciclos"
