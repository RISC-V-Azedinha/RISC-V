------------------------------------------------------------------------------------------------------------------
--
-- File: processor_top.vhd
--
--  ██████╗ ██╗██████╗ ███████╗██╗     ██╗███╗   ██╗███████╗
--  ██╔══██╗██║██╔══██╗██╔════╝██║     ██║████╗  ██║██╔════╝
--  ██████╔╝██║██████╔╝█████╗  ██║     ██║██╔██╗ ██║█████╗
--  ██╔═══╝ ██║██╔═══╝ ██╔══╝  ██║     ██║██║╚██╗██║██╔══╝
--  ██║     ██║██║     ███████╗███████╗██║██║ ╚████║███████╗
--  ╚═╝     ╚═╝╚═╝     ╚══════╝╚══════╝╚═╝╚═╝  ╚═══╝╚══════╝
--
-- Descrição : Núcleo RV32IM_Zicsr em pipeline de cinco estágios (IF, ID, EX, MEM, WB), com a mesma interface
--             do multiciclo (mais dbg_pc_o e dbg_bkp_i, para os breakpoints do depurador).
--
--             Busca      Um pedido por ciclo na porta de instruções, com a resposta no ciclo seguinte (a BRAM e a
--                        Boot ROM no modo em pipeline). Uma fila de duas entradas guarda as respostas que chegam
--                        com o ID parado, e o pedido só depende de registradores.
--             Hazards    Encaminhamento EX/MEM -> EX e MEM/WB -> EX; o banco escreve antes de ler; uma bolha no
--                        load-use e no CSR-use. Previsão "não tomado": JAL redireciona em ID (1 ciclo), desvios
--                        tomados e JALR em EX (2 ciclos), traps, MRET e FENCE.I em MEM (3 ciclos).
--             Commit     MEM é o ponto de commit: exceções anotadas nos estágios anteriores, interrupções, CSRs,
--                        MRET, WFI e o pedido de parada do depurador são tratados ali, em ordem.
--             Depurador  O pedido de parada (dbg_wake_i) faz a instrução que chega a MEM não executar: o PC recebe
--                        o endereço dela, o pipeline é descartado e, quando a instrução em WB termina, o núcleo
--                        está vazio (is_fetch_stage_o = 1), no mesmo estado em que o multiciclo para na busca. Ao
--                        sair da parada, a primeira instrução que chega a MEM sempre executa (passo a passo e
--                        retomada a partir de um breakpoint).
--
--             Ver docs/processador/pipeline.md.
--
-- Autor     : [André Maiolini]
-- Data      : [29/12/2026]
--
-------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.riscv_isa_pkg.all;
use work.riscv_uarch_pkg.all;

entity processor_top is
  port (
    CLK_i               : in  std_logic;
    Reset_i             : in  std_logic;
    dbg_boot_addr_i     : in  std_logic_vector(31 downto 0);
    dbg_reg_clr_i       : in  std_logic;
    -- Instruções: um pedido por ciclo (vld), resposta (rdy, dado, erro) no ciclo seguinte
    IMem_addr_o         : out std_logic_vector(31 downto 0);
    IMem_data_i         : in  std_logic_vector(31 downto 0);
    IMem_rdy_i          : in  std_logic;
    IMem_err_i          : in  std_logic := '0';
    IMem_vld_o          : out std_logic;
    -- Dados: o pedido fica estável até rdy
    DMem_addr_o         : out std_logic_vector(31 downto 0);
    DMem_data_o         : out std_logic_vector(31 downto 0);
    DMem_data_i         : in  std_logic_vector(31 downto 0);
    DMem_we_o           : out std_logic_vector( 3 downto 0);
    DMem_rdy_i          : in  std_logic;
    DMem_err_i          : in  std_logic := '0';
    DMem_vld_o          : out std_logic;
    -- Interrupções
    Irq_External_i      : in  std_logic;
    Irq_Timer_i         : in  std_logic;
    Irq_Software_i      : in  std_logic;
    Mtime_i             : in  std_logic_vector(63 downto 0) := (others => '0');
    -- Depurador
    soc_en_i            : in  std_logic;                          -- 0 congela o núcleo (só com ele parado)
    is_fetch_stage_o    : out std_logic;                          -- Núcleo parado e vazio
    dbg_wake_i          : in  std_logic := '0';                   -- Pedido de parada (e acorda o WFI)
    dbg_pc_o            : out std_logic_vector(31 downto 0);      -- PC da instrução em EX (breakpoints)
    dbg_bkp_i           : in  std_logic := '0';                   -- Breakpoint em dbg_pc_o: para em MEM
    debug_reg_addr_i    : in  std_logic_vector( 4 downto 0);
    debug_reg_data_o    : out std_logic_vector(31 downto 0);
    debug_wdata_i       : in  std_logic_vector(31 downto 0) := (others => '0');
    debug_reg_we_i      : in  std_logic := '0';
    debug_pc_we_i       : in  std_logic := '0';
    debug_csr_sel_i     : in  std_logic := '0';
    debug_csr_addr_i    : in  std_logic_vector(11 downto 0) := (others => '0');
    debug_csr_data_o    : out std_logic_vector(31 downto 0);
    dbg_ebreak_en_i     : in  std_logic := '0';
    dbg_ebreak_o        : out std_logic
  );
end processor_top;

