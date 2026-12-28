# ============================================================================================================================================================
# File: test_main_fsm.py
# ============================================================================================================================================================
#
# >>> Descrição: Testbench para a Máquina de Estados Principal (Main FSM) do Multiciclo.
#     Verifica:
#      1. Fluxo de Reset e inicialização.
#      2. Fluxo de uma instrução R-Type (IF -> ID -> EX_ALU -> WB_REG -> IF).
#      3. Fluxo de uma instrução LOAD com Handshake (IF -> ID -> EX_ADDR -> MEM_RD (Stall) -> WB_REG -> IF).
#      4. Fluxo de Branch com o microestado de "Wait".
#      5. Interrupções (Preempção no Decode).
#      6. Extensão M: espera em S_EX_MULDIV pelo Done da unidade, write-back com MulDivSel e
#         congelamento pelo debugger (soc_en_i = 0) no meio da operação.
#
# ============================================================================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly
from sim.core.single_cycle.include.test_utils import log_header, log_info, log_success, log_error, settle

# =====================================================================================================================
# CONSTANTES OPCODES (Para facilitar a legibilidade)
# =====================================================================================================================

OPCODE_R_TYPE = 0x33 # 0110011
OPCODE_LOAD   = 0x03 # 0000011
OPCODE_BRANCH = 0x63 # 1100011
FUNCT7_MULDIV = 0x01 # 0000001 (extensão M)

# =====================================================================================================================
# FUNÇÕES AUXILIARES
# =====================================================================================================================

def init_signals(dut):
    """Inicializa as entradas do DUT."""
    dut.Reset_i.value        = 0
    dut.soc_en_i.value       = 1  # CPU Habilitada
    dut.Opcode_i.value       = 0
    dut.Funct3_i.value       = 0
    dut.Funct7_i.value       = 0
    dut.MulDiv_Done_i.value  = 0
    dut.Funct12_i.value      = 0
    dut.imem_rdy_i.value     = 0
    dut.dmem_rdy_i.value     = 0
    dut.Irq_MIE_i.value      = 0
    dut.Irq_Mie_Reg_i.value  = 0
    dut.Irq_Mip_Reg_i.value  = 0
    dut.Csr_Valid_i.value    = 1

async def reset_dut(dut):
    """Executa a sequência de Reset."""
    dut.Reset_i.value = 1
    await RisingEdge(dut.Clk_i)
    await RisingEdge(dut.Clk_i)
    dut.Reset_i.value = 0
    await settle()

async def assert_state_outputs(dut, expected_outputs, state_name):
    """
    Verifica se os sinais de controle batem com o dicionário esperado.
    Só verifica as chaves que foram passadas no dicionário.
    """
    await ReadOnly() # Garante que os sinais combinacionais assentaram
    
    for signal_name, expected_val in expected_outputs.items():
        actual_val = getattr(dut, signal_name).value
        
        try:
             actual_int = int(actual_val)
        except ValueError:
             log_error(f"Sinal {signal_name} tem valor invalido: {actual_val} no estado {state_name}")
             assert False

        if actual_int != expected_val:
            log_error(f"FALHA ({state_name}): Sinal {signal_name} deveria ser {expected_val}, mas e {actual_int}")
            assert False

# =====================================================================================================================
# TESTES
# =====================================================================================================================

