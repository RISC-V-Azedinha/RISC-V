import os
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, FallingEdge, ReadOnly

# -----------------------------------------------------------------------------
# Constantes do Protocolo
# -----------------------------------------------------------------------------
CMD_HALT     = 0x01
CMD_RESUME   = 0x02
CMD_STEP     = 0x03
CMD_RESET    = 0x04
CMD_SET_BKP  = 0x05
CMD_CLR_BKP  = 0x06
CMD_READ_REG = 0x10

MAGIC_SEQ    = [0xCA, 0xFE, 0xBA, 0xBE]

# -----------------------------------------------------------------------------
# Utilitários de Log
# -----------------------------------------------------------------------------
def log_header(msg):
    cocotb.log.info("")
    cocotb.log.info("=================================================")
    cocotb.log.info(f">>> {msg}")
    cocotb.log.info("=================================================")

def log_info(msg):
    cocotb.log.info(f"ℹ️  {msg}")

def log_success(msg):
    cocotb.log.info(f"✅ {msg}")

def log_error(msg):
    cocotb.log.info(f"❌ {msg}")

# -----------------------------------------------------------------------------
# Drivers da UART (Bit-Banging Síncrono)
# -----------------------------------------------------------------------------
async def uart_send_byte(dut, data, bit_period):
    """Envia um byte para o uart_rx_i do DUT via bit-banging."""
    # Start bit (0)
    dut.uart_rx_i.value = 0
    for _ in range(bit_period): await RisingEdge(dut.clk_i)
    
    # Data bits (LSB first)
    for i in range(8):
        bit = (data >> i) & 1
        dut.uart_rx_i.value = bit
        for _ in range(bit_period): await RisingEdge(dut.clk_i)
        
    # Stop bit (1)
    dut.uart_rx_i.value = 1
    for _ in range(bit_period): await RisingEdge(dut.clk_i)

async def uart_recv_byte(dut, bit_period):
    """Recebe um byte do uart_tx_o do DUT via bit-banging."""
    # Aguarda o start bit (descida)
    while dut.uart_tx_o.value == 1:
        await RisingEdge(dut.clk_i)
        
    # Espera metade do período para amostrar no centro do bit
    for _ in range(bit_period // 2): await RisingEdge(dut.clk_i)
    
    data = 0
    # Pula o start bit e lê os 8 bits de dados
    for i in range(8):
        for _ in range(bit_period): await RisingEdge(dut.clk_i)
        bit = int(dut.uart_tx_o.value)
        data |= (bit << i)
        
    # Aguarda o stop bit para finalizar
    for _ in range(bit_period): await RisingEdge(dut.clk_i)
    return data

# -----------------------------------------------------------------------------
# Reset e Setup
# -----------------------------------------------------------------------------
async def setup_dut(dut):
    """Inicializa clock, reset e calcula o bit period."""
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    
    dut.rst_i.value = 1
    dut.uart_rx_i.value = 1  # Idle state da UART é 1
    dut.uart_rts_i.value = 1 # 1 = Debug Mode, 0 = Normal Mode
    dut.is_fetch_stage_i.value = 1
    dut.reg_data_i.value = 0
    dut.pc_i.value = 0
    
    for _ in range(3):
        await RisingEdge(dut.clk_i)
        
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)
    
    # Calcula o período do bit dinamicamente baseado nos generics do VHDL
    clk_freq = int(dut.CLK_FREQ.value)
    baud_rate = int(dut.BAUD_RATE.value)
    bit_period = clk_freq // baud_rate
    
    return bit_period

# -----------------------------------------------------------------------------
# Testes Unitários
# -----------------------------------------------------------------------------

