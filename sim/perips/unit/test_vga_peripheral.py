# =====================================================================================================================
# File: test_vga_peripheral.py
# =====================================================================================================================
#
# CONSIDERAÇÕES DE VERIFICAÇÃO E COBERTURA:
# 
# 1. Leitura de Status (VSYNC):
#    - Verifica se a CPU consegue ler corretamente o registrador reservado 0x1FFFF.
#    - O bit 0 do dado lido deve refletir perfeitamente o estado do pino físico `vga_vs_o`.
#
# 2. Caminho de Dados de Pixel (CPU -> VRAM -> Monitor):
#    - Simula a gravação de um pixel específico (Cor 0xE3) em um endereço conhecido da VRAM.
#    - Aguarda o varredor interno do VGA (Sync Generator) alcançar a coordenada física correspondente.
#    - Decodifica a saída combinacional dos pinos RGB para garantir que o byte gravado na VRAM 
#      foi corretamente expandido para os 12 bits do padrão VGA do monitor.
#
# 3. Vazão do AXI4-Lite:
#   - Mantém AW e W válidos por 64 ciclos (BREADY = 1): o periférico deve aceitar uma escrita por ciclo,
#     gravar a VRAM uma vez por escrita ('s_vram_we') e devolver uma resposta B por escrita.
#   - Repete com BREADY oscilando, para conferir que nenhuma resposta se perde com contrapressão.
#
# =====================================================================================================================

import cocotb
import random
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ReadOnly, FallingEdge
from sim.core.single_cycle.include.test_utils import log_header, log_info, log_success, log_error

# =====================================================================================================================
# CONSTANTES (Memory Map & Config)
# =====================================================================================================================

CLK_PERIOD_NS = 10         # 100 MHz
ADDR_VSYNC    = 0x1FFFF    # Endereço reservado para leitura do VSYNC

# =====================================================================================================================
# FUNÇÕES DE BARRAMENTO (MMIO)
# =====================================================================================================================

async def setup_dut(dut):
    """Inicializa clock e sinais do barramento."""
    cocotb.start_soon(Clock(dut.clk_i, CLK_PERIOD_NS, unit="ns").start())

    dut.rst_i.value = 1
    for sig in (dut.s_axil_awvalid, dut.s_axil_wvalid, dut.s_axil_arvalid, dut.s_axil_awaddr,
                dut.s_axil_wdata, dut.s_axil_araddr):
        sig.value = 0
    dut.s_axil_bready.value = 1
    dut.s_axil_rready.value = 1

    for _ in range(5):
        await RisingEdge(dut.clk_i)

    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)

async def bus_write(dut, address, data):
    """Escrita AXI4-Lite: AW e W juntos, depois espera a resposta B."""
    dut.s_axil_awaddr.value = address
    dut.s_axil_wdata.value = data
    dut.s_axil_awvalid.value = 1
    dut.s_axil_wvalid.value = 1
    while True:
        await ReadOnly()
        if int(dut.s_axil_awready.value) == 1:
            break
        await RisingEdge(dut.clk_i)
    await RisingEdge(dut.clk_i)
    dut.s_axil_awvalid.value = 0
    dut.s_axil_wvalid.value = 0
    while True:
        await ReadOnly()
        if int(dut.s_axil_bvalid.value) == 1:
            break
        await RisingEdge(dut.clk_i)
    await RisingEdge(dut.clk_i)

async def bus_read(dut, address):
    """Leitura AXI4-Lite: AR, depois espera o R."""
    dut.s_axil_araddr.value = address
    dut.s_axil_arvalid.value = 1
    while True:
        await ReadOnly()
        if int(dut.s_axil_arready.value) == 1:
            break
        await RisingEdge(dut.clk_i)
    await RisingEdge(dut.clk_i)
    dut.s_axil_arvalid.value = 0
    while True:
        await ReadOnly()
        if int(dut.s_axil_rvalid.value) == 1:
            val = int(dut.s_axil_rdata.value)
            break
        await RisingEdge(dut.clk_i)
    await RisingEdge(dut.clk_i)
    return val

# =====================================================================================================================
# TESTES
# =====================================================================================================================

@cocotb.test()
async def test_vga_registers(dut):
    """Verifica a leitura do registrador de status do VSYNC."""
    log_header("Teste 1: Leitura do Registrador VSYNC")
    await setup_dut(dut)
    
    log_info(f"Lendo endereço de status 0x{ADDR_VSYNC:X}...")
    val = await bus_read(dut, ADDR_VSYNC)
    vsync_pin = dut.vga_vs_o.value
    
    if (val & 0x1) != vsync_pin:
        log_error(f"Mismatch! CPU leu {val & 0x1}, mas pino físico é {vsync_pin}")
        assert False
    # Uma leitura de byte em 0x1FFFF pega o byte 3 da palavra: o VSYNC precisa estar lá também
    assert (val >> 24) & 1 == int(vsync_pin), "VSYNC ausente no byte 3 (lbu em 0x1FFFF)"
    val = await bus_read(dut, ADDR_VSYNC & ~3)
    assert val & 1 == int(dut.vga_vs_o.value), "lw alinhado em 0x1FFFC deveria ler o VSYNC"
        
    log_success(f"Leitura de Status OK! (VSYNC = {vsync_pin})")

