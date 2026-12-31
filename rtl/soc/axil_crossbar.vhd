------------------------------------------------------------------------------------------------------------------
--
-- File: axil_crossbar.vhd
--
-- Descrição : Crossbar AXI4-Lite: G_NM gerenciadores e os subordinados de valid_axi_subordinate_t (soc_map_pkg).
--
--             Decodificação: decodifica_axi (gerada a partir do soc_config.yml). Um endereço sem subordinado, ou de
--             um subordinado desabilitado, é respondido aqui mesmo com DECERR (leitura com dado zero; escrita sem
--             efeito).
--
--             Arbitragem: cada subordinado tem um árbitro de leitura (AR/R) e um de escrita (AW/W/B), independentes;
--             gerenciadores que miram subordinados diferentes andam em paralelo. A prioridade é fixa pelo índice do gerenciador
--             (0 é o mais prioritário), ou rotativa com G_ROUND_ROBIN.
--
--             Troca de dono (só com G_ROUND_ROBIN): enquanto outro gerenciador espera pelo subordinado, o dono atual
--             não emite transações novas nele. As pendentes terminam, o subordinado fica livre e o rodízio passa a vez.
--             Sem isso, um gerenciador em fluxo contínuo (o DMA) nunca zera as pendências e prende o subordinado.
--
--             Ordem das respostas (o AXI4-Lite não tem IDs): cada gerenciador guarda o subordinado atual e quantas
--             transações tem pendentes nele (até G_MAX_PEND), e só troca de subordinado com o contador em zero. Do
--             outro lado, o subordinado fica preso ao gerenciador enquanto houver transação dele pendente. Assim, cada
--             subordinado atende um gerenciador por vez, e cada gerenciador recebe as respostas na ordem em que pediu.
--
--             Escrita: AW e W de uma mesma escrita vão ao mesmo subordinado e podem ser aceitos em ciclos
--             diferentes. A escrita fica comprometida com o subordinado no primeiro dos dois aceites; a outra metade
--             segue para ele, e a próxima escrita do gerenciador espera. O W só é oferecido depois que o AW
--             correspondente chegou (o destino sai do endereço).
--
--             Register slices (axil_slice): G_SLICE_REQ registra os pedidos de cada gerenciador (AR, AW e W),
--             G_SLICE_RSP as respostas (R e B), e G_SLICE_SUB os cinco canais de cada subordinado.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity axil_crossbar is
    generic (
        G_NM          : positive := 3;        -- Número de gerenciadores
        G_MAX_PEND    : positive := 8;        -- Transações pendentes por gerenciador e sentido (cobre a ida e volta de ~7 ciclos)
        G_SLICE_REQ   : boolean  := true;
        G_SLICE_RSP   : boolean  := true;
        G_SLICE_SUB   : boolean  := false;
        G_ROUND_ROBIN : boolean  := false
    );
    port (
        clk_i   : in  std_logic;
        rst_i   : in  std_logic;

        m_req_i : in  axil_req_vec_t(0 to G_NM-1);
        m_rsp_o : out axil_rsp_vec_t(0 to G_NM-1);

        s_req_o : out axil_req_arr_t;
        s_rsp_i : in  axil_rsp_arr_t
    );
end entity;

