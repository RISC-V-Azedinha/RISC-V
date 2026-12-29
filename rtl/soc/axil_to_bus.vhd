------------------------------------------------------------------------------------------------------------------
--
-- File: axil_to_bus.vhd
--
-- Descrição : Escravo AXI4-Lite que conduz um escravo do barramento legado (vld/rdy).
--
--             Liga ao crossbar os escravos que ainda não têm interface AXI4-Lite nativa (NPU e VGA, até a #51)
--             e as portas B da Boot ROM e da RAM. Um acesso por vez no barramento legado; a leitura tem
--             prioridade sobre a escrita quando as duas chegam juntas.
--
--             O pedido vai direto dos canais AR (ou AW e W) para o barramento legado, sem registro, e o READY
--             do canal é o rdy do escravo. O dado de leitura e as respostas R e B ficam em registradores. Assim,
--             um escravo que responde rdy no mesmo ciclo do vld (portas de dados da NPU, escrita e pré-busca da
--             RAM) atende uma transação por ciclo.
--
--             G_BUBBLE: depois de um acesso que esperou o rdy por pelo menos um ciclo, baixa o vld por um ciclo
--             antes do próximo. É o comportamento da CPU no barramento antigo, e alguns escravos dependem dele
--             para distinguir dois pedidos seguidos (registradores de controle da NPU, VGA, Boot ROM). A RAM,
--             com pré-busca, trabalha com vld contínuo: G_BUBBLE = false.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.bus_pkg.all;

entity axil_to_bus is
    generic (
        G_BUBBLE : boolean := true
    );
    port (
        clk_i     : in  std_logic;
        rst_i     : in  std_logic;

        s_axil_i  : in  axil_req_t;
        s_axil_o  : out axil_rsp_t;

        bus_req_o : out bus_req_t;
        bus_rsp_i : in  bus_rsp_t
    );
end entity;

architecture rtl of axil_to_bus is

    type op_t is (OP_NONE, OP_RD, OP_WR);

    signal r_cur    : op_t := OP_NONE;      -- Acesso em andamento (já esperou um ciclo)
    signal r_bubble : std_logic := '0';
    signal r_rvalid : std_logic := '0';
    signal r_rdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_bvalid : std_logic := '0';

    signal s_sel    : op_t;
    signal s_can_r  : std_logic;
    signal s_can_b  : std_logic;

begin

    -- A resposta anterior sai neste ciclo ou já saiu
    s_can_r <= (not r_rvalid) or s_axil_i.rready;
    s_can_b <= (not r_bvalid) or s_axil_i.bready;

    s_sel <= r_cur  when r_cur /= OP_NONE else
             OP_NONE when r_bubble = '1' else
             OP_RD  when s_axil_i.arvalid = '1' and s_can_r = '1' else
             OP_WR  when s_axil_i.awvalid = '1' and s_axil_i.wvalid = '1' and s_can_b = '1' else
             OP_NONE;

    bus_req_o.vld  <= '0' when s_sel = OP_NONE else '1';
    bus_req_o.addr <= s_axil_i.awaddr when s_sel = OP_WR else s_axil_i.araddr;
    bus_req_o.data <= s_axil_i.wdata;
    bus_req_o.we   <= s_axil_i.wstrb when s_sel = OP_WR else "0000";

    s_axil_o.arready <= bus_rsp_i.rdy when s_sel = OP_RD else '0';
    s_axil_o.awready <= bus_rsp_i.rdy when s_sel = OP_WR else '0';
    s_axil_o.wready  <= bus_rsp_i.rdy when s_sel = OP_WR else '0';
    s_axil_o.rvalid  <= r_rvalid;
    s_axil_o.rdata   <= r_rdata;
    s_axil_o.rresp   <= C_AXI_OKAY;
    s_axil_o.bvalid  <= r_bvalid;
    s_axil_o.bresp   <= C_AXI_OKAY;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_cur    <= OP_NONE;
                r_bubble <= '0';
                r_rvalid <= '0';
                r_bvalid <= '0';
            else
                if s_axil_i.rready = '1' then
                    r_rvalid <= '0';
                end if;
                if s_axil_i.bready = '1' then
                    r_bvalid <= '0';
                end if;
                r_bubble <= '0';

                if s_sel /= OP_NONE then
                    if bus_rsp_i.rdy = '1' then
                        if s_sel = OP_RD then
                            r_rvalid <= '1';
                            r_rdata  <= bus_rsp_i.data;
                        else
                            r_bvalid <= '1';
                        end if;
                        r_cur <= OP_NONE;
                        if G_BUBBLE and r_cur /= OP_NONE then
                            r_bubble <= '1';
                        end if;
                    else
                        r_cur <= s_sel;
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture;
