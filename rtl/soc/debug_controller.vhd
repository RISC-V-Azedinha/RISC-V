------------------------------------------------------------------------------------------------------------------
-- File: debug_controller.vhd
--
-- Descrição : Controlador de depuração pela UART do console (multiplexada pelo RTS).
--
--             Com RTS = 1, a recepção vai ao depurador; a sequência CA FE BA BE congela o núcleo no próximo
--             estágio de busca e passa a aceitar comandos. Com RTS = 0, a recepção volta ao SoC: se o núcleo
--             parar sozinho (breakpoint ou EBREAK), o depurador avisa com o byte BB. A transmissão fica com o
--             SoC, menos quando o depurador vai falar (tx_sel_o), e a troca só acontece entre dois bytes do SoC.
--
--             Com o núcleo parado, o depurador lê e escreve os registradores, o PC, os CSRs (leitura) e a
--             memória. A memória é acessada pela porta de dados do núcleo, emprestada pelo soc_top enquanto
--             mem_sel_o = 1: o depurador vê o mesmo mapa da CPU (RAM, Boot ROM e periféricos).
--
--             Argumentos e respostas de vários bytes são little-endian. Comandos (com o núcleo parado):
--
--               02 RESUME                   continua
--               03 STEP                     executa uma instrução
--               04 RESET_RUN                reinicia o SoC e roda
--               05 SET_BKP a4               breakpoint 0 em a
--               06 CLR_BKP                  apaga todos os breakpoints
--               08 RESET_HALT               reinicia o SoC, parado no endereço de boot
--               09 SET_BOOT a4              endereço de boot dos próximos resets
--               0A CLR_REGS                 zera x1..x31
--               10 READ_REG                 → 33 palavras: x0..x31 e o PC
--               11 WRITE_REG i1 d4          escreve d em x[i] (i = 32: PC)                → 00
--               12 READ_CSR c2              → 4 bytes
--               13 READ_MEM a4 n2           lê n palavras a partir de a (alinhado)        → 4n bytes, status
--               14 WRITE_MEM a4 n2 s1 d4*n  escreve n palavras com a máscara de bytes s  → status
--               16 STATUS                   → motivo da parada (c_RSN_*)
--               17 SET_EBREAK e1            e = 1: EBREAK para no depurador
--               18 SET_HWBP i1 a4           breakpoint i (0 a N_BKP-1) em a
--               19 CLR_HWBP i1              apaga o breakpoint i
--               1A SET_WATCH i1 t1 a4       watchpoint i (0 a N_WATCH-1) na palavra de a; t: 1 escrita, 2 leitura
--               1B CLR_WATCH i1             apaga o watchpoint i
--
--             Um watchpoint compara a porta de dados do próprio núcleo (não os acessos do depurador): quando um
--             load/store termina na palavra vigiada, o núcleo para na busca da instrução seguinte (STATUS: 06,
--             com o índice do watchpoint nos 4 bits de cima).
--
--             O status de memória é 00 (ok) ou 01 (algum acesso terminou com erro de barramento).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity debug_controller is
    generic (
        CLK_FREQ    : integer  := 100_000_000;
        BAUD_RATE   : integer  := 115_200;
        N_BKP       : positive := 4;                -- Breakpoints de hardware
        N_WATCH     : positive := 2;                -- Watchpoints de hardware
        PIPELINE    : boolean  := false             -- Núcleo pipeline: parada no commit (ver abaixo)
    );
    port (
        clk_i            : in  std_logic;
        rst_i            : in  std_logic;
        uart_rx_i        : in  std_logic;
        uart_tx_o        : out std_logic;
        uart_rts_i       : in  std_logic;
        soc_tx_busy_i    : in  std_logic := '0';  -- A UART do SoC está no meio de um byte
        tx_sel_o         : out std_logic;         -- 1: a linha TX é do depurador (senão, do SoC)

        -- Controle do núcleo
        is_fetch_stage_i : in  std_logic;
        soc_en_o         : out std_logic;
        dbg_wake_o       : out std_logic;   -- Pede o núcleo no estágio de busca (acorda um WFI em espera)
        dbg_pc_i         : in  std_logic_vector(31 downto 0) := (others => '0'); -- Pipeline: PC em EX
        dbg_bkp_o        : out std_logic;   -- Pipeline: breakpoint em dbg_pc_i (o núcleo para nela em MEM)
        debug_rst_o      : out std_logic;
        dbg_boot_addr_o  : out std_logic_vector(31 downto 0);
        dbg_reg_clr_o    : out std_logic;
        ebreak_en_o      : out std_logic;   -- EBREAK para no depurador
        ebreak_i         : in  std_logic := '0';  -- Pulso: o núcleo executou um EBREAK (com ebreak_en_o)

        -- Porta de dados do núcleo (para os watchpoints)
        dmem_addr_i      : in  std_logic_vector(31 downto 0) := (others => '0');
        dmem_we_i        : in  std_logic_vector( 3 downto 0) := (others => '0');
        dmem_vld_i       : in  std_logic := '0';
        dmem_rdy_i       : in  std_logic := '0';

        -- Registradores, PC e CSRs (núcleo parado)
        reg_addr_o       : out std_logic_vector(4 downto 0);
        reg_data_i       : in  std_logic_vector(31 downto 0);
        pc_i             : in  std_logic_vector(31 downto 0);
        wdata_o          : out std_logic_vector(31 downto 0);
        reg_we_o         : out std_logic;
        pc_we_o          : out std_logic;
        csr_sel_o        : out std_logic;
        csr_addr_o       : out std_logic_vector(11 downto 0);
        csr_data_i       : in  std_logic_vector(31 downto 0) := (others => '0');

        -- Memória, pela porta de dados do núcleo (mesma interface: pedido estável até rdy)
        mem_sel_o        : out std_logic;
        mem_vld_o        : out std_logic;
        mem_addr_o       : out std_logic_vector(31 downto 0);
        mem_wdata_o      : out std_logic_vector(31 downto 0);
        mem_we_o         : out std_logic_vector( 3 downto 0);
        mem_rdata_i      : in  std_logic_vector(31 downto 0) := (others => '0');
        mem_rdy_i        : in  std_logic := '0';
        mem_err_i        : in  std_logic := '0'
    );
    -- A limpeza dos registradores chega aos ~1.000 flip-flops do banco do núcleo: sem duplicar o registrador que
    -- a gera, o roteamento desse único fio (9,4 ns, sem lógica) virou o caminho crítico do SoC na v2.3
    attribute max_fanout : integer;
    attribute max_fanout of dbg_reg_clr_o : signal is 64;
