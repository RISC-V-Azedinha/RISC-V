------------------------------------------------------------------------------------------------------------------
--
-- File: banked_ram.vhd
--
-- Descrição : RAM principal em 4 bancos entrelaçados por palavra (docs/soc/hierarquia-memoria.md, etapa 1).
--
--             O banco é addr[3:2] e a linha dentro do banco é addr[G_ADDR_WIDTH+1:4]: palavras seguidas ficam em
--             bancos seguidos. Cada banco é uma BRAM de duas portas:
--               - porta A: só a busca de instruções (porta I), que nunca espera ninguém. Todos os bancos leem a
--                 mesma linha, e a resposta sai do banco da palavra pedida;
--               - porta B: um árbitro por banco escolhe, a cada ciclo, entre os dados da CPU (porta D), a leitura
--                 (AXI-L, canais AR/R) e a escrita (AXI-E, canais AW/W/B) do crossbar. Quem pede bancos diferentes
--                 é atendido no mesmo ciclo.
--
--             Arbitragem: rodízio (round-robin) por banco, na ordem circular D → AXI-L → AXI-E, a partir do último
--             atendido naquele banco. Cada porta espera no máximo 2 ciclos por acesso.
--
--             Porta I: com G_PIPE_A (núcleo pipeline), um pedido por ciclo e a resposta no ciclo seguinte; sem ele,
--             o pedido fica estável até o rdy (edge guard), como no dual_port_ram.
--
--             Porta D (protocolo vld/rdy do bus_pkg, pedido estável até o rdy), com a latência do dual_port_ram:
--               - escrita: rdy no mesmo ciclo em que o banco atende;
--               - leitura: rdy no ciclo seguinte ao atendimento (edge guard: o pedido ainda está lá no ciclo da
--                 resposta e não é atendido de novo);
--               - pré-busca: no ciclo da resposta de uma leitura em A, a porta lê A+1 no banco seguinte, se ele estiver
--                 livre (prioridade mais baixa, fora do rodízio). Uma leitura de A+1 logo no ciclo seguinte responde
--                 na hora, e a pré-busca continua (A+2, ...). Leituras sequenciais da CPU custam um ciclo cada.
--
--             Porta AXI4-Lite: leitura e escrita independentes, uma transação de cada por ciclo. A leitura responde
--             no ciclo seguinte; um registrador segura o dado se o RREADY estiver baixo. A escrita responde (B) no
--             ciclo seguinte. Respostas sempre OKAY (o crossbar só manda a região da RAM).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.bus_pkg.all;

entity banked_ram is
    generic (
        G_ADDR_WIDTH : integer := 16;          -- Palavras de 32 bits: 2**G_ADDR_WIDTH (16 = 256 KB)
        G_PIPE_A     : boolean := false        -- Porta I em pipeline: um pedido por ciclo, resposta no seguinte
    );
    port (
        clk_i    : in  std_logic;
        rst_i    : in  std_logic;

        -- Busca de instruções (porta A dos bancos)
        i_req_i  : in  bus_req_t;
        i_rsp_o  : out bus_rsp_t;

        -- Dados da CPU (porta B, pelo árbitro)
        d_req_i  : in  bus_req_t;
        d_rsp_o  : out bus_rsp_t;

        -- Subordinado AXI4-Lite no crossbar (porta B, pelo árbitro)
        s_axil_i : in  axil_req_t;
        s_axil_o : out axil_rsp_t
    );
end entity;