architecture rtl of axil_crossbar is

    subtype midx_t is integer range 0 to G_NM-1;
    subtype cnt_t  is integer range 0 to G_MAX_PEND;

    type sl_m_t    is array (0 to G_NM-1) of std_logic;
    type a32_m_t   is array (0 to G_NM-1) of std_logic_vector(31 downto 0);
    type a3_m_t    is array (0 to G_NM-1) of std_logic_vector( 2 downto 0);
    type a4_m_t    is array (0 to G_NM-1) of std_logic_vector( 3 downto 0);
    type a2_m_t    is array (0 to G_NM-1) of std_logic_vector( 1 downto 0);
    type a35_m_t   is array (0 to G_NM-1) of std_logic_vector(34 downto 0);
    type a36_m_t   is array (0 to G_NM-1) of std_logic_vector(35 downto 0);
    type a34_m_t   is array (0 to G_NM-1) of std_logic_vector(33 downto 0);
    type tgt_m_t   is array (0 to G_NM-1) of axi_subordinate_t;
    type cnt_m_t   is array (0 to G_NM-1) of cnt_t;
    type own_s_t   is array (valid_axi_subordinate_t) of midx_t;
    type sl_s_t    is array (valid_axi_subordinate_t) of std_logic;

    -- Lado dos gerenciadores, depois dos slices de pedido e antes dos de resposta
    signal mi_ar_valid, mi_ar_ready : sl_m_t;
    signal mi_ar_data               : a35_m_t;                 -- araddr & arprot
    signal mi_aw_valid, mi_aw_ready : sl_m_t;
    signal mi_aw_data               : a35_m_t;                 -- awaddr & awprot
    signal mi_w_valid,  mi_w_ready  : sl_m_t;
    signal mi_w_data                : a36_m_t;                 -- wdata & wstrb
    signal mi_r_valid,  mi_r_ready  : sl_m_t;
    signal mi_r_data                : a34_m_t;                 -- rdata & rresp
    signal mi_b_valid,  mi_b_ready  : sl_m_t;
    signal mi_b_data                : a2_m_t;                  -- bresp

    -- Lado dos subordinados, antes dos slices de subordinado. Os pedidos ficam em arrays separados por canal: cada
    -- um é escrito por um só processo (P_READ ou P_WRITE), que o indexa por variável de laço.
    type a35_s_t is array (valid_axi_subordinate_t) of std_logic_vector(34 downto 0);
    type a36_s_t is array (valid_axi_subordinate_t) of std_logic_vector(35 downto 0);
    signal so_ar_data   : a35_s_t;
    signal so_ar_valid  : sl_s_t;
    signal so_r_ready   : sl_s_t;
    signal so_aw_data   : a35_s_t;
    signal so_aw_valid  : sl_s_t;
    signal so_w_data    : a36_s_t;
    signal so_w_valid   : sl_s_t;
    signal so_b_ready   : sl_s_t;
    signal so_rsp       : axil_rsp_arr_t;

    -- Estado de leitura por gerenciador
    signal r_rd_tgt : tgt_m_t := (others => AXS_NONE);
    signal r_rd_cnt : cnt_m_t := (others => 0);

    -- Estado de escrita por gerenciador
    signal r_wr_tgt  : tgt_m_t := (others => AXS_NONE);
    signal r_wr_cnt  : cnt_m_t := (others => 0);
    signal r_aw_done : sl_m_t  := (others => '0');            -- AW aceito, W pendente
    signal r_w_done  : sl_m_t  := (others => '0');            -- W aceito, AW pendente

    -- Último gerenciador servido por subordinado (para o round-robin)
    signal r_rd_last, r_wr_last : own_s_t := (others => G_NM-1);

    -- Sinais combinacionais
    signal s_ar_hs, s_r_hs, s_aw_hs, s_w_hs, s_b_hs : sl_m_t;
    signal s_ar_dec, s_w_dec                         : tgt_m_t;
    signal s_rd_grant, s_wr_grant                    : sl_s_t;  -- Árbitro do subordinado escolheu um gerenciador
    signal s_rd_own, s_wr_own                        : own_s_t; -- Gerenciador escolhido (válido com grant)

    -- Escolhe o gerenciador: prioridade fixa (menor índice) ou rotativa a partir do último servido
    function escolhe(cand : sl_m_t; last : midx_t; rr : boolean) return integer is
        variable idx : integer;
    begin
        for k in 0 to G_NM-1 loop
            if rr then
                idx := (last + 1 + k) mod G_NM;
            else
                idx := k;
            end if;
            if cand(idx) = '1' then
                return idx;
            end if;
        end loop;
        return -1;
    end function;