@cocotb.test()
async def test_r_type_flow(dut):
    """Testa o caminho de execução de uma instrução R-Type: IF -> ID -> EX_ALU -> WB_REG -> IF"""
    log_header("FSM: Fluxo R-Type (ADD)")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)
    
    # ---------------------------------------------------------------------------------
    # ESTADO 1: S_IF (Instruction Fetch) - STALL
    # ---------------------------------------------------------------------------------
    # No IF, a FSM pede instrução, mas espera o imem_rdy_i = 1 para avançar.
    await assert_state_outputs(dut, {'imem_vld_o': 1, 'is_fetch_stage_o': 1}, "S_IF (Wait)")
    
    # -> O TEMPO PRECISA AVANÇAR APÓS UM READONLY ANTES DE ESCREVER <-
    await RisingEdge(dut.Clk_i) 
    
    # ---------------------------------------------------------------------------------
    # ESTADO 1: S_IF (Instruction Fetch) - READY
    # ---------------------------------------------------------------------------------
    # Simula a memória entregando a instrução (ADD)
    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_R_TYPE
    await settle()
    await assert_state_outputs(dut, {'IRWrite_o': 1, 'PCWrite_o': 1}, "S_IF (Ready)")
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # ESTADO 2: S_ID (Instruction Decode)
    # ---------------------------------------------------------------------------------
    dut.imem_rdy_i.value = 0 # Memória abaixa o ready
    await settle()
    await assert_state_outputs(dut, {'RS1Write_o': 1, 'RS2Write_o': 1, 'is_fetch_stage_o': 0}, "S_ID")
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # ESTADO 3: S_EX_ALU (Execute)
    # ---------------------------------------------------------------------------------
    await assert_state_outputs(dut, {
        'ALUrWrite_o': 1, 
        'ALUSrcA_o': 0, # rs1 
        'ALUSrcB_o': 0, # rs2
        'ALUOp_o': 2    # R-Type
    }, "S_EX_ALU")
    await RisingEdge(dut.Clk_i)

    # ---------------------------------------------------------------------------------
    # ESTADO 4: S_WB_REG (Write-Back)
    # ---------------------------------------------------------------------------------
    await assert_state_outputs(dut, {
        'RegWrite_o': 1, 
        'WBSel_o': 0 # ALUResult
    }, "S_WB_REG")
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # VOLTA PARA S_IF
    # ---------------------------------------------------------------------------------
    await assert_state_outputs(dut, {'imem_vld_o': 1, 'is_fetch_stage_o': 1}, "Back to S_IF")
    log_success("Fluxo R-Type completo.")

@cocotb.test()
async def test_load_stall_flow(dut):
    """Testa uma instrução LOAD, com ênfase no Handshake da Memória (STALL)"""
    log_header("FSM: Fluxo LOAD com Stall na DMem")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)
    
    # S_IF
    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_LOAD
    await RisingEdge(dut.Clk_i)
    
    # S_ID
    dut.imem_rdy_i.value = 0
    await RisingEdge(dut.Clk_i)
    
    # S_EX_ADDR
    await assert_state_outputs(dut, {'ALUrWrite_o': 1, 'ALUOp_o': 0, 'ALUSrcB_o': 1}, "S_EX_ADDR")
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # ESTADO: S_MEM_RD (Com Atraso da Memória)
    # ---------------------------------------------------------------------------------
    # Ciclo 1 no estado de MEM_RD (Memória ainda não está pronta)
    dut.dmem_rdy_i.value = 0
    await assert_state_outputs(dut, {'dmem_vld_o': 1, 'MDRWrite_o': 0}, "S_MEM_RD (Stall 1)")
    await RisingEdge(dut.Clk_i)
    
    # Ciclo 2 no estado de MEM_RD (Ainda esperando)
    await assert_state_outputs(dut, {'dmem_vld_o': 1, 'MDRWrite_o': 0}, "S_MEM_RD (Stall 2)")
    await RisingEdge(dut.Clk_i)
    
    # Ciclo 3: Memória finalmente responde
    dut.dmem_rdy_i.value = 1
    await settle()
    await assert_state_outputs(dut, {'dmem_vld_o': 1, 'MDRWrite_o': 1}, "S_MEM_RD (Ready)")
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # ESTADO: S_WB_REG
    # ---------------------------------------------------------------------------------
    dut.dmem_rdy_i.value = 0
    await settle()
    await assert_state_outputs(dut, {'RegWrite_o': 1, 'WBSel_o': 1}, "S_WB_REG (Load)")
    await RisingEdge(dut.Clk_i)
    
    log_success("Fluxo LOAD com Stalls completo.")

