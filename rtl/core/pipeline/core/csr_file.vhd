------------------------------------------------------------------------------------------------------------------
-- File: csr_file.vhd
--
--   ██████╗███████╗██████╗ 
--  ██╔════╝██╔════╝██╔══██╗
--  ██║     ███████╗██████╔╝
--  ██║     ╚════██║██╔══██╗
--  ╚██████╗███████║██║  ██║
--   ╚═════╝╚══════╝╚═╝  ╚═╝
--
-- Descrição : Banco de Registradores de Controle e Status (CSRs) para RISC-V (M-Mode).
--             Implementa os registradores definidos na especificação Zicsr / Privileged
--             necessários para tratamento de traps e interrupções.
--
--             Destaques da Implementação:
--             - Suporte a operações Atômicas: Read/Write (RW), Read/Set (RS), Read/Clear (RC).
--             - Tratamento de Exceções em Hardware (Salva PC e Causa automaticamente).
--             - Lógica de prioridade de escrita (Trap > MRET > CSR Write).
--
-- Autor     : [André Maiolini]
-- Data      : [31/01/2026] 
--
------------------------------------------------------------------------------------------------------------------
--
-- Registradores Implementados (Machine Mode):
--    
--  - mstatus  (0x300): Status global (controla o bit MIE - Interrupt Enable).
--  - mie      (0x304): Máscara de habilitação de interrupções individuais.
--  - mtvec    (0x305): Endereço base para onde o processador salta em caso de Trap.
--  - mscratch (0x340): Registrador auxiliar para o kernel (uso livre do SO).
--  - mtval    (0x343): Informação extra do trap: a própria instrução, na instrução ilegal; o endereço, nas exceções
--                      de acesso (busca, load e store); zero nos demais.
--  - misa     (0x301): ISA implementada (RV32IM), somente leitura (escritas são ignoradas: WARL).
--  - mvendorid, marchid, mimpid (0xF11-0xF13) e mhartid (0xF14): somente leitura, zero.
--  - mcycle/mcycleh (0xB00/0xB80) e minstret/minstreth (0xB02/0xB82): contadores de 64 bits de ciclos e
--    de instruções concluídas, graváveis.
--  - cycle, time, instret e as metades "h" (0xC00-0xC02, 0xC80-0xC82): cópias somente leitura de mcycle,
--    do mtime do CLINT e de minstret.
--
-- Endereços com bits [11:10] = "11" são somente leitura: escrever neles (CSRRW, ou CSRRS/CSRRC com rs1
-- diferente de x0) gera instrução ilegal, como manda a especificação. Endereços inexistentes também.
--  - mepc     (0x341): Machine Exception Program Counter (salva o endereço de retorno).
--  - mcause   (0x342): Código numérico indicando a causa da exceção/interrupção.
--  - mip      (0x344): Machine Interrupt Pending (quais interrupções estão esperando).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

------------------------------------------------------------------------------------------------------------------
-- ENTIDADE: Definição da interface do banco de CSRs
------------------------------------------------------------------------------------------------------------------

