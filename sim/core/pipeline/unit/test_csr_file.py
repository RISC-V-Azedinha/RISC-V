# ============================================================================================================================================================
# File: test_csr_file.py
# ============================================================================================================================================================
#
# >>> Descrição: Testbench para o Banco de Registradores de Controle e Status (CSR File).
#     Verifica:
#      1. Operações Atômicas: CSRRW (Write), CSRRS (Set), CSRRC (Clear).
#      2. Tratamento de Traps (Hardware): Salvamento automático de PC e Causa, e MRET.
#      3. Hardwired bits (Ex: MTVEC[1:0] = 00).
#      4. Mapeamento Assíncrono do registrador MIP.
#      5. Detecção de endereços inválidos.
#      6. CSRs de máquina: mscratch, mtval (gravado no trap), misa, mvendorid/marchid/mimpid/mhartid.
#      7. Contadores mcycle/minstret (64 bits, graváveis) e as cópias de usuário cycle/instret/time.
#      8. Escrita em CSR somente leitura gera instrução ilegal (CSRRS/CSRRC com x0 só leem).
#
# ============================================================================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
import random

from sim.core.single_cycle.include.test_utils import log_header, log_info, log_success, log_error, settle

# =====================================================================================================================
# CONSTANTES (Mapeamento RISC-V Privileged)
# =====================================================================================================================

ADDR_MSTATUS = 0x300
ADDR_MIE     = 0x304
ADDR_MTVEC   = 0x305
ADDR_MEPC    = 0x341
ADDR_MCAUSE  = 0x342
ADDR_MIP     = 0x344
ADDR_MISA    = 0x301
ADDR_MSCRATCH = 0x340
ADDR_MTVAL   = 0x343
ADDR_MVENDORID, ADDR_MARCHID, ADDR_MIMPID, ADDR_MHARTID = 0xF11, 0xF12, 0xF13, 0xF14
ADDR_MCYCLE, ADDR_MINSTRET, ADDR_MCYCLEH, ADDR_MINSTRETH = 0xB00, 0xB02, 0xB80, 0xB82
ADDR_CYCLE, ADDR_TIME, ADDR_INSTRET = 0xC00, 0xC01, 0xC02
ADDR_CYCLEH, ADDR_TIMEH, ADDR_INSTRETH = 0xC80, 0xC81, 0xC82

MISA_RV32IM = 0x40001100   # MXL=1, extensões I (bit 8) e M (bit 12)

OP_CSRRW = 1 # "01"
OP_CSRRS = 2 # "10"
OP_CSRRC = 3 # "11"

# =====================================================================================================================
# FUNÇÕES AUXILIARES
# =====================================================================================================================

def init_signals(dut):
    """Inicializa todas as entradas para evitar propagação de 'U' no tempo zero."""
    dut.Reset_i.value       = 0
    dut.Csr_Addr_i.value    = 0
    dut.Csr_Write_i.value   = 0
    dut.Csr_Op_i.value      = 0
    dut.Csr_WData_i.value   = 0
    dut.Trap_Enter_i.value  = 0
    dut.Trap_Return_i.value = 0
    dut.Trap_PC_i.value     = 0
    dut.Trap_Cause_i.value  = 0
    dut.Irq_Ext_i.value     = 0
    dut.Irq_Timer_i.value   = 0
    dut.Irq_Soft_i.value    = 0
    dut.Trap_Instr_i.value  = 0
    dut.Csr_Src_Zero_i.value = 0
    dut.Instret_i.value     = 0
    dut.Mtime_i.value       = 0

async def verify_csr_read(dut, addr, expected_val, case_desc):
    """Lê um CSR combinacionalmente e verifica o resultado."""
    dut.Csr_Addr_i.value = addr
    dut.Csr_Write_i.value = 0
    await settle()
    
    current_val = dut.Csr_RData_o.value.to_unsigned()
    expected_norm = expected_val & 0xFFFFFFFF
    
    if current_val != expected_norm:
        log_error(f"FALHA: {case_desc}")
        log_error(f"CSR Addr: {hex(addr)} | Esperado: {hex(expected_norm)} | Recebido: {hex(current_val)}")
        assert False, f"Falha no caso: {case_desc}"

async def reset_dut(dut):
    """Inicia o clock e aplica o reset."""
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    dut.Reset_i.value = 1
    await RisingEdge(dut.Clk_i)
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 0
    await settle()

