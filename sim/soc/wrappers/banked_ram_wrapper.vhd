------------------------------------------------------------------------------------------------------------------
--
-- File: banked_ram_wrapper.vhd
--
-- Descrição : Wrapper de simulação do banked_ram com portas planas: as portas I e D (vld/rdy) e o subordinado
--             AXI4-Lite no padrão de nomes do cocotbext-axi (s_axil_*).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.bus_pkg.all;

entity banked_ram_wrapper is
    generic (
        G_ADDR_WIDTH : integer := 12;
        G_PIPE_A     : boolean := true
    );
    port (
        clk_i                 : in  std_logic;
        rst_i                 : in  std_logic;
        i_vld                 : in  std_logic;
        i_addr                : in  std_logic_vector(31 downto 0);
        i_rdata               : out std_logic_vector(31 downto 0);
        i_rdy                 : out std_logic;
        d_vld                 : in  std_logic;
        d_addr                : in  std_logic_vector(31 downto 0);
        d_wdata               : in  std_logic_vector(31 downto 0);
        d_we                  : in  std_logic_vector(3 downto 0);
        d_rdata               : out std_logic_vector(31 downto 0);
        d_rdy                 : out std_logic;
        s_axil_awaddr         : in  std_logic_vector(31 downto 0);
        s_axil_awprot         : in  std_logic_vector(2 downto 0);
        s_axil_awvalid        : in  std_logic;
        s_axil_wdata          : in  std_logic_vector(31 downto 0);
        s_axil_wstrb          : in  std_logic_vector(3 downto 0);
        s_axil_wvalid         : in  std_logic;
        s_axil_bready         : in  std_logic;
        s_axil_araddr         : in  std_logic_vector(31 downto 0);
        s_axil_arprot         : in  std_logic_vector(2 downto 0);
        s_axil_arvalid        : in  std_logic;
        s_axil_rready         : in  std_logic;
        s_axil_awready        : out std_logic;
        s_axil_wready         : out std_logic;
        s_axil_bresp          : out std_logic_vector(1 downto 0);
        s_axil_bvalid         : out std_logic;
        s_axil_arready        : out std_logic;
        s_axil_rdata          : out std_logic_vector(31 downto 0);
        s_axil_rresp          : out std_logic_vector(1 downto 0);
        s_axil_rvalid         : out std_logic
    );
end entity;

architecture sim of banked_ram_wrapper is
    signal s_ireq, s_dreq : bus_req_t;
    signal s_irsp, s_drsp : bus_rsp_t;
    signal s_req          : axil_req_t;
    signal s_rsp          : axil_rsp_t;
begin
    U_DUT: entity work.banked_ram
        generic map (G_ADDR_WIDTH => G_ADDR_WIDTH, G_PIPE_A => G_PIPE_A)
        port map (clk_i => clk_i, rst_i => rst_i, i_req_i => s_ireq, i_rsp_o => s_irsp,
                  d_req_i => s_dreq, d_rsp_o => s_drsp, s_axil_i => s_req, s_axil_o => s_rsp);

    s_ireq.vld  <= i_vld;
    s_ireq.addr <= i_addr;
    s_ireq.data <= (others => '0');
    s_ireq.we   <= "0000";
    i_rdata     <= s_irsp.data;
    i_rdy       <= s_irsp.rdy;

    s_dreq.vld  <= d_vld;
    s_dreq.addr <= d_addr;
    s_dreq.data <= d_wdata;
    s_dreq.we   <= d_we;
    d_rdata     <= s_drsp.data;
    d_rdy       <= s_drsp.rdy;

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

end architecture;
