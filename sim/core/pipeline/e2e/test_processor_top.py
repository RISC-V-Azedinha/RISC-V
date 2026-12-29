# ================================================================================================================
# File: test_processor.py
# ================================================================================================================
#
# >>> Descrição: Testbench para o núcleo pipeline (RV32IM_Zicsr).
#     Este módulo simula o ambiente externo ao processador, atuando como:
#      1. Memória Principal (RAM de Instruções e Dados unificada).
#      2. Controlador de Periféricos (MMIO) para Console e Controle de Simulação. 
#
# ================================================================================================================

# Importações COCOTB
import cocotb
from cocotb.clock import Clock 
from cocotb.triggers import RisingEdge, Event, with_timeout, FallingEdge, SimTimeoutError

# Importação módulo os do sistema operacional para manipulação de arquivos
import os

# Importa utilitários compartilhados (logs customizados, funções de delay, etc.)
from sim.core.single_cycle.include.test_utils import (
    log_header, log_info, log_success, log_console, log_error, 
    log_int, settle
)

# ================================================================================================================
# MAPA DE MEMÓRIA (Memory Map)
# ================================================================================================================

# Define os endereços reservados para interação com o ambiente de simulação.
# O processador escreve nestes endereços usando instruções SW (Store Word).

MMIO_CONSOLE_ADDR     = 0x10000000  # Escrita de char: Imprime caractere no terminal
MMIO_INT_ADDR         = 0x10000004  # Escrita de int:  Imprime valor numérico (debug)
MMIO_HALT_ADDR        = 0x10000008  # Escrita de flag: Encerra a simulação com sucesso (HALT)
MMIO_FAIL_ADDR        = 0x1000000C  # Escrita de código: o programa detectou um erro; encerra e reprova o teste
MMIO_IRQ_TRIGGER_ADDR = 0x20000000  # Endereço para solicitar disparo de Interrupção
ERR_REGION_BASE       = 0xF0000000  # Daqui para cima, as duas portas respondem com erro (exceções de acesso)

# ================================================================================================================
# 1. CARREGADOR DE PROGRAMA (HEX LOADER)
# ================================================================================================================

def load_hex_program(filepath):
    """
    Lê o arquivo .hex gerado e carrega em um dicionário.
    
    Args:
        filepath (str): Caminho para o arquivo .hex
        
    Returns:
        dict: Mapa {endereço_inteiro: valor_palavra_32bits} representando a RAM.
    """

    mem_dict = {}
    current_addr = 0
    buffer_bytes = []
    
    log_info(f"Loader: carregando software {filepath}...")
    
    try:
        with open(filepath, 'r') as f:
            for line in f:
                line = line.strip()
                if not line: continue
                
                # O formato gerado pelo objcopy -O verilog usa @ADDR para pular endereços
                if line.startswith('@'):
                    # Se havia bytes pendentes do bloco anterior, salva-os antes de mudar o endereço
                    if buffer_bytes:
                        flush_buffer_to_mem(mem_dict, current_addr, buffer_bytes)
                        buffer_bytes = []
                    # Define novo endereço base (remove o @ e converte de hex)
                    current_addr = int(line[1:], 16)
                else:
                    # Lê bytes de dados (ex: "13 00 00 00")
                    parts = line.split()
                    for byte_str in parts:
                        buffer_bytes.append(int(byte_str, 16))
                        # A cada 4 bytes, formamos uma palavra de 32 bits (RISC-V Word)
                        if len(buffer_bytes) == 4:
                            flush_buffer_to_mem(mem_dict, current_addr, buffer_bytes)
                            current_addr += 4
                            buffer_bytes = []
                            
        # Flush final caso o arquivo termine com bytes pendentes
        if buffer_bytes:
            flush_buffer_to_mem(mem_dict, current_addr, buffer_bytes)
            
    except Exception as e:
        log_error(f"Falha crítica no Loader: {e}")
        return {}
        
    return mem_dict

def flush_buffer_to_mem(mem, addr, bytes_list):
    """
    Converte uma lista de até 4 bytes para uma palavra de 32 bits (Little Endian).
    RISC-V é Little Endian: o byte menos significativo fica no menor endereço.
    """
    # Preenche com zeros se a última palavra estiver incompleta
    while len(bytes_list) < 4: 
        bytes_list.append(0)
    
    # Montagem da palavra: Byte3 << 24 | Byte2 << 16 | Byte1 << 8 | Byte0
    val = (bytes_list[3] << 24) | (bytes_list[2] << 16) | (bytes_list[1] << 8) | bytes_list[0]
    
    # Armazena no dicionário de memória (alinhado por endereço de byte)
    mem[addr] = val