async def read_csr(dut, addr):
    """Lê um CSR combinacionalmente (sem escrever)."""
    dut.Csr_Addr_i.value = addr
    dut.Csr_Write_i.value = 0
    await settle()
    return dut.Csr_RData_o.value.to_unsigned()

async def write_csr(dut, addr, data, op=OP_CSRRW):
    """Realiza um ciclo de escrita em um CSR."""
    dut.Csr_Addr_i.value  = addr
    dut.Csr_WData_i.value = data
    dut.Csr_Op_i.value    = op
    dut.Csr_Write_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Csr_Write_i.value = 0
    await settle()

# =====================================================================================================================
# TESTES
# =====================================================================================================================

@cocotb.test()
async def test_csr_operations(dut):
    
    log_header("Testes Dirigidos - CSR File (Operações Atômicas & Hardware Traps)")
    
    # Inicia o Clock (100MHz)
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    
    # -------------------------------------------------------------------------
    # 0. Reset
    # -------------------------------------------------------------------------
    dut.Reset_i.value = 1
    await RisingEdge(dut.Clk_i)
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 0
    await settle()
    
    # -------------------------------------------------------------------------
    # Teste 1: Escrita Simples (CSRRW) e Hardwired Bits
    # -------------------------------------------------------------------------
    # MTVEC deve forçar os 2 bits menos significativos para "00" (Direct Mode)
    await write_csr(dut, ADDR_MTVEC, 0x80000007, OP_CSRRW) # Bits 1:0 = 11
    
    # Esperado: 0x80000004 (Os bits 1:0 devem ser limpos pelo VHDL)
    await verify_csr_read(dut, ADDR_MTVEC, 0x80000004, "CSRRW no MTVEC (Com Hardwired 00)")
    
    # Verifica porta paralela
    assert dut.Mtvec_o.value.to_unsigned() == 0x80000004, "Saída paralela Mtvec_o falhou."
    log_success("Teste 1: Escrita CSRRW & Máscara Hardwired [OK]")

    # -------------------------------------------------------------------------
    # Teste 2: Lógica CSRRS (Read/Set)
    # -------------------------------------------------------------------------
    # Escreve 0x00000011 no MEPC
    await write_csr(dut, ADDR_MEPC, 0x00000011, OP_CSRRW)
    
    # Set bit 1 (0x00000002) usando CSRRS
    await write_csr(dut, ADDR_MEPC, 0x00000002, OP_CSRRS)
    
    # Esperado: 0x11 OR 0x02 = 0x13
    await verify_csr_read(dut, ADDR_MEPC, 0x00000013, "CSRRS no MEPC")
    log_success("Teste 2: Lógica CSRRS (Set Bits) [OK]")

    # -------------------------------------------------------------------------
    # Teste 3: Lógica CSRRC (Read/Clear)
    # -------------------------------------------------------------------------
    # Limpa bit 0 e bit 4 (0x00000011) usando CSRRC no valor 0x13
    await write_csr(dut, ADDR_MEPC, 0x00000011, OP_CSRRC)
    
    # Esperado: 0x13 AND NOT(0x11) = 0x02
    await verify_csr_read(dut, ADDR_MEPC, 0x00000002, "CSRRC no MEPC")
    log_success("Teste 3: Lógica CSRRC (Clear Bits) [OK]")

    # -------------------------------------------------------------------------
    # Teste 4: Hardware Trap Entry (Entrada na Exceção)
    # -------------------------------------------------------------------------
    # Setup inicial: Liga MIE (Bit 3 do MSTATUS)
    await write_csr(dut, ADDR_MSTATUS, 0x00000008, OP_CSRRW)
    
    # Dispara o Trap por hardware
    dut.Trap_Enter_i.value = 1
    dut.Trap_PC_i.value    = 0x40001004
    dut.Trap_Cause_i.value = 0x0000000B # Exemplo: Environment Call
    
    await RisingEdge(dut.Clk_i)
    dut.Trap_Enter_i.value = 0
    await settle()
    
    # Verificações pós-trap:
    await verify_csr_read(dut, ADDR_MEPC, 0x40001004, "MEPC após Trap Entry")
    await verify_csr_read(dut, ADDR_MCAUSE, 0x0000000B, "MCAUSE após Trap Entry")
    
    # -> CORREÇÃO AQUI: Força o endereço de volta para MSTATUS antes de ler <-
    dut.Csr_Addr_i.value = ADDR_MSTATUS
    await settle()
    
    mstatus_val = dut.Csr_RData_o.value.to_unsigned()
    assert (mstatus_val & 0x8) == 0, "MIE não foi limpo após o Trap"
    assert (mstatus_val & 0x80) != 0, "MPIE não guardou o valor antigo do MIE"
    assert dut.Global_Irq_En_o.value == 0, "Saída paralela Global_Irq_En_o não desligou."
    
    log_success("Teste 4: Hardware Trap Entry (Salva contexto) [OK]")

    # -------------------------------------------------------------------------
    # Teste 5: Hardware Trap Return (MRET)
    # -------------------------------------------------------------------------
    dut.Trap_Return_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Trap_Return_i.value = 0
    await settle()
    
    # -> CORREÇÃO AQUI: Por segurança, garanta o endereço no MSTATUS <-
    dut.Csr_Addr_i.value = ADDR_MSTATUS
    await settle()
    
    # MSTATUS: MIE (bit 3) deve receber MPIE (1). MPIE deve virar 1.
    mstatus_val = dut.Csr_RData_o.value.to_unsigned()
    assert (mstatus_val & 0x8) != 0, "MIE não foi restaurado após MRET"
    assert (mstatus_val & 0x80) != 0, "MPIE não foi setado para 1 após MRET"
    assert dut.Global_Irq_En_o.value == 1, "Saída paralela Global_Irq_En_o não ligou."
    
    log_success("Teste 5: Hardware Trap Return (Restaura contexto) [OK]")

    # -------------------------------------------------------------------------
    # Teste 6: Construção do MIP (Machine Interrupt Pending) Assíncrono
    # -------------------------------------------------------------------------
    # Levanta a interrupção de Timer (Bit 7) e Externa (Bit 11)
    dut.Irq_Timer_i.value = 1
    dut.Irq_Ext_i.value   = 1
    await settle()
    
    # MIP (0x344) deve refletir imediatamente: Bit 7 e Bit 11 = 0x880
    await verify_csr_read(dut, ADDR_MIP, 0x00000880, "Leitura Combinacional do MIP")
    
    # Verifica a porta de saída paralela
    assert dut.Mip_o.value.to_unsigned() == 0x880, "Saída paralela Mip_o falhou."
    
    dut.Irq_Timer_i.value = 0
    dut.Irq_Ext_i.value   = 0
    log_success("Teste 6: Mapeamento Assíncrono do MIP [OK]")

    # -------------------------------------------------------------------------
    # Teste 7: Endereço Inválido
    # -------------------------------------------------------------------------
    dut.Csr_Addr_i.value = 0xFFF # Endereço não mapeado
    await settle()
    
    assert dut.Csr_Valid_o.value == 0, "Csr_Valid_o deveria ser 0 para endereço inválido."
    log_success("Teste 7: Detecção de Endereço Inválido [OK]")


