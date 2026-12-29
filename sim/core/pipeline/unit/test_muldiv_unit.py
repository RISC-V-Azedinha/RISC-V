# =====================================================================================================================
# File: test_muldiv_unit.py (Testbench para a unidade de multiplicação/divisão da extensão M)
# =====================================================================================================================
#
# >>> Descrição: Verifica muldiv_unit.vhd contra um GOLDEN MODEL em Python da especificação RV32M.
#     Verifica:
#      1. Casos de borda: produto cruzado de valores críticos (0, ±1, INT_MIN, INT_MAX, ...) nas 8 operações,
#         incluindo divisão por zero e estouro (-2^31 / -1).
#      2. Operandos aleatórios (semente em COCOTB_RANDOM_SEED, reproduzível).
#      3. Latência: multiplicação, divisão e divisão por zero levam o número de ciclos documentado.
#      4. Handshake: Done_o fica em '1' enquanto Start_i estiver em '1' (CPU congelada pelo debugger)
#         e a unidade volta a ficar ociosa quando Start_i cai.
#      5. Reset no meio de uma divisão aborta a operação.
#
# =====================================================================================================================

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly

from sim.core.single_cycle.include.test_utils import log_header, log_info, log_success, settle

MASK32  = 0xFFFFFFFF
INT_MIN = 0x80000000
INT_MAX = 0x7FFFFFFF

# funct3 de cada operação (RV32M)
MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM, REMU = range(8)
NOMES = ["MUL", "MULH", "MULHSU", "MULHU", "DIV", "DIVU", "REM", "REMU"]

# Latências documentadas em muldiv_unit.vhd (ciclos entre Start_i subir e Done_o subir)
LAT_MUL      = 4
LAT_DIV      = 34
LAT_DIV_ZERO = 1

# Valores críticos para o produto cruzado
CRITICOS = [0x00000000, 0x00000001, 0x00000002, 0x00000003, 0xFFFFFFFF, 0xFFFFFFFE,
            INT_MIN, INT_MIN + 1, INT_MAX, INT_MAX - 1, 0x0000FFFF, 0xFFFF0000, 0x55555555, 0xAAAAAAAA]

# =====================================================================================================================
# GOLDEN MODEL
# =====================================================================================================================

def s32(x):
    """Interpreta 32 bits como inteiro com sinal."""
    x &= MASK32
    return x - (1 << 32) if x & 0x80000000 else x


def trunc_div(a, b):
    """Divisão inteira com truncamento em direção a zero (semântica do RISC-V, diferente do // do Python)."""
    q = abs(a) // abs(b)
    return -q if (a < 0) != (b < 0) else q


def model_muldiv(f3, a, b):
    """Resultado esperado pela especificação RV32M (capítulo "M" do manual não privilegiado)."""
    a &= MASK32
    b &= MASK32
    if f3 == MUL:
        return (a * b) & MASK32
    if f3 == MULH:
        return ((s32(a) * s32(b)) >> 32) & MASK32
    if f3 == MULHSU:
        return ((s32(a) * b) >> 32) & MASK32
    if f3 == MULHU:
        return ((a * b) >> 32) & MASK32
    if f3 == DIV:
        if b == 0:
            return MASK32
        if a == INT_MIN and b == MASK32:
            return INT_MIN                                  # Estouro: quociente = dividendo
        return trunc_div(s32(a), s32(b)) & MASK32
    if f3 == DIVU:
        return MASK32 if b == 0 else a // b
    if f3 == REM:
        if b == 0:
            return a
        if a == INT_MIN and b == MASK32:
            return 0
        return (s32(a) - trunc_div(s32(a), s32(b)) * s32(b)) & MASK32
    if f3 == REMU:
        return a if b == 0 else a % b
    raise ValueError(f3)


def latencia_esperada(f3, b):
    if f3 < DIV:
        return LAT_MUL
    return LAT_DIV_ZERO if (b & MASK32) == 0 else LAT_DIV

# =====================================================================================================================
# FUNÇÕES AUXILIARES
# =====================================================================================================================

async def iniciar(dut):
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    dut.Start_i.value  = 0
    dut.Funct3_i.value = 0
    dut.A_i.value      = 0
    dut.B_i.value      = 0
    dut.Reset_i.value  = 1
    await RisingEdge(dut.Clk_i)
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value  = 0
    await settle()


async def executa(dut, f3, a, b, limite=100):
    """Executa uma operação como a FSM: Start_i em '1' até Done_o; devolve (resultado, ciclos)."""
    dut.Funct3_i.value = f3
    dut.A_i.value      = a & MASK32
    dut.B_i.value      = b & MASK32
    dut.Start_i.value  = 1
    ciclos = 0
    while True:
        await RisingEdge(dut.Clk_i)
        ciclos += 1
        await ReadOnly()
        if int(dut.Done_o.value) == 1:
            break
        assert ciclos < limite, f"{NOMES[f3]}: Done_o não subiu em {limite} ciclos"
    resultado = dut.Result_o.value.to_unsigned()
    await RisingEdge(dut.Clk_i)                             # A FSM sai do estado de execução (Start_i cai)
    dut.Start_i.value = 0
    await RisingEdge(dut.Clk_i)                             # Unidade volta a ficar ociosa
    return resultado, ciclos


def confere(f3, a, b, obtido):
    esperado = model_muldiv(f3, a, b)
    assert obtido == esperado, (f"{NOMES[f3]}(0x{a & MASK32:08X}, 0x{b & MASK32:08X}): "
                                f"esperado 0x{esperado:08X}, obtido 0x{obtido:08X}")