entity csr_file is

    port (

        -- =======================================================================================================
        -- Interface de Controle Global
        -- =======================================================================================================

        Clk_i           : in  std_logic;
        Reset_i         : in  std_logic;

        -- =======================================================================================================
        -- Interface de Leitura/Escrita (Instruções CSR)
        -- =======================================================================================================

        Csr_Addr_i      : in  std_logic_vector(11 downto 0); -- Endereço do CSR (12 bits)
        Csr_Write_i     : in  std_logic;                     -- Enable de Escrita (comando da FSM)
        
        -- Opcode da operação CSR (Vem do Funct3[1:0]):
        -- 01: CSRRW (Write) - Troca o valor antigo pelo novo.
        -- 10: CSRRS (Set)   - Liga os bits indicados pela máscara (OR).
        -- 11: CSRRC (Clear) - Desliga os bits indicados pela máscara (AND NOT).

        Csr_Op_i        : in  std_logic_vector(1 downto 0);
        
        Csr_WData_i     : in  std_logic_vector(31 downto 0); -- Dado de entrada (rs1 ou uimm)
        Csr_RData_o     : out std_logic_vector(31 downto 0); -- Dado de saída (valor antigo do CSR)
        Csr_Valid_o     : out std_logic;                     -- '1' se o acesso é válido (CSR existe e pode ser escrito)
        Csr_Src_Zero_i  : in  std_logic := '0';              -- '1' se o campo rs1/uimm da instrução é zero (só leitura)

        -- =======================================================================================================
        -- Interface de Trap (Hardware) - Prioridade Máxima
        -- =======================================================================================================

        Trap_Enter_i    : in  std_logic;                     -- Sinal de entrada em Trap
        Trap_Return_i   : in  std_logic;                     -- Sinal de retorno (instrução MRET)
        Trap_PC_i       : in  std_logic_vector(31 downto 0); -- PC atual (para salvar no MEPC)
        Trap_Cause_i    : in  std_logic_vector(31 downto 0); -- Causa do Trap (para salvar no MCAUSE)
        Trap_Instr_i    : in  std_logic_vector(31 downto 0) := (others => '0'); -- Valor do MTVAL: instrução (ilegal) ou endereço (acesso)
        -- =======================================================================================================
        -- Contadores
        -- =======================================================================================================
        Instret_i       : in  std_logic := '0';              -- Uma instrução foi concluída neste ciclo
        Instret_Late_i  : in  std_logic := '0';              -- Um load/store foi concluído (conta no ciclo seguinte)
        Mtime_i         : in  std_logic_vector(63 downto 0) := (others => '0'); -- mtime do CLINT (CSR time)

        -- =======================================================================================================
        -- Sinais de Interrupção Externa (Entradas Assíncronas)
        -- =======================================================================================================

        Irq_Ext_i       : in  std_logic := '0';
        Irq_Timer_i     : in  std_logic := '0';
        Irq_Soft_i      : in  std_logic := '0';
        
        -- =======================================================================================================
        -- Saídas de Status para o Processador
        -- =======================================================================================================

        Mtvec_o         : out std_logic_vector(31 downto 0); -- Para o PC Logic (Next PC = MTVEC)
        Mepc_o          : out std_logic_vector(31 downto 0); -- Para o PC Logic (Next PC = MEPC)
        Global_Irq_En_o : out std_logic;                     -- Para a FSM/Control (mstatus.MIE)
        Mie_o           : out std_logic_vector(31 downto 0); -- Para a FSM (Interrupt Enable Mask)
        Mip_o           : out std_logic_vector(31 downto 0)  -- Para a FSM (Interrupt Pending)

        -- =======================================================================================================

    );

end entity;

------------------------------------------------------------------------------------------------------------------
-- ARQUITETURA: Implementação comportamental
------------------------------------------------------------------------------------------------------------------