@cocotb.test()
async def test_csrs_maquina(dut):
    """mscratch, mtval, misa e os registradores de identificação."""

    log_header("CSRs de máquina: mscratch, mtval, misa, mhartid e identificação")
    await reset_dut(dut)

    # Valores de reset
    for addr, nome in [(ADDR_MSCRATCH, "mscratch"), (ADDR_MTVAL, "mtval")]:
        await verify_csr_read(dut, addr, 0, f"{nome} zerado no reset")

    # mscratch: leitura e escrita livres, nas três operações
    await write_csr(dut, ADDR_MSCRATCH, 0xDEADBEEF, OP_CSRRW)
    await verify_csr_read(dut, ADDR_MSCRATCH, 0xDEADBEEF, "CSRRW no mscratch")
    await write_csr(dut, ADDR_MSCRATCH, 0x0000FFFF, OP_CSRRC)
    await verify_csr_read(dut, ADDR_MSCRATCH, 0xDEAD0000, "CSRRC no mscratch")
    await write_csr(dut, ADDR_MSCRATCH, 0x00000123, OP_CSRRS)
    await verify_csr_read(dut, ADDR_MSCRATCH, 0xDEAD0123, "CSRRS no mscratch")
    log_success("mscratch: leitura e escrita [OK]")

    # mtval: gravado pelo hardware no trap (a instrução, se ilegal; zero nos demais)
    dut.Trap_Instr_i.value = 0x12345073
    dut.Trap_PC_i.value    = 0x100
    dut.Trap_Cause_i.value = 2          # instrução ilegal
    dut.Trap_Enter_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Trap_Enter_i.value = 0
    await verify_csr_read(dut, ADDR_MTVAL, 0x12345073, "mtval recebe a instrução ilegal")

    dut.Trap_Cause_i.value = 0x0000000B  # ECALL
    dut.Trap_Enter_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Trap_Enter_i.value = 0
    await verify_csr_read(dut, ADDR_MTVAL, 0, "mtval zerado num trap que não é instrução ilegal")

    dut.Trap_Cause_i.value = 0x80000007  # interrupção do temporizador
    await write_csr(dut, ADDR_MTVAL, 0xCAFEF00D, OP_CSRRW)
    await verify_csr_read(dut, ADDR_MTVAL, 0xCAFEF00D, "mtval gravável por software")
    dut.Trap_Enter_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Trap_Enter_i.value = 0
    await verify_csr_read(dut, ADDR_MTVAL, 0, "mtval zerado numa interrupção")
    log_success("mtval: gravação no trap e por software [OK]")

    # misa: WARL (escrita aceita e ignorada, sem exceção)
    await verify_csr_read(dut, ADDR_MISA, MISA_RV32IM, "misa = RV32IM")
    await write_csr(dut, ADDR_MISA, 0xFFFFFFFF, OP_CSRRW)
    await verify_csr_read(dut, ADDR_MISA, MISA_RV32IM, "misa ignora escrita (WARL)")
    dut.Csr_Op_i.value = OP_CSRRW
    await settle()
    assert dut.Csr_Valid_o.value == 1, "Escrever no misa (WARL) não pode gerar instrução ilegal"
    log_success("misa: RV32IM, escrita ignorada [OK]")

    # Identificação: leitura zero e válida
    for addr in (ADDR_MVENDORID, ADDR_MARCHID, ADDR_MIMPID, ADDR_MHARTID):
        dut.Csr_Op_i.value = OP_CSRRS
        dut.Csr_Src_Zero_i.value = 1
        await verify_csr_read(dut, addr, 0, f"CSR {addr:#05x} lê zero")
        assert dut.Csr_Valid_o.value == 1, f"Leitura do CSR {addr:#05x} deveria ser válida"
    log_success("mvendorid, marchid, mimpid, mhartid = 0 [OK]")


