------------------------------------------------------------------------------------------------------------------
--
-- File: ddr2_cache_wrapper.vhd
--
-- Descrição : Wrapper de simulação do ddr2_cache com portas planas: a porta da CPU (vld/rdy), o subordinado
--             AXI4-Lite do DMA (s_axil_*), a busca de instruções (if_*) e o gerenciador AXI4 de 128 bits (m_axi_*), atendido no teste pelo modelo
--             AxiRam do cocotbext-axi.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.bus_pkg.all;

entity ddr2_cache_wrapper is
    port (
        clk_i                 : in  std_logic;
        rst_i                 : in  std_logic;
        cpu_vld               : in  std_logic;
        cpu_addr              : in  std_logic_vector(31 downto 0);
        cpu_wdata             : in  std_logic_vector(31 downto 0);
        cpu_we                : in  std_logic_vector(3 downto 0);
        cpu_rdata             : out std_logic_vector(31 downto 0);
        cpu_rdy               : out std_logic;
        if_vld                : in  std_logic;
        if_addr               : in  std_logic_vector(31 downto 0);
        if_rdata              : out std_logic_vector(31 downto 0);
        if_rdy                : out std_logic;
        s_axil_awaddr        : in  std_logic_vector(31 downto 0);
        s_axil_awprot        : in  std_logic_vector(2 downto 0);
        s_axil_awvalid       : in  std_logic;
        s_axil_wdata         : in  std_logic_vector(31 downto 0);
        s_axil_wstrb         : in  std_logic_vector(3 downto 0);
        s_axil_wvalid        : in  std_logic;
        s_axil_bready        : in  std_logic;
        s_axil_araddr        : in  std_logic_vector(31 downto 0);
        s_axil_arprot        : in  std_logic_vector(2 downto 0);
        s_axil_arvalid       : in  std_logic;
        s_axil_rready        : in  std_logic;
        s_axil_awready       : out std_logic;
        s_axil_wready        : out std_logic;
        s_axil_bresp         : out std_logic_vector(1 downto 0);
        s_axil_bvalid        : out std_logic;
        s_axil_arready       : out std_logic;
        s_axil_rdata         : out std_logic_vector(31 downto 0);
        s_axil_rresp         : out std_logic_vector(1 downto 0);
        s_axil_rvalid        : out std_logic;
        m_axi_awid           : out std_logic_vector(3 downto 0);
        m_axi_awaddr         : out std_logic_vector(26 downto 0);
        m_axi_awlen          : out std_logic_vector(7 downto 0);
        m_axi_awsize         : out std_logic_vector(2 downto 0);
        m_axi_awburst        : out std_logic_vector(1 downto 0);
        m_axi_awcache        : out std_logic_vector(3 downto 0);
        m_axi_awprot         : out std_logic_vector(2 downto 0);
        m_axi_awvalid        : out std_logic;
        m_axi_awready        : in  std_logic;
        m_axi_wdata          : out std_logic_vector(127 downto 0);
        m_axi_wstrb          : out std_logic_vector(15 downto 0);
        m_axi_wlast          : out std_logic;
        m_axi_wvalid         : out std_logic;
        m_axi_wready         : in  std_logic;
        m_axi_bid            : in  std_logic_vector(3 downto 0);
        m_axi_bresp          : in  std_logic_vector(1 downto 0);
        m_axi_bvalid         : in  std_logic;
        m_axi_bready         : out std_logic;
        m_axi_arid           : out std_logic_vector(3 downto 0);
        m_axi_araddr         : out std_logic_vector(26 downto 0);
        m_axi_arlen          : out std_logic_vector(7 downto 0);
        m_axi_arsize         : out std_logic_vector(2 downto 0);
        m_axi_arburst        : out std_logic_vector(1 downto 0);
        m_axi_arcache        : out std_logic_vector(3 downto 0);
        m_axi_arprot         : out std_logic_vector(2 downto 0);
        m_axi_arvalid        : out std_logic;
        m_axi_arready        : in  std_logic;
        m_axi_rid            : in  std_logic_vector(3 downto 0);
        m_axi_rdata          : in  std_logic_vector(127 downto 0);
        m_axi_rresp          : in  std_logic_vector(1 downto 0);
        m_axi_rlast          : in  std_logic;
        m_axi_rvalid         : in  std_logic;
        m_axi_rready         : out std_logic
    );
end entity;

architecture sim of ddr2_cache_wrapper is
    signal s_creq : bus_req_t;
    signal s_crsp : bus_rsp_t;
    signal s_ireq : bus_req_t;
    signal s_irsp : bus_rsp_t;
    signal s_req  : axil_req_t;
    signal s_rsp  : axil_rsp_t;
    signal m_req  : axi4_req_t;
    signal m_rsp  : axi4_rsp_t;
begin
    U_DUT: entity work.ddr2_cache
        port map (clk_i => clk_i, rst_i => rst_i, cpu_req_i => s_creq, cpu_rsp_o => s_crsp,
                  if_req_i => s_ireq, if_rsp_o => s_irsp,
                  s_axil_i => s_req, s_axil_o => s_rsp, m_axi_o => m_req, m_axi_i => m_rsp);

    s_creq.vld  <= cpu_vld;
    s_creq.addr <= cpu_addr;
    s_creq.data <= cpu_wdata;
    s_creq.we   <= cpu_we;
    cpu_rdata   <= s_crsp.data;
    cpu_rdy     <= s_crsp.rdy;
    s_ireq.vld  <= if_vld;
    s_ireq.addr <= if_addr;
    s_ireq.data <= (others => '0');
    s_ireq.we   <= "0000";
    if_rdata    <= s_irsp.data;
    if_rdy      <= s_irsp.rdy;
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
    m_axi_awid <= m_req.awid;
    m_axi_awaddr <= m_req.awaddr;
    m_axi_awlen <= m_req.awlen;
    m_axi_awsize <= m_req.awsize;
    m_axi_awburst <= m_req.awburst;
    m_axi_awcache <= m_req.awcache;
    m_axi_awprot <= m_req.awprot;
    m_axi_awvalid <= m_req.awvalid;
    m_rsp.awready <= m_axi_awready;
    m_axi_wdata <= m_req.wdata;
    m_axi_wstrb <= m_req.wstrb;
    m_axi_wlast <= m_req.wlast;
    m_axi_wvalid <= m_req.wvalid;
    m_rsp.wready <= m_axi_wready;
    m_rsp.bid <= m_axi_bid;
    m_rsp.bresp <= m_axi_bresp;
    m_rsp.bvalid <= m_axi_bvalid;
    m_axi_bready <= m_req.bready;
    m_axi_arid <= m_req.arid;
    m_axi_araddr <= m_req.araddr;
    m_axi_arlen <= m_req.arlen;
    m_axi_arsize <= m_req.arsize;
    m_axi_arburst <= m_req.arburst;
    m_axi_arcache <= m_req.arcache;
    m_axi_arprot <= m_req.arprot;
    m_axi_arvalid <= m_req.arvalid;
    m_rsp.arready <= m_axi_arready;
    m_rsp.rid <= m_axi_rid;
    m_rsp.rdata <= m_axi_rdata;
    m_rsp.rresp <= m_axi_rresp;
    m_rsp.rlast <= m_axi_rlast;
    m_rsp.rvalid <= m_axi_rvalid;
    m_axi_rready <= m_req.rready;
end architecture;