@cocotb.test()
async def test_interrupt_preemption(dut):
    """Testa se a FSM intercepta corretamente uma interrupção no Decode e força um Trap"""
    log_header("FSM: Preempção de Interrupção no DECODE")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)
    
    # S_IF 
    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_R_TYPE
    await RisingEdge(dut.Clk_i)
    
    # ---------------------------------------------------------------------------------
    # ESTADO: S_ID 
    # ---------------------------------------------------------------------------------
    dut.imem_rdy_i.value = 0
    
    # INJETA INTERRUPÇÃO EXTERNA AGORA!
    dut.Irq_MIE_i.value = 1
    dut.Irq_Mie_Reg_i.value = (1 << 11)
    dut.Irq_Mip_Reg_i.value = (1 << 11)
    await settle()
    
    await assert_state_outputs(dut, {
        'TrapEnter_o': 1, 
        'PCWrite_o': 1
    }, "S_ID (Interrupção Disparada)")
    
    assert dut.TrapCause_o.value.to_unsigned() == 0x8000000B, "Causa incorreta."
    
    await RisingEdge(dut.Clk_i)
    
    # Remove as interrupções para o próximo ciclo
    dut.Irq_MIE_i.value = 0
    dut.Irq_Mip_Reg_i.value = 0
    await settle()
    
    # ---------------------------------------------------------------------------------
    # O Próximo Estado deve ser S_IF abortado.
    # ---------------------------------------------------------------------------------
    await assert_state_outputs(dut, {'is_fetch_stage_o': 1}, "Abortou para S_IF")
    
    log_success("Preempção de Interrupção tratada com sucesso.")

@cocotb.test()
async def test_muldiv_flow(dut):
    """Extensão M: IF -> ID -> EX_MULDIV (espera Done) -> WB_REG (MulDivSel) -> IF"""
    log_header("FSM: Fluxo da extensão M (MUL/DIV)")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)

    # S_IF: chega uma instrução OP com funct7 = 0000001
    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_R_TYPE
    dut.Funct7_i.value   = FUNCT7_MULDIV
    await RisingEdge(dut.Clk_i)

    # S_ID
    dut.imem_rdy_i.value = 0
    await settle()
    await assert_state_outputs(dut, {'RS1Write_o': 1, 'RS2Write_o': 1, 'MulDivStart_o': 0}, "S_ID")
    await RisingEdge(dut.Clk_i)

    # S_EX_MULDIV: a FSM mantém o start e não escreve nada enquanto a unidade trabalha
    for ciclo in range(5):
        await assert_state_outputs(dut, {
            'MulDivStart_o': 1, 'ALUrWrite_o': 0, 'RegWrite_o': 0, 'PCWrite_o': 0, 'is_fetch_stage_o': 0
        }, f"S_EX_MULDIV (espera {ciclo})")
        await RisingEdge(dut.Clk_i)

    # A unidade termina
    dut.MulDiv_Done_i.value = 1
    await settle()
    await assert_state_outputs(dut, {'MulDivStart_o': 1, 'RegWrite_o': 0}, "S_EX_MULDIV (Done)")
    await RisingEdge(dut.Clk_i)

    # S_WB_REG: escreve rd com o resultado da unidade e solta o start
    await assert_state_outputs(dut, {'RegWrite_o': 1, 'MulDivSel_o': 1, 'MulDivStart_o': 0}, "S_WB_REG (MulDiv)")
    await RisingEdge(dut.Clk_i)
    dut.MulDiv_Done_i.value = 0

    await assert_state_outputs(dut, {'is_fetch_stage_o': 1, 'MulDivSel_o': 0}, "Back to S_IF")
    log_success("Fluxo MulDiv completo.")


@cocotb.test()
async def test_rtype_nao_usa_muldiv(dut):
    """Uma instrução OP comum (funct7 = 0) continua no caminho da ALU, sem tocar na unidade MulDiv."""
    log_header("FSM: R-Type comum não aciona a unidade MulDiv")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)

    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_R_TYPE
    dut.Funct7_i.value   = 0x20  # SUB
    await RisingEdge(dut.Clk_i)
    dut.imem_rdy_i.value = 0
    await RisingEdge(dut.Clk_i)
    await assert_state_outputs(dut, {'ALUrWrite_o': 1, 'MulDivStart_o': 0}, "S_EX_ALU")
    await RisingEdge(dut.Clk_i)
    await assert_state_outputs(dut, {'RegWrite_o': 1, 'WBSel_o': 0, 'MulDivSel_o': 0}, "S_WB_REG")
    log_success("SUB segue pela ALU.")