@cocotb.test()
async def test_somente_leitura(dut):
    """Escrita em CSR somente leitura (endereço 0xC00-0xFFF) gera instrução ilegal; leitura não."""

    log_header("CSRs somente leitura: leitura válida, escrita ilegal")
    await reset_dut(dut)

    somente_leitura = [ADDR_MVENDORID, ADDR_MARCHID, ADDR_MIMPID, ADDR_MHARTID,
                       ADDR_CYCLE, ADDR_TIME, ADDR_INSTRET, ADDR_CYCLEH, ADDR_TIMEH, ADDR_INSTRETH]
    gravaveis = [ADDR_MSTATUS, ADDR_MISA, ADDR_MIE, ADDR_MTVEC, ADDR_MSCRATCH, ADDR_MEPC, ADDR_MCAUSE,
                 ADDR_MTVAL, ADDR_MIP, ADDR_MCYCLE, ADDR_MINSTRET, ADDR_MCYCLEH, ADDR_MINSTRETH]

    # (op, campo rs1/uimm é zero?, há intenção de escrita?)
    casos = [(OP_CSRRW, 0, True), (OP_CSRRW, 1, True),     # CSRRW sempre escreve, mesmo com x0
             (OP_CSRRS, 0, True), (OP_CSRRS, 1, False),    # CSRRS/CSRRC com x0 só leem
             (OP_CSRRC, 0, True), (OP_CSRRC, 1, False)]

    for addr in somente_leitura + gravaveis:
        for op, zero, escreve in casos:
            dut.Csr_Addr_i.value     = addr
            dut.Csr_Op_i.value       = op
            dut.Csr_Src_Zero_i.value = zero
            await settle()
            esperado = 0 if (addr in somente_leitura and escreve) else 1
            assert dut.Csr_Valid_o.value == esperado, (
                f"CSR {addr:#05x}, op {op}, rs1=x0 {bool(zero)}: Csr_Valid_o={dut.Csr_Valid_o.value}, "
                f"esperado {esperado}")

    # Endereços inexistentes continuam inválidos, mesmo só para leitura
    for addr in (0x000, 0x302, 0x7C0, 0xB01, 0xC03, 0xF15, 0xFFF):
        dut.Csr_Addr_i.value     = addr
        dut.Csr_Op_i.value       = OP_CSRRS
        dut.Csr_Src_Zero_i.value = 1
        await settle()
        assert dut.Csr_Valid_o.value == 0, f"CSR inexistente {addr:#05x} deveria ser inválido"
    log_success("Somente leitura e endereços inexistentes [OK]")