@cocotb.test()
async def test_debug_entry_and_resume(dut):
    """Testa a sequência mágica de entrada (CA FE BA BE) e o comando RESUME"""
    
    log_header("Teste Debug: Magic Sequence & Resume")
    bit_period = await setup_dut(dut)
    
    assert dut.soc_en_o.value == 1, "❌ CPU deveria iniciar rodando livremente."
    
    log_info("Enviando Magic Sequence (CA FE BA BE)...")
    for byte in MAGIC_SEQ:
        await uart_send_byte(dut, byte, bit_period)
        
    # Dá alguns ciclos para a FSM processar o último byte
    for _ in range(10): await RisingEdge(dut.clk_i)
    
    # Como is_fetch_stage_i já está em 1, a FSM deve congelar a CPU imediatamente
    assert dut.soc_en_o.value == 0, "❌ soc_en_o não foi a 0 após o magic sequence!"
    log_success("CPU interceptada e congelada no estágio de Fetch.")
    
    log_info("Enviando comando RESUME...")
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    
    for _ in range(10): await RisingEdge(dut.clk_i)
    assert dut.soc_en_o.value == 1, "❌ soc_en_o não retornou a 1 após RESUME!"
    log_success("CPU retomou a execução com sucesso.")


@cocotb.test()
async def test_debug_single_step(dut):
    """Testa o comando de passo único (Single Step)"""
    
    log_header("Teste Debug: Single Step")
    bit_period = await setup_dut(dut)
    
    # Entra no modo debug
    for byte in MAGIC_SEQ:
        await uart_send_byte(dut, byte, bit_period)
        
    for _ in range(10): await RisingEdge(dut.clk_i)
    assert dut.soc_en_o.value == 0, "Falha ao entrar no modo debug."
    
    log_info("Enviando comando STEP...")
    await uart_send_byte(dut, CMD_STEP, bit_period)
    for _ in range(10): await RisingEdge(dut.clk_i)
    
    # A CPU deve ser liberada (soc_en_o = 1)
    assert dut.soc_en_o.value == 1, "❌ CPU não foi liberada para o Step."
    log_success("CPU liberada para executar 1 instrução.")
    
    # Simula a CPU executando e indo para o próximo Fetch
    dut.is_fetch_stage_i.value = 0
    await RisingEdge(dut.clk_i)
    dut.is_fetch_stage_i.value = 1
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    
    # Assim que atinge o novo Fetch, a FSM deve congelar a CPU novamente
    assert dut.soc_en_o.value == 0, "❌ CPU não foi recongelada após o Step!"
    log_success("Single Step concluído. CPU congelada no próximo Fetch.")


@cocotb.test()
async def test_debug_hw_breakpoint(dut):
    """Testa a configuração de Breakpoint, o hit e o aviso 0xBB (RTS=0)"""
    
    log_header("Teste Debug: Hardware Breakpoint & Alert")
    bit_period = await setup_dut(dut)
    
    # Entra no modo debug
    for byte in MAGIC_SEQ:
        await uart_send_byte(dut, byte, bit_period)
        
    BKP_ADDR = 0x00001004
    
    log_info(f"Configurando BKP no endereço {hex(BKP_ADDR)}...")
    await uart_send_byte(dut, CMD_SET_BKP, bit_period)
    # Envia o endereço Little Endian (B0, B1, B2, B3)
    await uart_send_byte(dut, (BKP_ADDR & 0xFF), bit_period)
    await uart_send_byte(dut, ((BKP_ADDR >> 8) & 0xFF), bit_period)
    await uart_send_byte(dut, ((BKP_ADDR >> 16) & 0xFF), bit_period)
    await uart_send_byte(dut, ((BKP_ADDR >> 24) & 0xFF), bit_period)
    
    log_info("Enviando RESUME e simulando desconexão do debugger (RTS=0)...")
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    for _ in range(10): await RisingEdge(dut.clk_i)
    
    # Desconecta o cabo de debug (Modo normal de operação do SoC)
    dut.uart_rts_i.value = 0
    await RisingEdge(dut.clk_i)
    
    assert dut.soc_en_o.value == 1, "CPU não está rodando livremente."
    
    # A instrução em que o núcleo estava parado executa (sai da busca)
    dut.is_fetch_stage_i.value = 0
    for _ in range(3): await RisingEdge(dut.clk_i)

    log_info("Simulando CPU chegando no endereço do Breakpoint...")
    dut.pc_i.value = BKP_ADDR
    dut.is_fetch_stage_i.value = 1
    
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    
    # Verifica a interceptação de latência zero
    assert dut.soc_en_o.value == 0, "❌ BKP Falhou! A CPU passou reto pela armadilha."
    log_success("Hardware Breakpoint HIT! CPU congelada com latência zero.")
    
    log_info("Aguardando o alerta 0xBB (Isso levará cerca de 1500 ciclos)...")
    # Inicia a corotina de recepção (ela vai travar até chegar o byte)
    alert_byte = await uart_recv_byte(dut, bit_period)
    
    assert alert_byte == 0xBB, f"❌ Alerta incorreto. Esperado 0xBB, recebido {hex(alert_byte)}"
    log_success("Sinal de alerta 0xBB recebido com sucesso no TX!")