architecture rtl of processor_top is

    -- === Busca ==================================================================================================
    type t_fq is record                                     -- Entrada da fila de instruções buscadas
        valid : std_logic;
        pc    : std_logic_vector(31 downto 0);
        instr : std_logic_vector(31 downto 0);
        fault : std_logic;                                  -- Busca com erro (instruction access fault)
    end record;
    constant C_FQ_EMPTY : t_fq := (valid => '0', pc => (others => '0'), instr => (others => '0'), fault => '0');

    signal r_pc       : std_logic_vector(31 downto 0) := (others => '0');   -- Próximo endereço a buscar
    signal r_pend     : std_logic := '0';                                   -- Pedido do ciclo anterior em voo
    signal r_pend_pc  : std_logic_vector(31 downto 0) := (others => '0');
    -- Fila circular de 2 entradas. Os dados só são escritos pela resposta da memória (habilitação cedo, sem
    -- depender do stall); a decisão tardia de ID mexe só nos ponteiros e na contagem.
    type t_fq_arr is array (0 to 1) of t_fq;
    signal r_fq       : t_fq_arr := (others => C_FQ_EMPTY);
    signal r_fq_wr    : natural range 0 to 1 := 0;                          -- Próxima entrada livre
    signal r_fq_rd    : natural range 0 to 1 := 0;                          -- Cabeça
    signal r_fq_n     : natural range 0 to 2 := 0;                          -- Entradas ocupadas
    signal s_head     : t_fq;
    signal s_resp     : t_fq;                                               -- Resposta que chega neste ciclo
    signal s_issue    : std_logic;
    signal s_lost     : std_logic;                                          -- Pedido em voo sem resposta

    -- === ID =====================================================================================================
    signal s_d        : t_fq;                                               -- Instrução em ID
    signal s_d_ctrl   : t_ctrl;
    signal s_d_exc    : std_logic;
    signal s_d_cause  : std_logic_vector(3 downto 0);
    signal s_d_imm    : std_logic_vector(31 downto 0);
    signal s_d_target : std_logic_vector(31 downto 0);
    signal s_d_timm   : std_logic_vector(31 downto 0);
    signal s_d_pc4    : std_logic_vector(31 downto 0);
    signal s_d_bt     : std_logic;                                          -- Desvio para trás: previsto tomado
    signal s_e_ld     : std_logic;
    signal s_d_jal    : std_logic;                                          -- JAL, pelo opcode                                          -- Load ou CSR em EX (só registradores)
    signal s_d_rd1, s_d_rd2 : std_logic;                                    -- Lê rs1 / rs2 (pelo opcode, conservador)                      -- Imediato J (JAL) ou B (desvios)
    signal s_d_rs1v   : std_logic_vector(31 downto 0);
    signal s_d_rs2v   : std_logic_vector(31 downto 0);
    signal s_load_use : std_logic;

    -- === EX =====================================================================================================
    signal r_idex     : t_idex;
    signal s_fwd_a    : std_logic_vector(31 downto 0);                      -- rs1 já encaminhado
    signal s_fwd_b    : std_logic_vector(31 downto 0);                      -- rs2 já encaminhado
    signal s_fwd_sel_a, s_fwd_sel_b : std_logic_vector(1 downto 0);         -- Calculados em ID: 10 EX/MEM, 01 MEM/WB
    signal r_fwd_a, r_fwd_b         : std_logic_vector(1 downto 0) := "00";
    -- Cópia de r_exmem.result só para o encaminhamento EX/MEM -> EX: o original vai também ao endereço da
    -- memória, ao dado de escrita e a WB, e o fanout alto atrasava o caminho até o comparador dos desvios
    signal r_ex_fwd   : std_logic_vector(31 downto 0) := (others => '0');
    attribute dont_touch : string;
    attribute dont_touch of r_ex_fwd : signal is "true";
    signal s_alu_a    : std_logic_vector(31 downto 0);
    signal s_alu_b    : std_logic_vector(31 downto 0);
    signal s_alu_ctl  : std_logic_vector(3 downto 0);
    signal s_alu_res  : std_logic_vector(31 downto 0);
    signal s_alu_zero : std_logic;
    signal s_e_taken  : std_logic;                                          -- Desvio tomado ou JALR
    signal s_e_target : std_logic_vector(31 downto 0);
    signal s_jalr_sum : std_logic_vector(31 downto 0);                      -- rs1 + imm do JALR
    signal s_e_result : std_logic_vector(31 downto 0);
    signal s_md_req   : std_logic;
    signal s_md_start : std_logic;
    signal s_md_done  : std_logic;
    signal s_md_ready : std_logic;
    signal s_md_rst   : std_logic;
    signal s_md_res   : std_logic_vector(31 downto 0);
    signal r_md_ack   : std_logic := '0';                                   -- Resultado da unidade M já usado
    signal r_md_flush : std_logic := '0';                                   -- EX foi descartado no ciclo anterior

    -- === MEM ====================================================================================================
    signal r_exmem      : t_exmem;
    signal r_m_started  : std_logic := '0';                                 -- A instrução já está em MEM há 1+ ciclo
    signal s_m_first    : std_logic;
    signal s_irq_any    : std_logic;                                        -- Interrupção pendente e habilitada em mie
    signal s_take_irq   : std_logic;
    signal s_halt_now   : std_logic;
    signal s_irq_now    : std_logic;
    signal s_m_exc      : std_logic;                                        -- Exceção da instrução em MEM
    signal s_m_cause    : std_logic_vector(3 downto 0);
    signal s_access     : std_logic;                                        -- Load ou store em andamento
    signal s_acc_fault  : std_logic;
    signal s_acc_err    : std_logic;                                        -- Acesso terminou com erro neste ciclo
    signal r_m_fault    : std_logic := '0';                                 -- Falha de acesso registrada
    signal s_trap       : std_logic;
    signal s_trap_cause : std_logic_vector(31 downto 0);
    signal s_trap_val   : std_logic_vector(31 downto 0);
    signal s_commit     : std_logic;
    signal s_load_data  : std_logic_vector(31 downto 0);
    signal s_csr_rdata  : std_logic_vector(31 downto 0);
    signal s_csr_valid  : std_logic;
    signal s_csr_addr   : std_logic_vector(11 downto 0);
    signal s_mtvec      : std_logic_vector(31 downto 0);
    signal s_mepc       : std_logic_vector(31 downto 0);
    signal s_mie_global : std_logic;
    signal s_mie        : std_logic_vector(31 downto 0);
    signal s_mip        : std_logic_vector(31 downto 0);
    signal s_m_pc4      : std_logic_vector(31 downto 0);
    signal s_mem_we     : std_logic;
    signal s_csr_we     : std_logic;
    signal s_csr_src0   : std_logic;
    signal s_trap_enter : std_logic;
    signal s_trap_ret   : std_logic;
    signal s_instret    : std_logic;

    -- === WB =====================================================================================================
    signal r_memwb    : t_memwb;
    signal s_reg_we   : std_logic;
    signal s_reg_wa   : std_logic_vector(4 downto 0);
    signal s_reg_wd   : std_logic_vector(31 downto 0);

    -- === Controle do pipeline ===================================================================================
    signal s_run      : std_logic;                                          -- soc_en_i
    signal s_stall_m  : std_logic;
    signal s_stall_w  : std_logic;                                          -- WFI esperando em MEM
    signal s_commit_x : std_logic;                                          -- Commit sem acesso à memória
    signal s_ret_mem  : std_logic;                                          -- Load/store concluído (instret atrasado)
    signal s_stall_e  : std_logic;
    signal s_stall_d  : std_logic;
    signal s_m_redir  : std_logic;                                          -- Trap, MRET, FENCE.I ou parada
    signal s_m_target : std_logic_vector(31 downto 0);
    -- O desvio de MEM carrega o PC um ciclo depois (o descarte é no mesmo ciclo): trap, MRET, FENCE.I e parada
    -- são raros, e a decisão deles não chega mais ao PC no mesmo ciclo
    signal r_m_redir  : std_logic := '0';
    signal r_m_target : std_logic_vector(31 downto 0) := (others => '0');
    signal s_e_redir  : std_logic;
    signal s_d_redir  : std_logic;
    signal s_kill_f   : std_logic;                                          -- Descarta a fila e o pedido em voo

    -- === Parada do depurador ====================================================================================
    signal r_halted   : std_logic := '1';                                   -- Núcleo parado e vazio
    signal r_frozen   : std_logic := '1';                                   -- Já foi congelado (soc_en_i = 0) parado
    signal r_allow    : std_logic := '0';                                   -- A próxima instrução em MEM executa
    signal r_wake_q   : std_logic := '0';                                   -- dbg_wake_i do ciclo anterior
    signal r_ebk_halt : std_logic := '0';                                   -- EBREAK do depurador: para a seguinte
    signal r_irq_q    : std_logic := '0';                                   -- Interrupção a tomar (registrada)
    signal r_irq_hold : std_logic_vector(1 downto 0) := "00";              -- Ciclos sem interrupção após CSR/load/store
    signal r_irq_cause: std_logic_vector(3 downto 0) := x"0";              -- Causa dela: 11, 3 ou 7

    function rd_of(i : std_logic_vector(31 downto 0)) return std_logic_vector is
    begin
        return i(11 downto 7);
    end function;