@cocotb.test()
async def test_contadores(dut):
    """mcycle conta ciclos, minstret conta Instret_i; ambos de 64 bits e graváveis; time espelha o mtime."""

    log_header("Contadores: mcycle, minstret, cycle, instret, time")
    await reset_dut(dut)

    # mcycle avança 1 por ciclo
    c0 = await read_csr(dut, ADDR_MCYCLE)
    for _ in range(10):
        await RisingEdge(dut.Clk_i)
    await settle()
    c1 = await read_csr(dut, ADDR_MCYCLE)
    assert c1 - c0 == 10, f"mcycle avançou {c1 - c0} em 10 ciclos"
    assert await read_csr(dut, ADDR_CYCLE) == c1, "cycle deve espelhar o mcycle"
    log_success("mcycle conta ciclos e cycle o espelha [OK]")

    # minstret avança só com Instret_i
    assert await read_csr(dut, ADDR_MINSTRET) == 0, "minstret deve começar em zero"
    padrao = [1, 0, 1, 1, 0, 0, 1, 0, 1, 1, 1, 0]
    for b in padrao:
        dut.Instret_i.value = b
        await RisingEdge(dut.Clk_i)
    dut.Instret_i.value = 0
    await settle()
    n = await read_csr(dut, ADDR_MINSTRET)
    assert n == sum(padrao), f"minstret = {n}, esperado {sum(padrao)}"
    assert await read_csr(dut, ADDR_INSTRET) == n, "instret deve espelhar o minstret"
    log_success("minstret conta instruções concluídas [OK]")

    # Escrita por software e propagação do carry para a metade alta
    await write_csr(dut, ADDR_MCYCLEH, 0x00000007)
    await write_csr(dut, ADDR_MCYCLE, 0xFFFFFFFD)
    for _ in range(5):
        await RisingEdge(dut.Clk_i)
    await settle()
    lo, hi = await read_csr(dut, ADDR_MCYCLE), await read_csr(dut, ADDR_MCYCLEH)
    assert hi == 8 and lo == 0xFFFFFFFD + 5 - (1 << 32), f"mcycle 64 bits: {hi:#x}:{lo:#x}"
    assert await read_csr(dut, ADDR_CYCLEH) == hi, "cycleh deve espelhar o mcycleh"
    log_success("mcycle: escrita e carry de 64 bits [OK]")

    # Escrita no minstret prevalece sobre o incremento do mesmo ciclo
    await write_csr(dut, ADDR_MINSTRETH, 0x00000001)
    dut.Instret_i.value = 1
    await write_csr(dut, ADDR_MINSTRET, 0xFFFFFFFF)
    dut.Instret_i.value = 0
    await settle()
    assert await read_csr(dut, ADDR_MINSTRET) == 0xFFFFFFFF, "a escrita deve prevalecer sobre o incremento"
    dut.Instret_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Instret_i.value = 0
    await settle()
    lo, hi = await read_csr(dut, ADDR_MINSTRET), await read_csr(dut, ADDR_MINSTRETH)
    assert (hi, lo) == (2, 0), f"minstret 64 bits: {hi:#x}:{lo:#x}"
    assert await read_csr(dut, ADDR_INSTRETH) == 2, "instreth deve espelhar o minstreth"
    log_success("minstret: escrita prevalece e carry de 64 bits [OK]")

    # time/timeh: espelho combinacional do mtime do CLINT
    for v in (0, 0x0123456789ABCDEF, (1 << 64) - 1, random.getrandbits(64)):
        dut.Mtime_i.value = v
        assert await read_csr(dut, ADDR_TIME) == v & 0xFFFFFFFF, "time (metade baixa)"
        assert await read_csr(dut, ADDR_TIMEH) == v >> 32, "timeh (metade alta)"
    log_success("time/timeh espelham o mtime [OK]")

    # Reset zera os contadores
    dut.Reset_i.value = 1
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 0
    await settle()
    assert await read_csr(dut, ADDR_MINSTRET) == 0 and await read_csr(dut, ADDR_MINSTRETH) == 0
    assert await read_csr(dut, ADDR_MCYCLEH) == 0
    log_success("Reset zera os contadores [OK]")