begin

    -- =============================================================================================================
    -- Slices dos gerenciadores
    -- =============================================================================================================

    GEN_MANAGERS: for m in 0 to G_NM-1 generate
        signal s_r_out : std_logic_vector(33 downto 0);
        signal s_b_out : std_logic_vector( 1 downto 0);
    begin
        U_AR: entity work.axil_slice
            generic map (G_WIDTH => 35, G_EN => G_SLICE_REQ)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => m_req_i(m).arvalid, s_ready_o => m_rsp_o(m).arready,
                      s_data_i  => m_req_i(m).araddr & m_req_i(m).arprot,
                      m_valid_o => mi_ar_valid(m), m_ready_i => mi_ar_ready(m), m_data_o => mi_ar_data(m));

        U_AW: entity work.axil_slice
            generic map (G_WIDTH => 35, G_EN => G_SLICE_REQ)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => m_req_i(m).awvalid, s_ready_o => m_rsp_o(m).awready,
                      s_data_i  => m_req_i(m).awaddr & m_req_i(m).awprot,
                      m_valid_o => mi_aw_valid(m), m_ready_i => mi_aw_ready(m), m_data_o => mi_aw_data(m));

        U_W: entity work.axil_slice
            generic map (G_WIDTH => 36, G_EN => G_SLICE_REQ)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => m_req_i(m).wvalid, s_ready_o => m_rsp_o(m).wready,
                      s_data_i  => m_req_i(m).wdata & m_req_i(m).wstrb,
                      m_valid_o => mi_w_valid(m), m_ready_i => mi_w_ready(m), m_data_o => mi_w_data(m));

        U_R: entity work.axil_slice
            generic map (G_WIDTH => 34, G_EN => G_SLICE_RSP)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => mi_r_valid(m), s_ready_o => mi_r_ready(m), s_data_i => mi_r_data(m),
                      m_valid_o => m_rsp_o(m).rvalid, m_ready_i => m_req_i(m).rready, m_data_o => s_r_out);

        U_B: entity work.axil_slice
            generic map (G_WIDTH => 2, G_EN => G_SLICE_RSP)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => mi_b_valid(m), s_ready_o => mi_b_ready(m), s_data_i => mi_b_data(m),
                      m_valid_o => m_rsp_o(m).bvalid, m_ready_i => m_req_i(m).bready, m_data_o => s_b_out);

        m_rsp_o(m).rdata <= s_r_out(33 downto 2);
        m_rsp_o(m).rresp <= s_r_out( 1 downto 0);
        m_rsp_o(m).bresp <= s_b_out;
    end generate;

    -- =============================================================================================================
    -- Slices dos subordinados
    -- =============================================================================================================

    GEN_SUBORDINATES: for s in valid_axi_subordinate_t generate
        signal s_ar_out, s_aw_out : std_logic_vector(34 downto 0);
        signal s_w_out            : std_logic_vector(35 downto 0);
        signal s_r_out            : std_logic_vector(33 downto 0);
        signal s_b_out            : std_logic_vector( 1 downto 0);
    begin
        U_AR: entity work.axil_slice
            generic map (G_WIDTH => 35, G_EN => G_SLICE_SUB)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => so_ar_valid(s), s_ready_o => so_rsp(s).arready,
                      s_data_i  => so_ar_data(s),
                      m_valid_o => s_req_o(s).arvalid, m_ready_i => s_rsp_i(s).arready, m_data_o => s_ar_out);

        U_AW: entity work.axil_slice
            generic map (G_WIDTH => 35, G_EN => G_SLICE_SUB)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => so_aw_valid(s), s_ready_o => so_rsp(s).awready,
                      s_data_i  => so_aw_data(s),
                      m_valid_o => s_req_o(s).awvalid, m_ready_i => s_rsp_i(s).awready, m_data_o => s_aw_out);

        U_W: entity work.axil_slice
            generic map (G_WIDTH => 36, G_EN => G_SLICE_SUB)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => so_w_valid(s), s_ready_o => so_rsp(s).wready,
                      s_data_i  => so_w_data(s),
                      m_valid_o => s_req_o(s).wvalid, m_ready_i => s_rsp_i(s).wready, m_data_o => s_w_out);

        U_R: entity work.axil_slice
            generic map (G_WIDTH => 34, G_EN => G_SLICE_SUB)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => s_rsp_i(s).rvalid, s_ready_o => s_req_o(s).rready,
                      s_data_i  => s_rsp_i(s).rdata & s_rsp_i(s).rresp,
                      m_valid_o => so_rsp(s).rvalid, m_ready_i => so_r_ready(s), m_data_o => s_r_out);

        U_B: entity work.axil_slice
            generic map (G_WIDTH => 2, G_EN => G_SLICE_SUB)
            port map (clk_i => clk_i, rst_i => rst_i,
                      s_valid_i => s_rsp_i(s).bvalid, s_ready_o => s_req_o(s).bready, s_data_i => s_rsp_i(s).bresp,
                      m_valid_o => so_rsp(s).bvalid, m_ready_i => so_b_ready(s), m_data_o => s_b_out);

        s_req_o(s).araddr <= s_ar_out(34 downto 3);
        s_req_o(s).arprot <= s_ar_out( 2 downto 0);
        s_req_o(s).awaddr <= s_aw_out(34 downto 3);
        s_req_o(s).awprot <= s_aw_out( 2 downto 0);
        s_req_o(s).wdata  <= s_w_out(35 downto 4);
        s_req_o(s).wstrb  <= s_w_out( 3 downto 0);
        so_rsp(s).rdata   <= s_r_out(33 downto 2);
        so_rsp(s).rresp   <= s_r_out( 1 downto 0);
        so_rsp(s).bresp   <= s_b_out;
    end generate;

    -- =============================================================================================================
    -- Leitura: decodificação, arbitragem e roteamento
    -- =============================================================================================================

    P_READ: process(all)
        variable v_dec     : tgt_m_t;
        variable v_ok      : sl_m_t;           -- Gerenciador pode emitir para o destino decodificado
        variable v_cand    : sl_m_t;
        variable v_lock    : boolean;
        variable v_own     : integer;
        variable v_grant   : sl_s_t;
        variable v_owner   : own_s_t;
        variable v_ar_rdy  : sl_m_t;
        variable v_wait    : boolean;
        variable v_r_vld   : sl_m_t;
        variable v_r_data  : a34_m_t;
    begin
        for m in 0 to G_NM-1 loop
            v_dec(m) := decodifica_axi(mi_ar_data(m)(34 downto 3));
            if r_rd_cnt(m) = 0 then
                v_ok(m) := '1';
            elsif r_rd_tgt(m) = v_dec(m) and r_rd_cnt(m) < G_MAX_PEND then
                v_ok(m) := '1';
            else
                v_ok(m) := '0';
            end if;
            v_ar_rdy(m) := '0';
        end loop;

        -- Árbitro de cada subordinado
        for s in valid_axi_subordinate_t loop
            v_lock := false;
            v_own  := -1;
            for m in 0 to G_NM-1 loop
                if r_rd_tgt(m) = s and r_rd_cnt(m) /= 0 then
                    v_lock := true;
                    v_own  := m;
                end if;
            end loop;
            v_wait := false;
            for m in 0 to G_NM-1 loop
                if mi_ar_valid(m) = '1' and v_dec(m) = s and v_ok(m) = '1' and (not v_lock or v_own = m) then
                    v_cand(m) := '1';
                else
                    v_cand(m) := '0';
                end if;
                -- Outro gerenciador quer este subordinado e espera o dono atual terminar
                if G_ROUND_ROBIN and v_lock and m /= v_own and mi_ar_valid(m) = '1' and v_dec(m) = s and
                   v_ok(m) = '1' then
                    v_wait := true;
                end if;
            end loop;
            if v_lock then
                v_owner(s) := v_own;
                if v_wait then
                    v_grant(s) := '0';
                else
                    v_grant(s) := v_cand(v_own);
                end if;
            else
                v_own := escolhe(v_cand, r_rd_last(s), G_ROUND_ROBIN);
                if v_own >= 0 then
                    v_owner(s) := v_own;
                    v_grant(s) := '1';
                else
                    v_owner(s) := 0;
                    v_grant(s) := '0';
                end if;
            end if;

            so_ar_data(s)  <= mi_ar_data(v_owner(s));
            so_ar_valid(s) <= v_grant(s);
            if v_grant(s) = '1' then
                v_ar_rdy(v_owner(s)) := so_rsp(s).arready;
            end if;
        end loop;

        -- DECERR: o crossbar aceita o pedido na hora
        for m in 0 to G_NM-1 loop
            if mi_ar_valid(m) = '1' and v_dec(m) = AXS_NONE and v_ok(m) = '1' then
                v_ar_rdy(m) := '1';
            end if;
        end loop;

        -- Respostas: cada gerenciador ouve o subordinado em que tem leituras pendentes
        for m in 0 to G_NM-1 loop
            v_r_vld(m)  := '0';
            v_r_data(m) := (others => '0');
            if r_rd_cnt(m) /= 0 then
                if r_rd_tgt(m) = AXS_NONE then
                    v_r_vld(m)  := '1';
                    v_r_data(m) := (33 downto 2 => '0') & C_AXI_DECERR;
                else
                    v_r_vld(m)  := so_rsp(r_rd_tgt(m)).rvalid;
                    v_r_data(m) := so_rsp(r_rd_tgt(m)).rdata & so_rsp(r_rd_tgt(m)).rresp;
                end if;
            end if;
        end loop;

        -- RREADY de cada subordinado: o do gerenciador que o ocupa
        for s in valid_axi_subordinate_t loop
            so_r_ready(s) <= '0';
            for m in 0 to G_NM-1 loop
                if r_rd_tgt(m) = s and r_rd_cnt(m) /= 0 then
                    so_r_ready(s) <= mi_r_ready(m);
                end if;
            end loop;
        end loop;

        s_ar_dec   <= v_dec;
        s_rd_grant <= v_grant;
        s_rd_own   <= v_owner;
        for m in 0 to G_NM-1 loop
            mi_ar_ready(m) <= v_ar_rdy(m);
            mi_r_valid(m)  <= v_r_vld(m);
            mi_r_data(m)   <= v_r_data(m);
            s_ar_hs(m)     <= mi_ar_valid(m) and v_ar_rdy(m);
            s_r_hs(m)      <= v_r_vld(m) and mi_r_ready(m);
        end loop;
    end process;

    -- =============================================================================================================
    -- Escrita: decodificação, arbitragem e roteamento
    -- =============================================================================================================

    P_WRITE: process(all)
        variable v_dec    : tgt_m_t;
        variable v_aw_req : sl_m_t;            -- AW da escrita atual ainda não aceito
        variable v_w_req  : sl_m_t;            -- W da escrita atual ainda não aceito (e o AW já chegou)
        variable v_half   : sl_m_t;            -- Escrita comprometida com metade pendente
        variable v_ok     : sl_m_t;
        variable v_cand   : sl_m_t;
        variable v_lock   : boolean;
        variable v_own    : integer;
        variable v_grant  : sl_s_t;
        variable v_owner  : own_s_t;
        variable v_aw_rdy : sl_m_t;
        variable v_wait   : boolean;
        variable v_w_rdy  : sl_m_t;
        variable v_b_vld  : sl_m_t;
        variable v_b_data : a2_m_t;
    begin
        for m in 0 to G_NM-1 loop
            v_half(m) := r_aw_done(m) or r_w_done(m);
            if v_half(m) = '1' then
                v_dec(m) := r_wr_tgt(m);
            else
                v_dec(m) := decodifica_axi(mi_aw_data(m)(34 downto 3));
            end if;
            v_aw_req(m) := mi_aw_valid(m) and not r_aw_done(m);
            v_w_req(m)  := mi_w_valid(m) and not r_w_done(m) and (mi_aw_valid(m) or r_aw_done(m));
            if v_half(m) = '1' or r_wr_cnt(m) = 0 then
                v_ok(m) := '1';
            elsif r_wr_tgt(m) = v_dec(m) and r_wr_cnt(m) < G_MAX_PEND then
                v_ok(m) := '1';
            else
                v_ok(m) := '0';
            end if;
            v_aw_rdy(m) := '0';
            v_w_rdy(m)  := '0';
        end loop;

        for s in valid_axi_subordinate_t loop
            v_lock := false;
            v_own  := -1;
            for m in 0 to G_NM-1 loop
                if r_wr_tgt(m) = s and r_wr_cnt(m) /= 0 then
                    v_lock := true;
                    v_own  := m;
                end if;
            end loop;
            v_wait := false;
            for m in 0 to G_NM-1 loop
                if (v_aw_req(m) = '1' or v_w_req(m) = '1') and v_dec(m) = s and v_ok(m) = '1' and
                   (not v_lock or v_own = m) then
                    v_cand(m) := '1';
                else
                    v_cand(m) := '0';
                end if;
                if G_ROUND_ROBIN and v_lock and m /= v_own and (v_aw_req(m) = '1' or v_w_req(m) = '1') and
                   v_dec(m) = s and v_ok(m) = '1' then
                    v_wait := true;
                end if;
            end loop;
            if v_lock then
                v_owner(s) := v_own;
                -- A metade que falta de uma escrita já comprometida (AW sem W, ou o contrário) sempre passa
                if v_wait and v_half(v_own) = '0' then
                    v_grant(s) := '0';
                else
                    v_grant(s) := v_cand(v_own);
                end if;
            else
                v_own := escolhe(v_cand, r_wr_last(s), G_ROUND_ROBIN);
                if v_own >= 0 then
                    v_owner(s) := v_own;
                    v_grant(s) := '1';
                else
                    v_owner(s) := 0;
                    v_grant(s) := '0';
                end if;
            end if;

            so_aw_data(s)  <= mi_aw_data(v_owner(s));
            so_w_data(s)   <= mi_w_data(v_owner(s));
            so_aw_valid(s) <= v_grant(s) and v_aw_req(v_owner(s));
            so_w_valid(s)  <= v_grant(s) and v_w_req(v_owner(s));
            if v_grant(s) = '1' then
                v_aw_rdy(v_owner(s)) := so_rsp(s).awready and v_aw_req(v_owner(s));
                v_w_rdy(v_owner(s))  := so_rsp(s).wready and v_w_req(v_owner(s));
            end if;
        end loop;

        -- DECERR: AW e W aceitos juntos, na hora
        for m in 0 to G_NM-1 loop
            if v_dec(m) = AXS_NONE and v_ok(m) = '1' and v_half(m) = '0' and
               mi_aw_valid(m) = '1' and mi_w_valid(m) = '1' then
                v_aw_rdy(m) := '1';
                v_w_rdy(m)  := '1';
            end if;
        end loop;

        for m in 0 to G_NM-1 loop
            v_b_vld(m)  := '0';
            v_b_data(m) := C_AXI_OKAY;
            if r_wr_cnt(m) /= 0 then
                if r_wr_tgt(m) = AXS_NONE then
                    v_b_vld(m)  := '1';
                    v_b_data(m) := C_AXI_DECERR;
                else
                    v_b_vld(m)  := so_rsp(r_wr_tgt(m)).bvalid;
                    v_b_data(m) := so_rsp(r_wr_tgt(m)).bresp;
                end if;
            end if;
        end loop;

        for s in valid_axi_subordinate_t loop
            so_b_ready(s) <= '0';
            for m in 0 to G_NM-1 loop
                if r_wr_tgt(m) = s and r_wr_cnt(m) /= 0 then
                    so_b_ready(s) <= mi_b_ready(m);
                end if;
            end loop;
        end loop;

        s_w_dec    <= v_dec;
        s_wr_grant <= v_grant;
        s_wr_own   <= v_owner;
        for m in 0 to G_NM-1 loop
            mi_aw_ready(m) <= v_aw_rdy(m);
            mi_w_ready(m)  <= v_w_rdy(m);
            mi_b_valid(m)  <= v_b_vld(m);
            mi_b_data(m)   <= v_b_data(m);
            s_aw_hs(m)     <= mi_aw_valid(m) and v_aw_rdy(m);
            s_w_hs(m)      <= mi_w_valid(m) and v_w_rdy(m);
            s_b_hs(m)      <= v_b_vld(m) and mi_b_ready(m);
        end loop;
    end process;

    -- =============================================================================================================
    -- Estado
    -- =============================================================================================================

    P_REGS: process(clk_i)
        variable v_cnt  : integer;
        variable v_half : std_logic;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_rd_tgt  <= (others => AXS_NONE);
                r_rd_cnt  <= (others => 0);
                r_wr_tgt  <= (others => AXS_NONE);
                r_wr_cnt  <= (others => 0);
                r_aw_done <= (others => '0');
                r_w_done  <= (others => '0');
                r_rd_last <= (others => G_NM-1);
                r_wr_last <= (others => G_NM-1);
            else
                for m in 0 to G_NM-1 loop
                    -- Leitura: +1 a cada AR aceito, -1 a cada R entregue
                    v_cnt := r_rd_cnt(m);
                    if s_ar_hs(m) = '1' then
                        r_rd_tgt(m) <= s_ar_dec(m);
                        v_cnt := v_cnt + 1;
                    end if;
                    if s_r_hs(m) = '1' then
                        v_cnt := v_cnt - 1;
                    end if;
                    r_rd_cnt(m) <= v_cnt;

                    -- Escrita: +1 quando a escrita se compromete (primeira metade aceita), -1 a cada B
                    v_half := r_aw_done(m) or r_w_done(m);
                    v_cnt  := r_wr_cnt(m);
                    if v_half = '0' and (s_aw_hs(m) = '1' or s_w_hs(m) = '1') then
                        r_wr_tgt(m) <= s_w_dec(m);
                        v_cnt := v_cnt + 1;
                    end if;
                    if s_b_hs(m) = '1' then
                        v_cnt := v_cnt - 1;
                    end if;
                    r_wr_cnt(m) <= v_cnt;

                    if r_aw_done(m) = '1' then
                        if s_w_hs(m) = '1' then
                            r_aw_done(m) <= '0';
                        end if;
                    elsif r_w_done(m) = '1' then
                        if s_aw_hs(m) = '1' then
                            r_w_done(m) <= '0';
                        end if;
                    else
                        if s_aw_hs(m) = '1' and s_w_hs(m) = '0' then
                            r_aw_done(m) <= '1';
                        elsif s_w_hs(m) = '1' and s_aw_hs(m) = '0' then
                            r_w_done(m) <= '1';
                        end if;
                    end if;
                end loop;

                for s in valid_axi_subordinate_t loop
                    if s_rd_grant(s) = '1' and s_ar_hs(s_rd_own(s)) = '1' then
                        r_rd_last(s) <= s_rd_own(s);
                    end if;
                    if s_wr_grant(s) = '1' and (s_aw_hs(s_wr_own(s)) = '1' or s_w_hs(s_wr_own(s)) = '1') then
                        r_wr_last(s) <= s_wr_own(s);
                    end if;
                end loop;
            end if;
        end if;
    end process;

end architecture;