@cocotb.test()
async def test_vga_pixel_output(dut):
    """Escreve um pixel na VRAM e monitora os pinos VGA para validar a saída RGB."""
    log_header("Teste 2: Caminho de Dados CPU -> VRAM -> Pinos RGB")
    await setup_dut(dut)
    
    target_addr = 50
    color_byte = 0xE3
    aligned_data = color_byte << 16
    
    log_info(f"Escrevendo cor 0x{color_byte:X} na VRAM (Endereço {target_addr})...")
    await bus_write(dut, target_addr, aligned_data)
    log_info("Aguardando o varredor VGA alcançar o Pixel X=100 (aprox. 400 ciclos)...")
    
    pixel_found = False
    for _ in range(1000):
        await RisingEdge(dut.clk_i)
        await ReadOnly()
        
        r_val = int(dut.vga_r_o.value)
        g_val = int(dut.vga_g_o.value)
        b_val = int(dut.vga_b_o.value)
        
        if r_val != 0 or g_val != 0 or b_val != 0:
            if r_val == 0xE and g_val == 0x0 and b_val == 0xC:
                log_success(f"Pixel gerado corretamente nos pinos! (R:0x{r_val:X}, G:0x{g_val:X}, B:0x{b_val:X})")
                pixel_found = True
                break
            else:
                log_error(f"Pixel com cor incorreta! Obtido: R:0x{r_val:X}, G:0x{g_val:X}, B:0x{b_val:X}")
                assert False
                
        # Pequeno passo para sair do ciclo ReadOnly
        await RisingEdge(dut.clk_i)
                
    if not pixel_found:
        log_error("Timeout: O controlador VGA não gerou os sinais de cor no tempo esperado!")
        assert False

async def rajada(dut, n, bready_aleatorio=False):
    """Mantém AW e W válidos até aceitar n escritas; devolve (ciclos, gravações na VRAM, respostas B)."""
    aceitas = gravacoes = respostas = ciclos = 0
    dut.s_axil_awvalid.value = 1
    dut.s_axil_wvalid.value = 1
    dut.s_axil_awaddr.value = 0
    dut.s_axil_wdata.value = 0x11223344
    while respostas < n:
        dut.s_axil_bready.value = random.randint(0, 1) if bready_aleatorio else 1
        await ReadOnly()
        acc = int(dut.s_axil_awready.value) and int(dut.s_axil_wvalid.value) and int(dut.s_axil_awvalid.value)
        resp = int(dut.s_axil_bvalid.value) and int(dut.s_axil_bready.value)
        gravacoes += int(dut.s_vram_we.value)
        await RisingEdge(dut.clk_i)
        ciclos += 1
        aceitas += acc
        respostas += resp
        if acc:
            dut.s_axil_awaddr.value = aceitas
        if aceitas == n:
            dut.s_axil_awvalid.value = 0
            dut.s_axil_wvalid.value = 0
    for _ in range(3):                                  # Gravação na VRAM 1 ciclo depois do aceite
        await ReadOnly()
        gravacoes += int(dut.s_vram_we.value)
        await RisingEdge(dut.clk_i)
    dut.s_axil_bready.value = 1
    return ciclos, gravacoes, aceitas, respostas

@cocotb.test()
async def test_vga_vazao(dut):
    """Uma escrita por ciclo, uma gravação na VRAM e uma resposta B por escrita"""
    log_header("Teste 3: Vazão do AXI4-Lite (VGA)")
    await setup_dut(dut)

    ciclos, gravacoes, aceitas, respostas = await rajada(dut, 64)
    log_info(f"64 escritas: {ciclos} ciclos até a última resposta")
    assert ciclos <= 65, f"Esperado ~1 escrita por ciclo, levou {ciclos} ciclos"
    assert gravacoes == 64 and aceitas == 64 and respostas == 64, (gravacoes, aceitas, respostas)

    ciclos, gravacoes, aceitas, respostas = await rajada(dut, 64, bready_aleatorio=True)
    assert gravacoes == 64 and aceitas == 64 and respostas == 64, (gravacoes, aceitas, respostas)
    log_success("Uma escrita por ciclo e nenhuma resposta perdida com contrapressão.")
