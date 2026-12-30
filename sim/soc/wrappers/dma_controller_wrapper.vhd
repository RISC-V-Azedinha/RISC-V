------------------------------------------------------------------------------------------------------------------
--
-- File: dma_controller_wrapper.vhd
--
-- Descrição : Wrapper de simulação do dma_controller: os dois gerenciadores (leitura e escrita) juntos num só
--             barramento AXI4-Lite de portas planas (m_axil_*), para um único modelo de memória do cocotbext-axi.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity dma_controller_wrapper is
    port (
        clk_i                 : in  std_logic;
        rst_i                 : in  std_logic;
        soc_en_i              : in  std_logic;
        psel_i                : in  std_logic;
        penable_i             : in  std_logic;
        pwrite_i              : in  std_logic;
        paddr_i               : in  std_logic_vector(3 downto 0);
        pwdata_i              : in  std_logic_vector(31 downto 0);
        prdata_o              : out std_logic_vector(31 downto 0);
        pready_o              : out std_logic;
        pslverr_o             : out std_logic;
        busy_o                : out std_logic;                     -- Espiado do DUT, para medir ciclos
        m_axil_awaddr         : out std_logic_vector(31 downto 0);
        m_axil_awprot         : out std_logic_vector(2 downto 0);
        m_axil_awvalid        : out std_logic;
        m_axil_awready        : in  std_logic;
        m_axil_wdata          : out std_logic_vector(31 downto 0);
        m_axil_wstrb          : out std_logic_vector(3 downto 0);
        m_axil_wvalid         : out std_logic;
        m_axil_wready         : in  std_logic;
        m_axil_bresp          : in  std_logic_vector(1 downto 0);
        m_axil_bvalid         : in  std_logic;
        m_axil_bready         : out std_logic;
        m_axil_araddr         : out std_logic_vector(31 downto 0);
        m_axil_arprot         : out std_logic_vector(2 downto 0);
        m_axil_arvalid        : out std_logic;
        m_axil_arready        : in  std_logic;
        m_axil_rdata          : in  std_logic_vector(31 downto 0);
        m_axil_rresp          : in  std_logic_vector(1 downto 0);
        m_axil_rvalid         : in  std_logic;
        m_axil_rready         : out std_logic;
        irq_done_o            : out std_logic
    );
end entity;

architecture sim of dma_controller_wrapper is
    signal s_rd_req, s_wr_req : axil_req_t;
    signal s_rd_rsp, s_wr_rsp : axil_rsp_t;
begin
    U_DUT: entity work.dma_controller
        port map (clk_i => clk_i, rst_i => rst_i, soc_en_i => soc_en_i,
                  psel_i => psel_i, penable_i => penable_i, pwrite_i => pwrite_i, paddr_i => paddr_i,
                  pwdata_i => pwdata_i, prdata_o => prdata_o, pready_o => pready_o, pslverr_o => pslverr_o,
                  m_rd_o => s_rd_req, m_rd_i => s_rd_rsp, m_wr_o => s_wr_req, m_wr_i => s_wr_rsp,
                  irq_done_o => irq_done_o);

    busy_o <= << signal .dma_controller_wrapper.U_DUT.r_busy : std_logic >>;

    m_axil_araddr  <= s_rd_req.araddr;
    m_axil_arprot  <= s_rd_req.arprot;
    m_axil_arvalid <= s_rd_req.arvalid;
    m_axil_rready  <= s_rd_req.rready;
    m_axil_awaddr  <= s_wr_req.awaddr;
    m_axil_awprot  <= s_wr_req.awprot;
    m_axil_awvalid <= s_wr_req.awvalid;
    m_axil_wdata   <= s_wr_req.wdata;
    m_axil_wstrb   <= s_wr_req.wstrb;
    m_axil_wvalid  <= s_wr_req.wvalid;
    m_axil_bready  <= s_wr_req.bready;

    s_rd_rsp <= (arready => m_axil_arready, rdata => m_axil_rdata, rresp => m_axil_rresp, rvalid => m_axil_rvalid,
                 awready => '0', wready => '0', bresp => "00", bvalid => '0');
    s_wr_rsp <= (awready => m_axil_awready, wready => m_axil_wready, bresp => m_axil_bresp, bvalid => m_axil_bvalid,
                 arready => '0', rdata => (others => '0'), rresp => "00", rvalid => '0');

end architecture;
