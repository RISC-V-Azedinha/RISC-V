------------------------------------------------------------------------------------------------------------------
-- File: ddr2_cache.vhd
--
-- Cache da DDR2, dentro do controlador (etapa 2b do plano da memória, #106). Fica entre o SoC e a porta AXI4 de
-- 128 bits do MIG (que está no topo da placa, atrás do conversor de relógio).
--
-- Organização: 8 KB, mapeamento direto, 256 linhas de 32 bytes (duas batidas de 128 bits), write-back.
--     endereço (27 bits): tag [26:13] | linha [12:5] | batida [4] | palavra na batida [3:2] | byte [1:0]
--
-- Duas portas, cada uma com a sua máquina de falta: uma falta de uma não para os acertos da outra.
--
--   CPU (vld/rdy do bus_pkg, direto do roteador): um acerto, leitura ou escrita, responde no ciclo seguinte. O rdy
--   sai de um registrador: a comparação da tag não entra no caminho do rdy até o núcleo (que fecha o PC).
--   A escrita que acerta é registrada e grava a BRAM no ciclo seguinte (o da resposta), e a leitura da BRAM é
--   feita sempre que a máquina está livre: a comparação da tag não chega aos pinos da BRAM. Numa falta, a linha antiga, se suja, volta para a DDR2 (uma
--   rajada de 2 batidas), a nova vem numa rajada de 2 batidas, e o pedido, que continua na porta, acerta.
--
--   Busca de instruções (só leitura, direto do roteador), na mesma máquina de falta que os dados da CPU e com
--   prioridade menor que eles. Um acerto responde no ciclo seguinte; com G_PIPE_I, um pedido por ciclo. Um pedido
--   que não é atendido (falta, dado da CPU no mesmo ciclo) fica sem resposta, e o núcleo pipeline o refaz; o
--   multiciclo segura o pedido até a resposta.
--
--   DMA (AXI4-Lite, no crossbar). Não aloca linhas: uma cópia grande não expulsa o que a CPU está usando.
--     - leitura que acerta: da cache; que falta: a linha vem para um buffer de linha (uma rajada) e as leituras
--       seguintes da mesma linha saem dele;
--     - escrita que acerta: na cache (a linha fica suja); que falta: direto na DDR2, uma batida com wstrb.
--
-- Os canais AR e AW/W do AXI4 são divididos em rodízio entre as duas máquinas, com ID 0 (CPU) e ID 1 (DMA); R e B
-- voltam pelo ID. Cada máquina tem no máximo uma leitura e uma escrita pendentes.
--
-- Coerência entre as duas portas (as duas passam pela mesma cache, e o software não precisa de nada):
--   - o DMA só escreve direto na DDR2 com a máquina da CPU parada, e a CPU só começa uma falta com o DMA fora de
--     uma escrita (D_WR, D_WR2, D_WMISS, D_WB): o preenchimento de uma linha nunca lê a DDR2 antes de uma escrita do DMA que veio antes;
--   - enquanto a linha antiga volta para a DDR2, o DMA não escreve nela; durante o preenchimento, a linha fica
--     inválida (o DMA erra e espera, se for escrita);
--   - o buffer de linha do DMA é descartado quando alguém escreve na linha dele;
--   - as duas portas nunca usam o mesmo endereço da BRAM no mesmo ciclo: a CPU espera um ciclo.
--
-- Endereço além do tamanho (addr[27] = 1): DECERR na porta do DMA. A porta da CPU só recebe endereços válidos
-- (o roteador manda os outros pelo crossbar).
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.bus_pkg.all;

entity ddr2_cache is
    generic (
        G_PIPE_I  : boolean := true        -- Busca em pipeline: um pedido por ciclo (sem a guarda do ciclo da resposta)
    );
    port (
        clk_i     : in  std_logic;
        rst_i     : in  std_logic;

        -- Porta da CPU (vld/rdy; o pedido fica estável até rdy)
        cpu_req_i : in  bus_req_t;
        cpu_rsp_o : out bus_rsp_t;

        -- Busca de instruções (só leitura; um pedido sem resposta no ciclo seguinte é refeito pelo núcleo)
        if_req_i  : in  bus_req_t := (addr => (others => '0'), data => (others => '0'), we => "0000", vld => '0');
        if_rsp_o  : out bus_rsp_t;

        -- Porta do DMA (subordinado AXI4-Lite no crossbar)
        s_axil_i  : in  axil_req_t;
        s_axil_o  : out axil_rsp_t;

        -- Gerenciador AXI4 de 128 bits (MIG, pelo conversor de relógio)
        m_axi_o   : out axi4_req_t;
        m_axi_i   : in  axi4_rsp_t
    );
end entity;

architecture rtl of ddr2_cache is

    constant C_LINES  : natural := 256;
    constant C_IDX_W  : natural := 8;
    constant C_TAG_W  : natural := C_AXI4_ADDR_W - 13;                -- 14

    subtype idx_t  is unsigned(C_IDX_W - 1 downto 0);
    subtype tag_t  is std_logic_vector(C_TAG_W - 1 downto 0);
    subtype line_t is std_logic_vector(C_AXI4_ADDR_W - 6 downto 0);  -- tag & linha (endereço da linha)
    subtype beat_t is std_logic_vector(127 downto 0);

    function idx_of(a : std_logic_vector) return idx_t is
    begin
        return unsigned(a(12 downto 5));
    end function;

    function tag_of(a : std_logic_vector) return tag_t is
    begin
        return a(C_AXI4_ADDR_W - 1 downto 13);
    end function;

    function line_of(a : std_logic_vector) return line_t is
    begin
        return a(C_AXI4_ADDR_W - 1 downto 5);
    end function;

    function bool_to_sl(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

    -- wstrb de 16 bytes com a máscara da palavra na faixa addr[3:2]
    function strb16(lane : std_logic_vector(1 downto 0); we : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable v : std_logic_vector(15 downto 0) := (others => '0');
    begin
        v(4 * to_integer(unsigned(lane)) + 3 downto 4 * to_integer(unsigned(lane))) := we;
        return v;
    end function;

    -- ============================================================================================================
    -- Tags (RAM distribuída: uma escrita, pela máquina da CPU, e duas leituras assíncronas) e bits de sujeira
    -- ============================================================================================================
    type tagram_t is array (0 to C_LINES - 1) of std_logic_vector(C_TAG_W downto 0);   -- valid & tag
    signal r_tagram : tagram_t := (others => (others => '0'));
    attribute ram_style : string;
    attribute ram_style of r_tagram : signal is "distributed";
    signal r_dirty  : std_logic_vector(C_LINES - 1 downto 0) := (others => '0');

    signal s_tw_en   : std_logic;
    signal s_tw_idx  : idx_t;
    signal s_tw_val  : std_logic_vector(C_TAG_W downto 0);

    -- ============================================================================================================
    -- Dados: 512 × 128 bits (índice = linha & batida), duas portas com escrita por byte
    -- ============================================================================================================
    signal s_a_en, s_b_en       : std_logic;
    signal s_a_addr, s_b_addr   : unsigned(8 downto 0);
    signal s_a_we, s_b_we       : std_logic_vector(15 downto 0);
    signal s_a_wd, s_b_wd       : beat_t;
    signal s_a_q, s_b_q         : beat_t;

    -- ============================================================================================================
    -- Máquina da CPU
    -- ============================================================================================================
    type c_state_t is (C_IDLE, C_WB_RD0, C_WB_RD1, C_WB_AW, C_WB_B, C_RF_AR, C_RF_R);
    signal r_c_st     : c_state_t := C_IDLE;
    signal r_c_rsp    : std_logic := '0';                             -- Ciclo da resposta de um acerto
    signal r_c_idx    : idx_t := (others => '0');                     -- Linha da falta
    signal r_c_vtag   : tag_t := (others => '0');                     -- Tag da linha antiga (escrita de volta)
    signal r_c_ntag   : tag_t := (others => '0');                     -- Tag da linha nova
    signal r_c_beat   : std_logic := '0';
    signal r_wb       : beat_t := (others => '0');                    -- Batida 0 da linha antiga
    signal r_wb1      : beat_t := (others => '0');                    -- Batida 1
    signal s_c_tv     : std_logic_vector(C_TAG_W downto 0);
    signal s_c_hit    : std_logic;
    signal s_c_new    : std_logic;
    signal s_c_dnew   : std_logic;                                    -- Pedido novo de dados
    signal s_c_inew   : std_logic;                                    -- Pedido novo de busca (sem dado no ciclo)
    signal s_c_addr   : std_logic_vector(31 downto 0);                -- Endereço do pedido atendido
    signal s_c_if_hit : std_logic;
    signal r_i_rsp    : std_logic := '0';
    signal r_c_lsel   : std_logic_vector(3 downto 0) := "0001";       -- Palavra da resposta, em one-hot
    signal r_i_lsel   : std_logic_vector(3 downto 0) := "0001";
    signal r_c_wpend  : std_logic := '0';                             -- Escrita que acertou, a gravar neste ciclo
    signal r_c_wrow   : unsigned(8 downto 0) := (others => '0');
    signal r_c_wstrb  : std_logic_vector(15 downto 0) := (others => '0');
    signal r_c_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_c_wline  : line_t := (others => '0');                    -- Linha da escrita (buffer do DMA)
    signal r_c_vdirty : std_logic := '0';                             -- A linha da falta está válida e suja
    signal r_c_missq  : std_logic := '0';                             -- Falta no ciclo anterior (a decidir agora)
    signal r_d_dpend  : std_logic := '0';                             -- O DMA sujou uma linha no ciclo anterior
    signal r_d_didx   : idx_t := (others => '0');
    signal s_d_blk    : std_logic;                                    -- O DMA espera: a CPU grava a mesma batida
    signal s_c_conf   : std_logic;                                    -- Mesmo endereço da BRAM que o DMA
    signal s_c_rd_hit : std_logic;
    signal s_c_wr_hit : std_logic;
    signal s_c_miss   : std_logic;

    -- ============================================================================================================
    -- Máquina do DMA
    -- ============================================================================================================
    type d_state_t is (D_IDLE, D_RD, D_RD2, D_RD_Q, D_RMISS, D_RFILL, D_WR, D_WR2, D_WMISS, D_WB, D_RESP_R, D_RESP_B);
    signal r_d_st     : d_state_t := D_IDLE;
    signal r_d_addr   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_d_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_d_wstrb  : std_logic_vector( 3 downto 0) := (others => '0');
    signal r_d_rdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_d_resp   : std_logic_vector( 1 downto 0) := C_AXI_OKAY;
    signal r_d_prio_w : std_logic := '0';                             -- Rodízio entre leitura e escrita aceitas
    signal s_d_tv     : std_logic_vector(C_TAG_W downto 0);
    signal s_d_hit    : std_logic;
    signal r_d_hit    : std_logic := '0';                             -- s_d_hit do ciclo anterior (D_RD/D_WR)
    signal s_d_tagw   : std_logic;                                    -- A CPU grava a tag da linha do DMA agora
    signal s_d_ar_hs  : std_logic;
    signal s_d_aw_hs  : std_logic;

    -- Buffer de linha do DMA
    signal r_lb       : std_logic_vector(255 downto 0) := (others => '0');
    signal r_lb_line  : line_t := (others => '0');
    signal r_lb_vld   : std_logic := '0';
    signal r_lb_kill  : std_logic := '0';                             -- Escrita na linha durante o preenchimento
    signal r_lb_beat  : std_logic := '0';
    signal s_lb_hit   : std_logic;
    signal s_lb_inval : std_logic;                                    -- Alguém escreve na linha do buffer

    -- ============================================================================================================
    -- Canais AXI4 compartilhados (rodízio)
    -- ============================================================================================================
    signal s_c_arreq, s_d_arreq : std_logic;
    signal r_ar_vld   : std_logic := '0';
    signal r_ar_own   : std_logic := '0';                             -- 0 CPU, 1 DMA
    signal r_ar_last  : std_logic := '1';
    signal r_ar_addr  : std_logic_vector(C_AXI4_ADDR_W - 1 downto 0) := (others => '0');
    signal s_c_ar_gnt, s_d_ar_gnt : std_logic;                        -- AR aceito pelo MIG neste ciclo

    signal s_c_wreq, s_d_wreq : std_logic;
    signal r_w_busy   : std_logic := '0';
    signal r_w_own    : std_logic := '0';
    signal r_w_last   : std_logic := '1';
    signal r_aw_done  : std_logic := '0';
    signal r_w_done   : std_logic := '0';
    signal r_w_beat   : std_logic := '0';
    signal r_aw_addr  : std_logic_vector(C_AXI4_ADDR_W - 1 downto 0) := (others => '0');
    signal r_aw_len   : std_logic_vector(7 downto 0) := (others => '0');
    signal s_wdata    : beat_t;
    signal s_wstrb    : std_logic_vector(15 downto 0);
    signal s_wlast    : std_logic;
    signal s_w_fim    : std_logic;                                    -- AW e todas as W aceitas neste ciclo
    signal s_c_w_fim, s_d_w_fim : std_logic;

    signal s_r_c, s_r_d : std_logic;                                  -- Batida de R para a CPU / para o DMA
    signal s_b_c, s_b_d : std_logic;

begin

    -- ============================================================================================================
    -- Memória de dados
    -- ============================================================================================================
    GEN_LANES: for l in 0 to 3 generate
        type lane_t is array (0 to 511) of std_logic_vector(31 downto 0);
        shared variable ram : lane_t := (others => (others => '0'));
        attribute ram_style of ram : variable is "block";
    begin
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if s_a_en = '1' then
                    s_a_q(32 * l + 31 downto 32 * l) <= ram(to_integer(s_a_addr));
                    for i in 0 to 3 loop
                        if s_a_we(4 * l + i) = '1' then
                            ram(to_integer(s_a_addr))(8 * i + 7 downto 8 * i) := s_a_wd(32 * l + 8 * i + 7 downto 32 * l + 8 * i);
                        end if;
                    end loop;
                end if;
            end if;
        end process;

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if s_b_en = '1' then
                    s_b_q(32 * l + 31 downto 32 * l) <= ram(to_integer(s_b_addr));
                    for i in 0 to 3 loop
                        if s_b_we(4 * l + i) = '1' then
                            ram(to_integer(s_b_addr))(8 * i + 7 downto 8 * i) := s_b_wd(32 * l + 8 * i + 7 downto 32 * l + 8 * i);
                        end if;
                    end loop;
                end if;
            end if;
        end process;
    end generate;

    -- Tags: escrita só pela máquina da CPU (invalida no começo do preenchimento, grava no fim)
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if s_tw_en = '1' then
                r_tagram(to_integer(s_tw_idx)) <= s_tw_val;
            end if;
        end if;
    end process;

    s_c_tv <= r_tagram(to_integer(idx_of(s_c_addr)));
    s_d_tv <= r_tagram(to_integer(idx_of(r_d_addr)));

    -- ============================================================================================================
    -- Porta da CPU
    -- ============================================================================================================
    -- Dados primeiro (são de uma instrução mais antiga); a busca usa os ciclos livres
    s_c_dnew <= cpu_req_i.vld and not r_c_rsp and not r_c_missq when r_c_st = C_IDLE else '0';
    s_c_inew <= if_req_i.vld and (not r_i_rsp or bool_to_sl(G_PIPE_I)) and not s_c_dnew and not r_c_wpend and
                not r_c_missq when r_c_st = C_IDLE else '0';
    s_c_new  <= s_c_dnew or s_c_inew;
    s_c_addr <= cpu_req_i.addr when s_c_dnew = '1' else if_req_i.addr;

    s_c_hit  <= '1' when s_c_tv(C_TAG_W) = '1' and s_c_tv(C_TAG_W - 1 downto 0) = tag_of(s_c_addr) else '0';
    s_c_conf <= '1' when s_b_en = '1' and s_b_addr = unsigned(s_c_addr(12 downto 4)) else '0';

    s_c_rd_hit <= s_c_dnew and s_c_hit and not s_c_conf when cpu_req_i.we = "0000" else '0';
    s_c_wr_hit <= s_c_dnew and s_c_hit and not s_c_conf when cpu_req_i.we /= "0000" else '0';
    s_c_if_hit <= s_c_inew and s_c_hit and not s_c_conf;
    -- Falta: só com o DMA fora de uma escrita (veja a coerência no cabeçalho)
    -- (e sem um bit de sujeira do DMA a gravar: a decisão de escrever a linha de volta o lê)
    s_c_miss   <= s_c_new and not s_c_hit and not r_d_dpend
                  when r_d_st /= D_WR and r_d_st /= D_WR2 and r_d_st /= D_WMISS and r_d_st /= D_WB else '0';

    cpu_rsp_o.rdy  <= r_c_rsp;
    if_rsp_o.rdy   <= r_i_rsp;
    -- A palavra da batida por AND-OR com a seleção em one-hot: um nível de lógica entre a BRAM e o núcleo
    process(all)
        variable v_c, v_i : std_logic_vector(31 downto 0);
    begin
        v_c := (others => '0');
        v_i := (others => '0');
        for k in 0 to 3 loop
            v_c := v_c or (s_a_q(32 * k + 31 downto 32 * k) and (31 downto 0 => r_c_lsel(k)));
            v_i := v_i or (s_a_q(32 * k + 31 downto 32 * k) and (31 downto 0 => r_i_lsel(k)));
        end loop;
        cpu_rsp_o.data <= v_c;
        if_rsp_o.data  <= v_i;
    end process;

    -- Porta A da BRAM: acertos da CPU, leitura da linha antiga e preenchimento
    process(all)
    begin
        s_a_en   <= '0';
        s_a_we   <= (others => '0');
        s_a_addr <= unsigned(s_c_addr(12 downto 4));
        s_a_wd   <= cpu_req_i.data & cpu_req_i.data & cpu_req_i.data & cpu_req_i.data;
        case r_c_st is
            when C_IDLE =>
                -- A escrita que acertou no ciclo anterior; senão, lê o endereço do pedido (o acerto decide depois
                -- se a resposta vale)
                s_a_en <= '1';
                if r_c_wpend = '1' then
                    s_a_addr <= r_c_wrow;
                    s_a_we   <= r_c_wstrb;
                    s_a_wd   <= r_c_wdata & r_c_wdata & r_c_wdata & r_c_wdata;
                end if;
            when C_WB_RD0 =>
                s_a_en   <= '1';
                s_a_addr <= r_c_idx & '0';
            when C_WB_RD1 =>
                s_a_en   <= '1';
                s_a_addr <= r_c_idx & '1';
            when C_RF_R =>
                s_a_addr <= r_c_idx & r_c_beat;
                s_a_wd   <= m_axi_i.rdata;
                if s_r_c = '1' then
                    s_a_en <= '1';
                    s_a_we <= (others => '1');
                end if;
            when others =>
                null;
        end case;
    end process;

    -- Tags: escritas da máquina da CPU
    s_tw_idx <= r_c_idx;
    s_tw_en  <= '1' when (r_c_st = C_RF_AR and s_c_ar_gnt = '1') or
                         (r_c_st = C_RF_R and s_r_c = '1' and m_axi_i.rlast = '1') else '0';
    s_tw_val <= '1' & r_c_ntag when r_c_st = C_RF_R else (others => '0');

    s_c_arreq <= '1' when r_c_st = C_RF_AR else '0';
    s_c_wreq  <= '1' when r_c_st = C_WB_AW else '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_c_st    <= C_IDLE;
                r_c_rsp   <= '0';
                r_i_rsp   <= '0';
                r_c_missq <= '0';
            else
                r_c_rsp   <= s_c_rd_hit or s_c_wr_hit;
                r_i_rsp   <= s_c_if_hit;
                -- A escrita é guardada todo ciclo; só r_c_wpend depende do acerto
                r_c_wpend <= s_c_wr_hit;
                r_c_wline <= line_of(cpu_req_i.addr);
                r_c_wrow  <= unsigned(cpu_req_i.addr(12 downto 4));
                r_c_wstrb <= strb16(cpu_req_i.addr(3 downto 2), cpu_req_i.we);
                r_c_wdata <= cpu_req_i.data;
                -- A palavra da resposta, guardada todo ciclo (só vale no ciclo seguinte a um acerto)
                for k in 0 to 3 loop
                    r_c_lsel(k) <= bool_to_sl(to_integer(unsigned(cpu_req_i.addr(3 downto 2))) = k);
                    r_i_lsel(k) <= bool_to_sl(to_integer(unsigned(if_req_i.addr(3 downto 2))) = k);
                end loop;

                case r_c_st is
                    when C_IDLE =>
                        -- A falta é registrada (r_c_missq), e a máquina sai de C_IDLE no ciclo seguinte: nem a
                        -- comparação da tag nem os dados da linha chegam ao registrador de estado no mesmo ciclo.
                        -- Os dados da linha são guardados todo ciclo, menos no da decisão.
                        r_c_missq <= '0';
                        if r_c_missq = '1' then
                            if r_c_vdirty = '1' then
                                r_c_st <= C_WB_RD0;
                            else
                                r_c_st <= C_RF_AR;
                            end if;
                        else
                            r_c_missq  <= s_c_miss;
                            r_c_idx    <= idx_of(s_c_addr);
                            r_c_vtag   <= s_c_tv(C_TAG_W - 1 downto 0);
                            r_c_ntag   <= tag_of(s_c_addr);
                            r_c_vdirty <= s_c_tv(C_TAG_W) and r_dirty(to_integer(idx_of(s_c_addr)));
                        end if;
                    when C_WB_RD0 =>
                        r_c_st <= C_WB_RD1;
                    when C_WB_RD1 =>
                        r_wb   <= s_a_q;                                  -- Batida 0
                        r_c_st <= C_WB_AW;
                    when C_WB_AW =>
                        if r_c_beat = '0' then
                            r_wb1    <= s_a_q;                            -- Batida 1 (lida em C_WB_RD1)
                            r_c_beat <= '1';
                        end if;
                        if s_c_w_fim = '1' then
                            r_c_beat <= '0';
                            r_c_st   <= C_WB_B;
                        end if;
                    when C_WB_B =>
                        if s_b_c = '1' then
                            r_c_st <= C_RF_AR;
                        end if;
                    when C_RF_AR =>
                        r_c_beat <= '0';
                        if s_c_ar_gnt = '1' then
                            r_c_st <= C_RF_R;
                        end if;
                    when C_RF_R =>
                        if s_r_c = '1' then
                            r_c_beat <= not r_c_beat;
                            if m_axi_i.rlast = '1' then
                                r_c_beat <= '0';
                                r_c_st   <= C_IDLE;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- ============================================================================================================
    -- Porta do DMA
    -- ============================================================================================================
    s_d_ar_hs <= s_axil_i.arvalid when r_d_st = D_IDLE and (r_d_prio_w = '0' or s_axil_i.awvalid = '0' or s_axil_i.wvalid = '0') else '0';
    s_d_aw_hs <= s_axil_i.awvalid and s_axil_i.wvalid when r_d_st = D_IDLE and s_d_ar_hs = '0' else '0';

    s_axil_o.arready <= s_d_ar_hs;
    s_axil_o.awready <= s_d_aw_hs;
    s_axil_o.wready  <= s_d_aw_hs;
    s_axil_o.rvalid  <= '1' when r_d_st = D_RESP_R else '0';
    s_axil_o.rdata   <= r_d_rdata;
    s_axil_o.rresp   <= r_d_resp;
    s_axil_o.bvalid  <= '1' when r_d_st = D_RESP_B else '0';
    s_axil_o.bresp   <= r_d_resp;

    s_d_hit  <= '1' when s_d_tv(C_TAG_W) = '1' and s_d_tv(C_TAG_W - 1 downto 0) = tag_of(r_d_addr) else '0';
    s_lb_hit <= '1' when r_lb_vld = '1' and r_lb_line = line_of(r_d_addr) else '0';

    -- Porta B da BRAM: acertos do DMA (o endereço vem de registradores: não depende da CPU)
    s_b_addr <= unsigned(r_d_addr(12 downto 4));
    s_b_wd   <= r_d_wdata & r_d_wdata & r_d_wdata & r_d_wdata;
    -- O DMA compara a tag em D_RD/D_WR e usa o resultado registrado em D_RD2/D_WR2: a comparação não chega aos
    -- pinos da BRAM. Se a CPU grava a tag dessa linha no ciclo da comparação, ela é refeita.
    s_d_tagw <= '1' when s_tw_en = '1' and s_tw_idx = idx_of(r_d_addr) else '0';
    s_d_blk  <= '1' when r_c_wpend = '1' and r_c_wrow = unsigned(r_d_addr(12 downto 4)) else '0';
    s_b_en   <= '1' when (r_d_st = D_RD2 and r_d_hit = '1' and s_d_blk = '0') or
                         (r_d_st = D_WR2 and r_d_hit = '1' and s_d_blk = '0' and
                          not (r_c_st /= C_IDLE and r_c_idx = idx_of(r_d_addr))) else '0';
    s_b_we   <= strb16(r_d_addr(3 downto 2), r_d_wstrb)
                when r_d_st = D_WR2 and r_d_hit = '1' and s_d_blk = '0' and
                     not (r_c_st /= C_IDLE and r_c_idx = idx_of(r_d_addr))
                else (others => '0');

    s_d_arreq <= '1' when r_d_st = D_RMISS else '0';
    s_d_wreq  <= '1' when r_d_st = D_WMISS else '0';

    -- Escrita na linha do buffer, pela CPU ou pelo DMA: o buffer fica velho
    s_lb_inval <= '1' when (r_c_wpend = '1' and r_c_wline = r_lb_line) or
                           (r_d_st = D_WR and line_of(r_d_addr) = r_lb_line) else '0';

    process(clk_i)
        variable v_w : natural range 0 to 7;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_d_st    <= D_IDLE;
                r_lb_vld  <= '0';
                r_lb_kill <= '0';
                r_lb_beat <= '0';
            else

                case r_d_st is
                    when D_IDLE =>
                        if s_d_ar_hs = '1' then
                            r_d_addr   <= s_axil_i.araddr;
                            r_d_prio_w <= '1';
                            if s_axil_i.araddr(27) = '1' then
                                r_d_rdata <= (others => '0');
                                r_d_resp  <= C_AXI_DECERR;
                                r_d_st    <= D_RESP_R;
                            else
                                r_d_st <= D_RD;
                            end if;
                        elsif s_d_aw_hs = '1' then
                            r_d_addr   <= s_axil_i.awaddr;
                            r_d_wdata  <= s_axil_i.wdata;
                            r_d_wstrb  <= s_axil_i.wstrb;
                            r_d_prio_w <= '0';
                            if s_axil_i.awaddr(27) = '1' then
                                r_d_resp <= C_AXI_DECERR;
                                r_d_st   <= D_RESP_B;
                            else
                                r_d_st <= D_WR;
                            end if;
                        end if;

                    -- ------------------------------------------------------------------ leitura
                    when D_RD =>
                        r_d_resp <= C_AXI_OKAY;
                        r_d_hit  <= s_d_hit;
                        if s_d_tagw = '0' then
                            r_d_st <= D_RD2;
                        end if;
                    when D_RD2 =>
                        v_w := to_integer(unsigned(r_d_addr(4 downto 2)));
                        if r_d_hit = '1' then
                            if s_d_blk = '0' then
                                r_d_st <= D_RD_Q;                         -- Dado da BRAM no ciclo seguinte
                            else
                                r_d_st <= D_RD;                           -- A CPU grava a batida: compara de novo
                            end if;
                        elsif s_lb_hit = '1' then
                            r_d_rdata <= r_lb(32 * v_w + 31 downto 32 * v_w);
                            r_d_st    <= D_RESP_R;
                        else
                            -- O buffer passa a ser desta linha já aqui: uma escrita nela daqui em diante o descarta
                            r_lb_vld  <= '0';
                            r_lb_kill <= '0';
                            r_lb_line <= line_of(r_d_addr);
                            r_d_st    <= D_RMISS;
                        end if;
                    when D_RD_Q =>
                        v_w := to_integer(unsigned(r_d_addr(3 downto 2)));
                        r_d_rdata <= s_b_q(32 * v_w + 31 downto 32 * v_w);
                        r_d_st    <= D_RESP_R;
                    when D_RMISS =>
                        r_lb_beat <= '0';
                        if s_d_ar_gnt = '1' then
                            r_d_st <= D_RFILL;
                        end if;
                    when D_RFILL =>
                        if s_r_d = '1' then
                            if r_lb_beat = '0' then
                                r_lb(127 downto 0) <= m_axi_i.rdata;
                            else
                                r_lb(255 downto 128) <= m_axi_i.rdata;
                            end if;
                            r_lb_beat <= not r_lb_beat;
                            if m_axi_i.rresp(1) = '1' then
                                r_d_resp <= m_axi_i.rresp;
                            end if;
                            if m_axi_i.rlast = '1' then
                                -- A palavra pedida sai da batida certa; o buffer só vale se ninguém escreveu na
                                -- linha durante o preenchimento
                                v_w := to_integer(unsigned(r_d_addr(3 downto 2)));
                                if r_d_addr(4) = '1' then
                                    r_d_rdata <= m_axi_i.rdata(32 * v_w + 31 downto 32 * v_w);
                                else
                                    r_d_rdata <= r_lb(32 * v_w + 31 downto 32 * v_w);
                                end if;
                                r_lb_vld <= not r_lb_kill and not m_axi_i.rresp(1);
                                r_d_st   <= D_RESP_R;
                            end if;
                        end if;
                    when D_RESP_R =>
                        if s_axil_i.rready = '1' then
                            r_d_st <= D_IDLE;
                        end if;

                    -- ------------------------------------------------------------------ escrita
                    when D_WR =>
                        r_d_resp <= C_AXI_OKAY;
                        r_d_hit  <= s_d_hit;
                        if s_d_tagw = '0' then
                            r_d_st <= D_WR2;
                        end if;
                    when D_WR2 =>
                        -- Sem poder seguir agora, volta a D_WR e compara de novo (a tag pode mudar na espera)
                        r_d_st <= D_WR;
                        if r_d_hit = '1' then
                            if s_d_blk = '0' and not (r_c_st /= C_IDLE and r_c_idx = idx_of(r_d_addr)) then
                                r_d_st <= D_RESP_B;                       -- Escreveu na cache (s_b_we)
                            end if;
                        elsif r_c_st = C_IDLE then
                            r_d_st <= D_WMISS;                            -- Direto na DDR2, com a CPU parada
                        end if;
                    when D_WMISS =>
                        if s_d_w_fim = '1' then
                            r_d_st <= D_WB;
                        end if;
                    when D_WB =>
                        if s_b_d = '1' then
                            r_d_resp <= m_axi_i.bresp;
                            r_d_st   <= D_RESP_B;
                        end if;
                    when D_RESP_B =>
                        if s_axil_i.bready = '1' then
                            r_d_st <= D_IDLE;
                        end if;
                end case;

                -- Escrita na linha do buffer (vale sobre o case: inclusive no ciclo em que o buffer é preenchido)
                if s_lb_inval = '1' then
                    r_lb_vld  <= '0';
                    r_lb_kill <= '1';
                end if;
            end if;
        end if;
    end process;

    -- Bits de sujeira: a CPU e o DMA sujam (escrita que acerta); o fim do preenchimento limpa. Não voltam a 0 no
    -- reset: a DDR2 não é apagada, e a cache continua coerente com ela.
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            -- As duas escritas que acertam sujam a linha no ciclo seguinte, de registradores (a comparação da tag
            -- não chega ao decodificador dos 256 bits). A CPU não começa uma falta nesse ciclo: na dela, a porta
            -- está ocupada com a escrita; na do DMA, r_d_dpend a segura.
            r_d_dpend <= '0';
            if s_b_we /= x"0000" then
                r_d_dpend <= '1';
                r_d_didx  <= idx_of(r_d_addr);
            end if;
            if r_c_wpend = '1' then
                r_dirty(to_integer(r_c_wrow(8 downto 1))) <= '1';
            end if;
            if r_d_dpend = '1' then
                r_dirty(to_integer(r_d_didx)) <= '1';
            end if;
            if r_c_st = C_RF_R and s_r_c = '1' and m_axi_i.rlast = '1' then
                r_dirty(to_integer(r_c_idx)) <= '0';
            end if;
        end if;
    end process;

    -- ============================================================================================================
    -- AR: rodízio entre as faltas de leitura (linha inteira, 2 batidas de 16 bytes, INCR)
    -- ============================================================================================================
    m_axi_o.arid    <= "000" & r_ar_own;
    m_axi_o.araddr  <= r_ar_addr;
    m_axi_o.arlen   <= x"01";
    m_axi_o.arsize  <= "100";
    m_axi_o.arburst <= "01";
    m_axi_o.arcache <= "0011";
    m_axi_o.arprot  <= "000";
    m_axi_o.arvalid <= r_ar_vld;

    s_c_ar_gnt <= r_ar_vld and m_axi_i.arready and not r_ar_own;
    s_d_ar_gnt <= r_ar_vld and m_axi_i.arready and r_ar_own;

    process(clk_i)
        variable v_c, v_d : boolean;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_ar_vld <= '0';
            elsif r_ar_vld = '1' then
                if m_axi_i.arready = '1' then
                    r_ar_vld  <= '0';
                    r_ar_last <= r_ar_own;
                end if;
            else
                -- O pedido de quem acabou de ser atendido ainda está de pé no ciclo seguinte: só os de quem não
                -- está com um AR aceito agora
                v_c := s_c_arreq = '1';
                v_d := s_d_arreq = '1';
                if v_c and (not v_d or r_ar_last = '1') then
                    r_ar_vld  <= '1';
                    r_ar_own  <= '0';
                    r_ar_addr <= r_c_ntag & std_logic_vector(r_c_idx) & "00000";
                elsif v_d then
                    r_ar_vld  <= '1';
                    r_ar_own  <= '1';
                    r_ar_addr <= line_of(r_d_addr) & "00000";
                end if;
            end if;
        end if;
    end process;

    -- R: pelo ID, sempre pronto (cada máquina tem no máximo uma leitura pendente e espera por ela)
    m_axi_o.rready <= '1';
    s_r_c <= m_axi_i.rvalid and not m_axi_i.rid(0);
    s_r_d <= m_axi_i.rvalid and m_axi_i.rid(0);

    -- ============================================================================================================
    -- AW/W: rodízio entre a escrita de volta da CPU (2 batidas) e a escrita direta do DMA (1 batida com wstrb)
    -- ============================================================================================================
    m_axi_o.awid    <= "000" & r_w_own;
    m_axi_o.awaddr  <= r_aw_addr;
    m_axi_o.awlen   <= r_aw_len;
    m_axi_o.awsize  <= "100";
    m_axi_o.awburst <= "01";
    m_axi_o.awcache <= "0011";
    m_axi_o.awprot  <= "000";
    m_axi_o.awvalid <= r_w_busy and not r_aw_done;
    m_axi_o.wvalid  <= r_w_busy and not r_w_done;
    m_axi_o.wdata   <= s_wdata;
    m_axi_o.wstrb   <= s_wstrb;
    m_axi_o.wlast   <= s_wlast;

    s_wdata <= r_wb  when r_w_own = '0' and r_w_beat = '0' else
               r_wb1 when r_w_own = '0' else
               r_d_wdata & r_d_wdata & r_d_wdata & r_d_wdata;
    s_wstrb <= (others => '1') when r_w_own = '0' else strb16(r_d_addr(3 downto 2), r_d_wstrb);
    s_wlast <= r_w_beat or r_w_own;

    s_w_fim <= '1' when r_w_busy = '1' and
                        (r_aw_done = '1' or m_axi_i.awready = '1') and
                        (r_w_done = '1' or (m_axi_i.wready = '1' and s_wlast = '1')) else '0';
    s_c_w_fim <= s_w_fim and not r_w_own;
    s_d_w_fim <= s_w_fim and r_w_own;

    process(clk_i)
        variable v_c, v_d : boolean;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_w_busy  <= '0';
                r_aw_done <= '0';
                r_w_done  <= '0';
                r_w_beat  <= '0';
            elsif r_w_busy = '1' then
                if s_w_fim = '1' then
                    r_w_busy  <= '0';
                    r_aw_done <= '0';
                    r_w_done  <= '0';
                    r_w_beat  <= '0';
                    r_w_last  <= r_w_own;
                else
                    if m_axi_i.awready = '1' then
                        r_aw_done <= '1';
                    end if;
                    if r_w_done = '0' and m_axi_i.wready = '1' then
                        if s_wlast = '1' then
                            r_w_done <= '1';
                        else
                            r_w_beat <= '1';
                        end if;
                    end if;
                end if;
            else
                -- A batida 1 da CPU (r_wb1) é capturada no primeiro ciclo em C_WB_AW: o pedido só é aceito depois
                v_c := s_c_wreq = '1' and r_c_beat = '1';
                v_d := s_d_wreq = '1';
                if v_c and (not v_d or r_w_last = '1') then
                    r_w_busy  <= '1';
                    r_w_own   <= '0';
                    r_aw_addr <= r_c_vtag & std_logic_vector(r_c_idx) & "00000";
                    r_aw_len  <= x"01";
                elsif v_d then
                    r_w_busy  <= '1';
                    r_w_own   <= '1';
                    r_aw_addr <= r_d_addr(C_AXI4_ADDR_W - 1 downto 4) & "0000";
                    r_aw_len  <= x"00";
                end if;
            end if;
        end if;
    end process;

    -- B: pelo ID, sempre pronto
    m_axi_o.bready <= '1';
    s_b_c <= m_axi_i.bvalid and not m_axi_i.bid(0);
    s_b_d <= m_axi_i.bvalid and m_axi_i.bid(0);

end architecture;