# ================================================================================================================
# GATILHO DE INTERRUPÇÕES (Simulação de Hardware Externo/CLINT/PLIC)
# ================================================================================================================

async def pulse_irq(dut, irq_type):
    """
    Gera um pulso na linha de interrupção baseada no tipo solicitado pelo C.
    irq_type: 1=Timer, 2=Software, 3=External nos 4 bits baixos. O bit 4 pede um pulso longo (500 ciclos em
    vez de 30) e os bits acima do 8 pedem um atraso em ciclos antes do pulso (ex.: (2000 << 8) | 1 dispara o
    timer 2000 ciclos depois). Os dois servem ao teste do WFI.
    """
    atraso = irq_type >> 8
    duracao = 500 if irq_type & 0x10 else 30
    irq_type &= 0x0F
    signal = None
    name = "Unknown"

    # Seleciona qual pino do processador acionar
    if irq_type == 1:
        signal = dut.Irq_Timer_i
        name = "TIMER (MTIP)"
    elif irq_type == 2:
        signal = dut.Irq_Software_i
        name = "SOFTWARE (MSIP)"
    elif irq_type == 3:
        signal = dut.Irq_External_i
        name = "EXTERNAL (MEIP)"

    if signal is not None:
        if atraso:
            log_info(f"⚡ [SIM] Trigger recebido: IRQ {name} em {atraso} ciclos...")
            for _ in range(atraso):
                await RisingEdge(dut.CLK_i)
        log_info(f"⚡ [SIM] Trigger recebido: Disparando IRQ {name}...")
        
        # Levanta o sinal
        signal.value = 1
        
        # Mantém alto por tempo suficiente para o core detectar e entrar na trap.
        # CUIDADO: Se for muito longo e o handler for rápido, o core re-entra na IRQ (Interrupt Storm).
        # 30 ciclos costuma ser seguro (suficiente para fetch/decode/trap entry).
        for _ in range(duracao):
            await RisingEdge(dut.CLK_i)
        
        # Baixa o sinal (Simula o CLINT limpando a flag ou pulso momentâneo)
        signal.value = 0
        log_info(f"⚡ [SIM] IRQ {name} liberada (Low).")
    else:
        log_error(f"⚠️ [SIM] Tipo de IRQ inválido recebido: {irq_type}")

# ================================================================================================================
# 2. CONTROLADOR DE MEMÓRIA E PERIFÉRICOS (Modelo BRAM Síncrono)
# ================================================================================================================

