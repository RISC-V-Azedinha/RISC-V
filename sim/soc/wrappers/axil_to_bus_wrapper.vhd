------------------------------------------------------------------------------------------------------------------
--
-- File: axil_to_bus_wrapper.vhd
--
-- Descrição : Wrapper de simulação do axil_to_bus com portas planas (cocotbext-axi do lado AXI4-Lite).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity axil_to_bus_wrapper is
    generic (
        G_BUBBLE : boolean := true
    );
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
        bus_vld               : out std_logic;
        bus_addr              : out std_logic_vector(31 downto 0);
        bus_wdata             : out std_logic_vector(31 downto 0);
        bus_we                : out std_logic_vector(3 downto 0);
        bus_rdata             : in  std_logic_vector(31 downto 0);
        bus_rdy               : in  std_logic
    );
end entity;

architecture sim of axil_to_bus_wrapper is
    signal s_req : axil_req_t;
    signal s_rsp : axil_rsp_t;
    signal s_breq : bus_req_t;
begin
    U_DUT: entity work.axil_to_bus
        generic map (G_BUBBLE => G_BUBBLE)
        port map (clk_i => clk_i, rst_i => rst_i, s_axil_i => s_req, s_axil_o => s_rsp,
                  bus_req_o => s_breq, bus_rsp_i.data => bus_rdata, bus_rsp_i.rdy => bus_rdy);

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

    bus_vld   <= s_breq.vld;
    bus_addr  <= s_breq.addr;
    bus_wdata <= s_breq.data;
    bus_we    <= s_breq.we;

end architecture;
