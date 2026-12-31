------------------------------------------------------------------------------------------------------------------
--
-- File: axil_to_apb_bridge.vhd
--
-- Descrição : Ponte AXI4-Lite → APB. É um subordinado do crossbar e o único gerenciador do APB.
--
--             Uma transação por vez:
--               - leitura: aceita o AR, conduz o APB e responde em R;
--               - escrita: aceita AW e W (em qualquer ordem), conduz o APB com PSTRB = WSTRB e responde em B.
--             Com leitura e escrita esperando, a leitura vai primeiro.
--
--             O APB tem duas fases: preparação (PSEL = 1) e acesso (PSEL = PENABLE = 1), que dura até o PREADY
--             do periférico. A ponte decodifica o periférico pelo endereço (decodifica_apb, do soc_map_pkg) e
--             liga só o PSEL dele; os demais sinais do APB são comuns a todos.
--
--             Isolamento: a ponte registra o endereço antes de decodificá-lo (estado S_DECODE). Assim a comparação
--             das janelas de 4 KB não fica no caminho que vem do crossbar, e todos os sinais do APB (PSEL, PADDR,
--             PWDATA...) saem de registradores. Custa 1 ciclo por acesso a um periférico de controle.
--
--             Erros: PSLVERR vira SLVERR. Um endereço sem periférico no APB (periférico desabilitado no
--             soc_config.yml) é respondido com DECERR, sem passar pelo APB.
--
--             Latência de uma leitura sem espera, do AR aceito ao R: 4 ciclos (captura, decodificação, preparação e
--             acesso).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity axil_to_apb_bridge is
    port (
        clk_i    : in  std_logic;
        rst_i    : in  std_logic;

        s_axil_i : in  axil_req_t;
        s_axil_o : out axil_rsp_t;

        apb_o    : out apb_req_arr_t;
        apb_i    : in  apb_rsp_arr_t
    );
end entity;

architecture rtl of axil_to_apb_bridge is

    type state_t is (S_IDLE, S_DECODE, S_SETUP, S_ACCESS, S_RESP);

    signal r_state  : state_t := S_IDLE;
    signal r_write  : std_logic := '0';
    signal r_addr   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_prot   : std_logic_vector( 2 downto 0) := (others => '0');
    signal r_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_wstrb  : std_logic_vector( 3 downto 0) := (others => '0');
    signal r_have_aw: std_logic := '0';
    signal r_have_w : std_logic := '0';
    signal r_sub    : apb_subordinate_t := APS_NONE;
    signal r_rdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_resp   : std_logic_vector( 1 downto 0) := C_AXI_OKAY;

    signal s_ar_hs, s_aw_hs, s_w_hs : std_logic;
    signal s_rsp_sel                : apb_rsp_t;

begin

    -- Canais de pedido: só em repouso. AW e W podem chegar em ciclos diferentes; a leitura tem prioridade.
    s_axil_o.arready <= '1' when r_state = S_IDLE and r_have_aw = '0' and r_have_w = '0' else '0';
    s_axil_o.awready <= '1' when r_state = S_IDLE and r_have_aw = '0' and s_axil_i.arvalid = '0' else '0';
    s_axil_o.wready  <= '1' when r_state = S_IDLE and r_have_w  = '0' and s_axil_i.arvalid = '0' else '0';

    s_ar_hs <= '1' when r_state = S_IDLE and r_have_aw = '0' and r_have_w = '0' and s_axil_i.arvalid = '1' else '0';
    s_aw_hs <= '1' when r_state = S_IDLE and r_have_aw = '0' and s_axil_i.arvalid = '0' and s_axil_i.awvalid = '1' else '0';
    s_w_hs  <= '1' when r_state = S_IDLE and r_have_w  = '0' and s_axil_i.arvalid = '0' and s_axil_i.wvalid  = '1' else '0';

    -- Respostas
    s_axil_o.rvalid <= '1' when r_state = S_RESP and r_write = '0' else '0';
    s_axil_o.rdata  <= r_rdata;
    s_axil_o.rresp  <= r_resp;
    s_axil_o.bvalid <= '1' when r_state = S_RESP and r_write = '1' else '0';
    s_axil_o.bresp  <= r_resp;

    -- APB: sinais comuns e PSEL do periférico decodificado
    GEN_APB: for p in valid_apb_subordinate_t generate
        apb_o(p).psel    <= '1' when (r_state = S_SETUP or r_state = S_ACCESS) and r_sub = p else '0';
        apb_o(p).penable <= '1' when r_state = S_ACCESS else '0';
        apb_o(p).pwrite  <= r_write;
        apb_o(p).paddr   <= r_addr;
        apb_o(p).pwdata  <= r_wdata;
        apb_o(p).pstrb   <= r_wstrb when r_write = '1' else "0000";
        apb_o(p).pprot   <= r_prot;
    end generate;

    process(all)
    begin
        s_rsp_sel <= C_APB_RSP_IDLE;
        for p in valid_apb_subordinate_t loop
            if r_sub = p then
                s_rsp_sel <= apb_i(p);
            end if;
        end loop;
    end process;

    process(clk_i)
        variable v_have_aw, v_have_w : std_logic;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_state   <= S_IDLE;
                r_have_aw <= '0';
                r_have_w  <= '0';
                r_write   <= '0';
                r_sub     <= APS_NONE;
            else
                case r_state is

                    when S_IDLE =>
                        v_have_aw := r_have_aw;
                        v_have_w  := r_have_w;
                        if s_ar_hs = '1' then
                            r_write <= '0';
                            r_addr  <= s_axil_i.araddr;
                            r_prot  <= s_axil_i.arprot;
                        end if;
                        if s_aw_hs = '1' then
                            r_addr    <= s_axil_i.awaddr;
                            r_prot    <= s_axil_i.awprot;
                            v_have_aw := '1';
                        end if;
                        if s_w_hs = '1' then
                            r_wdata  <= s_axil_i.wdata;
                            r_wstrb  <= s_axil_i.wstrb;
                            v_have_w := '1';
                        end if;

                        if s_ar_hs = '1' or (v_have_aw = '1' and v_have_w = '1') then
                            r_write   <= not s_ar_hs;
                            r_have_aw <= '0';
                            r_have_w  <= '0';
                            r_state   <= S_DECODE;
                        else
                            r_have_aw <= v_have_aw;
                            r_have_w  <= v_have_w;
                        end if;

                    when S_DECODE =>
                        r_sub <= decodifica_apb(r_addr);
                        if decodifica_apb(r_addr) = APS_NONE then
                            r_rdata <= (others => '0');
                            r_resp  <= C_AXI_DECERR;
                            r_state <= S_RESP;
                        else
                            r_state <= S_SETUP;
                        end if;

                    when S_SETUP =>
                        r_state <= S_ACCESS;

                    when S_ACCESS =>
                        if s_rsp_sel.pready = '1' then
                            r_rdata <= s_rsp_sel.prdata;
                            r_resp  <= C_AXI_SLVERR when s_rsp_sel.pslverr = '1' else C_AXI_OKAY;
                            r_state <= S_RESP;
                        end if;

                    when S_RESP =>
                        if (r_write = '0' and s_axil_i.rready = '1') or (r_write = '1' and s_axil_i.bready = '1') then
                            r_state <= S_IDLE;
                            r_sub   <= APS_NONE;
                        end if;

                end case;
            end if;
        end if;
    end process;

end architecture;