@cocotb.test()
async def test_muldiv_halt(dut):
    """Debugger congela a CPU (soc_en_i = 0) durante a espera: a FSM não avança nem escreve."""
    log_header("FSM: MulDiv com CPU congelada pelo debugger")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)

    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_R_TYPE
    dut.Funct7_i.value   = FUNCT7_MULDIV
    await RisingEdge(dut.Clk_i)
    dut.imem_rdy_i.value = 0
    await RisingEdge(dut.Clk_i)                     # -> S_EX_MULDIV

    # Congela; a unidade termina enquanto a CPU está parada
    dut.soc_en_i.value      = 0
    dut.MulDiv_Done_i.value = 1
    for ciclo in range(4):
        await RisingEdge(dut.Clk_i)
        await assert_state_outputs(dut, {'RegWrite_o': 0, 'is_fetch_stage_o': 0}, f"Congelado ({ciclo})")

    # Descongela: Done continua alto (a unidade segura o nível), a FSM segue para o write-back
    await RisingEdge(dut.Clk_i)
    dut.soc_en_i.value = 1
    await settle()
    await assert_state_outputs(dut, {'MulDivStart_o': 1}, "S_EX_MULDIV (retomado)")
    await RisingEdge(dut.Clk_i)
    await assert_state_outputs(dut, {'RegWrite_o': 1, 'MulDivSel_o': 1}, "S_WB_REG (MulDiv)")
    log_success("Resultado não se perde com a CPU congelada.")


# =====================================================================================================================
# minstret: quais instruções contam como concluídas
# =====================================================================================================================

OPCODE_I_TYPE = 0x13
OPCODE_STORE  = 0x23
OPCODE_JAL    = 0x6F
OPCODE_JALR   = 0x67
OPCODE_LUI    = 0x37
OPCODE_AUIPC  = 0x17
OPCODE_FENCE  = 0x0F
OPCODE_SYSTEM = 0x73


async def executa_contando(dut, opcode, funct3=0, funct7=0, funct12=0, csr_valido=1, irq=False, max_ciclos=60):
    """
    Leva uma instrução do Fetch até o próximo Fetch, com as memórias respondendo com 1 ciclo de atraso e a
    unidade MulDiv terminando após 3 ciclos. Devolve quantos pulsos de Instret_o houve.
    """
    dut.Opcode_i.value, dut.Funct3_i.value, dut.Funct7_i.value = opcode, funct3, funct7
    dut.Funct12_i.value, dut.Csr_Valid_i.value = funct12, csr_valido
    if irq:
        dut.Irq_MIE_i.value, dut.Irq_Mie_Reg_i.value, dut.Irq_Mip_Reg_i.value = 1, 1 << 7, 1 << 7

    pulsos, saiu_do_if, espera = 0, False, 0
    for _ in range(max_ciclos):
        await ReadOnly()
        em_if = int(dut.is_fetch_stage_o.value) == 1
        if em_if and saiu_do_if:
            break                                   # chegou ao Fetch da próxima instrução
        saiu_do_if |= not em_if
        pulsos += int(dut.Instret_o.value)
        vld = int(dut.imem_vld_o.value) or int(dut.dmem_vld_o.value)
        start = int(dut.MulDivStart_o.value)
        await RisingEdge(dut.Clk_i)
        # Memória: pronto um ciclo depois do pedido; MulDiv: pronto após 3 ciclos de start
        espera = espera + 1 if (vld or start) else 0
        dut.imem_rdy_i.value = 1 if (vld and espera >= 1) else 0
        dut.dmem_rdy_i.value = 1 if (vld and espera >= 1) else 0
        dut.MulDiv_Done_i.value = 1 if (start and espera >= 3) else 0
    else:
        assert False, f"opcode {opcode:#x} não voltou ao Fetch em {max_ciclos} ciclos"

    await settle()                                  # sai da fase ReadOnly antes de mexer nas entradas
    dut.Irq_MIE_i.value = dut.Irq_Mie_Reg_i.value = dut.Irq_Mip_Reg_i.value = 0
    dut.imem_rdy_i.value = dut.dmem_rdy_i.value = dut.MulDiv_Done_i.value = 0
    return pulsos