begin

    s_run <= soc_en_i;

    -- ============================================================================================================
    -- IF: busca
    -- ============================================================================================================

    s_resp.valid <= r_pend and IMem_rdy_i;
    s_resp.pc    <= r_pend_pc;
    s_resp.instr <= IMem_data_i;
    s_resp.fault <= IMem_err_i;

    -- Um pedido novo só se a fila tiver lugar para ele e para o que já está em voo (só registradores no caminho)
    process(s_run, r_halted, r_m_redir, r_fq_n, r_pend)
        variable v_n : integer range 0 to 3;
    begin
        v_n := r_fq_n;
        if r_pend = '1'     then v_n := v_n + 1; end if;
        if s_run = '1' and r_halted = '0' and r_m_redir = '0' and v_n < 2 then
            s_issue <= '1';
        else
            s_issue <= '0';
        end if;
    end process;

    IMem_addr_o <= r_pc;
    IMem_vld_o  <= s_issue;

    -- A instrução em ID: a cabeça da fila ou, com a fila vazia, a resposta que chega
    s_head.valid <= '1';
    s_head.pc    <= r_fq(r_fq_rd).pc;
    s_head.instr <= r_fq(r_fq_rd).instr;
    s_head.fault <= r_fq(r_fq_rd).fault;
    s_d <= s_head when r_fq_n /= 0 else s_resp;

    s_kill_f <= s_m_redir or s_e_redir or s_d_redir;

    -- A BRAM e a Boot ROM sempre respondem no ciclo seguinte; se um pedido ficar sem resposta, ele é refeito
    -- (e o pedido deste ciclo, mais novo, é ignorado)
    s_lost <= r_pend and not IMem_rdy_i;

    process(CLK_i)
        variable v_take, v_push, v_pop : boolean;
        variable v_wr : natural range 0 to 1;
    begin
        if rising_edge(CLK_i) then
            if Reset_i = '1' then
                r_pc      <= dbg_boot_addr_i;
                r_pend    <= '0';
                r_m_redir <= '0';
                r_fq_n    <= 0;
                r_fq_wr   <= 0;
                r_fq_rd   <= 0;
            else
                r_m_redir  <= s_run and s_m_redir;
                r_m_target <= s_m_target;

                if debug_pc_we_i = '1' then
                    r_pc <= debug_wdata_i;                          -- Depurador, com o núcleo parado
                elsif r_m_redir = '1' then
                    r_pc <= r_m_target;                             -- Desvio de MEM do ciclo anterior
                elsif s_run = '1' then
                    -- No ciclo do desvio de MEM o PC fica com qualquer valor: a busca é descartada e ele é
                    -- trocado no ciclo seguinte
                    if s_e_redir = '1' then
                        r_pc <= s_e_target;
                    elsif s_d_redir = '1' then
                        r_pc <= s_d_target;
                    elsif s_lost = '1' then
                        r_pc <= r_pend_pc;
                    elsif s_issue = '1' then
                        r_pc <= std_logic_vector(unsigned(r_pc) + 4);
                    end if;
                end if;

                if s_run = '1' then
                    r_pend    <= s_issue and not s_kill_f and not s_lost;
                    r_pend_pc <= r_pc;

                    -- ID passa a instrução para EX; com a fila vazia, a resposta que chega vai direto e não entra nela
                    v_take := s_d.valid = '1' and s_stall_d = '0';
                    v_pop  := r_fq_n /= 0 and v_take;
                    v_push := s_resp.valid = '1' and not (r_fq_n = 0 and v_take);

                    -- A resposta sempre é escrita na entrada livre: se não for guardada, o ponteiro não anda e ela
                    -- não vale nada. (Com as duas entradas ocupadas não há pedido em voo, então não há resposta.)
                    if s_resp.valid = '1' then
                        r_fq(r_fq_wr) <= s_resp;
                    end if;

                    v_wr := r_fq_wr;
                    if v_push then v_wr := 1 - r_fq_wr; end if;
                    r_fq_wr <= v_wr;
                    if v_pop then r_fq_rd <= 1 - r_fq_rd; end if;
                    if v_push and not v_pop then
                        r_fq_n <= r_fq_n + 1;
                    elsif v_pop and not v_push then
                        r_fq_n <= r_fq_n - 1;
                    end if;

                    -- Descarte (desvio, salto ou trap): a fila fica vazia, com a cabeça na próxima entrada livre
                    if s_kill_f = '1' then
                        r_fq_n  <= 0;
                        r_fq_rd <= v_wr;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- ============================================================================================================
    -- ID: decodificação, banco de registradores e detecção de hazards
    -- ============================================================================================================

    process(s_d)
        variable c      : t_ctrl;
        variable v_exc  : std_logic;
        variable v_cau  : std_logic_vector(3 downto 0);
        variable v_op   : std_logic_vector(6 downto 0);
        variable v_f3   : std_logic_vector(2 downto 0);
    begin
        c     := C_CTRL_NOP;
        v_exc := '0';
        v_cau := "0000";
        v_op  := s_d.instr(6 downto 0);
        v_f3  := s_d.instr(14 downto 12);

        case v_op is
            when c_OPCODE_R_TYPE =>
                c.reg_write := '1'; c.alu_op := "10";
                if s_d.instr(31 downto 25) = c_FUNCT7_MULDIV then c.muldiv := '1'; end if;
            when c_OPCODE_I_TYPE =>
                c.reg_write := '1'; c.alu_op := "11"; c.alu_src_b := '1';
            when c_OPCODE_LOAD =>
                c.reg_write := '1'; c.mem_read := '1'; c.alu_src_b := '1';
            when c_OPCODE_STORE =>
                c.mem_write := '1'; c.alu_src_b := '1';
            when c_OPCODE_BRANCH =>
                c.branch := '1';
            when c_OPCODE_JAL =>
                c.jal := '1'; c.reg_write := '1'; c.link := '1';
            when c_OPCODE_JALR =>
                c.jalr := '1'; c.reg_write := '1'; c.link := '1'; c.alu_src_b := '1';
            when c_OPCODE_LUI =>
                c.reg_write := '1'; c.alu_src_a := "10"; c.alu_src_b := '1';
            when c_OPCODE_AUIPC =>
                c.reg_write := '1'; c.alu_src_a := "01"; c.alu_src_b := '1';
            when c_OPCODE_FENCE =>
                if v_f3 = "001" then c.fencei := '1'; end if;       -- FENCE comum: NOP (um hart, sem caches)
            when c_OPCODE_SYSTEM =>
                if v_f3 = "000" then
                    case s_d.instr(31 downto 20) is
                        when c_FUNCT12_ECALL  => v_exc := '1'; v_cau := x"B";
                        when c_FUNCT12_EBREAK => c.ebreak := '1';   -- Trap ou parada: decidido em MEM
                        when c_FUNCT12_MRET   => c.mret := '1';
                        when c_FUNCT12_WFI    => c.wfi := '1';
                        when others           => v_exc := '1'; v_cau := x"2";
                    end case;
                else
                    -- Zicsr: o CSR é lido e escrito em MEM; a validade do endereço também é vista lá
                    c.csr := '1'; c.reg_write := '1';
                end if;
            when others =>
                v_exc := '1'; v_cau := x"2";                        -- Opcode desconhecido: instrução ilegal
        end case;

        if s_d.fault = '1' then                                     -- Falha de busca: a instrução não existe
            v_exc := '1'; v_cau := x"1";
        end if;
        if v_exc = '1' then                                         -- Instrução anotada não faz mais nada
            c := C_CTRL_NOP;
        end if;

        s_d_ctrl  <= c;
        s_d_exc   <= v_exc;
        s_d_cause <= v_cau;
    end process;

    U_IMM_GEN: entity work.imm_gen
        port map (
            Instruction_i => s_d.instr,
            Immediate_o   => s_d_imm
        );

    -- Alvo do JAL e dos desvios: o imediato J ou B sai direto dos fios da instrução (escolhido pelo bit 2 do
    -- opcode: 1 no JAL, 0 nos desvios), sem passar pelo imm_gen, que fica no caminho da memória até o PC
    s_d_timm   <= std_logic_vector(resize(signed(s_d.instr(31) & s_d.instr(19 downto 12) & s_d.instr(20) &
                                                 s_d.instr(30 downto 21) & '0'), 32))
                  when s_d.instr(2) = '1' else
                  std_logic_vector(resize(signed(s_d.instr(31) & s_d.instr(7) & s_d.instr(30 downto 25) &
                                                 s_d.instr(11 downto 8) & '0'), 32));
    s_d_target <= std_logic_vector(signed(s_d.pc) + signed(s_d_timm));

    -- O depurador escreve pela mesma porta, com o núcleo parado (sem write-back de instrução)
    s_reg_we <= (r_memwb.valid and s_run) or debug_reg_we_i;
    s_reg_wa <= debug_reg_addr_i when debug_reg_we_i = '1' else r_memwb.rd;
    s_reg_wd <= debug_wdata_i    when debug_reg_we_i = '1' else r_memwb.data;

    U_REG_FILE: entity work.reg_file
        port map (
            clk_i        => CLK_i,
            clr_i        => dbg_reg_clr_i,
            RegWrite_i   => s_reg_we,
            ReadAddr1_i  => s_d.instr(19 downto 15),
            ReadAddr2_i  => s_d.instr(24 downto 20),
            WriteAddr_i  => s_reg_wa,
            WriteData_i  => s_reg_wd,
            ReadData1_o  => s_d_rs1v,
            ReadData2_o  => s_d_rs2v,
            debug_addr_i => debug_reg_addr_i,
            debug_data_o => debug_reg_data_o
        );

    -- Load-use e CSR-use: o valor só existe no fim de MEM; a instrução dependente espera um ciclo em ID
    -- Quem lê rs1/rs2 sai direto dos bits 5..2 do opcode, sem o decodificador completo (a instrução chega da
    -- BRAM, e este é o caminho até o controle da fila de busca). É conservador: alguns casos raros (CSR com
    -- imediato, que não lê rs2) esperam um ciclo sem precisar, mas nenhum que lê fica sem esperar.
    --   rs1: todos, menos LUI/AUIPC (x101) e JAL/FENCE (x011)
    --   rs2: desvios, stores (1000), OP e SYSTEM (1100)
    s_d_rd1 <= '0' when s_d.instr(4 downto 2) = "101" or s_d.instr(4 downto 2) = "011" else '1';
    s_d_rd2 <= '1' when s_d.instr(5) = '1' and (s_d.instr(4 downto 2) = "000" or s_d.instr(4 downto 2) = "100")
               else '0';

    s_load_use <= '1' when s_d.valid = '1' and r_idex.valid = '1' and
                           (r_idex.ctrl.mem_read = '1' or r_idex.ctrl.csr = '1') and
                           rd_of(r_idex.instr) /= "00000" and
                           ((rd_of(r_idex.instr) = s_d.instr(19 downto 15) and s_d_rd1 = '1') or
                            (rd_of(r_idex.instr) = s_d.instr(24 downto 20) and s_d_rd2 = '1'))
                  else '0';

    -- Previsão estática BTFN: desvio para trás (imediato negativo, bit 31) é tomado, para a frente não. Os
    -- laços fecham com um desvio para trás, que passa a custar 1 ciclo em vez de 2. EX confirma: se errar,
    -- desvia para o outro caminho (PC + 4, guardado em r_idex.target).
    -- Com um load ou CSR em EX, o desvio para trás não é previsto: ele pode depender do load, e esperar o
    -- load-use aqui punha a comparação rd x rs no caminho da BRAM até o PC. Com dependência, o desvio espera um
    -- ciclo em ID e é previsto no seguinte (EX já tem uma bolha); sem dependência, segue como não tomado e EX
    -- corrige se for tomado.
    s_e_ld  <= r_idex.valid and (r_idex.ctrl.mem_read or r_idex.ctrl.csr);
    -- Pelo opcode cru, sem o decodificador (e sua checagem de instrução ilegal) no caminho até o PC: um desvio
    -- ilegal previsto só busca o alvo à toa, e a exceção em MEM descarta tudo
    s_d_bt  <= '1' when s_d.instr(6 downto 0) = "1100011" and s_d.instr(31) = '1' and s_e_ld = '0' else '0';
    s_d_jal <= '1' when s_d.instr(6 downto 0) = "1101111" else '0';
    s_d_pc4 <= std_logic_vector(unsigned(s_d.pc) + 4);

    -- JAL e desvio previsto tomado: o alvo não depende de registradores e é conhecido aqui
    -- JAL não lê registradores e o desvio previsto não tem load em EX: nenhum dos dois cai no load-use
    s_d_redir <= s_d.valid and (s_d_jal or s_d_bt) and not s_stall_e and not s_e_redir;   -- (o desvio de MEM tem prioridade onde importa)

    -- ============================================================================================================
    -- EX: encaminhamento, ULA, desvios e unidade M
    -- ============================================================================================================

    -- O mais recente vence (EX/MEM antes de MEM/WB); x0 nunca é encaminhado. Loads e CSRs em EX/MEM ainda não
    -- têm o valor, mas o load-use garante que nenhuma instrução dependente esteja em EX nesse caso.
    -- As comparações rd x rs são feitas em ID, quando a instrução entra em EX (a que está em EX vai para MEM e
    -- a que está em MEM vai para WB no mesmo ciclo), e os seletores chegam registrados: em EX fica só o mux.
    process(s_d, r_idex, r_exmem)
        variable v_ex_ok, v_wb_ok : boolean;
    begin
        v_ex_ok := r_idex.valid = '1' and r_idex.ctrl.reg_write = '1' and r_idex.ctrl.mem_read = '0' and
                   r_idex.ctrl.csr = '0' and rd_of(r_idex.instr) /= "00000";
        v_wb_ok := r_exmem.valid = '1' and r_exmem.ctrl.reg_write = '1' and rd_of(r_exmem.instr) /= "00000";
        s_fwd_sel_a <= "00";
        s_fwd_sel_b <= "00";
        if v_ex_ok and rd_of(r_idex.instr) = s_d.instr(19 downto 15) then
            s_fwd_sel_a <= "10";
        elsif v_wb_ok and rd_of(r_exmem.instr) = s_d.instr(19 downto 15) then
            s_fwd_sel_a <= "01";
        end if;
        if v_ex_ok and rd_of(r_idex.instr) = s_d.instr(24 downto 20) then
            s_fwd_sel_b <= "10";
        elsif v_wb_ok and rd_of(r_exmem.instr) = s_d.instr(24 downto 20) then
            s_fwd_sel_b <= "01";
        end if;
    end process;

    s_fwd_a <= r_ex_fwd       when r_fwd_a(1) = '1' else
               r_memwb.data   when r_fwd_a(0) = '1' else
               r_idex.rs1v;
    s_fwd_b <= r_ex_fwd       when r_fwd_b(1) = '1' else
               r_memwb.data   when r_fwd_b(0) = '1' else
               r_idex.rs2v;

    with r_idex.ctrl.alu_src_a select
        s_alu_a <= r_idex.pc       when "01",
                   (others => '0') when "10",
                   s_fwd_a         when others;

    s_alu_b <= r_idex.imm when r_idex.ctrl.alu_src_b = '1' else s_fwd_b;

    U_ALU_CONTROL: entity work.alu_control
        port map (
            ALUOp_i      => r_idex.ctrl.alu_op,
            Funct3_i     => r_idex.instr(14 downto 12),
            Funct7_i     => r_idex.instr(31 downto 25),
            ALUControl_o => s_alu_ctl
        );

    U_ALU: entity work.alu
        port map (
            A_i          => s_alu_a,
            B_i          => s_alu_b,
            ALUControl_i => s_alu_ctl,
            Result_o     => s_alu_res,
            Zero_o       => s_alu_zero
        );

    -- Comparador de desvios, sobre os operandos já encaminhados
    process(r_idex, s_fwd_a, s_fwd_b)
        variable v_cond : boolean;
    begin
        case r_idex.instr(14 downto 12) is
            when c_FUNCT3_BEQ  => v_cond := s_fwd_a = s_fwd_b;
            when c_FUNCT3_BNE  => v_cond := s_fwd_a /= s_fwd_b;
            when c_FUNCT3_BLT  => v_cond := signed(s_fwd_a) <  signed(s_fwd_b);
            when c_FUNCT3_BGE  => v_cond := signed(s_fwd_a) >= signed(s_fwd_b);
            when c_FUNCT3_BLTU => v_cond := unsigned(s_fwd_a) <  unsigned(s_fwd_b);
            when c_FUNCT3_BGEU => v_cond := unsigned(s_fwd_a) >= unsigned(s_fwd_b);
            when others        => v_cond := false;
        end case;
        -- Redireciona no JALR e quando a previsão do desvio errou (tomado sem previsão, ou previsto e não tomado)
        if r_idex.valid = '1' and (r_idex.ctrl.jalr = '1' or (r_idex.ctrl.branch = '1' and (v_cond xor (r_idex.pred = '1')))) then
            s_e_taken <= '1';
        else
            s_e_taken <= '0';
        end if;
    end process;

    -- JALR: rs1 + imm num somador próprio (sem passar pelos muxes de operando e pelo resto da ULA)
    s_jalr_sum <= std_logic_vector(unsigned(s_fwd_a) + unsigned(r_idex.imm));
    s_e_target <= s_jalr_sum(31 downto 1) & '0' when r_idex.ctrl.jalr = '1' else r_idex.target;

    -- Unidade M: start/done; o start cai por um ciclo entre duas operações (a unidade volta ao repouso) e a
    -- unidade é reiniciada quando a instrução em EX é descartada. O reinício vem um ciclo depois do descarte
    -- (EX fica com uma bolha por pelo menos dois ciclos depois dele), fora do caminho do rdy da memória.
    s_md_req   <= r_idex.valid and r_idex.ctrl.muldiv;
    s_md_start <= s_md_req and not r_md_ack;
    s_md_ready <= s_md_done and not r_md_ack;
    s_md_rst   <= Reset_i or r_md_flush;

    U_MULDIV: entity work.muldiv_unit
        port map (
            Clk_i    => CLK_i,
            Reset_i  => s_md_rst,
            Start_i  => s_md_start,
            Funct3_i => r_idex.instr(14 downto 12),
            A_i      => s_fwd_a,
            B_i      => s_fwd_b,
            Result_o => s_md_res,
            Done_o   => s_md_done
        );

    -- Resultado único de EX (uma fonte de encaminhamento por estágio)
    process(r_idex, s_alu_res, s_md_res, s_fwd_a)
    begin
        if r_idex.ctrl.link = '1' then
            s_e_result <= std_logic_vector(unsigned(r_idex.pc) + 4);
        elsif r_idex.ctrl.muldiv = '1' then
            s_e_result <= s_md_res;
        elsif r_idex.ctrl.csr = '1' then
            if r_idex.instr(14) = '0' then                          -- Operando do CSR: rs1 ou uimm
                s_e_result <= s_fwd_a;
            else
                s_e_result <= std_logic_vector(resize(unsigned(r_idex.instr(19 downto 15)), 32));
            end if;
        else
            s_e_result <= s_alu_res;
        end if;
    end process;

    -- Um desvio tomado redireciona a busca mesmo com EX parado (o que ele descarta é o caminho errado de
    -- qualquer jeito): assim o rdy da memória de dados não entra no caminho até o PC
    s_e_redir <= s_e_taken;                  -- O desvio de MEM tem prioridade nos registradores

    -- ============================================================================================================
    -- MEM: memória de dados, CSRs e commit
    -- ============================================================================================================

    s_m_first <= not r_m_started;

    -- Interrupções: mip & mie; a tomada também exige mstatus.MIE. Prioridade: externa, software, timer.
    s_irq_any  <= (s_mip(11) and s_mie(11)) or (s_mip(3) and s_mie(3)) or (s_mip(7) and s_mie(7));
    s_take_irq <= s_mie_global and s_irq_any;

    -- Só no primeiro ciclo em MEM, antes de um acesso começar. A parada do depurador vem antes de tudo.
    -- As duas decisões usam valores registrados (do ciclo anterior), porque também decidem o pedido à memória
    -- de dados, e o caminho vld -> barramento -> rdy -> stall é o mais longo do núcleo:
    --   r_wake_q    pedido de parada do depurador (o watchpoint chega combinacional e é registrado aqui);
    --   r_ebk_halt  EBREAK com o depurador concluído: a instrução seguinte para;
    --   r_irq_q     interrupção pendente e habilitada, desligada por dois ciclos depois do commit de um CSR, load
    --               ou store (que podem desabilitar ou limpar a interrupção).
    s_halt_now <= r_exmem.valid and s_m_first and (r_wake_q or r_ebk_halt or r_exmem.bkp) and not r_allow;
    s_irq_now  <= r_exmem.valid and s_m_first and r_irq_q and not s_halt_now;

    -- Exceções da instrução: as anotadas antes, CSR inválido e EBREAK sem o depurador
    process(r_exmem, s_csr_valid, dbg_ebreak_en_i)
    begin
        s_m_exc   <= '0';
        s_m_cause <= x"0";
        if r_exmem.exc = '1' then
            s_m_exc <= '1'; s_m_cause <= r_exmem.cause;
        elsif r_exmem.ctrl.csr = '1' and s_csr_valid = '0' then
            s_m_exc <= '1'; s_m_cause <= x"2";
        elsif r_exmem.ctrl.ebreak = '1' and dbg_ebreak_en_i = '0' then
            s_m_exc <= '1'; s_m_cause <= x"3";
        end if;
    end process;

    -- O pedido à memória só depende de registradores, da parada e da interrupção (um load/store nunca é CSR
    -- nem EBREAK, então as exceções de MEM não entram aqui): o caminho vld -> barramento -> rdy -> stall é o
    -- mais longo do núcleo
    s_access    <= r_exmem.valid and r_exmem.acc and not s_halt_now and not s_irq_now and not r_m_fault;

    -- Falha de acesso (rdy com err): a instrução fica mais um ciclo em MEM, com a falha registrada, e o trap
    -- sai de flip-flops. Assim o rdy da memória não chega à lógica de trap (CSRs e PC).
    s_acc_err   <= s_access and DMem_rdy_i and DMem_err_i;
    s_acc_fault <= r_exmem.valid and r_m_fault;

    s_trap <= s_irq_now or (r_exmem.valid and s_m_exc and not s_halt_now and not s_irq_now) or s_acc_fault;

    s_stall_w <= r_exmem.valid and r_exmem.ctrl.wfi and not s_halt_now and not s_irq_now and
                 not (s_irq_any or r_wake_q);                       -- WFI: acorda sem olhar mstatus.MIE
    s_stall_m <= (s_access and (not DMem_rdy_i or DMem_err_i)) or s_stall_w;

    s_commit <= r_exmem.valid and not s_halt_now and not s_trap and not s_stall_m;

    -- Commit de uma instrução que não acessa a memória (CSR, MRET, FENCE.I, EBREAK): o mesmo que s_commit
    -- para elas, mas sem o rdy da memória de dados, que fica fora do caminho até os CSRs e o PC
    s_commit_x <= r_exmem.valid and not r_exmem.acc and not s_halt_now and not s_trap and not s_stall_w;

    process(s_irq_now, s_acc_fault, r_irq_cause, r_exmem, s_m_cause)
    begin
        if s_irq_now = '1' then
            s_trap_cause <= x"800000" & "0000" & r_irq_cause;
        elsif s_acc_fault = '1' then
            if r_exmem.ctrl.mem_write = '1' then
                s_trap_cause <= x"00000007";
            else
                s_trap_cause <= x"00000005";
            end if;
        else
            s_trap_cause <= x"0000000" & s_m_cause;
        end if;
    end process;

    -- MTVAL: o endereço nas falhas de acesso (o PC na de busca); a instrução nos demais (o csr_file só a guarda
    -- na instrução ilegal)
    s_trap_val <= r_exmem.result when s_acc_fault = '1' else
                  r_exmem.pc     when s_m_cause = x"1" else
                  r_exmem.instr;

    s_m_pc4 <= std_logic_vector(unsigned(r_exmem.pc) + 4);

    s_m_redir  <= s_halt_now or s_trap or (s_commit_x and (r_exmem.ctrl.mret or r_exmem.ctrl.fencei));
    s_m_target <= r_exmem.pc when s_halt_now = '1' else
                  s_mtvec    when s_trap = '1'     else
                  s_mepc     when r_exmem.ctrl.mret = '1' else
                  s_m_pc4;

    s_mem_we     <= s_access and r_exmem.ctrl.mem_write;
    s_csr_we     <= s_run and s_commit_x and r_exmem.ctrl.csr;
    s_csr_src0   <= '1' when r_exmem.instr(19 downto 15) = "00000" else '0';
    s_trap_enter <= s_run and s_trap;
    s_trap_ret   <= s_run and s_commit_x and r_exmem.ctrl.mret;
    -- EBREAK do depurador não conta. Loads e stores contam um ciclo depois (o csr_file registra s_ret_mem e
    -- soma o pendente na leitura do minstret), para o rdy da memória não chegar ao contador de 64 bits.
    s_instret    <= s_run and s_commit_x and not r_exmem.ctrl.ebreak;
    s_ret_mem    <= s_run and s_access and DMem_rdy_i and not DMem_err_i;

    U_LSU: entity work.lsu
        port map (
            Addr_i      => r_exmem.result,
            WriteData_i => r_exmem.sdata,
            MemWrite_i  => s_mem_we,
            Funct3_i    => r_exmem.instr(14 downto 12),
            DMem_data_i => DMem_data_i,
            DMem_addr_o => DMem_addr_o,
            DMem_data_o => DMem_data_o,
            DMem_we_o   => DMem_we_o,
            LoadData_o  => s_load_data
        );

    DMem_vld_o <= s_access;

    -- Com o núcleo parado, o depurador lê os CSRs pela mesma porta
    s_csr_addr       <= debug_csr_addr_i when debug_csr_sel_i = '1' else r_exmem.instr(31 downto 20);
    debug_csr_data_o <= s_csr_rdata;

    U_CSR_FILE: entity work.csr_file
        port map (
            Clk_i           => CLK_i,
            Reset_i         => Reset_i,
            Csr_Addr_i      => s_csr_addr,
            Csr_Op_i        => r_exmem.instr(13 downto 12),
            Csr_Write_i     => s_csr_we,
            Csr_WData_i     => r_exmem.result,
            Csr_RData_o     => s_csr_rdata,
            Csr_Valid_o     => s_csr_valid,
            Csr_Src_Zero_i  => s_csr_src0,
            Trap_Enter_i    => s_trap_enter,
            Trap_Return_i   => s_trap_ret,
            Trap_PC_i       => r_exmem.pc,
            Trap_Cause_i    => s_trap_cause,
            Trap_Instr_i    => s_trap_val,
            Instret_i       => s_instret,
            Instret_Late_i  => s_ret_mem,
            Mtime_i         => Mtime_i,
            Irq_Ext_i       => Irq_External_i,
            Irq_Timer_i     => Irq_Timer_i,
            Irq_Soft_i      => Irq_Software_i,
            Mtvec_o         => s_mtvec,
            Mepc_o          => s_mepc,
            Global_Irq_En_o => s_mie_global,
            Mie_o           => s_mie,
            Mip_o           => s_mip
        );

    -- EBREAK com o depurador: faz o commit como NOP, e a instrução seguinte para
    dbg_ebreak_o <= s_run and s_commit_x and r_exmem.ctrl.ebreak;
    -- Breakpoints: o depurador compara o PC da instrução em EX, e o resultado segue com ela para MEM (a
    -- comparação fica fora do caminho do stall)
    dbg_pc_o     <= r_idex.pc;

    -- ============================================================================================================
    -- Controle do pipeline: um stall no estágio k congela IF..k e põe uma bolha em k+1
    -- ============================================================================================================

    s_stall_e <= s_stall_m or (s_md_req and not s_md_ready);
    s_stall_d <= s_stall_e or s_load_use;

    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            if Reset_i = '1' then
                r_idex.valid  <= '0';
                r_exmem.valid <= '0';
                r_memwb.valid <= '0';
                r_m_started   <= '0';
                r_m_fault     <= '0';
                r_md_ack      <= '0';
                r_md_flush    <= '0';
            elsif s_run = '1' then

                -- MEM/WB
                r_memwb.valid <= s_commit and r_exmem.ctrl.reg_write;
                r_memwb.rd    <= rd_of(r_exmem.instr);
                if r_exmem.ctrl.mem_read = '1' then
                    r_memwb.data <= s_load_data;
                elsif r_exmem.ctrl.csr = '1' then
                    r_memwb.data <= s_csr_rdata;
                else
                    r_memwb.data <= r_exmem.result;
                end if;

                -- EX/MEM
                if s_m_redir = '1' then
                    r_exmem.valid <= '0';
                elsif s_stall_m = '0' then
                    r_exmem.valid  <= r_idex.valid and not s_stall_e;
                    r_exmem.pc     <= r_idex.pc;
                    r_exmem.instr  <= r_idex.instr;
                    r_exmem.result <= s_e_result;
                    r_ex_fwd       <= s_e_result;
                    r_exmem.sdata  <= s_fwd_b;
                    r_exmem.ctrl   <= r_idex.ctrl;
                    r_exmem.exc    <= r_idex.exc;
                    r_exmem.cause  <= r_idex.cause;
                    r_exmem.bkp    <= dbg_bkp_i;
                    r_exmem.acc    <= (r_idex.ctrl.mem_read or r_idex.ctrl.mem_write) and not r_idex.exc;
                end if;

                if s_m_redir = '1' or s_stall_m = '0' then
                    r_m_started <= '0';
                else
                    r_m_started <= '1';
                end if;

                if s_m_redir = '1' then
                    r_m_fault <= '0';
                elsif s_acc_err = '1' then
                    r_m_fault <= '1';
                end if;

                -- ID/EX
                if s_m_redir = '1' then
                    r_idex.valid <= '0';
                elsif s_stall_e = '0' then
                    r_idex.valid  <= s_d.valid and not s_load_use and not s_e_redir;
                    r_idex.pc     <= s_d.pc;
                    r_idex.instr  <= s_d.instr;
                    if s_d_bt = '1' then
                        r_idex.target <= s_d_pc4;                   -- Previsto tomado: o outro caminho é PC + 4
                    else
                        r_idex.target <= s_d_target;
                    end if;
                    r_idex.pred   <= s_d_bt;
                    r_idex.rs1v   <= s_d_rs1v;
                    r_idex.rs2v   <= s_d_rs2v;
                    r_idex.imm    <= s_d_imm;
                    r_idex.ctrl   <= s_d_ctrl;
                    r_idex.exc    <= s_d_exc;
                    r_idex.cause  <= s_d_cause;
                    r_fwd_a       <= s_fwd_sel_a;
                    r_fwd_b       <= s_fwd_sel_b;
                else
                    -- EX parado: as fontes do encaminhamento seguem adiante (e escrevem no banco), então os
                    -- operandos já encaminhados ficam guardados no próprio ID/EX
                    r_idex.rs1v <= s_fwd_a;
                    r_idex.rs2v <= s_fwd_b;
                    r_fwd_a     <= "00";
                    r_fwd_b     <= "00";
                end if;

                r_md_ack   <= s_md_ready and not s_stall_e and not s_m_redir;
                r_md_flush <= s_m_redir;
            end if;
        end if;
    end process;

    -- ============================================================================================================
    -- Parada do depurador
    -- ============================================================================================================
    -- Parado: sem buscas, pipeline vazio, PC na próxima instrução. Sai da parada depois de ter sido congelado
    -- (soc_en_i = 0) e solto: retomada (dbg_wake_i = 0) ou passo (dbg_wake_i = 1, que para de novo na instrução
    -- seguinte). Em ambos, a primeira instrução que chega a MEM executa (r_allow).
    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            if Reset_i = '1' then
                r_halted <= '1';
                r_frozen <= '1';
                r_allow  <= '0';
            elsif r_halted = '1' then
                if soc_en_i = '0' then
                    r_frozen <= '1';
                elsif r_frozen = '1' then
                    r_halted <= '0';
                    r_frozen <= '0';
                    r_allow  <= '1';
                end if;
            elsif s_run = '1' then
                if s_halt_now = '1' then
                    r_halted <= '1';
                end if;
                if s_trap = '1' or s_commit = '1' then
                    r_allow <= '0';
                end if;
            end if;
        end if;
    end process;

    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            if Reset_i = '1' then
                r_wake_q   <= '0';
                r_ebk_halt <= '0';
                r_irq_q    <= '0';
                r_irq_hold <= "00";
            else
                r_wake_q <= dbg_wake_i;
                if s_run = '1' then
                    -- Um CSR, store ou load (o claim do PLIC) que faz o commit pode desligar a interrupção, e a
                    -- linha leva alguns ciclos para cair: dois ciclos sem tomar interrupção depois deles
                    if s_commit = '1' and (r_exmem.ctrl.csr or r_exmem.ctrl.mem_write or r_exmem.ctrl.mem_read) = '1' then
                        r_irq_hold <= "11";
                    else
                        r_irq_hold <= r_irq_hold(0) & '0';
                    end if;
                    r_irq_q <= s_take_irq and not r_irq_hold(1) and
                               not (s_commit and (r_exmem.ctrl.csr or r_exmem.ctrl.mem_write or r_exmem.ctrl.mem_read));
                    if s_mip(11) = '1' and s_mie(11) = '1' then
                        r_irq_cause <= x"B";
                    elsif s_mip(3) = '1' and s_mie(3) = '1' then
                        r_irq_cause <= x"3";
                    else
                        r_irq_cause <= x"7";
                    end if;
                    if s_commit = '1' and r_exmem.ctrl.ebreak = '1' then
                        r_ebk_halt <= '1';
                    elsif s_halt_now = '1' then
                        r_ebk_halt <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;

    is_fetch_stage_o <= r_halted;

end architecture rtl;
