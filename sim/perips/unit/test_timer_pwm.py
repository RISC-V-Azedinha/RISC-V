# =====================================================================================================================
# File: test_timer_pwm.py
# =====================================================================================================================
#
# >>> Descrição: Testbench do temporizador com 4 saídas PWM. Mede, ciclo a ciclo, o período e o tempo em 1 de cada
#       saída e confere com PRESC, PERIOD e DUTY; confere os extremos (0 e 100%), a polaridade, a troca do ciclo de
#       trabalho sem pulso cortado, o modo único e as interrupções.
#
# =====================================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles, ReadOnly

from sim.soc.apb import ApbManager

REG_CTRL, REG_PRESC, REG_PERIOD, REG_COUNT, REG_STATUS, REG_IE, REG_POL = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18
REG_DUTY = [0x20, 0x24, 0x28, 0x2C]
EN, PMOD, AUDIO, ONESHOT = 1, 2, 4, 8


async def inicia(dut):
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    apb = ApbManager(dut)
    apb.ocioso()
    dut.paddr_i.value = 0
    dut.pwdata_i.value = 0
    dut.rst_i.value = 1
    await ClockCycles(dut.clk_i, 3)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    return apb


async def amostra(dut, n):
    """Valor das 4 saídas em n ciclos seguidos."""
    v = []
    for _ in range(n):
        await RisingEdge(dut.clk_i)
        await ReadOnly()
        v.append(int(dut.pwm_o.value))
    await RisingEdge(dut.clk_i)
    return v


def mede(amostras, ch):
    """Período (entre subidas) e tempos em 1 de um canal, em ciclos."""
    bits = [(a >> ch) & 1 for a in amostras]
    subidas = [i for i in range(1, len(bits)) if bits[i] and not bits[i - 1]]
    periodos = {b - a for a, b in zip(subidas, subidas[1:])}
    altos = set()
    for s in subidas[:-1]:
        k = s
        while bits[k]:
            k += 1
        altos.add(k - s)
    return periodos, altos


@cocotb.test()
async def test_periodo_e_ciclo(dut):
    """Com PRESC = 2 e PERIOD = 9, o período é 30 ciclos; cada canal fica DUTY x 3 ciclos em 1."""
    apb = await inicia(dut)
    await apb.write(REG_PRESC, 2)
    await apb.write(REG_PERIOD, 9)
    duties = [1, 3, 5, 9]
    for i, d in enumerate(duties):
        await apb.write(REG_DUTY[i], d)
    await apb.write(REG_CTRL, EN)
    a = await amostra(dut, 200)
    for i, d in enumerate(duties):
        per, alto = mede(a, i)
        assert per == {30}, f"canal {i}: períodos {per}"
        assert alto == {3 * d}, f"canal {i}: tempo em 1 {alto}, esperado {3 * d}"


@cocotb.test()
async def test_extremos_e_polaridade(dut):
    """DUTY 0 deixa a saída em 0 e DUTY > PERIOD em 1; POL inverte."""
    apb = await inicia(dut)
    await apb.write(REG_PERIOD, 7)
    await apb.write(REG_DUTY[0], 0)
    await apb.write(REG_DUTY[1], 8)
    await apb.write(REG_DUTY[2], 1000)
    await apb.write(REG_DUTY[3], 4)
    await apb.write(REG_POL, 0b1000)
    await apb.write(REG_CTRL, EN)
    a = await amostra(dut, 64)
    assert all(v & 1 == 0 for v in a), "DUTY 0 com pulso"
    assert all(v & 2 and v & 4 for v in a), "DUTY > PERIOD com a saída em 0"
    per, alto = mede([v ^ 0b1000 for v in a], 3)
    assert per == {8} and alto == {4}, f"canal 3 invertido: {per} {alto}"


@cocotb.test()
async def test_troca_sem_pulso_cortado(dut):
    """Mudar o DUTY no meio de um período só vale no próximo: nenhum pulso fica com largura intermediária."""
    apb = await inicia(dut)
    await apb.write(REG_PERIOD, 99)
    await apb.write(REG_DUTY[0], 20)
    await apb.write(REG_CTRL, EN)
    await ClockCycles(dut.clk_i, 150)                    # no meio de um período
    await apb.write(REG_DUTY[0], 70)
    a = await amostra(dut, 400)
    _, alto = mede(a, 0)
    assert alto <= {20, 70}, f"larguras {alto}"


@cocotb.test()
async def test_oneshot_e_interrupcao(dut):
    """WRAP e CMP levantam as flags e a interrupção; no modo único, o contador para no fim do período."""
    apb = await inicia(dut)
    await apb.write(REG_PERIOD, 19)
    await apb.write(REG_DUTY[2], 5)
    await apb.write(REG_IE, 1 << 6)                      # CMP do canal 2
    await apb.write(REG_CTRL, EN | ONESHOT)
    await ClockCycles(dut.clk_i, 10)
    assert int(dut.irq_o.value) == 1, "CMP sem interrupção"
    await ClockCycles(dut.clk_i, 30)
    st = await apb.read(REG_STATUS)
    assert st & 1 and st & (1 << 6), f"STATUS 0x{st:X}"
    assert (await apb.read(REG_CTRL)) & EN == 0, "o modo único não parou o contador"
    c = await apb.read(REG_COUNT)
    await ClockCycles(dut.clk_i, 20)
    assert await apb.read(REG_COUNT) == c == 0
    await apb.write(REG_STATUS, 0xF1)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 0 and await apb.read(REG_STATUS) == 0
    await apb.write(REG_CTRL, PMOD | AUDIO)
    await RisingEdge(dut.clk_i)
    assert int(dut.pmod_o.value) == 1 and int(dut.audio_o.value) == 1
