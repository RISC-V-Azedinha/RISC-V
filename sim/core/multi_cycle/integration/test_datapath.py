# =====================================================================================================================
# File: test_datapath.py
# =====================================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
from sim.core.single_cycle.include.test_utils import log_header, log_success, log_info, log_error, settle

# =====================================================================================================================
# CONSTANTES (Instruções pré-compiladas)
# =====================================================================================================================

# ADD x3, x1, x2  (Opcode: 0110011, rd: x3, funct3: 000, rs1: x1, rs2: x2, funct7: 0000000)
INSTR_ADD = 0x002081B3

# LW x4, 4(x1)    (Opcode: 0000011, rd: x4, funct3: 010, rs1: x1, imm: 4)
INSTR_LW  = 0x0040A203

# Extensão M: OP com funct7 = 0000001, rd = x5, rs1 = x1, rs2 = x2
def instr_muldiv(funct3, rd=5, rs1=1, rs2=2):
    return (0x01 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x33

# =====================================================================================================================
# FUNÇÕES DE CONTROLE
# =====================================================================================================================

def init_datapath(dut):
    """Zera os sinais de controle (Muxes e Enables)."""
    dut.PCWrite_i.value    = 0
    dut.OPCWrite_i.value   = 0
    dut.IRWrite_i.value    = 0
    dut.RS1Write_i.value   = 0
    dut.RS2Write_i.value   = 0
    dut.ALUWrite_i.value   = 0
    dut.MDRWrite_i.value   = 0
    dut.reg_write_i.value  = 0
    dut.mem_write_i.value  = 0
    dut.dbg_boot_addr_i.value = 0
    dut.dbg_reg_clr_i.value = 0
    
    dut.pcsrc_i.value      = 0  
    dut.alu_src_a_i.value  = 0  
    dut.alu_src_b_i.value  = 0  
    dut.wb_src_i.value     = 0  
    dut.alucontrol_i.value = 0  
    dut.muldiv_start_i.value = 0
    dut.muldiv_sel_i.value   = 0

async def reset_dut(dut):
    init_datapath(dut)
    dut.Reset_i.value = 1
    await RisingEdge(dut.CLK_i)
    await RisingEdge(dut.CLK_i)
    dut.Reset_i.value = 0
    await settle()

async def execute_addi(dut, rd, imm):
    """Executa um ADDI rd, x0, imm manualmente."""
    imm_12 = imm & 0xFFF
    instr = (imm_12 << 20) | (0 << 15) | (0 << 12) | (rd << 7) | 0x13
    
    # 1. FETCH
    dut.IMem_data_i.value = instr
    dut.IRWrite_i.value   = 1
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # 2. DECODE
    dut.RS1Write_i.value = 1
    dut.RS2Write_i.value = 1
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # 3. EXECUTE
    dut.alu_src_a_i.value  = 0 # RS1 (x0 = 0)
    dut.alu_src_b_i.value  = 1 # IMM
    dut.alucontrol_i.value = 0 # ADD
    dut.ALUWrite_i.value   = 1
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # 4. WB
    dut.wb_src_i.value    = 0 # ALUResult
    dut.reg_write_i.value = 1
    await RisingEdge(dut.CLK_i) 
    init_datapath(dut)

# =====================================================================================================================
# TESTES
# =====================================================================================================================

@cocotb.test()
async def test_rtype_flow(dut):
    log_header("Testando Fluxo R-Type (ADD x3, x1, x2)")
    cocotb.start_soon(Clock(dut.CLK_i, 10, unit="ns").start())
    await reset_dut(dut)

    log_info("Setup: Executando ADDI para carregar x1=10 e x2=20...")
    await execute_addi(dut, 1, 10)
    await execute_addi(dut, 2, 20)
    
    # -------------------------------------------------------------------------
    # CICLO 1: FETCH
    # -------------------------------------------------------------------------
    log_info("Ciclo 1: FETCH")
    dut.IMem_data_i.value = INSTR_ADD 
    dut.IRWrite_i.value   = 1         
    dut.PCWrite_i.value   = 1         
    dut.pcsrc_i.value     = 0         
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    await settle()
    assert dut.DBG_instruction_o.value.to_unsigned() == INSTR_ADD, "IR não capturou a instrução."

    # -------------------------------------------------------------------------
    # CICLO 2: DECODE
    # -------------------------------------------------------------------------
    log_info("Ciclo 2: DECODE")
    dut.RS1Write_i.value = 1 
    dut.RS2Write_i.value = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # -------------------------------------------------------------------------
    # CICLO 3: EXECUTE
    # -------------------------------------------------------------------------
    log_info("Ciclo 3: EXECUTE")
    dut.alu_src_a_i.value  = 0 # RS1
    dut.alu_src_b_i.value  = 0 # RS2
    dut.alucontrol_i.value = 0 # ADD
    dut.ALUWrite_i.value   = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)

    # -------------------------------------------------------------------------
    # CICLO 4: WRITE-BACK
    # -------------------------------------------------------------------------
    log_info("Ciclo 4: WRITE-BACK")
    dut.wb_src_i.value    = 0 # ALUResult
    dut.reg_write_i.value = 1 # Grava em x3
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # -------------------------------------------------------------------------
    # VERIFICAÇÃO: Carrega o IR no novo ciclo para ler a saída de x3 no DBG
    # -------------------------------------------------------------------------
    dut.IMem_data_i.value = 0x00018000 # Instrução Dummy com rs1=3 (Bits 19:15 = "00011")
    dut.IRWrite_i.value   = 1
    await RisingEdge(dut.CLK_i) # Grava o Dummy no IR
    init_datapath(dut)
    
    # Agora a instrução no IR aponta rs1 para x3. 
    # Precisamos dar um clock para que o dado passe do RegFile para o r_RS1!
    dut.RS1Write_i.value = 1 
    await RisingEdge(dut.CLK_i) 
    init_datapath(dut)
    
    await settle()
    assert dut.DBG_rs1_data_o.value.to_unsigned() == 30, "Write-Back falhou. x3 não contém 30."
    log_success("Fluxo R-Type Validado com Sucesso.")