@cocotb.test()
async def test_debug_acorda_wfi(dut):
    """Pausa e passo a passo pedem o núcleo na busca (dbg_wake_o), para não travarem num WFI em espera."""

    log_header("Teste Debug: dbg_wake_o (WFI)")
    bit_period = await setup_dut(dut)

    # Núcleo parado num WFI: fora do estágio de busca. Rodando normalmente, o depurador não acorda ninguém.
    dut.is_fetch_stage_i.value = 0
    for _ in range(5): await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.dbg_wake_o.value == 0, "❌ dbg_wake_o ativo com a CPU rodando livremente."
    await RisingEdge(dut.clk_i)

    # Pedido de pausa: espera a busca, então precisa acordar o WFI
    for byte in MAGIC_SEQ:
        await uart_send_byte(dut, byte, bit_period)
    for _ in range(10): await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 1 and dut.dbg_wake_o.value == 1, "❌ Pausa não pediu o núcleo na busca."
    log_success("Pausa armada: CPU segue rodando e dbg_wake_o acorda o WFI.")

    # O núcleo chega à busca: congela e o pedido cai
    await RisingEdge(dut.clk_i)
    dut.is_fetch_stage_i.value = 1
    for _ in range(3): await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 0 and dut.dbg_wake_o.value == 0, "❌ CPU não congelou na busca."

    # Passo a passo: acorda enquanto a instrução executa e cai ao voltar à busca
    await RisingEdge(dut.clk_i)
    await uart_send_byte(dut, CMD_STEP, bit_period)
    dut.is_fetch_stage_i.value = 0
    for _ in range(5): await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.dbg_wake_o.value == 1, "❌ Passo a passo não acorda o WFI."
    await RisingEdge(dut.clk_i)
    dut.is_fetch_stage_i.value = 1
    for _ in range(3): await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 0 and dut.dbg_wake_o.value == 0, "❌ Passo não terminou na busca."
    log_success("Passo a passo acorda o WFI e termina na busca seguinte.")

# -----------------------------------------------------------------------------
# Comandos para o GDB: registradores, CSRs, memória, EBREAK e breakpoints
# -----------------------------------------------------------------------------
CMD_WRITE_REG  = 0x11
CMD_READ_CSR   = 0x12
CMD_READ_MEM   = 0x13
CMD_WRITE_MEM  = 0x14
CMD_STATUS     = 0x16
CMD_SET_EBREAK = 0x17
CMD_SET_HWBP   = 0x18
CMD_CLR_HWBP   = 0x19

RSN_HALT, RSN_STEP, RSN_BKP, RSN_EBREAK = 0x01, 0x02, 0x03, 0x04


def le32(v):
    return [(v >> (8 * i)) & 0xFF for i in range(4)]


async def envia(dut, dados, bit_period):
    for b in dados:
        await uart_send_byte(dut, b, bit_period)


async def recebe(dut, n, bit_period):
    return [await uart_recv_byte(dut, bit_period) for _ in range(n)]


async def comando(dut, dados, n_resp, bit_period):
    """Envia um comando e recebe a resposta. A recepção começa antes do último byte sair."""
    await envia(dut, dados[:-1], bit_period)
    rx = cocotb.start_soon(recebe(dut, n_resp, bit_period))
    await uart_send_byte(dut, dados[-1], bit_period)
    return await rx


async def entra_debug(dut, bit_period):
    await envia(dut, MAGIC_SEQ, bit_period)
    for _ in range(10): await RisingEdge(dut.clk_i)
    assert dut.soc_en_o.value == 0, "❌ O núcleo não parou com a sequência mágica."