architecture rtl of banked_ram is

    constant C_BANKS    : integer := 4;
    constant C_ROW_BITS : integer := G_ADDR_WIDTH - 2;

    subtype row_t  is unsigned(C_ROW_BITS-1 downto 0);
    subtype word_t is unsigned(G_ADDR_WIDTH-1 downto 0);
    subtype bank_t is integer range 0 to C_BANKS-1;

    -- Quem usa a porta B de um banco
    type who_t is (W_NONE, W_D, W_L, W_E, W_PF);
    subtype src_t is integer range 0 to 2;            -- 0 = D, 1 = AXI-L, 2 = AXI-E (ordem do rodízio)

    type q_arr_t    is array (0 to C_BANKS-1) of std_logic_vector(31 downto 0);
    type row_arr_t  is array (0 to C_BANKS-1) of row_t;
    type we_arr_t   is array (0 to C_BANKS-1) of std_logic_vector(3 downto 0);
    type who_arr_t  is array (0 to C_BANKS-1) of who_t;
    type last_arr_t is array (0 to C_BANKS-1) of src_t;

    function bool_to_sl(b : boolean) return std_logic is
    begin
        if b then
            return '1';
        end if;
        return '0';
    end function;

    function word_of(addr : std_logic_vector(31 downto 0)) return word_t is
    begin
        return unsigned(addr(G_ADDR_WIDTH+1 downto 2));
    end function;

    function bank_of(w : word_t) return bank_t is
    begin
        return to_integer(w(1 downto 0));
    end function;

    function row_of(w : word_t) return row_t is
    begin
        return w(G_ADDR_WIDTH-1 downto 2);
    end function;

    -- Porta A
    signal s_i_word  : word_t;
    signal s_i_acc   : std_logic;
    signal r_i_rdy   : std_logic := '0';
    signal r_i_bank  : bank_t := 0;
    signal s_a_q     : q_arr_t;

    -- Porta B: pedidos
    signal s_d_word, s_l_word, s_e_word : word_t;
    signal s_d_wr    : std_logic;
    signal s_d_pfhit : std_logic;
    signal s_d_req, s_l_req, s_e_req, s_pf_req : std_logic;
    signal s_l_can, s_e_can : std_logic;

    -- Porta B: arbitragem e bancos
    signal s_who     : who_arr_t;
    signal s_b_en    : std_logic_vector(C_BANKS-1 downto 0);
    signal s_b_row   : row_arr_t;
    signal s_b_we    : we_arr_t;
    signal s_b_wdata : q_arr_t;
    signal s_b_q     : q_arr_t;
    signal s_gnt_d, s_gnt_l, s_gnt_e, s_gnt_pf : std_logic;
    signal r_last    : last_arr_t := (others => 2);   -- Começa com D na frente (último = AXI-E)

    -- Porta D: resposta e pré-busca
    signal r_d_rsp   : std_logic := '0';          -- Ciclo da resposta de uma leitura atendida no ciclo anterior
    signal r_d_sel   : bank_t := 0;               -- Banco com o dado da porta D (leitura ou pré-busca)
    signal r_pf_next : word_t := (others => '0'); -- Endereço a pré-buscar neste ciclo
    signal r_pf_addr : word_t := (others => '0'); -- Endereço pré-buscado no ciclo anterior
    signal r_pf_vld  : std_logic := '0';

    -- Porta AXI: respostas
    signal r_rv      : std_logic := '0';          -- Dado de leitura na saída do banco r_l_sel
    signal r_l_sel   : bank_t := 0;
    signal r_hv      : std_logic := '0';          -- Dado de leitura seguro no registrador (RREADY baixo)
    signal r_hold    : std_logic_vector(31 downto 0) := (others => '0');
    signal r_bvalid  : std_logic := '0';