end entity debug_controller;

architecture rtl of debug_controller is

    constant c_BIT_PERIOD : integer := CLK_FREQ / BAUD_RATE;

    constant CMD_RESUME     : std_logic_vector(7 downto 0) := x"02";
    constant CMD_STEP       : std_logic_vector(7 downto 0) := x"03";
    constant CMD_RESET_RUN  : std_logic_vector(7 downto 0) := x"04";
    constant CMD_SET_BKP    : std_logic_vector(7 downto 0) := x"05";
    constant CMD_CLR_BKP    : std_logic_vector(7 downto 0) := x"06";
    constant CMD_RESET_HALT : std_logic_vector(7 downto 0) := x"08";
    constant CMD_SET_BOOT   : std_logic_vector(7 downto 0) := x"09";
    constant CMD_CLR_REGS   : std_logic_vector(7 downto 0) := x"0A";
    constant CMD_READ_REG   : std_logic_vector(7 downto 0) := x"10";
    constant CMD_WRITE_REG  : std_logic_vector(7 downto 0) := x"11";
    constant CMD_READ_CSR   : std_logic_vector(7 downto 0) := x"12";
    constant CMD_READ_MEM   : std_logic_vector(7 downto 0) := x"13";
    constant CMD_WRITE_MEM  : std_logic_vector(7 downto 0) := x"14";
    constant CMD_STATUS     : std_logic_vector(7 downto 0) := x"16";
    constant CMD_SET_EBREAK : std_logic_vector(7 downto 0) := x"17";
    constant CMD_SET_HWBP   : std_logic_vector(7 downto 0) := x"18";
    constant CMD_CLR_HWBP   : std_logic_vector(7 downto 0) := x"19";
    constant CMD_SET_WATCH  : std_logic_vector(7 downto 0) := x"1A";
    constant CMD_CLR_WATCH  : std_logic_vector(7 downto 0) := x"1B";

    -- Motivo da última parada (resposta do STATUS)
    constant c_RSN_NONE   : std_logic_vector(7 downto 0) := x"00";
    constant c_RSN_HALT   : std_logic_vector(7 downto 0) := x"01";   -- Pedido do depurador (sequência mágica)
    constant c_RSN_STEP   : std_logic_vector(7 downto 0) := x"02";   -- Passo concluído
    constant c_RSN_BKP    : std_logic_vector(7 downto 0) := x"03";   -- Breakpoint de hardware
    constant c_RSN_EBREAK : std_logic_vector(7 downto 0) := x"04";   -- EBREAK (o PC fica em EBREAK + 4)
    constant c_RSN_RESET  : std_logic_vector(7 downto 0) := x"05";   -- RESET_HALT
    constant c_RSN_WATCH  : std_logic_vector(3 downto 0) := x"6";    -- Watchpoint (índice nos bits 7..4)

    -- UART ----------------------------------------------------------------------------------------------------

    type t_rx_state is (RX_IDLE, RX_START, RX_DATA, RX_STOP);
    signal rx_state   : t_rx_state;
    signal rx_timer   : integer range 0 to c_BIT_PERIOD;
    signal rx_bit_idx : integer range 0 to 7;
    signal rx_shifter : std_logic_vector(7 downto 0);
    signal rx_sync    : std_logic_vector(1 downto 0);

    signal s_rx_data  : std_logic_vector(7 downto 0);
    signal s_rx_valid : std_logic;

    type t_tx_state is (TX_IDLE, TX_START, TX_DATA, TX_STOP);
    signal tx_state       : t_tx_state;
    signal tx_timer       : integer range 0 to c_BIT_PERIOD;
    signal tx_bit_idx     : integer range 0 to 7;
    signal tx_shifter     : std_logic_vector(7 downto 0);

    signal r_tx_start     : std_logic;
    signal r_tx_data      : std_logic_vector(7 downto 0);
    signal s_tx_busy      : std_logic;

    -- Comandos ------------------------------------------------------------------------------------------------

    type t_dbg_state is (
        IDLE, WAIT_FE, WAIT_BA, WAIT_BE,
        ARMED_WAIT_FETCH, DEBUG_ACTIVE, STEP_EXEC, STEP_FETCH,
        APPLY_RESET, WAIT_REG_CLR,
        ARGS,                   -- Recebe os bytes de argumento de r_cmd
        EXEC,                   -- Executa r_cmd com os argumentos
        TX_BYTES,               -- Envia r_tx_cnt bytes de r_tx_buf e vai para r_ret
        DUMP_NEXT,              -- READ_REG: próximo registrador
        CSR_WAIT, CSR_READ,     -- READ_CSR: o endereço vai ao IR do núcleo e, no ciclo seguinte, ao banco
        MEM_REQ, MEM_NEXT,      -- READ_MEM/WRITE_MEM: um acesso e o seguinte
        MEM_RX                  -- WRITE_MEM: recebe a próxima palavra
    );
    signal dbg_state : t_dbg_state;
    signal r_ret     : t_dbg_state;

    signal r_cmd     : std_logic_vector(7 downto 0);
    signal r_need    : integer range 0 to 7;                       -- Bytes de argumento que faltam
    signal r_args    : std_logic_vector(71 downto 0);              -- Argumentos: o último byte em 71..64
    signal r_tx_buf  : std_logic_vector(31 downto 0);
    signal r_tx_cnt  : integer range 0 to 4;
    signal r_rx_cnt  : integer range 0 to 3;

    signal reg_idx   : integer range 0 to 32;
    signal s_mux_reg_data : std_logic_vector(31 downto 0);

    signal r_wdata   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_reg_we  : std_logic := '0';
    signal r_pc_we   : std_logic := '0';
    signal r_csr_sel : std_logic := '0';
    signal r_csr_addr: std_logic_vector(11 downto 0) := (others => '0');

    signal r_mem_sel  : std_logic := '0';
    signal r_mem_vld  : std_logic := '0';
    signal r_mem_addr : unsigned(31 downto 0) := (others => '0');
    signal r_mem_we   : std_logic_vector(3 downto 0) := (others => '0');
    signal r_mem_strb : std_logic_vector(3 downto 0) := (others => '0');
    signal r_mem_n    : unsigned(15 downto 0) := (others => '0');
    signal r_mem_err  : std_logic := '0';

    -- Parada ---------------------------------------------------------------------------------------------------

    type t_addr_vec is array (0 to N_BKP-1) of std_logic_vector(31 downto 0);
    signal r_bkp_addr       : t_addr_vec := (others => (others => '0'));
    signal r_bkp_en         : std_logic_vector(N_BKP-1 downto 0) := (others => '0');
    signal r_boot_addr      : std_logic_vector(31 downto 0) := (others => '0');
    signal r_reset_run_flag : std_logic := '0';
    signal r_hit            : std_logic := '0';    -- Núcleo parado por breakpoint ou EBREAK
    signal r_bkp_bypass     : std_logic := '0';    -- Ignora os breakpoints na instrução em que parou
    signal s_bkp_match      : std_logic;
    signal s_bkp_mem        : std_logic := '0';    -- Pipeline: breakpoint na instrução em EX
    signal s_wake_cmd       : std_logic;
    signal r_watch_now      : std_logic := '0';    -- Pipeline: watchpoint do acesso do ciclo anterior
    signal r_pc_match       : std_logic := '0';    -- O PC do ciclo anterior bate com um breakpoint
    signal r_fetch_q        : std_logic := '0';    -- O núcleo já estava na busca no ciclo anterior
    signal r_soc_en         : std_logic := '1';
    signal r_ebreak_en      : std_logic := '0';
    signal r_reason         : std_logic_vector(7 downto 0) := c_RSN_NONE;
    signal r_alerted        : std_logic := '0';
    signal r_alert_delay    : integer range 0 to 2047 := 0;
    signal s_resume_cmd     : std_logic;

    type t_watch_addr is array (0 to N_WATCH-1) of std_logic_vector(31 downto 2);
    type t_watch_tipo is array (0 to N_WATCH-1) of std_logic_vector(1 downto 0);
    signal r_watch_addr     : t_watch_addr := (others => (others => '0'));
    signal r_watch_tipo     : t_watch_tipo := (others => "00");   -- bit 0: escrita, bit 1: leitura; 00: apagado
    signal s_watch_hit      : std_logic;
    signal r_d_fim          : std_logic := '0';    -- Acesso do núcleo terminou no ciclo anterior
    signal r_d_esc          : std_logic := '0';
    signal r_d_addr         : std_logic_vector(31 downto 2) := (others => '0');
    signal s_watch_idx      : integer range 0 to N_WATCH-1;
    signal r_tx_own         : std_logic := '0';    -- O depurador tem a linha TX
    signal s_tx_want        : std_logic;