def inicia_entradas(dut):
    dut.ebreak_i.value = 0
    dut.csr_data_i.value = 0
    dut.mem_rdata_i.value = 0
    dut.mem_rdy_i.value = 0
    dut.mem_err_i.value = 0


async def memoria_falsa(dut, mem, latencia=2):
    """Responde aos pedidos de mem_vld_o como a porta de dados do núcleo: endereços >= 0xF0000000 dão erro."""
    while True:
        await RisingEdge(dut.clk_i)
        dut.mem_rdy_i.value = 0
        dut.mem_err_i.value = 0
        if dut.mem_vld_o.value != 1 or dut.mem_sel_o.value != 1:
            continue
        for _ in range(latencia): await RisingEdge(dut.clk_i)
        addr = int(dut.mem_addr_o.value)
        we = int(dut.mem_we_o.value)
        if addr >= 0xF0000000:
            dut.mem_err_i.value = 1
            dut.mem_rdata_i.value = 0
        else:
            antigo = mem.get(addr, 0)
            if we:
                novo = int(dut.mem_wdata_o.value)
                mascara = sum(0xFF << (8 * i) for i in range(4) if we >> i & 1)
                mem[addr] = (antigo & ~mascara) | (novo & mascara)
            dut.mem_rdata_i.value = mem.get(addr, 0)
        dut.mem_rdy_i.value = 1
        await RisingEdge(dut.clk_i)
        dut.mem_rdy_i.value = 0
        dut.mem_err_i.value = 0


@cocotb.test()
async def test_debug_escreve_registrador_e_pc(dut):
    """WRITE_REG: pulso de escrita no registrador pedido (ou no PC, índice 32) e confirmação 00."""
    log_header("Teste Debug: WRITE_REG")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    await entra_debug(dut, bit_period)

    escritas = []

    async def observa():
        while True:
            await RisingEdge(dut.clk_i)
            await ReadOnly()
            if dut.reg_we_o.value == 1:
                escritas.append(("x", int(dut.reg_addr_o.value), int(dut.wdata_o.value)))
            if dut.pc_we_o.value == 1:
                escritas.append(("pc", None, int(dut.wdata_o.value)))

    cocotb.start_soon(observa())

    resp = await comando(dut, [CMD_WRITE_REG, 5] + le32(0xDEADBEEF), 1, bit_period)
    assert resp == [0x00], f"❌ Confirmação errada: {resp}"
    resp = await comando(dut, [CMD_WRITE_REG, 32] + le32(0x80000800), 1, bit_period)
    assert resp == [0x00]

    assert escritas == [("x", 5, 0xDEADBEEF), ("pc", None, 0x80000800)], f"❌ Escritas: {escritas}"
    assert dut.soc_en_o.value == 0, "❌ O núcleo deveria continuar parado."
    log_success("Registrador e PC escritos com um pulso cada.")


@cocotb.test()
async def test_debug_le_csr(dut):
    """READ_CSR: o endereço vai ao banco de CSRs (csr_sel_o) e o valor volta em 4 bytes."""
    log_header("Teste Debug: READ_CSR")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    await entra_debug(dut, bit_period)

    async def banco_csr_comb():
        # Leitura combinacional, como no núcleo: o valor acompanha o endereço no mesmo ciclo
        while True:
            await FallingEdge(dut.clk_i)
            dut.csr_data_i.value = (0xC5000000 | int(dut.csr_addr_o.value)) if dut.csr_sel_o.value == 1 else 0

    cocotb.start_soon(banco_csr_comb())

    for csr in (0x341, 0x342, 0xB00):
        resp = await comando(dut, [CMD_READ_CSR, csr & 0xFF, csr >> 8], 4, bit_period)
        valor = int.from_bytes(bytes(resp), "little")
        assert valor == 0xC5000000 | csr, f"❌ CSR {csr:#x}: {valor:#x}"
    log_success("CSRs lidos pelo endereço pedido.")


