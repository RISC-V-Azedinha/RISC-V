------------------------------------------------------------------------------------------------------------------
--
-- File: axil_crossbar_wrapper.vhd
--
-- Descrição : Wrapper de simulação do axil_crossbar (3 gerenciadores) com portas planas no padrão de nomes do
--             cocotbext-axi: s<m>_axil_* para os gerenciadores e m_<subordinado>_axil_* para os subordinados.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity axil_crossbar_wrapper is
    generic (
        G_SLICE_REQ   : boolean := true;
        G_SLICE_RSP   : boolean := true;
        G_SLICE_SUB   : boolean := true;          -- Como no soc_top
        G_ROUND_ROBIN : boolean := true           -- Como no soc_top
    );
    port (
        clk_i                 : in  std_logic;
        rst_i                 : in  std_logic;
        s0_axil_awaddr        : in  std_logic_vector(31 downto 0);
        s0_axil_awprot        : in  std_logic_vector(2 downto 0);
        s0_axil_awvalid       : in  std_logic;
        s0_axil_awready       : out std_logic;
        s0_axil_wdata         : in  std_logic_vector(31 downto 0);
        s0_axil_wstrb         : in  std_logic_vector(3 downto 0);
        s0_axil_wvalid        : in  std_logic;
        s0_axil_wready        : out std_logic;
        s0_axil_bresp         : out std_logic_vector(1 downto 0);
        s0_axil_bvalid        : out std_logic;
        s0_axil_bready        : in  std_logic;
        s0_axil_araddr        : in  std_logic_vector(31 downto 0);
        s0_axil_arprot        : in  std_logic_vector(2 downto 0);
        s0_axil_arvalid       : in  std_logic;
        s0_axil_arready       : out std_logic;
        s0_axil_rdata         : out std_logic_vector(31 downto 0);
        s0_axil_rresp         : out std_logic_vector(1 downto 0);
        s0_axil_rvalid        : out std_logic;
        s0_axil_rready        : in  std_logic;
        s1_axil_awaddr        : in  std_logic_vector(31 downto 0);
        s1_axil_awprot        : in  std_logic_vector(2 downto 0);
        s1_axil_awvalid       : in  std_logic;
        s1_axil_awready       : out std_logic;
        s1_axil_wdata         : in  std_logic_vector(31 downto 0);
        s1_axil_wstrb         : in  std_logic_vector(3 downto 0);
        s1_axil_wvalid        : in  std_logic;
        s1_axil_wready        : out std_logic;
        s1_axil_bresp         : out std_logic_vector(1 downto 0);
        s1_axil_bvalid        : out std_logic;
        s1_axil_bready        : in  std_logic;
        s1_axil_araddr        : in  std_logic_vector(31 downto 0);
        s1_axil_arprot        : in  std_logic_vector(2 downto 0);
        s1_axil_arvalid       : in  std_logic;
        s1_axil_arready       : out std_logic;
        s1_axil_rdata         : out std_logic_vector(31 downto 0);
        s1_axil_rresp         : out std_logic_vector(1 downto 0);
        s1_axil_rvalid        : out std_logic;
        s1_axil_rready        : in  std_logic;
        s2_axil_awaddr        : in  std_logic_vector(31 downto 0);
        s2_axil_awprot        : in  std_logic_vector(2 downto 0);
        s2_axil_awvalid       : in  std_logic;
        s2_axil_awready       : out std_logic;
        s2_axil_wdata         : in  std_logic_vector(31 downto 0);
        s2_axil_wstrb         : in  std_logic_vector(3 downto 0);
        s2_axil_wvalid        : in  std_logic;
        s2_axil_wready        : out std_logic;
        s2_axil_bresp         : out std_logic_vector(1 downto 0);
        s2_axil_bvalid        : out std_logic;
        s2_axil_bready        : in  std_logic;
        s2_axil_araddr        : in  std_logic_vector(31 downto 0);
        s2_axil_arprot        : in  std_logic_vector(2 downto 0);
        s2_axil_arvalid       : in  std_logic;
        s2_axil_arready       : out std_logic;
        s2_axil_rdata         : out std_logic_vector(31 downto 0);
        s2_axil_rresp         : out std_logic_vector(1 downto 0);
        s2_axil_rvalid        : out std_logic;
        s2_axil_rready        : in  std_logic;
        m_ram_axil_awaddr     : out std_logic_vector(31 downto 0);
        m_ram_axil_awprot     : out std_logic_vector(2 downto 0);
        m_ram_axil_awvalid    : out std_logic;
        m_ram_axil_awready    : in  std_logic;
        m_ram_axil_wdata      : out std_logic_vector(31 downto 0);
        m_ram_axil_wstrb      : out std_logic_vector(3 downto 0);
        m_ram_axil_wvalid     : out std_logic;
        m_ram_axil_wready     : in  std_logic;
        m_ram_axil_bresp      : in  std_logic_vector(1 downto 0);
        m_ram_axil_bvalid     : in  std_logic;
        m_ram_axil_bready     : out std_logic;
        m_ram_axil_araddr     : out std_logic_vector(31 downto 0);
        m_ram_axil_arprot     : out std_logic_vector(2 downto 0);
        m_ram_axil_arvalid    : out std_logic;
        m_ram_axil_arready    : in  std_logic;
        m_ram_axil_rdata      : in  std_logic_vector(31 downto 0);
        m_ram_axil_rresp      : in  std_logic_vector(1 downto 0);
        m_ram_axil_rvalid     : in  std_logic;
        m_ram_axil_rready     : out std_logic;
        m_vga_axil_awaddr     : out std_logic_vector(31 downto 0);
        m_vga_axil_awprot     : out std_logic_vector(2 downto 0);
        m_vga_axil_awvalid    : out std_logic;
        m_vga_axil_awready    : in  std_logic;
        m_vga_axil_wdata      : out std_logic_vector(31 downto 0);
        m_vga_axil_wstrb      : out std_logic_vector(3 downto 0);
        m_vga_axil_wvalid     : out std_logic;
        m_vga_axil_wready     : in  std_logic;
        m_vga_axil_bresp      : in  std_logic_vector(1 downto 0);
        m_vga_axil_bvalid     : in  std_logic;
        m_vga_axil_bready     : out std_logic;
        m_vga_axil_araddr     : out std_logic_vector(31 downto 0);
        m_vga_axil_arprot     : out std_logic_vector(2 downto 0);
        m_vga_axil_arvalid    : out std_logic;
        m_vga_axil_arready    : in  std_logic;
        m_vga_axil_rdata      : in  std_logic_vector(31 downto 0);
        m_vga_axil_rresp      : in  std_logic_vector(1 downto 0);
        m_vga_axil_rvalid     : in  std_logic;
        m_vga_axil_rready     : out std_logic;
        m_npu_axil_awaddr     : out std_logic_vector(31 downto 0);
        m_npu_axil_awprot     : out std_logic_vector(2 downto 0);
        m_npu_axil_awvalid    : out std_logic;
        m_npu_axil_awready    : in  std_logic;
        m_npu_axil_wdata      : out std_logic_vector(31 downto 0);
        m_npu_axil_wstrb      : out std_logic_vector(3 downto 0);
        m_npu_axil_wvalid     : out std_logic;
        m_npu_axil_wready     : in  std_logic;
        m_npu_axil_bresp      : in  std_logic_vector(1 downto 0);
        m_npu_axil_bvalid     : in  std_logic;
        m_npu_axil_bready     : out std_logic;
        m_npu_axil_araddr     : out std_logic_vector(31 downto 0);
        m_npu_axil_arprot     : out std_logic_vector(2 downto 0);
        m_npu_axil_arvalid    : out std_logic;
        m_npu_axil_arready    : in  std_logic;
        m_npu_axil_rdata      : in  std_logic_vector(31 downto 0);
        m_npu_axil_rresp      : in  std_logic_vector(1 downto 0);
        m_npu_axil_rvalid     : in  std_logic;
        m_npu_axil_rready     : out std_logic;
        m_apb_axil_awaddr     : out std_logic_vector(31 downto 0);
        m_apb_axil_awprot     : out std_logic_vector(2 downto 0);
        m_apb_axil_awvalid    : out std_logic;
        m_apb_axil_awready    : in  std_logic;
        m_apb_axil_wdata      : out std_logic_vector(31 downto 0);
        m_apb_axil_wstrb      : out std_logic_vector(3 downto 0);
        m_apb_axil_wvalid     : out std_logic;
        m_apb_axil_wready     : in  std_logic;
        m_apb_axil_bresp      : in  std_logic_vector(1 downto 0);
        m_apb_axil_bvalid     : in  std_logic;
        m_apb_axil_bready     : out std_logic;
        m_apb_axil_araddr     : out std_logic_vector(31 downto 0);
        m_apb_axil_arprot     : out std_logic_vector(2 downto 0);
        m_apb_axil_arvalid    : out std_logic;
        m_apb_axil_arready    : in  std_logic;
        m_apb_axil_rdata      : in  std_logic_vector(31 downto 0);
        m_apb_axil_rresp      : in  std_logic_vector(1 downto 0);
        m_apb_axil_rvalid     : in  std_logic;
        m_apb_axil_rready     : out std_logic
    );
