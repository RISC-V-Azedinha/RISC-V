------------------------------------------------------------------------------------------------------------------
--
-- File: axil_to_apb_bridge_wrapper.vhd
--
-- Descrição : Wrapper de simulação da axil_to_apb_bridge: AXI4-Lite com portas planas (cocotbext-axi) e o
--             APB com os sinais comuns, um PSEL por periférico (bit 0 = primeiro de apb_subordinate_t) e uma resposta
--             só, entregue ao periférico selecionado.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity axil_to_apb_bridge_wrapper is
    port (
        clk_i                 : in  std_logic;
        rst_i                 : in  std_logic;
        s_axil_awaddr         : in  std_logic_vector(31 downto 0);
        s_axil_awprot         : in  std_logic_vector(2 downto 0);
        s_axil_awvalid        : in  std_logic;
        s_axil_awready        : out std_logic;
        s_axil_wdata          : in  std_logic_vector(31 downto 0);
        s_axil_wstrb          : in  std_logic_vector(3 downto 0);
        s_axil_wvalid         : in  std_logic;
        s_axil_wready         : out std_logic;
        s_axil_bresp          : out std_logic_vector(1 downto 0);
        s_axil_bvalid         : out std_logic;
        s_axil_bready         : in  std_logic;
        s_axil_araddr         : in  std_logic_vector(31 downto 0);
        s_axil_arprot         : in  std_logic_vector(2 downto 0);
        s_axil_arvalid        : in  std_logic;
        s_axil_arready        : out std_logic;
        s_axil_rdata          : out std_logic_vector(31 downto 0);
        s_axil_rresp          : out std_logic_vector(1 downto 0);
        s_axil_rvalid         : out std_logic;
        s_axil_rready         : in  std_logic;
        apb_psel              : out std_logic_vector(apb_subordinate_t'pos(valid_apb_subordinate_t'high) - 1 downto 0);  -- um por subordinado APB
        apb_penable           : out std_logic;
        apb_pwrite            : out std_logic;
        apb_paddr             : out std_logic_vector(31 downto 0);
        apb_pwdata            : out std_logic_vector(31 downto 0);
        apb_pstrb             : out std_logic_vector(3 downto 0);
        apb_prdata            : in  std_logic_vector(31 downto 0);
        apb_pready            : in  std_logic;
        apb_pslverr           : in  std_logic
    );
end entity;

architecture sim of axil_to_apb_bridge_wrapper is
    signal s_req : axil_req_t;
    signal s_rsp : axil_rsp_t;
    signal s_apb_req : apb_req_arr_t;
    signal s_apb_rsp : apb_rsp_arr_t;
begin
    U_DUT: entity work.axil_to_apb_bridge
        port map (clk_i => clk_i, rst_i => rst_i, s_axil_i => s_req, s_axil_o => s_rsp, apb_o => s_apb_req, apb_i => s_apb_rsp);

    s_req.awaddr <= s_axil_awaddr;
    s_req.awprot <= s_axil_awprot;
    s_req.awvalid <= s_axil_awvalid;
    s_req.wdata <= s_axil_wdata;
    s_req.wstrb <= s_axil_wstrb;
    s_req.wvalid <= s_axil_wvalid;
    s_req.bready <= s_axil_bready;
    s_req.araddr <= s_axil_araddr;
    s_req.arprot <= s_axil_arprot;
    s_req.arvalid <= s_axil_arvalid;
    s_req.rready <= s_axil_rready;
    s_axil_awready <= s_rsp.awready;
    s_axil_wready <= s_rsp.wready;
    s_axil_bresp <= s_rsp.bresp;
    s_axil_bvalid <= s_rsp.bvalid;
    s_axil_arready <= s_rsp.arready;
    s_axil_rdata <= s_rsp.rdata;
    s_axil_rresp <= s_rsp.rresp;
    s_axil_rvalid <= s_rsp.rvalid;

    GEN_P: for p in valid_apb_subordinate_t generate
        apb_psel(apb_subordinate_t'pos(p) - 1) <= s_apb_req(p).psel;
        s_apb_rsp(p) <= (prdata => apb_prdata, pready => apb_pready, pslverr => apb_pslverr);
    end generate;

    apb_penable <= s_apb_req(APS_UART).penable;
    apb_pwrite  <= s_apb_req(APS_UART).pwrite;
    apb_paddr   <= s_apb_req(APS_UART).paddr;
    apb_pwdata  <= s_apb_req(APS_UART).pwdata;
    apb_pstrb   <= s_apb_req(APS_UART).pstrb;

end architecture;