@cocotb.test()
async def test_debug_memoria(dut):
    """WRITE_MEM e READ_MEM: palavras em sequência, máscara de bytes e status de erro de barramento."""
    log_header("Teste Debug: READ_MEM / WRITE_MEM")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    mem = {0x80000008: 0x11223344}
    cocotb.start_soon(memoria_falsa(dut, mem))
    await entra_debug(dut, bit_period)

    base = 0x80000000
    cmd = [CMD_WRITE_MEM] + le32(base) + [2, 0, 0xF] + le32(0xCAFEF00D) + le32(0x01020304)
    resp = await comando(dut, cmd, 1, bit_period)
    assert resp == [0x00], f"❌ Status da escrita: {resp}"
    assert mem[base] == 0xCAFEF00D and mem[base + 4] == 0x01020304, f"❌ Memória: {mem}"

    # Máscara 0b0110: só os bytes 1 e 2; endereço desalinhado é alinhado pelo depurador
    cmd = [CMD_WRITE_MEM] + le32(base + 8 + 1) + [1, 0, 0b0110] + le32(0xAABBCCDD)
    assert await comando(dut, cmd, 1, bit_period) == [0x00]
    assert mem[base + 8] == 0x11BBCC44, f"❌ Escrita parcial: {mem[base + 8]:#x}"

    resp = await comando(dut, [CMD_READ_MEM] + le32(base) + [3, 0], 13, bit_period)
    palavras = [int.from_bytes(bytes(resp[i:i + 4]), "little") for i in range(0, 12, 4)]
    assert palavras == [0xCAFEF00D, 0x01020304, 0x11BBCC44], f"❌ Leitura: {[hex(p) for p in palavras]}"
    assert resp[12] == 0x00, "❌ Status da leitura deveria ser 00."

    resp = await comando(dut, [CMD_READ_MEM] + le32(0xF0000000) + [1, 0], 5, bit_period)
    assert resp[4] == 0x01, f"❌ Erro de barramento não sinalizado: {resp}"

    await for_ciclos(dut, 5)
    assert dut.mem_sel_o.value == 0, "❌ A porta de dados deveria voltar ao núcleo."
    log_success("Memória lida e escrita, com máscara e erro.")


async def for_ciclos(dut, n):
    for _ in range(n): await RisingEdge(dut.clk_i)


@cocotb.test()
async def test_debug_ebreak(dut):
    """SET_EBREAK: um EBREAK do núcleo o congela, o host recebe BB (RTS=0) e o STATUS diz EBREAK."""
    log_header("Teste Debug: EBREAK")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    await entra_debug(dut, bit_period)

    await envia(dut, [CMD_SET_EBREAK, 1], bit_period)
    await for_ciclos(dut, 5)
    assert dut.ebreak_en_o.value == 1, "❌ ebreak_en_o não ligou."

    assert await comando(dut, [CMD_STATUS], 1, bit_period) == [RSN_HALT]

    await uart_send_byte(dut, CMD_RESUME, bit_period)
    dut.is_fetch_stage_i.value = 0
    dut.uart_rts_i.value = 0
    await for_ciclos(dut, 5)
    assert dut.soc_en_o.value == 1

    # O núcleo executa um EBREAK e volta à busca
    dut.ebreak_i.value = 1
    await RisingEdge(dut.clk_i)
    dut.ebreak_i.value = 0
    dut.is_fetch_stage_i.value = 1
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 0, "❌ O EBREAK não congelou o núcleo."

    assert await uart_recv_byte(dut, bit_period) == 0xBB, "❌ Sem o aviso BB."

    await RisingEdge(dut.clk_i)
    dut.uart_rts_i.value = 1
    await envia(dut, MAGIC_SEQ, bit_period)
    assert await comando(dut, [CMD_STATUS], 1, bit_period) == [RSN_EBREAK]
    log_success("EBREAK parou o núcleo e foi informado.")


