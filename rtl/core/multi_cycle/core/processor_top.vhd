-- ===============================================================================================================================================
--
-- File: processor_top.vhd (Top Level do Processador RISC-V RV32I)
-- 
--   ██████╗ ██╗   ██╗██████╗ ██████╗ ██╗
--   ██╔══██╗██║   ██║╚════██╗╚════██╗██║
--   ██████╔╝██║   ██║ █████╔╝ █████╔╝██║
--   ██╔══██╗╚██╗ ██╔╝ ╚═══██╗██╔═══╝ ██║    ->> PROJETO: Processador RISC-V (RV32I) - Implementação em VHDL
--   ██║  ██║ ╚████╔╝ ██████╔╝███████╗██║    ->> AUTOR: André Solano F. R. Maiolini 
--   ╚═╝  ╚═╝  ╚═══╝  ╚═════╝ ╚══════╝╚═╝    ->> DATA: 15/09/2025
--
-- ============+=================================================================================================================================
--   Descrição |
-- ------------+
--
-- Este código VHDL descreve a arquitetura RISC-V de 32 bits (RV32I), organizada em duas principais seções: o datapath e o control path.
--
-- O datapath é responsável pelo processamento dos dados, incluindo a Unidade Lógica e Aritmética (ALU),
-- o banco de registradores, o acesso à memória de instruções e de dados, e os multiplexadores que direcionam o fluxo de dados.
--
-- O control path gera os sinais de controle a partir da instrução atual, determinando o comportamento do datapath,
-- como qual operação a ALU deve executar, quando escrever em registradores ou memória, e quando atualizar o PC.
--
-- =====================+=========================================================================================================================
--  Diagrama de Blocos  |
-- ---------------------+                     Arquitetura de Harvard Modificada                    ____________________________
--                                                                                                /                           /\
--                  +--------+             +-----+   addr   +-----+   addr   +-----+             /         RISC-V           _/ /\
--       Reset_i >--|        |             |     | <------- |     | -------> |     |            /       (Harvard Mod)      / \/
--         CLK_i >--|  CPU   |     ==>     | ROM |   inst   | CPU |   data   | RAM |           /                           /\
--                  |        |             |     | -------> |     | <------> |     |          /___________________________/ /
--                  +--------+             +-----+          +-----+          +-----+          \___________________________\/
--                                                  (IMEM)           (DMEM)                    \ \ \ \ \ \ \ \ \ \ \ \ \ \ \
--
--
--  A arquitetura de Harvard modificada permite que o processador acesse simultaneamente a memória de instruções (IMEM) e a memória de dados (DMEM),
--  melhorando o desempenho geral. A CPU busca instruções da IMEM enquanto lê ou escreve dados na DMEM.
--
-- ===============================================================================================================================================

-- ==| Libraries |================================================================================================================================

library ieee;                     -- Biblioteca padrão IEEE
use ieee.std_logic_1164.all;      -- Tipos lógicos (std_logic, std_logic_vector)
use ieee.numeric_std.all;         -- Biblioteca para operações aritméticas com vetores lógicos (signed, unsigned)
use work.riscv_uarch_pkg.all;     -- Contém todas as definições específicas para a microarquitetura

-- ==| PROCESSOR_TOP |============================================================================================================================