end entity;

architecture sim of axil_crossbar_wrapper is
    signal s_mreq : axil_req_vec_t(0 to 2);
    signal s_mrsp : axil_rsp_vec_t(0 to 2);
    signal s_sreq : axil_req_arr_t;
    signal s_srsp : axil_rsp_arr_t;
begin
    U_DUT: entity work.axil_crossbar
        generic map (G_NM => 3, G_SLICE_REQ => G_SLICE_REQ, G_SLICE_RSP => G_SLICE_RSP,
                     G_SLICE_SUB => G_SLICE_SUB, G_ROUND_ROBIN => G_ROUND_ROBIN)
        port map (clk_i => clk_i, rst_i => rst_i, m_req_i => s_mreq, m_rsp_o => s_mrsp, s_req_o => s_sreq, s_rsp_i => s_srsp);

    s_mreq(0).awaddr <= s0_axil_awaddr;
    s_mreq(0).awprot <= s0_axil_awprot;
    s_mreq(0).awvalid <= s0_axil_awvalid;
    s_mreq(0).wdata <= s0_axil_wdata;
    s_mreq(0).wstrb <= s0_axil_wstrb;
    s_mreq(0).wvalid <= s0_axil_wvalid;
    s_mreq(0).bready <= s0_axil_bready;
    s_mreq(0).araddr <= s0_axil_araddr;
    s_mreq(0).arprot <= s0_axil_arprot;
    s_mreq(0).arvalid <= s0_axil_arvalid;
    s_mreq(0).rready <= s0_axil_rready;
    s0_axil_awready <= s_mrsp(0).awready;
    s0_axil_wready <= s_mrsp(0).wready;
    s0_axil_bresp <= s_mrsp(0).bresp;
    s0_axil_bvalid <= s_mrsp(0).bvalid;
    s0_axil_arready <= s_mrsp(0).arready;
    s0_axil_rdata <= s_mrsp(0).rdata;
    s0_axil_rresp <= s_mrsp(0).rresp;
    s0_axil_rvalid <= s_mrsp(0).rvalid;

    s_mreq(1).awaddr <= s1_axil_awaddr;
    s_mreq(1).awprot <= s1_axil_awprot;
    s_mreq(1).awvalid <= s1_axil_awvalid;
    s_mreq(1).wdata <= s1_axil_wdata;
    s_mreq(1).wstrb <= s1_axil_wstrb;
    s_mreq(1).wvalid <= s1_axil_wvalid;
    s_mreq(1).bready <= s1_axil_bready;
    s_mreq(1).araddr <= s1_axil_araddr;
    s_mreq(1).arprot <= s1_axil_arprot;
    s_mreq(1).arvalid <= s1_axil_arvalid;
    s_mreq(1).rready <= s1_axil_rready;
    s1_axil_awready <= s_mrsp(1).awready;
    s1_axil_wready <= s_mrsp(1).wready;
    s1_axil_bresp <= s_mrsp(1).bresp;
    s1_axil_bvalid <= s_mrsp(1).bvalid;
    s1_axil_arready <= s_mrsp(1).arready;
    s1_axil_rdata <= s_mrsp(1).rdata;
    s1_axil_rresp <= s_mrsp(1).rresp;
    s1_axil_rvalid <= s_mrsp(1).rvalid;

    s_mreq(2).awaddr <= s2_axil_awaddr;
    s_mreq(2).awprot <= s2_axil_awprot;
    s_mreq(2).awvalid <= s2_axil_awvalid;
    s_mreq(2).wdata <= s2_axil_wdata;
    s_mreq(2).wstrb <= s2_axil_wstrb;
    s_mreq(2).wvalid <= s2_axil_wvalid;
    s_mreq(2).bready <= s2_axil_bready;
    s_mreq(2).araddr <= s2_axil_araddr;
    s_mreq(2).arprot <= s2_axil_arprot;
    s_mreq(2).arvalid <= s2_axil_arvalid;
    s_mreq(2).rready <= s2_axil_rready;
    s2_axil_awready <= s_mrsp(2).awready;
    s2_axil_wready <= s_mrsp(2).wready;
    s2_axil_bresp <= s_mrsp(2).bresp;
    s2_axil_bvalid <= s_mrsp(2).bvalid;
    s2_axil_arready <= s_mrsp(2).arready;
    s2_axil_rdata <= s_mrsp(2).rdata;
    s2_axil_rresp <= s_mrsp(2).rresp;
    s2_axil_rvalid <= s_mrsp(2).rvalid;


    m_ram_axil_awaddr <= s_sreq(AXS_RAM).awaddr;
    m_ram_axil_awprot <= s_sreq(AXS_RAM).awprot;
    m_ram_axil_awvalid <= s_sreq(AXS_RAM).awvalid;
    m_ram_axil_wdata <= s_sreq(AXS_RAM).wdata;
    m_ram_axil_wstrb <= s_sreq(AXS_RAM).wstrb;
    m_ram_axil_wvalid <= s_sreq(AXS_RAM).wvalid;
    m_ram_axil_bready <= s_sreq(AXS_RAM).bready;
    m_ram_axil_araddr <= s_sreq(AXS_RAM).araddr;
    m_ram_axil_arprot <= s_sreq(AXS_RAM).arprot;
    m_ram_axil_arvalid <= s_sreq(AXS_RAM).arvalid;
    m_ram_axil_rready <= s_sreq(AXS_RAM).rready;
    s_srsp(AXS_RAM).awready <= m_ram_axil_awready;
    s_srsp(AXS_RAM).wready <= m_ram_axil_wready;
    s_srsp(AXS_RAM).bresp <= m_ram_axil_bresp;
    s_srsp(AXS_RAM).bvalid <= m_ram_axil_bvalid;
    s_srsp(AXS_RAM).arready <= m_ram_axil_arready;
    s_srsp(AXS_RAM).rdata <= m_ram_axil_rdata;
    s_srsp(AXS_RAM).rresp <= m_ram_axil_rresp;
    s_srsp(AXS_RAM).rvalid <= m_ram_axil_rvalid;

    m_vga_axil_awaddr <= s_sreq(AXS_VGA).awaddr;
    m_vga_axil_awprot <= s_sreq(AXS_VGA).awprot;
    m_vga_axil_awvalid <= s_sreq(AXS_VGA).awvalid;
    m_vga_axil_wdata <= s_sreq(AXS_VGA).wdata;
    m_vga_axil_wstrb <= s_sreq(AXS_VGA).wstrb;
    m_vga_axil_wvalid <= s_sreq(AXS_VGA).wvalid;
    m_vga_axil_bready <= s_sreq(AXS_VGA).bready;
    m_vga_axil_araddr <= s_sreq(AXS_VGA).araddr;
    m_vga_axil_arprot <= s_sreq(AXS_VGA).arprot;
    m_vga_axil_arvalid <= s_sreq(AXS_VGA).arvalid;
    m_vga_axil_rready <= s_sreq(AXS_VGA).rready;
    s_srsp(AXS_VGA).awready <= m_vga_axil_awready;
    s_srsp(AXS_VGA).wready <= m_vga_axil_wready;
    s_srsp(AXS_VGA).bresp <= m_vga_axil_bresp;
    s_srsp(AXS_VGA).bvalid <= m_vga_axil_bvalid;
    s_srsp(AXS_VGA).arready <= m_vga_axil_arready;
    s_srsp(AXS_VGA).rdata <= m_vga_axil_rdata;
    s_srsp(AXS_VGA).rresp <= m_vga_axil_rresp;
    s_srsp(AXS_VGA).rvalid <= m_vga_axil_rvalid;

    m_npu_axil_awaddr <= s_sreq(AXS_NPU).awaddr;
    m_npu_axil_awprot <= s_sreq(AXS_NPU).awprot;
    m_npu_axil_awvalid <= s_sreq(AXS_NPU).awvalid;
    m_npu_axil_wdata <= s_sreq(AXS_NPU).wdata;
    m_npu_axil_wstrb <= s_sreq(AXS_NPU).wstrb;
    m_npu_axil_wvalid <= s_sreq(AXS_NPU).wvalid;
    m_npu_axil_bready <= s_sreq(AXS_NPU).bready;
    m_npu_axil_araddr <= s_sreq(AXS_NPU).araddr;
    m_npu_axil_arprot <= s_sreq(AXS_NPU).arprot;
    m_npu_axil_arvalid <= s_sreq(AXS_NPU).arvalid;
    m_npu_axil_rready <= s_sreq(AXS_NPU).rready;
    s_srsp(AXS_NPU).awready <= m_npu_axil_awready;
    s_srsp(AXS_NPU).wready <= m_npu_axil_wready;
    s_srsp(AXS_NPU).bresp <= m_npu_axil_bresp;
    s_srsp(AXS_NPU).bvalid <= m_npu_axil_bvalid;
    s_srsp(AXS_NPU).arready <= m_npu_axil_arready;
    s_srsp(AXS_NPU).rdata <= m_npu_axil_rdata;
    s_srsp(AXS_NPU).rresp <= m_npu_axil_rresp;
    s_srsp(AXS_NPU).rvalid <= m_npu_axil_rvalid;

    m_apb_axil_awaddr <= s_sreq(AXS_APB).awaddr;
    m_apb_axil_awprot <= s_sreq(AXS_APB).awprot;
    m_apb_axil_awvalid <= s_sreq(AXS_APB).awvalid;
    m_apb_axil_wdata <= s_sreq(AXS_APB).wdata;
    m_apb_axil_wstrb <= s_sreq(AXS_APB).wstrb;
    m_apb_axil_wvalid <= s_sreq(AXS_APB).wvalid;
    m_apb_axil_bready <= s_sreq(AXS_APB).bready;
    m_apb_axil_araddr <= s_sreq(AXS_APB).araddr;
    m_apb_axil_arprot <= s_sreq(AXS_APB).arprot;
    m_apb_axil_arvalid <= s_sreq(AXS_APB).arvalid;
    m_apb_axil_rready <= s_sreq(AXS_APB).rready;
    s_srsp(AXS_APB).awready <= m_apb_axil_awready;
    s_srsp(AXS_APB).wready <= m_apb_axil_wready;
    s_srsp(AXS_APB).bresp <= m_apb_axil_bresp;
    s_srsp(AXS_APB).bvalid <= m_apb_axil_bvalid;
    s_srsp(AXS_APB).arready <= m_apb_axil_arready;
    s_srsp(AXS_APB).rdata <= m_apb_axil_rdata;
    s_srsp(AXS_APB).rresp <= m_apb_axil_rresp;
    s_srsp(AXS_APB).rvalid <= m_apb_axil_rvalid;

end architecture;