architecture rtl of csr_file is

    -- Endereços dos CSRs (Padrão RISC-V Privileged) -------------------------------------------------------------

    constant c_ADDR_MSTATUS : std_logic_vector(11 downto 0) := x"300";
    constant c_ADDR_MIE     : std_logic_vector(11 downto 0) := x"304";
    constant c_ADDR_MTVEC   : std_logic_vector(11 downto 0) := x"305";
    constant c_ADDR_MEPC    : std_logic_vector(11 downto 0) := x"341";
    constant c_ADDR_MCAUSE  : std_logic_vector(11 downto 0) := x"342";
    constant c_ADDR_MIP     : std_logic_vector(11 downto 0) := x"344";
    constant c_ADDR_MISA     : std_logic_vector(11 downto 0) := x"301";
    constant c_ADDR_MSCRATCH : std_logic_vector(11 downto 0) := x"340";
    constant c_ADDR_MTVAL    : std_logic_vector(11 downto 0) := x"343";
    constant c_ADDR_MVENDOR  : std_logic_vector(11 downto 0) := x"F11";
    constant c_ADDR_MARCHID  : std_logic_vector(11 downto 0) := x"F12";
    constant c_ADDR_MIMPID   : std_logic_vector(11 downto 0) := x"F13";
    constant c_ADDR_MHARTID  : std_logic_vector(11 downto 0) := x"F14";
    constant c_ADDR_MCYCLE   : std_logic_vector(11 downto 0) := x"B00";
    constant c_ADDR_MINSTRET : std_logic_vector(11 downto 0) := x"B02";
    constant c_ADDR_MCYCLEH  : std_logic_vector(11 downto 0) := x"B80";
    constant c_ADDR_MINSTRETH: std_logic_vector(11 downto 0) := x"B82";
    constant c_ADDR_CYCLE    : std_logic_vector(11 downto 0) := x"C00";
    constant c_ADDR_TIME     : std_logic_vector(11 downto 0) := x"C01";
    constant c_ADDR_INSTRET  : std_logic_vector(11 downto 0) := x"C02";
    constant c_ADDR_CYCLEH   : std_logic_vector(11 downto 0) := x"C80";
    constant c_ADDR_TIMEH    : std_logic_vector(11 downto 0) := x"C81";
    constant c_ADDR_INSTRETH : std_logic_vector(11 downto 0) := x"C82";

    -- misa: MXL = 1 (32 bits), extensões I (bit 8) e M (bit 12)
    constant c_MISA : std_logic_vector(31 downto 0) := x"40001100";

    -- Causa da instrução ilegal (o MTVAL recebe a instrução)
    constant c_CAUSE_ILLEGAL : std_logic_vector(31 downto 0) := x"00000002";
    constant c_CAUSE_FETCH_FAULT : std_logic_vector(31 downto 0) := x"00000001";   -- Instruction access fault
    constant c_CAUSE_LOAD_FAULT  : std_logic_vector(31 downto 0) := x"00000005";   -- Load access fault
    constant c_CAUSE_STORE_FAULT : std_logic_vector(31 downto 0) := x"00000007";   -- Store access fault

    -- Índices de Bits importantes no mstatus --------------------------------------------------------------------

    constant c_MIE_BIT  : integer := 3; -- Machine Interrupt Enable (1=Habilitado)
    constant c_MPIE_BIT : integer := 7; -- Machine Previous Interrupt Enable (Backup ao entrar em trap)

    -- Registradores Físicos -------------------------------------------------------------------------------------

    signal r_mtvec   : std_logic_vector(31 downto 0);
    signal r_mepc    : std_logic_vector(31 downto 0);
    signal r_mcause  : std_logic_vector(31 downto 0);
    signal r_mie     : std_logic_vector(31 downto 0);
    signal r_mstatus : std_logic_vector(31 downto 0);
    signal r_mscratch  : std_logic_vector(31 downto 0);
    signal r_mtval     : std_logic_vector(31 downto 0);
    signal r_mcycle    : unsigned(63 downto 0);
    signal r_minstret  : unsigned(63 downto 0);
    signal r_ret_late  : std_logic := '0';                   -- Load/store concluído no ciclo anterior, ainda não somado
    signal s_minstret  : unsigned(63 downto 0);              -- Valor visível do minstret (com o pendente)
    signal s_exists    : std_logic;                       -- O endereço corresponde a um CSR implementado
    signal s_wr_intent : std_logic;                       -- A instrução pretende escrever no CSR

    -- Sinais combinacionais -------------------------------------------------------------------------------------

    signal s_mip_comb : std_logic_vector(31 downto 0); -- Vetor MIP construído dinamicamente

    -- Sinais auxiliares para a lógica Read-Modify-Write (RMW) ---------------------------------------------------

    signal s_write_val   : std_logic_vector(31 downto 0); -- Valor final a ser escrito
    signal s_curr_val    : std_logic_vector(31 downto 0); -- Valor lido atualmente
    signal s_we_internal : std_logic;                     -- Write Enable interno (após validação)

    --------------------------------------------------------------------------------------------------------------