entity processor_top is

  port (
    
    -- Sinais de controle

    CLK_i               : in  std_logic;                          -- Clock principal do processador
    Reset_i             : in  std_logic;                          -- Sinal de reset síncrono (ativo em nível alto)

    -- Singais do Debug Controller

    dbg_boot_addr_i     : in  std_logic_vector(31 downto 0);      -- Endereço de boot configurável
    dbg_reg_clr_i       : in  std_logic;                          -- Sinal para limpar o banco de registradores

    -- Barramento de memória de instruções (IMEM)

    IMem_addr_o         : out std_logic_vector(31 downto 0);      -- Endereço de 32 bits para a memória de instruções
    IMem_data_i         : in  std_logic_vector(31 downto 0);      -- Instrução de 32 bits vinda da memória de instruções

    -- Barramento de memória de dados (DMEM)

    DMem_addr_o         : out std_logic_vector(31 downto 0);      -- Endereço de 32 bits para a memória de dados
    DMem_data_o         : out std_logic_vector(31 downto 0);      -- Dados de 32 bits a serem escritos na memória de dados
    DMem_data_i         : in  std_logic_vector(31 downto 0);      -- Dados de 32 bits lidos da memória de dados
    DMem_we_o           : out std_logic_vector( 3 downto 0);      -- Sinal de habilitação de escrita na memória de dados (ativo em nível alto)

    -- Handshake 
    
    IMem_rdy_i          : in  std_logic;
    IMem_err_i          : in  std_logic := '0';                   -- Com IMem_rdy_i: busca com erro (instruction access fault)
    IMem_vld_o          : out std_logic;
    DMem_rdy_i          : in  std_logic;                          -- Barramento indica que dado está pronto/escrito
    DMem_err_i          : in  std_logic := '0';                   -- Com DMem_rdy_i: acesso com erro (load/store access fault)
    DMem_vld_o          : out std_logic;                          -- Processador indica intenção de transação
    DMem_pre_addr_o     : out std_logic_vector(31 downto 0);      -- Só no pipeline (leitura antecipada da RAM)
    DMem_pre_vld_o      : out std_logic;

    -- Interface de Interrupções

    Irq_External_i      : in  std_logic;                          -- Interrupção Externa (ex: Botão)
    Irq_Timer_i         : in  std_logic;                          -- Interrupção de Timer
    Irq_Software_i      : in  std_logic;                          -- Interrupção de Software (ex: IPI)
    Mtime_i             : in  std_logic_vector(63 downto 0) := (others => '0'); -- mtime do CLINT (CSR time)

    -- Interface de Debug (Hardware Interlock)

    soc_en_i            : in  std_logic;                          -- 1 = Roda normal, 0 = Congela CPU
    is_fetch_stage_o    : out std_logic;                          -- Avisa o Debugger que está no Fetch
    dbg_wake_i          : in  std_logic := '0';                   -- Debugger quer o núcleo na busca (acorda o WFI)
    dbg_pc_o            : out std_logic_vector(31 downto 0);      -- PC da busca (a mesma interface do pipeline)
    dbg_bkp_i           : in  std_logic := '0';                   -- Só no pipeline (breakpoint em dbg_pc_o)
    debug_reg_addr_i    : in  std_logic_vector( 4 downto 0);      -- Registrador lido (e escrito) pelo Debugger
    debug_reg_data_o    : out std_logic_vector(31 downto 0);      -- Dado lido do reg
    -- Com o núcleo parado na busca (soc_en_i = 0):
    debug_wdata_i       : in  std_logic_vector(31 downto 0) := (others => '0'); -- Dado para o registrador ou o PC
    debug_reg_we_i      : in  std_logic := '0';                   -- Escreve no registrador debug_reg_addr_i
    debug_pc_we_i       : in  std_logic := '0';                   -- Escreve no PC
    debug_csr_sel_i     : in  std_logic := '0';                   -- Lê o CSR debug_csr_addr_i
    debug_csr_addr_i    : in  std_logic_vector(11 downto 0) := (others => '0');
    debug_csr_data_o    : out std_logic_vector(31 downto 0);
    dbg_ebreak_en_i     : in  std_logic := '0';                   -- EBREAK para no Debugger em vez de gerar trap
    dbg_ebreak_o        : out std_logic                           -- Pulso: EBREAK executado (com dbg_ebreak_en_i)

  );

end processor_top ;

-- ==| ARQUITETURA |==============================================================================================================================

-- Faz conexão estrutural dos dois principais blocos do processador:
--  1) Control Path (U_CONTROLPATH)  -> circuito de comando (gera sinais de controle)
--  2) Datapath (U_DATAPATH)         -> circuito de potência (lida com os dados)

architecture rtl of processor_top is

    -- ============== DECLARAÇÃO DOS SINAIS INTERMEDIÁRIOS ============== --
    
        -- Estes sinais conectam controlpath ao datapath, 
        -- indicando o que deve ser feito a cada ciclo de clock.

        -- 1. Pacote de Controle (Substitui RegWrite, ALUSrc, MemWrite, etc.)
        
            signal s_ctrl : t_control;

        -- 2. Feedback do Datapath para o Control

            signal s_alu_zero     : std_logic := '0';
            signal s_muldiv_done  : std_logic := '0';   -- Extensão M: unidade MulDiv terminou
            signal s_instruction  : std_logic_vector(31 downto 0) := (others => '0');

        -- 3. Sinais de Status de Interrupção (Datapath -> Control)

            signal s_csr_mstatus_mie : std_logic := '0';
            signal s_csr_mie         : std_logic_vector(31 downto 0) := (others => '0');
            signal s_csr_mip         : std_logic_vector(31 downto 0) := (others => '0');

        -- 4. Sinal de Validação de CSR (Datapath -> Control)

            signal s_csr_valid       : std_logic := '0';