@cocotb.test()
async def test_load_flow(dut):
    log_header("Testando Fluxo LOAD (LW x4, 4(x1))")
    cocotb.start_soon(Clock(dut.CLK_i, 10, unit="ns").start())
    await reset_dut(dut)
    
    log_info("Setup: Executando ADDI para carregar o endereço base x1=0x100...")
    await execute_addi(dut, 1, 0x100)

    # -------------------------------------------------------------------------
    # CICLO 1: FETCH
    # -------------------------------------------------------------------------
    dut.IMem_data_i.value = INSTR_LW 
    dut.IRWrite_i.value   = 1         
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)

    # -------------------------------------------------------------------------
    # CICLO 2: DECODE
    # -------------------------------------------------------------------------
    dut.RS1Write_i.value = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)

    # -------------------------------------------------------------------------
    # CICLO 3: EXECUTE (Cálculo de Endereço)
    # -------------------------------------------------------------------------
    dut.alu_src_a_i.value  = 0 # RS1
    dut.alu_src_b_i.value  = 1 # IMM
    dut.alucontrol_i.value = 0 # ADD
    dut.ALUWrite_i.value   = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    await settle()
    assert dut.DMem_addr_o.value.to_unsigned() == 0x104, "Cálculo de endereço da ALU falhou."

    # -------------------------------------------------------------------------
    # CICLO 4: MEMORY (Leitura de Dados)
    # -------------------------------------------------------------------------
    dut.DMem_data_i.value = 0xDEADBEEF
    dut.MDRWrite_i.value  = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)

    # -------------------------------------------------------------------------
    # CICLO 5: WRITE-BACK
    # -------------------------------------------------------------------------
    dut.wb_src_i.value    = 1 # MDR
    dut.reg_write_i.value = 1 
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    
    # -------------------------------------------------------------------------
    # VERIFICAÇÃO: Lendo x4
    # -------------------------------------------------------------------------
    dut.IMem_data_i.value = 0x00020000 # Instrução Dummy com rs1=4
    dut.IRWrite_i.value   = 1
    await RisingEdge(dut.CLK_i) # Grava Dummy no IR
    init_datapath(dut)
    
    dut.RS1Write_i.value = 1 
    await RisingEdge(dut.CLK_i) 
    init_datapath(dut)
    
    await settle()
    assert dut.DBG_rs1_data_o.value.to_unsigned() == 0xDEADBEEF, "Write-Back do LOAD falhou."
    log_success("Fluxo LOAD Validado com Sucesso.")

async def read_reg(dut, reg):
    """Lê um registrador pelo caminho normal (IR -> banco -> r_RS1) e devolve o valor."""
    dut.IMem_data_i.value = reg << 15             # Instrução dummy com rs1 = reg
    dut.IRWrite_i.value   = 1
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    dut.RS1Write_i.value = 1
    await RisingEdge(dut.CLK_i)
    init_datapath(dut)
    await settle()
    return dut.DBG_rs1_data_o.value.to_unsigned()


@cocotb.test()
async def test_muldiv_flow(dut):
    """Extensão M pelo datapath: r_RS1/r_RS2 -> unidade MulDiv -> mux de write-back -> banco."""
    log_header("Testando Fluxo da extensão M (MUL e DIV pelo datapath)")
    cocotb.start_soon(Clock(dut.CLK_i, 10, unit="ns").start())
    await reset_dut(dut)

    await execute_addi(dut, 1, -7)                 # x1 = -7
    await execute_addi(dut, 2, 3)                  # x2 = 3

    # (funct3, nome, resultado esperado de x1 op x2)
    casos = [(0b000, "MUL", (-21) & 0xFFFFFFFF), (0b001, "MULH", 0xFFFFFFFF),
             (0b100, "DIV", (-2) & 0xFFFFFFFF), (0b110, "REM", (-1) & 0xFFFFFFFF),
             (0b101, "DIVU", 0xFFFFFFF9 // 3)]
    for funct3, nome, esperado in casos:
        # FETCH + DECODE
        dut.IMem_data_i.value = instr_muldiv(funct3)
        dut.IRWrite_i.value   = 1
        await RisingEdge(dut.CLK_i)
        init_datapath(dut)
        dut.RS1Write_i.value = 1
        dut.RS2Write_i.value = 1
        await RisingEdge(dut.CLK_i)
        init_datapath(dut)

        # EXECUTE: mantém o start (como a FSM em S_EX_MULDIV) até o Done
        dut.muldiv_start_i.value = 1
        ciclos = 0
        while True:
            await RisingEdge(dut.CLK_i)
            ciclos += 1
            await settle()
            if dut.MulDiv_Done_o.value == 1:
                break
            assert ciclos < 100, f"{nome}: a unidade MulDiv não terminou"

        # WRITE-BACK com o resultado da unidade
        dut.muldiv_start_i.value = 0
        dut.muldiv_sel_i.value   = 1
        dut.reg_write_i.value    = 1
        await RisingEdge(dut.CLK_i)
        init_datapath(dut)

        valor = await read_reg(dut, 5)
        assert valor == esperado, f"{nome}: x5 = 0x{valor:08X}, esperado 0x{esperado:08X}"
        log_info(f"{nome:<5} x5 = 0x{valor:08X} ({ciclos} ciclos)")

    log_success("Fluxo MulDiv pelo datapath validado.")