# =====================================================================================================================
# TESTES
# =====================================================================================================================

@cocotb.test()
async def test_casos_de_borda(dut):
    """Produto cruzado dos valores críticos nas 8 operações (inclui divisão por zero e estouro)."""
    log_header("MulDiv: casos de borda (produto cruzado)")
    await iniciar(dut)
    total = 0
    for f3 in range(8):
        for a in CRITICOS:
            for b in CRITICOS:
                obtido, _ = await executa(dut, f3, a, b)
                confere(f3, a, b, obtido)
                total += 1
        log_info(f"{NOMES[f3]:<7} {len(CRITICOS) ** 2} combinações OK")
    log_success(f"{total} operações de borda conferidas com o golden model")


@cocotb.test()
async def test_aleatorio(dut):
    """Operandos aleatórios, com mistura de valores pequenos (para exercitar quocientes grandes)."""
    log_header("MulDiv: operandos aleatórios")
    await iniciar(dut)
    N = 2000
    for _ in range(N):
        f3 = random.randrange(8)
        a  = random.getrandbits(32)
        b  = random.choice([random.getrandbits(32), random.getrandbits(8), -random.getrandbits(8)])
        obtido, _ = await executa(dut, f3, a, b)
        confere(f3, a, b, obtido)
    log_success(f"{N} operações aleatórias conferidas com o golden model")


@cocotb.test()
async def test_latencia(dut):
    """Cada classe de operação termina exatamente na latência documentada."""
    log_header("MulDiv: latência")
    await iniciar(dut)
    casos = [(MUL, 7, 6), (MULH, -7, 6), (MULHSU, -1, 2), (MULHU, 3, 5),
             (DIV, 100, 7), (DIVU, 100, 7), (REM, -100, 7), (REMU, 100, 7),
             (DIV, 5, 0), (DIVU, 5, 0), (REM, 5, 0), (REMU, 5, 0)]
    for f3, a, b in casos:
        obtido, ciclos = await executa(dut, f3, a, b)
        confere(f3, a, b, obtido)
        esperado = latencia_esperada(f3, b)
        assert ciclos == esperado, f"{NOMES[f3]}({a}, {b}): {ciclos} ciclos, esperado {esperado}"
    log_success(f"Latências: MUL* = {LAT_MUL}, DIV/REM = {LAT_DIV}, divisão por zero = {LAT_DIV_ZERO} ciclos")


@cocotb.test()
async def test_handshake(dut):
    """Done_o se mantém enquanto Start_i estiver alto; a unidade só aceita nova operação depois de liberada."""
    log_header("MulDiv: handshake start/done")
    await iniciar(dut)

    # Operação 1 (DIV): Start_i fica alto por muito mais tempo que a latência (CPU congelada pelo debugger)
    dut.Funct3_i.value = DIV
    dut.A_i.value      = (-1000) & MASK32
    dut.B_i.value      = 7
    dut.Start_i.value  = 1
    for _ in range(LAT_DIV + 20):
        await RisingEdge(dut.Clk_i)
    await ReadOnly()
    assert int(dut.Done_o.value) == 1, "Done_o caiu com Start_i ainda alto"
    assert dut.Result_o.value.to_unsigned() == model_muldiv(DIV, -1000, 7)
    await RisingEdge(dut.Clk_i)

    # Trocar operandos com a unidade em S_DONE não pode alterar o resultado nem disparar outra operação
    dut.Funct3_i.value = MUL
    dut.A_i.value      = 3
    dut.B_i.value      = 3
    for _ in range(5):
        await RisingEdge(dut.Clk_i)
    await ReadOnly()
    assert int(dut.Done_o.value) == 1
    assert dut.Result_o.value.to_unsigned() == model_muldiv(DIV, -1000, 7), "Resultado mudou em S_DONE"
    log_info("Done_o e resultado estáveis com Start_i alto")

    # Libera: Done_o cai no ciclo seguinte e a próxima operação começa do zero
    await RisingEdge(dut.Clk_i)
    dut.Start_i.value = 0
    await RisingEdge(dut.Clk_i)
    await ReadOnly()
    assert int(dut.Done_o.value) == 0, "Done_o não caiu depois de Start_i cair"
    await RisingEdge(dut.Clk_i)

    obtido, ciclos = await executa(dut, MUL, 3, 3)
    assert obtido == 9 and ciclos == LAT_MUL
    log_success("Handshake OK")


@cocotb.test()
async def test_reset_aborta(dut):
    """Reset no meio de uma divisão volta a unidade para ociosa; a operação seguinte é correta."""
    log_header("MulDiv: reset durante a divisão")
    await iniciar(dut)
    dut.Funct3_i.value = DIVU
    dut.A_i.value      = 0xFFFFFFFF
    dut.B_i.value      = 3
    dut.Start_i.value  = 1
    for _ in range(10):
        await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 1
    dut.Start_i.value = 0
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 0
    await RisingEdge(dut.Clk_i)
    await ReadOnly()
    assert int(dut.Done_o.value) == 0, "Done_o alto depois do reset"
    await RisingEdge(dut.Clk_i)

    obtido, ciclos = await executa(dut, REMU, 0xFFFFFFFF, 10)
    confere(REMU, 0xFFFFFFFF, 10, obtido)
    assert ciclos == LAT_DIV
    log_success("Reset aborta a operação e a unidade segue funcional")