@cocotb.test()
async def test_instret(dut):
    """Instret_o pulsa uma vez por instrução concluída; traps, opcodes ilegais e interrupções não contam."""
    log_header("FSM: contagem de instruções concluídas (minstret)")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)

    casos = [
        # (descrição, argumentos, pulsos esperados)
        ("ADD (R-type)",          dict(opcode=OPCODE_R_TYPE),                                  1),
        ("ADDI (I-type)",         dict(opcode=OPCODE_I_TYPE),                                  1),
        ("MUL (extensão M)",      dict(opcode=OPCODE_R_TYPE, funct7=FUNCT7_MULDIV),            1),
        ("LW (load)",             dict(opcode=OPCODE_LOAD, funct3=2),                          1),
        ("SW (store)",            dict(opcode=OPCODE_STORE, funct3=2),                         1),
        ("BEQ (branch)",          dict(opcode=OPCODE_BRANCH),                                  1),
        ("JAL",                   dict(opcode=OPCODE_JAL),                                     1),
        ("JALR",                  dict(opcode=OPCODE_JALR),                                    1),
        ("LUI",                   dict(opcode=OPCODE_LUI),                                     1),
        ("AUIPC",                 dict(opcode=OPCODE_AUIPC),                                   1),
        ("FENCE",                 dict(opcode=OPCODE_FENCE),                                   1),
        ("CSRRW válido",          dict(opcode=OPCODE_SYSTEM, funct3=1, funct12=0x340),         1),
        ("MRET",                  dict(opcode=OPCODE_SYSTEM, funct12=0x302),                   1),
        ("ECALL (trap)",          dict(opcode=OPCODE_SYSTEM, funct12=0x000),                   0),
        ("EBREAK (trap)",         dict(opcode=OPCODE_SYSTEM, funct12=0x001),                   0),
        ("WFI (ainda ilegal)",    dict(opcode=OPCODE_SYSTEM, funct12=0x105),                   0),
        ("CSR inválido (trap)",   dict(opcode=OPCODE_SYSTEM, funct3=1, csr_valido=0),          0),
        ("Opcode ilegal",         dict(opcode=0x7F),                                           0),
        ("ADD preemptado por IRQ", dict(opcode=OPCODE_R_TYPE, irq=True),                       0),
    ]
    for nome, args, esperado in casos:
        pulsos = await executa_contando(dut, **args)
        assert pulsos == esperado, f"{nome}: {pulsos} pulsos de Instret_o, esperado {esperado}"
        log_info(f"{nome:<24} -> {pulsos}")
    log_success("Instret_o conta só instruções concluídas.")


@cocotb.test()
async def test_trap_congelado(dut):
    """Com a CPU congelada pelo debugger, TrapEnter/TrapReturn e Instret ficam em zero."""
    log_header("FSM: trap e minstret com a CPU congelada")
    cocotb.start_soon(Clock(dut.Clk_i, 10, unit="ns").start())
    init_signals(dut)
    await reset_dut(dut)

    # ECALL: S_IF -> S_ID -> S_EX_SYSTEM
    dut.imem_rdy_i.value = 1
    dut.Opcode_i.value   = OPCODE_SYSTEM
    dut.Funct12_i.value  = 0x000
    await RisingEdge(dut.Clk_i)                     # -> S_ID
    dut.imem_rdy_i.value = 0
    await RisingEdge(dut.Clk_i)                     # -> S_EX_SYSTEM

    # Congela logo ao entrar: nada pode sair (senão o MPIE receberia o MIE já zerado a cada ciclo)
    dut.soc_en_i.value = 0
    for ciclo in range(3):
        await settle()
        await assert_state_outputs(dut, {'TrapEnter_o': 0, 'TrapReturn_o': 0, 'PCWrite_o': 0, 'Instret_o': 0,
                                         'is_fetch_stage_o': 0}, f"S_EX_SYSTEM congelado {ciclo}")
        await RisingEdge(dut.Clk_i)

    # Descongela: o trap sai uma única vez e a FSM volta ao Fetch
    dut.soc_en_i.value = 1
    await settle()
    await assert_state_outputs(dut, {'TrapEnter_o': 1, 'PCWrite_o': 1, 'Instret_o': 0}, "S_EX_SYSTEM liberado")
    await RisingEdge(dut.Clk_i)
    await assert_state_outputs(dut, {'TrapEnter_o': 0, 'is_fetch_stage_o': 1}, "S_IF")
    log_success("Trap não se repete com a CPU congelada.")