async def memory_and_mmio_controller(dut, mem_data, halt_event):
    """
    Simula as duas memórias do núcleo pipeline. A de instruções é síncrona como a BRAM: um pedido por ciclo,
    resposta no ciclo seguinte. A de dados responde no mesmo ciclo do pedido, que fica estável até o rdy.
    """
    log_info("Controlador de Memória Ativo (Handshake com 'await settle()').")
    console_buffer = ""
    cycle_count = 0
    i_pedido = None          # Pedido de instrução do ciclo anterior (endereço), respondido neste ciclo

    while True:
        # ----------------------------------------------------------------------
        # [FASE 0] INÍCIO DO CICLO (Sincronização com o Clock)
        # ----------------------------------------------------------------------
        await RisingEdge(dut.CLK_i)
        
        # FUNDAMENTAL: Espera o VHDL atualizar a Máquina de Estados e saídas combinacionais!
        await settle() 
        
        cycle_count += 1

        # ----------------------------------------------------------------------
        # [FASE 1] INSTRUCTION FETCH (Handshake de Instruções)
        # ----------------------------------------------------------------------
        # Responde o pedido do ciclo anterior (a memória registra o endereço na borda)
        if i_pedido is not None:
            dut.IMem_data_i.value = mem_data.get(i_pedido & 0xFFFFFFFC, 0)
            dut.IMem_rdy_i.value = 1
            dut.IMem_err_i.value = 1 if i_pedido >= ERR_REGION_BASE else 0
        else:
            dut.IMem_rdy_i.value = 0
            dut.IMem_err_i.value = 0

        try:
            i_vld = int(dut.IMem_vld_o.value)
            i_addr = int(dut.IMem_addr_o.value)
        except ValueError:
            i_vld = 0
            i_addr = 0
        i_pedido = i_addr if i_vld == 1 else None

        # ----------------------------------------------------------------------
        # [FASE 2] DATA MEMORY & MMIO (Handshake de Dados)
        # ----------------------------------------------------------------------
        try:
            d_vld  = int(dut.DMem_vld_o.value)
            d_addr = int(dut.DMem_addr_o.value)
            d_we   = int(dut.DMem_we_o.value)
            d_data = int(dut.DMem_data_o.value)
        except ValueError:
            d_vld  = 0
            d_addr = 0
            d_we   = 0
            d_data = 0

        if d_vld == 1 and d_addr >= ERR_REGION_BASE:
            # Região de erro: responde com erro; leitura dá zero e escrita não tem efeito
            dut.DMem_rdy_i.value = 1
            dut.DMem_err_i.value = 1
            dut.DMem_data_i.value = 0
        elif d_vld == 1:
            dut.DMem_rdy_i.value = 1
            dut.DMem_err_i.value = 0
            
            # Leitura (Loads)
            dut.DMem_data_i.value = mem_data.get(d_addr & 0xFFFFFFFC, 0)

            # Escrita (Stores & MMIO)
            if d_we > 0:
                if d_addr == MMIO_CONSOLE_ADDR:
                    char = chr(d_data & 0xFF)
                    if char == '\n':
                        log_console(f"{console_buffer}")
                        console_buffer = ""
                    else:
                        console_buffer += char
                elif d_addr == MMIO_HALT_ADDR:
                    log_success("Sinal de HALT recebido via MMIO! Encerrando simulação.")
                    halt_event.set()
                    break 
                elif d_addr == MMIO_FAIL_ADDR:
                    log_error(f"O programa sinalizou FALHA via MMIO (código {d_data}).")
                    halt_event.fail_code = d_data
                    halt_event.set()
                    break
                elif d_addr == MMIO_INT_ADDR:
                    val_signed = d_data if d_data < 0x80000000 else d_data - 0x100000000
                    log_int(f"{val_signed}")
                elif d_addr == MMIO_IRQ_TRIGGER_ADDR:
                    cocotb.start_soon(pulse_irq(dut, d_data))
                else:
                    aligned_addr = d_addr & 0xFFFFFFFC
                    current_word = mem_data.get(aligned_addr, 0)
                    new_word = current_word
                    if (d_we & 0x1): new_word = (new_word & 0xFFFFFF00) | (d_data & 0x000000FF)
                    if (d_we & 0x2): new_word = (new_word & 0xFFFF00FF) | (d_data & 0x0000FF00)
                    if (d_we & 0x4): new_word = (new_word & 0xFF00FFFF) | (d_data & 0x00FF0000)
                    if (d_we & 0x8): new_word = (new_word & 0x00FFFFFF) | (d_data & 0xFF000000)
                    mem_data[aligned_addr] = new_word
        else:
            dut.DMem_rdy_i.value = 0
            dut.DMem_err_i.value = 0

# ================================================================================================================
# 3. TESTE PRINCIPAL (Main Test)
# ================================================================================================================