@cocotb.test()
async def test_debug_varios_breakpoints(dut):
    """SET_HWBP/CLR_HWBP: o breakpoint 3 para o núcleo; apagado, o núcleo passa reto."""
    log_header("Teste Debug: vários breakpoints")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    await entra_debug(dut, bit_period)

    await envia(dut, [CMD_SET_HWBP, 3] + le32(0x80000120), bit_period)
    await envia(dut, [CMD_SET_HWBP, 1] + le32(0x80000200), bit_period)
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    dut.is_fetch_stage_i.value = 0
    await for_ciclos(dut, 3)

    dut.pc_i.value = 0x80000120
    dut.is_fetch_stage_i.value = 1
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 0, "❌ O breakpoint 3 não parou o núcleo."
    await RisingEdge(dut.clk_i)

    await envia(dut, MAGIC_SEQ, bit_period)
    assert await comando(dut, [CMD_STATUS], 1, bit_period) == [RSN_BKP]

    # Apaga o 3 e passa pelo endereço dele, depois para no 1
    await envia(dut, [CMD_CLR_HWBP, 3], bit_period)
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    dut.is_fetch_stage_i.value = 0
    await for_ciclos(dut, 3)
    dut.is_fetch_stage_i.value = 1
    await for_ciclos(dut, 3)
    assert dut.soc_en_o.value == 1, "❌ O breakpoint apagado ainda para o núcleo."

    dut.is_fetch_stage_i.value = 0
    await RisingEdge(dut.clk_i)
    dut.pc_i.value = 0x80000200
    dut.is_fetch_stage_i.value = 1
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 0, "❌ O breakpoint 1 não parou o núcleo."
    log_success("Breakpoints independentes.")


CMD_SET_WATCH = 0x1A
CMD_CLR_WATCH = 0x1B
RSN_WATCH = 0x06


async def acesso_nucleo(dut, endereco, escrita):
    """Um load/store do núcleo terminando (vld e rdy no mesmo ciclo)."""
    dut.dmem_addr_i.value = endereco
    dut.dmem_we_i.value = 0xF if escrita else 0
    dut.dmem_vld_i.value = 1
    dut.dmem_rdy_i.value = 1
    await RisingEdge(dut.clk_i)
    dut.dmem_vld_i.value = 0
    dut.dmem_rdy_i.value = 0
    dut.dmem_we_i.value = 0


@cocotb.test()
async def test_debug_watchpoint(dut):
    """SET_WATCH: uma escrita do núcleo na palavra vigiada o para; a leitura, num watchpoint de escrita, não."""
    log_header("Teste Debug: watchpoints")
    bit_period = await setup_dut(dut)
    inicia_entradas(dut)
    dut.dmem_addr_i.value = 0
    dut.dmem_we_i.value = 0
    dut.dmem_vld_i.value = 0
    dut.dmem_rdy_i.value = 0
    await entra_debug(dut, bit_period)

    await envia(dut, [CMD_SET_WATCH, 1, 0b01] + le32(0x80001234), bit_period)   # escrita, palavra 0x80001234
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    dut.is_fetch_stage_i.value = 0
    await for_ciclos(dut, 3)
    assert dut.soc_en_o.value == 1

    await acesso_nucleo(dut, 0x80001234, escrita=False)        # leitura: não para
    await acesso_nucleo(dut, 0x80001238, escrita=True)         # outra palavra: não para
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 1, "❌ O watchpoint parou num acesso que não vigia."
    await RisingEdge(dut.clk_i)

    await acesso_nucleo(dut, 0x80001236, escrita=True)         # mesma palavra (byte 2): para
    await RisingEdge(dut.clk_i)                                # comparado no ciclo seguinte ao acesso
    await ReadOnly()
    assert dut.soc_en_o.value == 0, "❌ A escrita vigiada não parou o núcleo."
    await RisingEdge(dut.clk_i)
    dut.is_fetch_stage_i.value = 1

    await envia(dut, MAGIC_SEQ, bit_period)
    assert await comando(dut, [CMD_STATUS], 1, bit_period) == [(1 << 4) | RSN_WATCH]

    await envia(dut, [CMD_CLR_WATCH, 1], bit_period)
    await uart_send_byte(dut, CMD_RESUME, bit_period)
    dut.is_fetch_stage_i.value = 0
    await for_ciclos(dut, 3)
    await acesso_nucleo(dut, 0x80001234, escrita=True)
    await RisingEdge(dut.clk_i)
    await ReadOnly()
    assert dut.soc_en_o.value == 1, "❌ O watchpoint apagado ainda para o núcleo."
    log_success("Watchpoint de escrita parou só na palavra e no tipo vigiados.")