begin

    -- ===========================================================================================================
    -- 1. Construção do Vetor MIP (Machine Interrupt Pending)
    -- ===========================================================================================================
    -- O registrador MIP reflete o estado das linhas de interrupção em tempo real.
    -- Bits definidos pela spec RISC-V:
    -- Bit 11: MEIP (Machine External Interrupt)
    -- Bit  7: MTIP (Machine Timer Interrupt)
    -- Bit  3: MSIP (Machine Software Interrupt)

    s_mip_comb <= (
        11 => Irq_Ext_i, 
        7  => Irq_Timer_i, 
        3  => Irq_Soft_i, 
        others => '0'
    );

    -- ===========================================================================================================
    -- 2. Processo de Leitura Assíncrona (Read Logic)
    -- ===========================================================================================================
    -- Este processo seleciona qual registrador está sendo lido com base no endereço.
    -- O valor lido (s_curr_val) é usado tanto para a saída (Csr_RData_o) quanto para
    -- calcular o novo valor nas operações de bitwise (Set/Clear).

    s_minstret <= r_minstret + 1 when r_ret_late = '1' else r_minstret;

    process(Csr_Addr_i, r_mtvec, r_mepc, r_mcause, r_mie, r_mstatus, s_mip_comb, r_mscratch, r_mtval,
            r_mcycle, s_minstret, Mtime_i)
    begin
        s_exists <= '1'; -- Default: existe
        case Csr_Addr_i is
            when c_ADDR_MTVEC   => s_curr_val <= r_mtvec;
            when c_ADDR_MEPC    => s_curr_val <= r_mepc;
            when c_ADDR_MCAUSE  => s_curr_val <= r_mcause;
            when c_ADDR_MIE     => s_curr_val <= r_mie;
            when c_ADDR_MSTATUS => s_curr_val <= r_mstatus;
            when c_ADDR_MIP     => s_curr_val <= s_mip_comb; -- MIP é Read-Only (Hardware driven)
            when c_ADDR_MSCRATCH=> s_curr_val <= r_mscratch;
            when c_ADDR_MTVAL   => s_curr_val <= r_mtval;
            when c_ADDR_MISA    => s_curr_val <= c_MISA;
            when c_ADDR_MVENDOR | c_ADDR_MARCHID | c_ADDR_MIMPID | c_ADDR_MHARTID =>
                                   s_curr_val <= (others => '0');   -- Um núcleo (hart 0), sem identificação
            when c_ADDR_MCYCLE   | c_ADDR_CYCLE    => s_curr_val <= std_logic_vector(r_mcycle(31 downto 0));
            when c_ADDR_MCYCLEH  | c_ADDR_CYCLEH   => s_curr_val <= std_logic_vector(r_mcycle(63 downto 32));
            when c_ADDR_MINSTRET | c_ADDR_INSTRET  => s_curr_val <= std_logic_vector(s_minstret(31 downto 0));
            when c_ADDR_MINSTRETH| c_ADDR_INSTRETH => s_curr_val <= std_logic_vector(s_minstret(63 downto 32));
            when c_ADDR_TIME    => s_curr_val <= Mtime_i(31 downto 0);
            when c_ADDR_TIMEH   => s_curr_val <= Mtime_i(63 downto 32);
            when others =>
                s_curr_val <= (others => '0');
                s_exists   <= '0'; -- Endereço inválido gera exceção na FSM
        end case;
    end process;

    -- Intenção de escrita (pela codificação, não pelo valor): CSRRW/CSRRWI sempre escrevem; CSRRS/CSRRC e as
    -- versões imediatas só escrevem quando o campo rs1/uimm não é zero.
    s_wr_intent <= '1' when Csr_Op_i = "01" or (Csr_Op_i(1) = '1' and Csr_Src_Zero_i = '0') else '0';

    -- Acesso válido: o CSR existe e, se for somente leitura (bits [11:10] = "11"), não há tentativa de escrita
    Csr_Valid_o <= '0' when s_exists = '0' or (Csr_Addr_i(11 downto 10) = "11" and s_wr_intent = '1') else '1';
    
    Csr_RData_o <= s_curr_val;

    -- ===========================================================================================================
    -- 3. Lógica Combinacional de Read-Modify-Write (Atomicidade)
    -- ===========================================================================================================
    -- Aqui calculamos o "Próximo Valor" (s_write_val) dependendo da operação (Funct3).
    -- Isso garante atomicidade: lemos o valor atual, modificamos e preparamos a escrita no mesmo ciclo.

    process(s_curr_val, Csr_WData_i, Csr_Op_i, Csr_Write_i)
    begin
        s_we_internal <= '0';
        s_write_val   <= s_curr_val; -- Default: Se nada acontecer, mantém o valor.

        if Csr_Write_i = '1' then
            case Csr_Op_i is
                
                -- CSRRW (Read / Write): Escreve o novo valor diretamente.
                -- Equivalente a: CSR = rs1
                when "01" => 
                    s_write_val   <= Csr_WData_i;
                    s_we_internal <= '1';
                
                -- CSRRS (Read / Set Bit): Liga os bits onde a máscara (rs1) é '1'.
                -- Equivalente a: CSR = CSR OR rs1
                when "10" => 
                    s_write_val   <= s_curr_val OR Csr_WData_i;
                    
                    -- Proteção RISC-V: Se rs1=0, a instrução serve apenas para LEITURA.
                    -- Não devemos gerar pulso de escrita para evitar efeitos colaterais.
                    if unsigned(Csr_WData_i) /= 0 then
                        s_we_internal <= '1';
                    end if;

                -- CSRRC (Read / Clear Bit): Desliga os bits onde a máscara (rs1) é '1'.
                -- Equivalente a: CSR = CSR AND (NOT rs1)
                when "11" => 
                    s_write_val   <= s_curr_val AND (NOT Csr_WData_i);
                    
                    -- Proteção RISC-V: Se rs1=0, não escreve.
                    if unsigned(Csr_WData_i) /= 0 then
                        s_we_internal <= '1';
                    end if;
                    
                when others => null;
            end case;
        end if;
    end process;

    -- ===========================================================================================================
    -- 4. Processo Principal de Escrita (Síncrono)
    -- ===========================================================================================================
    -- Gerencia as atualizações dos registradores com base em prioridades:
    -- 1. Reset (Highest)
    -- 2. Trap Entry (Hardware Exception/IRQ)
    -- 3. Trap Return (MRET)
    -- 4. CSR Instruction (Software Write)

    process(Clk_i, Reset_i)
    begin
        if rising_edge(Clk_i) then
            if Reset_i = '1' then
                r_mtvec   <= (others => '0'); 
                r_mepc    <= (others => '0'); 
                r_mcause  <= (others => '0'); 
                r_mie     <= (others => '0');
                
                -- mstatus Reset: 
                -- MIE=0 (Interrupções desabilitadas), MPIE=1, MPP=11 (Machine Mode)
                r_mstatus <= (others => '0'); 
                r_mstatus(c_MPIE_BIT) <= '1'; 
                r_mstatus(12 downto 11) <= "11";
                r_mscratch <= (others => '0');
                r_mtval    <= (others => '0');
                r_mcycle   <= (others => '0');
                r_minstret <= (others => '0');
                r_ret_late <= '0';
            else
                -- -----------------------------------------------------------
                -- Contadores (uma escrita de software no mesmo ciclo prevalece: ver o case de escrita)
                -- -----------------------------------------------------------
                r_mcycle <= r_mcycle + 1;
                r_ret_late <= Instret_Late_i;
                if Instret_i = '1' and r_ret_late = '1' then
                    r_minstret <= r_minstret + 2;
                elsif Instret_i = '1' or r_ret_late = '1' then
                    r_minstret <= r_minstret + 1;
                end if;

                
                -- -----------------------------------------------------------
                -- A. TRAP ENTRY (Entrada em Exceção/Interrupção)
                -- -----------------------------------------------------------
                if Trap_Enter_i = '1' then
                    r_mepc   <= Trap_PC_i;    -- Salva PC atual
                    r_mcause <= Trap_Cause_i; -- Salva o motivo do erro
                    -- MTVAL: a instrução, na instrução ilegal; o endereço, nas exceções de acesso (busca, load
                    -- e store); zero nos demais traps
                    if Trap_Cause_i = c_CAUSE_ILLEGAL or Trap_Cause_i = c_CAUSE_FETCH_FAULT or
                       Trap_Cause_i = c_CAUSE_LOAD_FAULT or Trap_Cause_i = c_CAUSE_STORE_FAULT then
                        r_mtval <= Trap_Instr_i;
                    else
                        r_mtval <= (others => '0');
                    end if;
                    
                    -- Manipulação de Contexto (mstatus):
                    r_mstatus(c_MPIE_BIT) <= r_mstatus(c_MIE_BIT); -- Backup do Enable atual
                    r_mstatus(c_MIE_BIT)  <= '0';                  -- Desabilita interrupções globalmente
                
                -- -----------------------------------------------------------
                -- B. TRAP RETURN (Instrução MRET)
                -- -----------------------------------------------------------
                elsif Trap_Return_i = '1' then
                    -- Restaura Contexto:
                    r_mstatus(c_MIE_BIT)  <= r_mstatus(c_MPIE_BIT); -- Restaura Enable do backup
                    r_mstatus(c_MPIE_BIT) <= '1';                   -- Define backup como 1 (padrão)
                
                -- -----------------------------------------------------------
                -- C. ESCRITA DE SOFTWARE (Instruções CSRRW/RS/RC)
                -- -----------------------------------------------------------
                elsif s_we_internal = '1' then
                    case Csr_Addr_i is
                        when c_ADDR_MTVEC   => 
                            r_mtvec(31 downto 2) <= s_write_val(31 downto 2); 
                            r_mtvec(1 downto 0)  <= "00"; -- Hardwired: Direct Mode Only
                        
                        when c_ADDR_MEPC    => r_mepc    <= s_write_val;
                        when c_ADDR_MCAUSE  => r_mcause  <= s_write_val;
                        when c_ADDR_MIE     => r_mie     <= s_write_val;
                        
                        when c_ADDR_MSTATUS => 
                            -- Apenas bits específicos são writable
                            r_mstatus(c_MIE_BIT)  <= s_write_val(c_MIE_BIT);
                            r_mstatus(c_MPIE_BIT) <= s_write_val(c_MPIE_BIT);
                            -- MPP é mantido em "11" (Machine Mode Only)
                        when c_ADDR_MSCRATCH  => r_mscratch <= s_write_val;
                        when c_ADDR_MTVAL     => r_mtval    <= s_write_val;
                        when c_ADDR_MCYCLE    => r_mcycle(31 downto 0)    <= unsigned(s_write_val);
                        when c_ADDR_MCYCLEH   => r_mcycle(63 downto 32)   <= unsigned(s_write_val);
                        when c_ADDR_MINSTRET  => r_minstret(31 downto 0)  <= unsigned(s_write_val);
                        when c_ADDR_MINSTRETH => r_minstret(63 downto 32) <= unsigned(s_write_val);
                        -- misa (WARL) e os somente leitura: escrita ignorada
                        when others => null;
                    end case;
                end if;

            end if;
        end if;
    end process;

    -- ===========================================================================================================
    -- 5. Conexão das Saídas
    -- ===========================================================================================================

    Mtvec_o         <= r_mtvec;
    Mepc_o          <= r_mepc;
    Global_Irq_En_o <= r_mstatus(c_MIE_BIT); -- Bit MIE controla interrupções globais no Datapath
    Mie_o           <= r_mie;
    Mip_o           <= s_mip_comb;

end architecture; -- rtl 

------------------------------------------------------------------------------------------------------------------