begin

    dbg_boot_addr_o <= r_boot_addr;
    tx_sel_o        <= r_tx_own;
    ebreak_en_o     <= r_ebreak_en;

    -- Breakpoints: a comparação do PC é registrada, fora do caminho do soc_en_o. A busca leva pelo menos dois
    -- ciclos (a memória de instruções responde no ciclo seguinte ao pedido), então o PC é comparado no primeiro
    -- ciclo da busca e o núcleo congela no segundo, antes de a instrução entrar, como na pausa pedida.
    process(clk_i)
        variable v : std_logic;
    begin
        if rising_edge(clk_i) then
            v := '0';
            for i in 0 to N_BKP-1 loop
                if r_bkp_en(i) = '1' and pc_i = r_bkp_addr(i) then v := '1'; end if;
            end loop;
            r_pc_match <= v;
            r_fetch_q  <= is_fetch_stage_i;
        end if;
    end process;

    s_bkp_match <= r_pc_match and r_fetch_q and is_fetch_stage_i and not r_bkp_bypass;

    -- Núcleo pipeline: não há um estado de busca com o núcleo rodando. Um pedido de parada (dbg_wake_o) faz a
    -- instrução que chega ao commit (MEM) não executar; quando o pipeline esvazia, o núcleo fica parado
    -- (is_fetch_stage_i = 1), com o PC nela, e só então é congelado. Os breakpoints comparam o PC da instrução
    -- em EX (dbg_pc_i); o resultado (dbg_bkp_o) segue com ela e a faz parar em MEM. O motivo (BKP) é confirmado
    -- depois, com o núcleo parado, pela mesma comparação registrada do multiciclo. Na retomada, o núcleo deixa
    -- a primeira instrução executar.
    GEN_SOC_EN_MULTI: if not PIPELINE generate
        soc_en_o <= '0' when (r_hit = '1' or s_bkp_match = '1') else r_soc_en;
    end generate;
    GEN_SOC_EN_PIPE: if PIPELINE generate
        soc_en_o <= '0' when is_fetch_stage_i = '1' and (r_hit = '1' or s_bkp_match = '1') else r_soc_en;
    end generate;

    -- Watchpoints: o acesso do núcleo terminou (vld e rdy) na palavra vigiada, do tipo vigiado. O acesso é
    -- registrado e comparado no ciclo seguinte (o rdy chega tarde); a parada ainda pega o núcleo na busca, que
    -- leva pelo menos dois ciclos
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            r_d_fim  <= dmem_vld_i and dmem_rdy_i;
            r_d_esc  <= dmem_we_i(0) or dmem_we_i(1) or dmem_we_i(2) or dmem_we_i(3);
            r_d_addr <= dmem_addr_i(31 downto 2);
        end if;
    end process;

    process(r_watch_addr, r_watch_tipo, r_d_fim, r_d_esc, r_d_addr)
    begin
        s_watch_hit <= '0';
        s_watch_idx <= 0;
        for i in N_WATCH-1 downto 0 loop
            if r_d_fim = '1' and r_d_addr = r_watch_addr(i) and
               ((r_d_esc = '1' and r_watch_tipo(i)(0) = '1') or (r_d_esc = '0' and r_watch_tipo(i)(1) = '1')) then
                s_watch_hit <= '1';
                s_watch_idx <= i;
            end if;
        end loop;
    end process;

    -- Pausa e passo a passo esperam o núcleo chegar ao estágio de busca; um WFI em espera nunca chegaria
    s_wake_cmd <= '1' when dbg_state = ARMED_WAIT_FETCH or dbg_state = STEP_EXEC or dbg_state = STEP_FETCH
                  else '0';

    GEN_WAKE_MULTI: if not PIPELINE generate
        dbg_wake_o <= s_wake_cmd;
        dbg_bkp_o  <= '0';
    end generate;

    -- Pipeline: também pedem a parada um EBREAK ou watchpoint já visto (r_hit) e o watchpoint no ciclo em
    -- que é detectado (a instrução seguinte ao acesso para)
    GEN_WAKE_PIPE: if PIPELINE generate
        process(r_bkp_en, r_bkp_addr, dbg_pc_i)
            variable v : std_logic;
        begin
            v := '0';
            for i in 0 to N_BKP-1 loop
                if r_bkp_en(i) = '1' and dbg_pc_i = r_bkp_addr(i) then v := '1'; end if;
            end loop;
            s_bkp_mem <= v;
        end process;

        -- O watchpoint do acesso que termina neste ciclo, já registrado (o mesmo instante do s_watch_hit, mas
        -- saindo de um flip-flop: dbg_wake_o entra no caminho do pedido à memória do núcleo)
        process(clk_i)
            variable v : std_logic;
        begin
            if rising_edge(clk_i) then
                v := '0';
                for i in 0 to N_WATCH-1 loop
                    if dmem_vld_i = '1' and dmem_rdy_i = '1' and dmem_addr_i(31 downto 2) = r_watch_addr(i) and
                       ((dmem_we_i /= "0000" and r_watch_tipo(i)(0) = '1') or
                        (dmem_we_i = "0000" and r_watch_tipo(i)(1) = '1')) then
                        v := '1';
                    end if;
                end loop;
                r_watch_now <= v;
            end if;
        end process;

        dbg_wake_o <= s_wake_cmd or r_hit or r_watch_now;
        dbg_bkp_o  <= s_bkp_mem;
    end generate;

    -- Registradores e CSRs
    reg_addr_o     <= std_logic_vector(to_unsigned(reg_idx mod 32, 5));
    s_mux_reg_data <= pc_i when reg_idx = 32 else reg_data_i;
    wdata_o        <= r_wdata;
    reg_we_o       <= r_reg_we;
    pc_we_o        <= r_pc_we;
    csr_sel_o      <= r_csr_sel;
    csr_addr_o     <= r_csr_addr;

    -- Memória
    mem_sel_o   <= r_mem_sel;
    mem_vld_o   <= r_mem_vld;
    mem_addr_o  <= std_logic_vector(r_mem_addr(31 downto 2)) & "00";
    mem_wdata_o <= r_wdata;
    mem_we_o    <= r_mem_we;

    -- ==========================================================================================================
    -- UART
    -- ==========================================================================================================

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            rx_sync <= rx_sync(0) & uart_rx_i;
        end if;
    end process;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                rx_state <= RX_IDLE;
                s_rx_valid <= '0';
            else
                s_rx_valid <= '0';
                case rx_state is
                    when RX_IDLE =>
                        rx_timer <= 0;
                        if rx_sync(1) = '0' then rx_state <= RX_START; end if;
                    when RX_START =>
                        if rx_timer < (c_BIT_PERIOD / 2) - 1 then rx_timer <= rx_timer + 1;
                        else
                            rx_timer <= 0;
                            if rx_sync(1) = '0' then rx_state <= RX_DATA; rx_bit_idx <= 0;
                            else rx_state <= RX_IDLE; end if;
                        end if;
                    when RX_DATA =>
                        if rx_timer < c_BIT_PERIOD - 1 then rx_timer <= rx_timer + 1;
                        else
                            rx_timer <= 0;
                            rx_shifter(rx_bit_idx) <= rx_sync(1);
                            if rx_bit_idx < 7 then rx_bit_idx <= rx_bit_idx + 1;
                            else rx_state <= RX_STOP; end if;
                        end if;
                    when RX_STOP =>
                        if rx_timer < c_BIT_PERIOD - 1 then rx_timer <= rx_timer + 1;
                        else
                            s_rx_data  <= rx_shifter;
                            s_rx_valid <= '1';
                            rx_state   <= RX_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                tx_state <= TX_IDLE;
                uart_tx_o <= '1';
                s_tx_busy <= '0';
            else
                case tx_state is
                    when TX_IDLE =>
                        uart_tx_o <= '1';
                        if r_tx_start = '1' then
                            tx_shifter <= r_tx_data;
                            tx_state   <= TX_START;
                            s_tx_busy  <= '1';
                            tx_timer   <= 0;
                        else
                            s_tx_busy <= '0';
                        end if;
                    when TX_START =>
                        uart_tx_o <= '0';
                        if tx_timer < c_BIT_PERIOD - 1 then tx_timer <= tx_timer + 1;
                        else tx_timer <= 0; tx_state <= TX_DATA;
                        tx_bit_idx <= 0; end if;
                    when TX_DATA =>
                        uart_tx_o <= tx_shifter(tx_bit_idx);
                        if tx_timer < c_BIT_PERIOD - 1 then tx_timer <= tx_timer + 1;
                        else
                            tx_timer <= 0;
                            if tx_bit_idx < 7 then tx_bit_idx <= tx_bit_idx + 1;
                            else tx_state <= TX_STOP; end if;
                        end if;
                    when TX_STOP =>
                        uart_tx_o <= '1';
                        if tx_timer < c_BIT_PERIOD - 1 then tx_timer <= tx_timer + 1;
                        else tx_state <= TX_IDLE; end if;
                end case;
            end if;
        end if;
    end process;

    -- ==========================================================================================================
    -- Posse da linha TX
    -- ==========================================================================================================
    -- O depurador quer a linha numa sessão de comandos (núcleo parado) e para o aviso BB; e a mantém enquanto
    -- transmite. Só a toma com a UART do SoC entre dois bytes, e só transmite depois de tê-la.

    s_tx_want <= '1' when (uart_rts_i = '1' and dbg_state /= IDLE) or
                          (uart_rts_i = '0' and r_hit = '1' and r_alerted = '0') or
                          s_tx_busy = '1' or r_tx_start = '1'
                 else '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_tx_own <= '0';
            elsif s_tx_want = '0' then
                r_tx_own <= '0';
            elsif soc_tx_busy_i = '0' then
                r_tx_own <= '1';
            end if;
        end if;
    end process;

    -- ==========================================================================================================
    -- Parada por breakpoint ou EBREAK
    -- ==========================================================================================================

    -- Comandos que soltam o núcleo parado num breakpoint
    s_resume_cmd <= '1' when dbg_state = DEBUG_ACTIVE and s_rx_valid = '1' and
                             (s_rx_data = CMD_RESUME or s_rx_data = CMD_STEP or s_rx_data = CMD_RESET_RUN or
                              s_rx_data = CMD_RESET_HALT)
                    else '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_hit        <= '0';
                r_bkp_bypass <= '0';
            else
                -- O bypass vale para a instrução em que o núcleo parou: acaba quando ela sai da busca
                if is_fetch_stage_i = '0' then
                    r_bkp_bypass <= '0';
                end if;

                if s_resume_cmd = '1' then
                    r_hit        <= '0';
                    r_bkp_bypass <= '1';
                elsif s_bkp_match = '1' or ebreak_i = '1' or s_watch_hit = '1' then
                    r_hit <= '1';
                end if;
            end if;
        end if;
    end process;

    -- ==========================================================================================================
    -- Comandos
    -- ==========================================================================================================

    process(clk_i)
        variable v_idx : integer range 0 to 255;
    begin
        if rising_edge(clk_i) then

            if rst_i = '1' then
                dbg_state     <= IDLE;
                r_soc_en      <= '1';
                debug_rst_o   <= '0';
                dbg_reg_clr_o <= '0';
                r_tx_start    <= '0';
                r_bkp_en      <= (others => '0');
                r_ebreak_en   <= '0';
                r_watch_tipo  <= (others => "00");
                r_alerted     <= '0';
                r_reason      <= c_RSN_NONE;
                r_boot_addr   <= (others => '0'); -- Retorna à ROM em hardware-reset
                r_reg_we      <= '0';
                r_pc_we       <= '0';
                r_csr_sel     <= '0';
                r_mem_sel     <= '0';
                r_mem_vld     <= '0';
                r_mem_we      <= (others => '0');
                reg_idx       <= 0;
            else
                r_tx_start  <= '0';
                debug_rst_o <= '0';
                r_reg_we    <= '0';
                r_pc_we     <= '0';

                -- Motivo da parada sozinha (com o núcleo rodando)
                if s_bkp_match = '1' and r_hit = '0' then
                    r_reason <= c_RSN_BKP;
                elsif ebreak_i = '1' then
                    r_reason <= c_RSN_EBREAK;
                elsif s_watch_hit = '1' and r_hit = '0' then
                    r_reason <= std_logic_vector(to_unsigned(s_watch_idx, 4)) & c_RSN_WATCH;
                end if;

                if uart_rts_i = '0' then
                    dbg_state     <= IDLE;
                    r_soc_en      <= '1';
                    dbg_reg_clr_o <= '0';
                    r_csr_sel     <= '0';
                    r_mem_sel     <= '0';
                    r_mem_vld     <= '0';
                    r_mem_we      <= (others => '0');

                    -- Núcleo parou sozinho: avisa o host com BB depois que o SoC termina o byte que enviava
                    if r_hit = '1' and r_alerted = '0' then
                        if r_alert_delay < 1500 then
                            r_alert_delay <= r_alert_delay + 1;
                        elsif s_tx_busy = '0' and r_tx_own = '1' then
                            r_tx_data  <= x"BB";
                            r_tx_start <= '1';
                            r_alerted  <= '1';
                        end if;
                    else
                        r_alert_delay <= 0;
                    end if;
                else
                    case dbg_state is
                        when IDLE =>
                            r_soc_en      <= '1';
                            r_alerted     <= '0';
                            dbg_reg_clr_o <= '0';
                            if s_rx_valid = '1' and s_rx_data = x"CA" then dbg_state <= WAIT_FE; end if;
                        when WAIT_FE =>
                            if s_rx_valid = '1' then
                                if s_rx_data = x"FE" then dbg_state <= WAIT_BA;
                                else dbg_state <= IDLE; end if;
                            end if;
                        when WAIT_BA =>
                            if s_rx_valid = '1' then
                                if s_rx_data = x"BA" then dbg_state <= WAIT_BE;
                                else dbg_state <= IDLE; end if;
                            end if;
                        when WAIT_BE =>
                            if s_rx_valid = '1' then
                                if s_rx_data = x"BE" then dbg_state <= ARMED_WAIT_FETCH;
                                else dbg_state <= IDLE; end if;
                            end if;

                        when ARMED_WAIT_FETCH =>
                            if is_fetch_stage_i = '1' then
                                r_soc_en  <= '0';
                                dbg_state <= DEBUG_ACTIVE;
                                if r_hit = '0' and s_bkp_match = '0' then
                                    r_reason <= c_RSN_HALT;
                                end if;
                            else
                                r_soc_en  <= '1';
                            end if;

                        when DEBUG_ACTIVE =>
                            r_soc_en      <= '0';
                            dbg_reg_clr_o <= '0'; -- O pulso de Clear encerra aqui
                            r_csr_sel     <= '0';
                            r_mem_sel     <= '0';
                            if s_rx_valid = '1' then
                                r_cmd  <= s_rx_data;
                                r_args <= (others => '0');
                                case s_rx_data is
                                    when CMD_RESUME     => dbg_state <= IDLE; r_reason <= c_RSN_NONE;
                                    when CMD_STEP       => dbg_state <= STEP_EXEC;
                                    when CMD_RESET_RUN  => r_reset_run_flag <= '1'; dbg_state <= APPLY_RESET;
                                    when CMD_RESET_HALT => r_reset_run_flag <= '0'; dbg_state <= APPLY_RESET;
                                    when CMD_CLR_BKP    => r_bkp_en <= (others => '0'); r_watch_tipo <= (others => "00");
                                    when CMD_READ_REG   =>
                                        reg_idx   <= 0;
                                        dbg_state <= DUMP_NEXT;
                                    when CMD_CLR_REGS   => dbg_reg_clr_o <= '1'; dbg_state <= WAIT_REG_CLR; -- Pulso Síncrono 1 ciclo
                                    when CMD_STATUS     =>
                                        r_tx_buf  <= x"000000" & r_reason;
                                        r_tx_cnt  <= 1;
                                        r_ret     <= DEBUG_ACTIVE;
                                        dbg_state <= TX_BYTES;
                                    when CMD_SET_BKP | CMD_SET_BOOT    => r_need <= 4; dbg_state <= ARGS;
                                    when CMD_WRITE_REG | CMD_SET_HWBP  => r_need <= 5; dbg_state <= ARGS;
                                    when CMD_SET_WATCH                 => r_need <= 6; dbg_state <= ARGS;
                                    when CMD_READ_CSR                  => r_need <= 2; dbg_state <= ARGS;
                                    when CMD_READ_MEM                  => r_need <= 6; dbg_state <= ARGS;
                                    when CMD_WRITE_MEM                 => r_need <= 7; dbg_state <= ARGS;
                                    when CMD_SET_EBREAK | CMD_CLR_HWBP |
                                         CMD_CLR_WATCH                 => r_need <= 1; dbg_state <= ARGS;
                                    when others => null;
                                end case;
                            end if;

                        when WAIT_REG_CLR =>
                            dbg_reg_clr_o <= '0';
                            dbg_state <= DEBUG_ACTIVE;

                        when APPLY_RESET =>
                            debug_rst_o <= '1';
                            if r_reset_run_flag = '1' then
                                r_soc_en  <= '1';
                                r_reason  <= c_RSN_NONE;
                                dbg_state <= IDLE;
                            else
                                r_soc_en  <= '0';
                                r_reason  <= c_RSN_RESET;
                                dbg_state <= DEBUG_ACTIVE;
                            end if;

                        when STEP_EXEC =>
                            r_soc_en <= '1';
                            if is_fetch_stage_i = '0' then dbg_state <= STEP_FETCH; end if;
                        when STEP_FETCH =>
                            r_soc_en <= '1';
                            if is_fetch_stage_i = '1' then
                                r_soc_en  <= '0';
                                dbg_state <= DEBUG_ACTIVE;
                                if r_hit = '0' and s_bkp_match = '0' then
                                    r_reason <= c_RSN_STEP;
                                end if;
                            end if;

                        -- Argumentos: cada byte entra por cima e empurra os anteriores para baixo ---------------
                        when ARGS =>
                            if s_rx_valid = '1' then
                                r_args <= s_rx_data & r_args(71 downto 8);
                                if r_need = 1 then
                                    dbg_state <= EXEC;
                                end if;
                                r_need <= r_need - 1;
                            end if;

                        -- Com k bytes de argumento, o primeiro fica em r_args(79-8k downto 72-8k) ---------------
                        when EXEC =>
                            dbg_state <= DEBUG_ACTIVE;
                            case r_cmd is
                                when CMD_SET_BKP =>                                         -- a4
                                    r_bkp_addr(0) <= r_args(71 downto 40);
                                    r_bkp_en(0)   <= '1';
                                when CMD_SET_BOOT =>                                        -- a4
                                    r_boot_addr <= r_args(71 downto 40);
                                when CMD_SET_HWBP =>                                        -- i1 a4
                                    v_idx := to_integer(unsigned(r_args(39 downto 32)));
                                    if v_idx < N_BKP then
                                        r_bkp_addr(v_idx) <= r_args(71 downto 40);
                                        r_bkp_en(v_idx)   <= '1';
                                    end if;
                                when CMD_CLR_HWBP =>                                        -- i1
                                    v_idx := to_integer(unsigned(r_args(71 downto 64)));
                                    if v_idx < N_BKP then
                                        r_bkp_en(v_idx) <= '0';
                                    end if;
                                when CMD_SET_WATCH =>                                       -- i1 t1 a4
                                    v_idx := to_integer(unsigned(r_args(31 downto 24)));
                                    if v_idx < N_WATCH then
                                        r_watch_tipo(v_idx) <= r_args(33 downto 32);
                                        r_watch_addr(v_idx) <= r_args(71 downto 42);
                                    end if;
                                when CMD_CLR_WATCH =>                                       -- i1
                                    v_idx := to_integer(unsigned(r_args(71 downto 64)));
                                    if v_idx < N_WATCH then
                                        r_watch_tipo(v_idx) <= "00";
                                    end if;
                                when CMD_SET_EBREAK =>                                      -- e1
                                    r_ebreak_en <= r_args(64);
                                when CMD_WRITE_REG =>                                       -- i1 d4 → 00
                                    v_idx   := to_integer(unsigned(r_args(39 downto 32)));
                                    r_wdata <= r_args(71 downto 40);
                                    if v_idx = 32 then
                                        r_pc_we  <= '1';
                                    elsif v_idx < 32 then
                                        reg_idx  <= v_idx;
                                        r_reg_we <= '1';
                                    end if;
                                    r_tx_buf  <= (others => '0');
                                    r_tx_cnt  <= 1;
                                    r_ret     <= DEBUG_ACTIVE;
                                    dbg_state <= TX_BYTES;
                                when CMD_READ_CSR =>                                        -- c2 → 4 bytes
                                    r_csr_addr <= r_args(67 downto 56);
                                    r_csr_sel  <= '1';
                                    dbg_state  <= CSR_WAIT;
                                when CMD_READ_MEM =>                                        -- a4 n2
                                    r_mem_addr <= unsigned(r_args(55 downto 24));
                                    r_mem_n    <= unsigned(r_args(71 downto 56));
                                    r_mem_we   <= (others => '0');
                                    r_mem_err  <= '0';
                                    r_mem_sel  <= '1';
                                    if unsigned(r_args(71 downto 56)) = 0 then
                                        r_tx_buf  <= (others => '0');
                                        r_tx_cnt  <= 1;
                                        r_ret     <= DEBUG_ACTIVE;
                                        dbg_state <= TX_BYTES;
                                    else
                                        r_mem_vld <= '1';
                                        dbg_state <= MEM_REQ;
                                    end if;
                                when CMD_WRITE_MEM =>                                       -- a4 n2 s1, d4 * n
                                    r_mem_addr <= unsigned(r_args(47 downto 16));
                                    r_mem_n    <= unsigned(r_args(63 downto 48));
                                    r_mem_strb <= r_args(67 downto 64);
                                    r_mem_err  <= '0';
                                    r_mem_sel  <= '1';
                                    r_rx_cnt   <= 0;
                                    if unsigned(r_args(63 downto 48)) = 0 then
                                        r_tx_buf  <= (others => '0');
                                        r_tx_cnt  <= 1;
                                        r_ret     <= DEBUG_ACTIVE;
                                        dbg_state <= TX_BYTES;
                                    else
                                        dbg_state <= MEM_RX;
                                    end if;
                                when others => null;
                            end case;

                        -- Envio de 1 a 4 bytes, o menos significativo primeiro ---------------------------------
                        when TX_BYTES =>
                            if s_tx_busy = '0' and r_tx_start = '0' and r_tx_own = '1' then
                                r_tx_data  <= r_tx_buf(7 downto 0);
                                r_tx_start <= '1';
                                r_tx_buf   <= x"00" & r_tx_buf(31 downto 8);
                                if r_tx_cnt = 1 then
                                    dbg_state <= r_ret;
                                end if;
                                r_tx_cnt <= r_tx_cnt - 1;
                            end if;

                        -- READ_REG: x0..x31 e o PC -------------------------------------------------------------
                        when DUMP_NEXT =>
                            r_tx_buf  <= s_mux_reg_data;
                            r_tx_cnt  <= 4;
                            dbg_state <= TX_BYTES;
                            if reg_idx = 32 then
                                r_ret <= DEBUG_ACTIVE;
                            else
                                r_ret   <= DUMP_NEXT;
                                reg_idx <= reg_idx + 1;
                            end if;

                        -- READ_CSR: o núcleo grava o endereço no IR (CSR_WAIT); o valor sai no ciclo seguinte ----
                        when CSR_WAIT =>
                            dbg_state <= CSR_READ;

                        when CSR_READ =>
                            r_tx_buf  <= csr_data_i;
                            r_tx_cnt  <= 4;
                            r_ret     <= DEBUG_ACTIVE;
                            dbg_state <= TX_BYTES;

                        -- Memória ------------------------------------------------------------------------------
                        when MEM_RX =>
                            if s_rx_valid = '1' then
                                r_wdata <= s_rx_data & r_wdata(31 downto 8);
                                if r_rx_cnt = 3 then
                                    r_rx_cnt  <= 0;
                                    r_mem_we  <= r_mem_strb;
                                    r_mem_vld <= '1';
                                    dbg_state <= MEM_REQ;
                                else
                                    r_rx_cnt <= r_rx_cnt + 1;
                                end if;
                            end if;

                        when MEM_REQ =>
                            if mem_rdy_i = '1' then
                                r_mem_vld <= '0';
                                r_mem_we  <= (others => '0');
                                r_mem_err <= r_mem_err or mem_err_i;
                                if r_cmd = CMD_READ_MEM then
                                    r_tx_buf  <= mem_rdata_i;
                                    r_tx_cnt  <= 4;
                                    r_ret     <= MEM_NEXT;
                                    dbg_state <= TX_BYTES;
                                else
                                    dbg_state <= MEM_NEXT;
                                end if;
                            end if;

                        when MEM_NEXT =>
                            r_mem_addr <= r_mem_addr + 4;
                            r_mem_n    <= r_mem_n - 1;
                            if r_mem_n = 1 then
                                r_tx_buf  <= x"0000000" & "000" & r_mem_err;
                                r_tx_cnt  <= 1;
                                r_ret     <= DEBUG_ACTIVE;
                                dbg_state <= TX_BYTES;
                            elsif r_cmd = CMD_READ_MEM then
                                r_mem_vld <= '1';
                                dbg_state <= MEM_REQ;
                            else
                                dbg_state <= MEM_RX;
                            end if;

                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture;