begin

    -- =============================================================================================================
    -- Bancos
    -- =============================================================================================================

    GEN_BANKS: for b in 0 to C_BANKS-1 generate
        type ram_t is array (0 to 2**C_ROW_BITS-1) of std_logic_vector(31 downto 0);
        shared variable ram : ram_t := (others => (others => '0'));
        attribute ram_style : string;
        attribute ram_style of ram : variable is "block";
    begin
        -- Porta A: só leitura
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if s_i_acc = '1' then
                    s_a_q(b) <= ram(to_integer(row_of(s_i_word)));
                end if;
            end if;
        end process;

        -- Porta B: leitura (read-first) e escrita por byte no mesmo endereço
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if s_b_en(b) = '1' then
                    s_b_q(b) <= ram(to_integer(s_b_row(b)));
                    for i in 0 to 3 loop
                        if s_b_we(b)(i) = '1' then
                            ram(to_integer(s_b_row(b)))(8*i+7 downto 8*i) := s_b_wdata(b)(8*i+7 downto 8*i);
                        end if;
                    end loop;
                end if;
            end if;
        end process;
    end generate;

    -- =============================================================================================================
    -- Porta I (porta A)
    -- =============================================================================================================

    s_i_word <= word_of(i_req_i.addr);
    s_i_acc  <= i_req_i.vld and (not r_i_rdy or bool_to_sl(G_PIPE_A));

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_i_rdy <= '0';
            else
                r_i_rdy <= s_i_acc;
            end if;
            if s_i_acc = '1' then
                r_i_bank <= bank_of(s_i_word);
            end if;
        end if;
    end process;

    i_rsp_o.rdy  <= r_i_rdy;
    i_rsp_o.data <= s_a_q(r_i_bank);

    -- =============================================================================================================
    -- Porta B: pedidos
    -- =============================================================================================================

    s_d_word  <= word_of(d_req_i.addr);
    s_l_word  <= word_of(s_axil_i.araddr);
    s_e_word  <= word_of(s_axil_i.awaddr);

    s_d_wr    <= '1' when d_req_i.we /= "0000" else '0';
    s_d_pfhit <= '1' when d_req_i.vld = '1' and s_d_wr = '0' and r_pf_vld = '1' and s_d_word = r_pf_addr else '0';
    -- No ciclo da resposta, o pedido atendido ainda está na porta: não é um pedido novo. Um acerto na pré-busca
    -- também pede o banco (a leitura repetida é descartada): assim a comparação do endereço com a pré-busca fica só
    -- no rdy, fora do caminho até o endereço das BRAMs, que é o caminho crítico.
    s_d_req   <= d_req_i.vld and not r_d_rsp;

    s_l_can   <= not r_hv and (not r_rv or s_axil_i.rready);
    s_e_can   <= not r_bvalid or s_axil_i.bready;
    s_l_req   <= s_axil_i.arvalid and s_l_can;
    s_e_req   <= s_axil_i.awvalid and s_axil_i.wvalid and s_e_can;

    -- Pré-busca: no ciclo da resposta de uma leitura e no ciclo seguinte a cada pré-busca (só registradores; a
    -- sequência continua se houve acerto, veja abaixo)
    s_pf_req  <= r_d_rsp or r_pf_vld;

    -- =============================================================================================================
    -- Porta B: árbitro de cada banco (rodízio D → AXI-L → AXI-E; a pré-busca só usa um banco livre)
    -- =============================================================================================================

    P_ARB: process(all)
        variable v_cand : std_logic_vector(0 to 2);
        variable v_win  : integer range -1 to 2;
        variable v_idx  : integer range 0 to 2;
        variable v_who  : who_t;
        variable v_gd, v_gl, v_ge, v_gp : std_logic;
    begin
        v_gd := '0'; v_gl := '0'; v_ge := '0'; v_gp := '0';
        for b in 0 to C_BANKS-1 loop
            v_cand(0) := s_d_req and bool_to_sl(bank_of(s_d_word) = b);
            v_cand(1) := s_l_req and bool_to_sl(bank_of(s_l_word) = b);
            v_cand(2) := s_e_req and bool_to_sl(bank_of(s_e_word) = b);

            v_win := -1;
            for k in 1 to 3 loop
                v_idx := (r_last(b) + k) mod 3;
                if v_win = -1 and v_cand(v_idx) = '1' then
                    v_win := v_idx;
                end if;
            end loop;

            case v_win is
                when 0      => v_who := W_D; v_gd := '1';
                when 1      => v_who := W_L; v_gl := '1';
                when 2      => v_who := W_E; v_ge := '1';
                when others =>
                    if s_pf_req = '1' and bank_of(r_pf_next) = b then
                        v_who := W_PF; v_gp := '1';
                    else
                        v_who := W_NONE;
                    end if;
            end case;
            s_who(b) <= v_who;

            -- Endereço, escrita e habilitação da porta B do banco
            case v_who is
                when W_D    => s_b_row(b) <= row_of(s_d_word);  s_b_we(b) <= d_req_i.we;
                               s_b_wdata(b) <= d_req_i.data;
                when W_L    => s_b_row(b) <= row_of(s_l_word);  s_b_we(b) <= "0000";
                               s_b_wdata(b) <= s_axil_i.wdata;
                when W_E    => s_b_row(b) <= row_of(s_e_word);  s_b_we(b) <= s_axil_i.wstrb;
                               s_b_wdata(b) <= s_axil_i.wdata;
                when W_PF   => s_b_row(b) <= row_of(r_pf_next); s_b_we(b) <= "0000";
                               s_b_wdata(b) <= d_req_i.data;
                when W_NONE => s_b_row(b) <= row_of(s_d_word);  s_b_we(b) <= "0000";
                               s_b_wdata(b) <= d_req_i.data;
            end case;
            s_b_en(b) <= bool_to_sl(v_who /= W_NONE);
        end loop;
        s_gnt_d  <= v_gd;
        s_gnt_l  <= v_gl;
        s_gnt_e  <= v_ge;
        s_gnt_pf <= v_gp;
    end process;

    P_ARB_REG: process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_last <= (others => 2);
            else
                for b in 0 to C_BANKS-1 loop
                    case s_who(b) is
                        when W_D    => r_last(b) <= 0;
                        when W_L    => r_last(b) <= 1;
                        when W_E    => r_last(b) <= 2;
                        when others => null;
                    end case;
                end loop;
            end if;
        end if;
    end process;

    -- =============================================================================================================
    -- Porta D: resposta e pré-busca
    -- =============================================================================================================

    d_rsp_o.rdy  <= r_d_rsp or s_d_pfhit or (s_gnt_d and s_d_wr);
    d_rsp_o.data <= s_b_q(r_d_sel);

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_d_rsp  <= '0';
                r_pf_vld <= '0';
            else
                r_d_rsp <= s_gnt_d and not s_d_wr and not s_d_pfhit;

                if s_gnt_d = '1' and s_d_wr = '0' and s_d_pfhit = '0' then
                    -- Leitura atendida: o dado sai do banco dela no ciclo seguinte, e a pré-busca será o seguinte
                    r_d_sel   <= bank_of(s_d_word);
                    r_pf_next <= s_d_word + 1;
                end if;

                if s_gnt_pf = '1' and (r_d_rsp = '1' or s_d_pfhit = '1') then
                    -- Pré-busca atendida no ciclo da resposta ou de um acerto: o dado fica na saída do banco dela no
                    -- ciclo seguinte
                    r_pf_vld  <= '1';
                    r_pf_addr <= r_pf_next;
                    r_pf_next <= r_pf_next + 1;
                    r_d_sel   <= bank_of(r_pf_next);
                else
                    -- Sem acerto, a sequência acaba (uma pré-busca atendida neste ciclo é descartada)
                    r_pf_vld <= '0';
                end if;
            end if;
        end if;
    end process;

    -- =============================================================================================================
    -- Porta AXI4-Lite
    -- =============================================================================================================

    s_axil_o.arready <= s_gnt_l;
    s_axil_o.rvalid  <= r_rv or r_hv;
    s_axil_o.rdata   <= r_hold when r_hv = '1' else s_b_q(r_l_sel);
    s_axil_o.rresp   <= C_AXI_OKAY;

    s_axil_o.awready <= s_gnt_e;
    s_axil_o.wready  <= s_gnt_e;
    s_axil_o.bvalid  <= r_bvalid;
    s_axil_o.bresp   <= C_AXI_OKAY;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_rv     <= '0';
                r_hv     <= '0';
                r_bvalid <= '0';
            else
                -- Leitura: o dado do banco só vale no ciclo seguinte ao atendimento; com RREADY baixo, vai para o
                -- registrador, e nada novo é aceito até ele sair
                r_rv <= s_gnt_l;
                if s_gnt_l = '1' then
                    r_l_sel <= bank_of(s_l_word);
                end if;
                if r_rv = '1' and s_axil_i.rready = '0' then
                    r_hv   <= '1';
                    r_hold <= s_b_q(r_l_sel);
                elsif r_hv = '1' and s_axil_i.rready = '1' then
                    r_hv <= '0';
                end if;

                -- Escrita: B no ciclo seguinte
                if s_gnt_e = '1' then
                    r_bvalid <= '1';
                elsif s_axil_i.bready = '1' then
                    r_bvalid <= '0';
                end if;
            end if;
        end if;
    end process;

end architecture;
