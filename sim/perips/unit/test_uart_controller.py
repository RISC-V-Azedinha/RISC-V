# =====================================================================================================
# File: test_uart_controller.py
# =====================================================================================================
# 
# CONSIDERAÇÕES DE VERIFICAÇÃO E COBERTURA:
# 
# 1. Cobertura do Caminho de Transmissão (TX Path):
#    - Simula a escrita da CPU no registrador de dados (0x0).
#    - Verifica se a flag TX_BUSY levanta imediatamente para impedir sobrescritas acidentais.
#    - Decodifica passivamente a forma de onda serial gerada no pino físico `uart_tx_pin` 
#      (Start bit, 8 bits de dados, Stop bit) respeitando a latência do Baud Rate (115200 bps).
#    - Garante que a flag TX_BUSY é baixada apenas após a transmissão completa do bit de parada.
# 
# 2. Cobertura do Caminho de Recepção (RX Path):
#    - Injeta uma forma de onda serial assíncrona (bit a bit) no pino físico `uart_rx_pin`.
#    - Verifica se o controlador (Over-sampling) identifica o dado e levanta a flag RX_READY.
#    - Valida se a CPU consegue ler o byte exato armazenado na FIFO.
#    - Testa a integridade da FIFO exigindo que a CPU envie o comando de POP (escrita em 0x4) 
#      para limpar a flag, validando a separação entre leitura destrutiva e não-destrutiva.
# 
# 3. Cobertura do protocolo APB:
#    - Cada transação leva 2 ciclos (SETUP + ACCESS), sem estados de espera.
#    - Uma escrita no registrador de dados dispara exatamente uma transmissão.
# 
# =====================================================================================================

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer, ReadOnly, FallingEdge
from sim.core.single_cycle.include.test_utils import log_header, log_info, log_success, log_error, log_console
from sim.soc.apb import ApbManager

# =====================================================================================================
# CONFIGURAÇÕES GLOBAIS
# =====================================================================================================

CLK_PERIOD_NS  = 10
CYCLES_PER_BIT = 868 # 100 MHz / 115200 baud = 868.055... ciclos 
BIT_PERIOD_NS  = CYCLES_PER_BIT * CLK_PERIOD_NS

ADDR_DATA = 0x0
ADDR_STAT = 0x4
ADDR_EN   = 0x8

# =====================================================================================================
# HELPER FUNCTIONS (BFM & PHY)
# =====================================================================================================

async def setup_dut(dut):
    """Inicializa clock e sinais para evitar Warnings de Metavalue"""

    # Inicializa o Clock
    cocotb.start_soon(Clock(dut.clk_i, CLK_PERIOD_NS, unit="ns").start())
    
    # Inicializa entradas ANTES de qualquer borda de clock
    dut.rst_i.value = 1
    ApbManager(dut).ocioso()
    dut.paddr_i.value = 0
    dut.pwdata_i.value = 0
    dut.uart_rx_pin.value = 1 # Idle High
    
    # Espera Reset
    for _ in range(5): await RisingEdge(dut.clk_i)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)

async def cpu_write(dut, addr, data):
    """Escrita pelo APB"""
    await ApbManager(dut).write(addr, data)

async def cpu_read(dut, addr):
    """Leitura pelo APB"""
    return await ApbManager(dut).read(addr)

async def sniff_tx_pin(dut):
    """Monitora passivamente o pino TX físico e decodifica os bits"""
    while dut.uart_tx_pin.value == 1: await RisingEdge(dut.clk_i)
    
    # Pula para o meio do primeiro bit de dados (Start + 0.5 Data)
    # Start (1 bit) + 0.5 bit = 1.5 bits
    await Timer(int(BIT_PERIOD_NS * 1.5), unit="ns")
    
    byte_val = 0
    for i in range(8):
        byte_val |= (int(dut.uart_tx_pin.value) << i)
        await Timer(BIT_PERIOD_NS, unit="ns")
    return byte_val

async def drive_rx_pin(dut, byte_val):
    """Injeta dados seriais simulando um host externo no pino RX físico"""
    dut.uart_rx_pin.value = 0 # Start
    await Timer(BIT_PERIOD_NS, unit="ns")
    for i in range(8):
        dut.uart_rx_pin.value = (byte_val >> i) & 1
        await Timer(BIT_PERIOD_NS, unit="ns")
    dut.uart_rx_pin.value = 1 # Stop
    await Timer(BIT_PERIOD_NS, unit="ns")

# =====================================================================================================
# TESTE 1: TRANSMISSÃO (TX PATH)
# =====================================================================================================