@cocotb.test()
async def test_processor_execution(dut):
    
    # Testbench Principal:
    # 1. Carrega o software compilado (.hex).
    # 2. Inicializa Clock e Reset.
    # 3. Monitora a execução até receber o sinal de HALT ou estourar o tempo (Timeout).
    
    log_header("INICIANDO SIMULAÇÃO CORE RISC-V (PIPELINE)")

    # ----------------------------------------------------------------------
    # [FASE 1] Configuração e Carga 
    # ----------------------------------------------------------------------
    
    # Obtém o caminho do arquivo .hex a partir da variável de ambiente
    hex_path = os.environ.get("PROGRAM_PATH")
    if not hex_path or not os.path.exists(hex_path):
        log_error(f"Arquivo HEX não encontrado em: {hex_path}")
        log_error("Verifique se a variável de ambiente PROGRAM_PATH está definida corretamente.")
        return
    
    # Carrega a "imagem" da RAM a partir do arquivo
    ram_image = load_hex_program(hex_path)
    
    # ----------------------------------------------------------------------
    # [FASE 2] Inicialização da Simulação
    # ----------------------------------------------------------------------
    
    # Inicia o Clock (100MHz = 10ns período)
    cocotb.start_soon(Clock(dut.CLK_i, 10, unit="ns").start())
    
    # Cria evento de sincronização para saber quando o processador terminou
    halt_event = Event()
    
    # Inicia o controlador de memória em paralelo (thread secundária)
    cocotb.start_soon(memory_and_mmio_controller(dut, ram_image, halt_event))

    # ----------------------------------------------------------------------
    # [FASE 3] Sequência de Reset e Inicialização de Sinais
    # ----------------------------------------------------------------------

    # Aplica reset inicial
    log_info("Aplicando Reset ao processador...")
    dut.Reset_i.value = 1
    
    # Inicializa barramentos de entrada para evitar estados indeterminados ('X')
    dut.IMem_data_i.value = 0
    dut.DMem_data_i.value = 0
    dut.IMem_rdy_i.value = 0
    dut.DMem_rdy_i.value = 0
    dut.IMem_err_i.value = 0
    dut.DMem_err_i.value = 0
    
    # Inicializa as portas do Debug Controller de forma dinâmica via env
    boot_addr_str = os.environ.get("SIM_BOOT_ADDR", "0")
    boot_addr = int(boot_addr_str, 16) if boot_addr_str.startswith("0x") else int(boot_addr_str)
    dut.dbg_boot_addr_i.value = boot_addr
    dut.dbg_reg_clr_i.value = 0

    # Inicializa linhas de interrupção em 0
    dut.Irq_External_i.value = 0
    dut.Irq_Timer_i.value    = 0
    dut.Irq_Software_i.value = 0
    
    # Habilita a FSM do processador!
    dut.soc_en_i.value = 1            
    
    # Evita estado 'U' no barramento de debug
    dut.debug_reg_addr_i.value = 0    
    
    # Segura o Reset por 2 ciclos de clock
    await RisingEdge(dut.CLK_i)
    await RisingEdge(dut.CLK_i)
    dut.Reset_i.value = 0
    
    # Indica que o processador pode começar a operar
    log_info("Reset liberado. Processador em execução...")

    # ----------------------------------------------------------------------
    # [FASE 4] Aguarda Conclusão
    # ----------------------------------------------------------------------

    # Define um timeout de segurança (de 500ms)
    # Se o processador entrar em loop infinito, o teste falha aqui.

    try:
        await with_timeout(halt_event.wait(), 500, "ms")
        fail_code = getattr(halt_event, "fail_code", None)
        assert fail_code is None, f"O programa reportou falha (código {fail_code})"
        log_success("Simulação concluída com sucesso! Processador executou HALT.")

        # =====================================================================
        # DUMP DA ASSINATURA (COMPLIANCE)
        # =====================================================================
        sig_start_str = os.environ.get("SIG_START")
        sig_end_str   = os.environ.get("SIG_END")
        sig_out = os.environ.get("SIG_OUT")

        if sig_start_str and sig_end_str and sig_out:
            os.makedirs(os.path.dirname(sig_out), exist_ok=True)
            
            # Converte endereços de hex string para int
            start = int(sig_start_str, 16)
            end   = int(sig_end_str, 16)
            
            log_info(f"💾 Gerando assinatura: {hex(start)} até {hex(end)}")

            with open(sig_out, 'w') as f:
                # O riscv-compliance espera 4 words (16 bytes) por linha,
                # concatenadas da word mais significativa para a menos significativa.
                for addr in range(start, end, 16):
                    w0 = ram_image.get(addr, 0)
                    w1 = ram_image.get(addr + 4, 0)
                    w2 = ram_image.get(addr + 8, 0)
                    w3 = ram_image.get(addr + 12, 0)
                    
                    # Formata as 4 words em uma única linha de 32 caracteres hex
                    f.write(f"{w3:08x}{w2:08x}{w1:08x}{w0:08x}\n")
            
            log_info(f"✅ Assinatura salva com sucesso.")
        # =====================================================================
    except SimTimeoutError:
        log_error("TIMEOUT: O processador não finalizou no tempo limite (500ms).")
        log_error("Possíveis causas: Loop infinito no software ou falha no hardware.")
        assert False, "Simulation Timeout"