begin

    -- ============== CONTROL PATH ======================== 

        -- Este bloco recebe a instrução atual da memória de programa
        -- e gera todos os sinais de controle necessários para o datapath executar a instrução corretamente.

            U_CONTROLPATH: entity work.control
                port map (
                    -- Sinais de Sincronismo 
                    Clk_i              => CLK_i,          -- CLOCK global
                    Reset_i            => Reset_i,        -- Master-Reset

                    -- Interface de Handshake 
                    imem_rdy_i         => IMem_rdy_i,
                    imem_err_i         => IMem_err_i,
                    imem_vld_o         => IMem_vld_o,
                    dmem_rdy_i         => DMem_rdy_i,
                    dmem_err_i         => DMem_err_i,
                    dmem_vld_o         => DMem_vld_o,

                    -- Interface de CSR / Interrupção
                    CSR_Mstatus_MIE_i  => s_csr_mstatus_mie,
                    CSR_Mie_i          => s_csr_mie,
                    CSR_Mip_i          => s_csr_mip,
                    Csr_Valid_i        => s_csr_valid,

                    -- Sinais de Controle de Debug 
                    soc_en_i           => soc_en_i,
                    is_fetch_stage_o   => is_fetch_stage_o,
                    dbg_wake_i         => dbg_wake_i,
                    dbg_ebreak_en_i    => dbg_ebreak_en_i,
                    dbg_ebreak_o       => dbg_ebreak_o,

                    -- Interface de dados
                    Instruction_i      => s_instruction,  -- Instrução buscada na memória
                    ALU_Zero_i         => s_alu_zero,     -- Flag zero da ALU
                    MulDiv_Done_i      => s_muldiv_done,  -- Extensão M: unidade MulDiv terminou
                    Control_o          => s_ctrl          -- Todos os sinais de controle embalados
                );

    -- ============== DATAPATH =============================

        -- O datapath realiza todas as operações aritméticas, lógicas e de movimentação de dados.
        -- Ele também atualiza o PC (program counter) e acessa a memória de dados conforme os sinais de controle.

            U_DATAPATH: entity work.datapath
                generic map (
                    DEBUG_EN  => false
                )
                port map (
                    CLK_i              => CLK_i,
                    Reset_i            => Reset_i,
                    dbg_boot_addr_i    => dbg_boot_addr_i,
                    dbg_reg_clr_i      => dbg_reg_clr_i,
                    debug_reg_addr_i   => debug_reg_addr_i,
                    debug_reg_data_o   => debug_reg_data_o,
                    debug_wdata_i      => debug_wdata_i,
                    debug_reg_we_i     => debug_reg_we_i,
                    debug_pc_we_i      => debug_pc_we_i,
                    debug_csr_sel_i    => debug_csr_sel_i,
                    debug_csr_addr_i   => debug_csr_addr_i,
                    debug_csr_data_o   => debug_csr_data_o,
                    IMem_addr_o        => IMem_addr_o,
                    IMem_data_i        => IMem_data_i,
                    DMem_addr_o        => DMem_addr_o,
                    DMem_data_o        => DMem_data_o,
                    DMem_data_i        => DMem_data_i,
                    DMem_writeEnable_o => DMem_we_o,
                    Irq_External_i     => Irq_External_i,
                    Irq_Timer_i        => Irq_Timer_i,
                    Irq_Software_i     => Irq_Software_i,
                    Mtime_i            => Mtime_i,
                    Control_i          => s_ctrl,
                    Instruction_o      => s_instruction,
                    ALU_Zero_o         => s_alu_zero,
                    MulDiv_Done_o      => s_muldiv_done,
                    CSR_Mstatus_MIE_o  => s_csr_mstatus_mie,
                    CSR_Mie_o          => s_csr_mie,
                    CSR_Mip_o          => s_csr_mip,
                    CSR_Valid_o        => s_csr_valid
                );

            -- Os breakpoints do multiciclo comparam o PC da busca (IMem_addr_o); esta saída existe para o SoC
            -- ligar os dois núcleos do mesmo jeito (no pipeline, é o PC da instrução em MEM)
            dbg_pc_o <= IMem_addr_o;

    DMem_pre_addr_o <= (others => '0');
    DMem_pre_vld_o  <= '0';

end architecture rtl; -- rtl

-- ===============================================================================================================================================