@cocotb.test()
async def test_uart_tx_path(dut):
    log_header("Teste 1: Caminho de Transmissão (CPU -> TX Pin)")
    await setup_dut(dut)

    # Vetores de teste
    test_chars = [0x41, 0x55, 0xFF]

    for char_tx in test_chars:
        log_console(f"Enviando 0x{char_tx:02X}...")
        
        # 1. Inicia monitoramento
        sniffer = cocotb.start_soon(sniff_tx_pin(dut))
        
        # 2. CPU comanda envio
        await cpu_write(dut, ADDR_DATA, char_tx)
        
        # 3. Verifica Flag Busy (Imediato)
        await RisingEdge(dut.clk_i)
        status = await cpu_read(dut, ADDR_STAT)
        if not (status & 1):
            log_error("Flag BUSY não subiu!")
            assert False

        # 4. Aguarda resultado físico
        res = await sniffer
        if res != char_tx:
            log_error(f"Mismatch! CPU: 0x{char_tx:02X} -> Pino: 0x{res:02X}")
            assert False
            
        # 5. Espera Busy baixar
        # O sniffer retorna no MEIO do stop bit. Precisamos esperar o resto dele.
        await Timer(int(BIT_PERIOD_NS), unit="ns")
        
        status = await cpu_read(dut, ADDR_STAT)
        if (status & 1):
            log_error(f"Flag BUSY travada em 1 após tempo de guarda! (Status: {status})")
            assert False

        # Pequeno intervalo entre caracteres
        await Timer(2000, unit="ns")

    log_success("Caminho TX verificado com sucesso.")

# =====================================================================================================
# TESTE 2: RECEPÇÃO (RX PATH)
# =====================================================================================================

@cocotb.test()
async def test_uart_rx_path(dut):
    log_header("Teste 2: Caminho de Recepção (RX Pin -> CPU)")
    await setup_dut(dut)

    test_chars = [0x7B, 0x00, 0xAA]

    for char_rx in test_chars:
        log_console(f"Injetando 0x{char_rx:02X}...")

        # 1. Injeta sinal externo
        await drive_rx_pin(dut, char_rx)

        # 2. Espera processamento do HW
        await Timer(2000, unit="ns")

        # 3. CPU Checa Status
        status = await cpu_read(dut, ADDR_STAT)
        if not (status & 2): # Bit 1 = RX Ready
            log_error("Flag RX_READY não subiu!")
            assert False

        # 4. CPU Lê Dados
        val = await cpu_read(dut, ADDR_DATA)
        if val != char_rx:
            log_error(f"Mismatch! Pino: 0x{char_rx:02X} -> CPU: 0x{val:02X}")
            assert False

        # 5. Comando de POP da FIFO
        await cpu_write(dut, ADDR_STAT, 0x01) 

        # 6. CPU Checa se Status limpou
        status = await cpu_read(dut, ADDR_STAT)
        if (status & 2):
            log_error("Flag RX_READY não limpou após leitura e POP!")
            assert False
            
        await Timer(1000, unit="ns")

    log_success("Caminho RX verificado com sucesso.")

# =====================================================================================================
# TESTE 3: PROTOCOLO APB
# =====================================================================================================

@cocotb.test()
async def test_uart_apb_uma_escrita(dut):
    """Transações de 2 ciclos (sem estados de espera) e exatamente uma transmissão por escrita"""
    log_header("Teste 3: protocolo APB (UART)")
    await setup_dut(dut)

    pulsos = 0
    async def conta_pulsos():
        nonlocal pulsos
        while True:
            await RisingEdge(dut.clk_i)
            await ReadOnly()
            pulsos += int(dut.tx_start_pulse.value)
    monitor = cocotb.start_soon(conta_pulsos())

    apb = ApbManager(dut)
    await apb.write(ADDR_DATA, 0xAA)
    assert apb.ciclos == 2, f"A escrita levou {apb.ciclos} ciclos (esperado: 2)"
    assert (await apb.read(ADDR_STAT)) & 1 == 1, "TX_BUSY deveria estar em 1 logo após a escrita"
    assert apb.ciclos == 2, f"A leitura levou {apb.ciclos} ciclos (esperado: 2)"
    for _ in range(20):
        await RisingEdge(dut.clk_i)
    monitor.cancel()

    assert pulsos == 1, f"A escrita disparou {pulsos} transmissões (esperado: 1)"
    log_success("APB sem estados de espera e uma transmissão por escrita.")

# =====================================================================================================
# TESTE 4: REGISTRADOR EN
# =====================================================================================================

@cocotb.test()
async def test_uart_ctrl_enable(dut):
    """O bit EN (registrador EN, 0x8) começa em 0, é lido de volta e aparece em en_o (usado pela UART2 no Pmod)"""
    await setup_dut(dut)

    await ReadOnly()
    assert int(dut.en_o.value) == 0, "EN deveria começar desabilitado após o reset"
    await RisingEdge(dut.clk_i)

    assert (await cpu_read(dut, ADDR_EN)) & 1 == 0, "EN deveria ler EN = 0 após o reset"

    await cpu_write(dut, ADDR_EN, 0x1)
    await ReadOnly()
    assert int(dut.en_o.value) == 1, "en_o não subiu após escrever EN = 1"
    await RisingEdge(dut.clk_i)
    assert (await cpu_read(dut, ADDR_EN)) & 1 == 1, "EN deveria ler EN = 1"

    # Escrever no STATUS (pop/flush) não pode mexer no EN
    await cpu_write(dut, ADDR_STAT, 0x4)
    assert (await cpu_read(dut, ADDR_EN)) & 1 == 1, "Flush não deveria alterar o EN"

    await cpu_write(dut, ADDR_EN, 0x0)
    await ReadOnly()
    assert int(dut.en_o.value) == 0, "en_o não desceu após escrever EN = 0"

    log_success("Registrador EN validado: EN escrito, lido de volta e exposto em en_o.")
