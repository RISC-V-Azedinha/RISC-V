------------------------------------------------------------------------------------------------------------------
-- File: nexys_a7_top.vhd
--
-- Topo da Nexys A7: o SoC com a DDR2 de 128 MB (MT47H64M16HR-25E). O build.tcl escolhe o topo pela placa
-- (<placa>_top), e só nesta placa gera os IPs da DDR2 (fpga/scripts/ip_ddr2.tcl).
--
--                     CLK_i (100 MHz) ──┬──────────────────────────► soc_top (relógio do SoC)
--                                       └─► MMCM ─► 200 MHz ───────► MIG (sistema e referência dos IDELAY)
--
--     soc_top ── AXI4 128 bits (relógio do SoC) ──► ddr2_cdc ── AXI4 (ui_clk, 81,25 MHz) ──► ddr2_mig ──► DDR2
--
-- O controlador do lado do SoC (a cache, ddr2_cache) fica dentro do soc_top, no relógio
-- dele; aqui ficam só o MIG, o conversor de relógio (axi_clock_converter) e os resets. O fim da calibração do
-- MIG passa por dois flip-flops para o relógio do SoC e vai ao sysid.
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

library unisim;
use unisim.vcomponents.all;

entity nexys_a7_top is
    generic (
        INIT_FILE : string := "build/fpga/boot/bootloader.hex";
        BUILD_ID  : std_logic_vector(31 downto 0) := x"00000000"
    );
    port (
        CLK_i       : in  std_logic;
        Reset_i     : in  std_logic;
        UART_TX_o   : out std_logic;
        UART_RX_i   : in  std_logic;
        UART_RTS_i  : in  std_logic;
        GPIO_LEDS_o : out std_logic_vector(15 downto 0);
        GPIO_SW_i   : in  std_logic_vector(15 downto 0);
        GPIO_BTN_i  : in  std_logic_vector( 3 downto 0);
        PMOD_JA_io  : inout std_logic_vector(7 downto 0);
        PMOD_JB_io  : inout std_logic_vector(7 downto 0);
        PMOD_JC_io  : inout std_logic_vector(7 downto 0);
        PMOD_JD_io  : inout std_logic_vector(7 downto 0);
        RGB0_o      : out std_logic_vector(2 downto 0);
        RGB1_o      : out std_logic_vector(2 downto 0);
        VGA_HS_o    : out std_logic;
        VGA_VS_o    : out std_logic;
        VGA_R_o     : out std_logic_vector(3 downto 0);
        VGA_G_o     : out std_logic_vector(3 downto 0);
        VGA_B_o     : out std_logic_vector(3 downto 0);
        SEG_CAT_o   : out std_logic_vector(6 downto 0);
        SEG_DP_o    : out std_logic;
        SEG_AN_o    : out std_logic_vector(7 downto 0);
        SD_SCK_o    : out std_logic;
        SD_CMD_o    : out std_logic;
        SD_DAT0_i   : in  std_logic;
        SD_DAT_o    : out std_logic_vector(3 downto 1);
        SD_RESET_o  : out std_logic;
        SD_CD_i     : in  std_logic;

        -- Acelerômetro (ADXL362), sensor de temperatura (ADT7420) e saída de áudio da placa
        ACL_SCLK_o  : out std_logic;
        ACL_MOSI_o  : out std_logic;
        ACL_MISO_i  : in  std_logic;
        ACL_CSN_o   : out std_logic;
        TMP_SCL_io  : inout std_logic;
        TMP_SDA_io  : inout std_logic;
        AUD_PWM_o   : out std_logic;
        AUD_SD_o    : out std_logic;

        -- DDR2
        ddr2_dq     : inout std_logic_vector(15 downto 0);
        ddr2_dqs_n  : inout std_logic_vector(1 downto 0);
        ddr2_dqs_p  : inout std_logic_vector(1 downto 0);
        ddr2_addr   : out std_logic_vector(12 downto 0);
        ddr2_ba     : out std_logic_vector(2 downto 0);
        ddr2_ras_n  : out std_logic;
        ddr2_cas_n  : out std_logic;
        ddr2_we_n   : out std_logic;
        ddr2_ck_p   : out std_logic_vector(0 downto 0);
        ddr2_ck_n   : out std_logic_vector(0 downto 0);
        ddr2_cke    : out std_logic_vector(0 downto 0);
        ddr2_cs_n   : out std_logic_vector(0 downto 0);
        ddr2_dm     : out std_logic_vector(1 downto 0);
        ddr2_odt    : out std_logic_vector(0 downto 0)
    );
end entity;

architecture rtl of nexys_a7_top is

    component ddr2_mig
        port (
            ddr2_dq             : inout std_logic_vector(15 downto 0);
            ddr2_dqs_n          : inout std_logic_vector(1 downto 0);
            ddr2_dqs_p          : inout std_logic_vector(1 downto 0);
            ddr2_addr           : out std_logic_vector(12 downto 0);
            ddr2_ba             : out std_logic_vector(2 downto 0);
            ddr2_ras_n          : out std_logic;
            ddr2_cas_n          : out std_logic;
            ddr2_we_n           : out std_logic;
            ddr2_ck_p           : out std_logic_vector(0 downto 0);
            ddr2_ck_n           : out std_logic_vector(0 downto 0);
            ddr2_cke            : out std_logic_vector(0 downto 0);
            ddr2_cs_n           : out std_logic_vector(0 downto 0);
            ddr2_dm             : out std_logic_vector(1 downto 0);
            ddr2_odt            : out std_logic_vector(0 downto 0);
            sys_clk_i           : in  std_logic;
            ui_clk              : out std_logic;
            ui_clk_sync_rst     : out std_logic;
            mmcm_locked         : out std_logic;
            aresetn             : in  std_logic;
            app_sr_req          : in  std_logic;
            app_ref_req         : in  std_logic;
            app_zq_req          : in  std_logic;
            app_sr_active       : out std_logic;
            app_ref_ack         : out std_logic;
            app_zq_ack          : out std_logic;
            s_axi_awid     : in  std_logic_vector(3 downto 0);
            s_axi_awaddr   : in  std_logic_vector(26 downto 0);
            s_axi_awlen    : in  std_logic_vector(7 downto 0);
            s_axi_awsize   : in  std_logic_vector(2 downto 0);
            s_axi_awburst  : in  std_logic_vector(1 downto 0);
            s_axi_awcache  : in  std_logic_vector(3 downto 0);
            s_axi_awprot   : in  std_logic_vector(2 downto 0);
            s_axi_awvalid  : in  std_logic;
            s_axi_awready  : out std_logic;
            s_axi_wdata    : in  std_logic_vector(127 downto 0);
            s_axi_wstrb    : in  std_logic_vector(15 downto 0);
            s_axi_wlast    : in  std_logic;
            s_axi_wvalid   : in  std_logic;
            s_axi_wready   : out std_logic;
            s_axi_bid      : out std_logic_vector(3 downto 0);
            s_axi_bresp    : out std_logic_vector(1 downto 0);
            s_axi_bvalid   : out std_logic;
            s_axi_bready   : in  std_logic;
            s_axi_arid     : in  std_logic_vector(3 downto 0);
            s_axi_araddr   : in  std_logic_vector(26 downto 0);
            s_axi_arlen    : in  std_logic_vector(7 downto 0);
            s_axi_arsize   : in  std_logic_vector(2 downto 0);
            s_axi_arburst  : in  std_logic_vector(1 downto 0);
            s_axi_arcache  : in  std_logic_vector(3 downto 0);
            s_axi_arprot   : in  std_logic_vector(2 downto 0);
            s_axi_arvalid  : in  std_logic;
            s_axi_arready  : out std_logic;
            s_axi_rid      : out std_logic_vector(3 downto 0);
            s_axi_rdata    : out std_logic_vector(127 downto 0);
            s_axi_rresp    : out std_logic_vector(1 downto 0);
            s_axi_rlast    : out std_logic;
            s_axi_rvalid   : out std_logic;
            s_axi_rready   : in  std_logic;
            s_axi_awlock        : in  std_logic_vector(0 downto 0);
            s_axi_awqos         : in  std_logic_vector(3 downto 0);
            s_axi_arlock        : in  std_logic_vector(0 downto 0);
            s_axi_arqos         : in  std_logic_vector(3 downto 0);
            init_calib_complete : out std_logic;
            sys_rst             : in  std_logic
        );
    end component;

    component ddr2_cdc
        port (
            s_axi_aclk    : in  std_logic;
            s_axi_aresetn : in  std_logic;
            s_axi_awid     : in  std_logic_vector(3 downto 0);
            s_axi_awaddr   : in  std_logic_vector(26 downto 0);
            s_axi_awlen    : in  std_logic_vector(7 downto 0);
            s_axi_awsize   : in  std_logic_vector(2 downto 0);
            s_axi_awburst  : in  std_logic_vector(1 downto 0);
            s_axi_awcache  : in  std_logic_vector(3 downto 0);
            s_axi_awprot   : in  std_logic_vector(2 downto 0);
            s_axi_awvalid  : in  std_logic;
            s_axi_awready  : out std_logic;
            s_axi_wdata    : in  std_logic_vector(127 downto 0);
            s_axi_wstrb    : in  std_logic_vector(15 downto 0);
            s_axi_wlast    : in  std_logic;
            s_axi_wvalid   : in  std_logic;
            s_axi_wready   : out std_logic;
            s_axi_bid      : out std_logic_vector(3 downto 0);
            s_axi_bresp    : out std_logic_vector(1 downto 0);
            s_axi_bvalid   : out std_logic;
            s_axi_bready   : in  std_logic;
            s_axi_arid     : in  std_logic_vector(3 downto 0);
            s_axi_araddr   : in  std_logic_vector(26 downto 0);
            s_axi_arlen    : in  std_logic_vector(7 downto 0);
            s_axi_arsize   : in  std_logic_vector(2 downto 0);
            s_axi_arburst  : in  std_logic_vector(1 downto 0);
            s_axi_arcache  : in  std_logic_vector(3 downto 0);
            s_axi_arprot   : in  std_logic_vector(2 downto 0);
            s_axi_arvalid  : in  std_logic;
            s_axi_arready  : out std_logic;
            s_axi_rid      : out std_logic_vector(3 downto 0);
            s_axi_rdata    : out std_logic_vector(127 downto 0);
            s_axi_rresp    : out std_logic_vector(1 downto 0);
            s_axi_rlast    : out std_logic;
            s_axi_rvalid   : out std_logic;
            s_axi_rready   : in  std_logic;
            s_axi_awlock  : in  std_logic_vector(0 downto 0);
            s_axi_awregion: in  std_logic_vector(3 downto 0);
            s_axi_awqos   : in  std_logic_vector(3 downto 0);
            s_axi_arlock  : in  std_logic_vector(0 downto 0);
            s_axi_arregion: in  std_logic_vector(3 downto 0);
            s_axi_arqos   : in  std_logic_vector(3 downto 0);
            m_axi_aclk    : in  std_logic;
            m_axi_aresetn : in  std_logic;
            m_axi_awid     : out std_logic_vector(3 downto 0);
            m_axi_awaddr   : out std_logic_vector(26 downto 0);
            m_axi_awlen    : out std_logic_vector(7 downto 0);
            m_axi_awsize   : out std_logic_vector(2 downto 0);
            m_axi_awburst  : out std_logic_vector(1 downto 0);
            m_axi_awcache  : out std_logic_vector(3 downto 0);
            m_axi_awprot   : out std_logic_vector(2 downto 0);
            m_axi_awvalid  : out std_logic;
            m_axi_awready  : in  std_logic;
            m_axi_wdata    : out std_logic_vector(127 downto 0);
            m_axi_wstrb    : out std_logic_vector(15 downto 0);
            m_axi_wlast    : out std_logic;
            m_axi_wvalid   : out std_logic;
            m_axi_wready   : in  std_logic;
            m_axi_bid      : in  std_logic_vector(3 downto 0);
            m_axi_bresp    : in  std_logic_vector(1 downto 0);
            m_axi_bvalid   : in  std_logic;
            m_axi_bready   : out std_logic;
            m_axi_arid     : out std_logic_vector(3 downto 0);
            m_axi_araddr   : out std_logic_vector(26 downto 0);
            m_axi_arlen    : out std_logic_vector(7 downto 0);
            m_axi_arsize   : out std_logic_vector(2 downto 0);
            m_axi_arburst  : out std_logic_vector(1 downto 0);
            m_axi_arcache  : out std_logic_vector(3 downto 0);
            m_axi_arprot   : out std_logic_vector(2 downto 0);
            m_axi_arvalid  : out std_logic;
            m_axi_arready  : in  std_logic;
            m_axi_rid      : in  std_logic_vector(3 downto 0);
            m_axi_rdata    : in  std_logic_vector(127 downto 0);
            m_axi_rresp    : in  std_logic_vector(1 downto 0);
            m_axi_rlast    : in  std_logic;
            m_axi_rvalid   : in  std_logic;
            m_axi_rready   : out std_logic;
            m_axi_awlock  : out std_logic_vector(0 downto 0);
            m_axi_awregion: out std_logic_vector(3 downto 0);
            m_axi_awqos   : out std_logic_vector(3 downto 0);
            m_axi_arlock  : out std_logic_vector(0 downto 0);
            m_axi_arregion: out std_logic_vector(3 downto 0);
            m_axi_arqos   : out std_logic_vector(3 downto 0)
        );
    end component;

    -- AXI4 do SoC (relógio do SoC) e do MIG (ui_clk)
    signal s_ddr_awid    : std_logic_vector(3 downto 0);
    signal s_ddr_awaddr  : std_logic_vector(26 downto 0);
    signal s_ddr_awlen   : std_logic_vector(7 downto 0);
    signal s_ddr_awsize  : std_logic_vector(2 downto 0);
    signal s_ddr_awburst : std_logic_vector(1 downto 0);
    signal s_ddr_awcache : std_logic_vector(3 downto 0);
    signal s_ddr_awprot  : std_logic_vector(2 downto 0);
    signal s_ddr_awvalid : std_logic;
    signal s_ddr_awready : std_logic;
    signal s_ddr_wdata   : std_logic_vector(127 downto 0);
    signal s_ddr_wstrb   : std_logic_vector(15 downto 0);
    signal s_ddr_wlast   : std_logic;
    signal s_ddr_wvalid  : std_logic;
    signal s_ddr_wready  : std_logic;
    signal s_ddr_bid     : std_logic_vector(3 downto 0);
    signal s_ddr_bresp   : std_logic_vector(1 downto 0);
    signal s_ddr_bvalid  : std_logic;
    signal s_ddr_bready  : std_logic;
    signal s_ddr_arid    : std_logic_vector(3 downto 0);
    signal s_ddr_araddr  : std_logic_vector(26 downto 0);
    signal s_ddr_arlen   : std_logic_vector(7 downto 0);
    signal s_ddr_arsize  : std_logic_vector(2 downto 0);
    signal s_ddr_arburst : std_logic_vector(1 downto 0);
    signal s_ddr_arcache : std_logic_vector(3 downto 0);
    signal s_ddr_arprot  : std_logic_vector(2 downto 0);
    signal s_ddr_arvalid : std_logic;
    signal s_ddr_arready : std_logic;
    signal s_ddr_rid     : std_logic_vector(3 downto 0);
    signal s_ddr_rdata   : std_logic_vector(127 downto 0);
    signal s_ddr_rresp   : std_logic_vector(1 downto 0);
    signal s_ddr_rlast   : std_logic;
    signal s_ddr_rvalid  : std_logic;
    signal s_ddr_rready  : std_logic;
    signal s_mig_awid    : std_logic_vector(3 downto 0);
    signal s_mig_awaddr  : std_logic_vector(26 downto 0);
    signal s_mig_awlen   : std_logic_vector(7 downto 0);
    signal s_mig_awsize  : std_logic_vector(2 downto 0);
    signal s_mig_awburst : std_logic_vector(1 downto 0);
    signal s_mig_awcache : std_logic_vector(3 downto 0);
    signal s_mig_awprot  : std_logic_vector(2 downto 0);
    signal s_mig_awvalid : std_logic;
    signal s_mig_awready : std_logic;
    signal s_mig_wdata   : std_logic_vector(127 downto 0);
    signal s_mig_wstrb   : std_logic_vector(15 downto 0);
    signal s_mig_wlast   : std_logic;
    signal s_mig_wvalid  : std_logic;
    signal s_mig_wready  : std_logic;
    signal s_mig_bid     : std_logic_vector(3 downto 0);
    signal s_mig_bresp   : std_logic_vector(1 downto 0);
    signal s_mig_bvalid  : std_logic;
    signal s_mig_bready  : std_logic;
    signal s_mig_arid    : std_logic_vector(3 downto 0);
    signal s_mig_araddr  : std_logic_vector(26 downto 0);
    signal s_mig_arlen   : std_logic_vector(7 downto 0);
    signal s_mig_arsize  : std_logic_vector(2 downto 0);
    signal s_mig_arburst : std_logic_vector(1 downto 0);
    signal s_mig_arcache : std_logic_vector(3 downto 0);
    signal s_mig_arprot  : std_logic_vector(2 downto 0);
    signal s_mig_arvalid : std_logic;
    signal s_mig_arready : std_logic;
    signal s_mig_rid     : std_logic_vector(3 downto 0);
    signal s_mig_rdata   : std_logic_vector(127 downto 0);
    signal s_mig_rresp   : std_logic_vector(1 downto 0);
    signal s_mig_rlast   : std_logic;
    signal s_mig_rvalid  : std_logic;
    signal s_mig_rready  : std_logic;

    -- Relógios e resets
    signal s_clk200      : std_logic;
    signal s_clk200_ub   : std_logic;
    signal s_mmcm_fb     : std_logic;
    signal s_mmcm_locked : std_logic;
    signal s_ui_clk      : std_logic;
    signal s_ui_rst      : std_logic;
    signal s_calib       : std_logic;
    signal r_calib_sync  : std_logic_vector(1 downto 0) := "00";       -- fim da calibração, no relógio do SoC
    signal r_soc_rst_n   : std_logic_vector(3 downto 0) := "0000";     -- reset do lado SoC do conversor

    attribute ASYNC_REG : string;
    attribute ASYNC_REG of r_calib_sync : signal is "TRUE";

begin

    -- ============================================================================================================
    -- SoC
    -- ============================================================================================================
    U_SOC: entity work.soc_top
        generic map (INIT_FILE => INIT_FILE, BUILD_ID => BUILD_ID, G_DDR2 => true)
        port map (
            CLK_i       => CLK_i,
            Reset_i     => Reset_i,
            UART_TX_o   => UART_TX_o,
            UART_RX_i   => UART_RX_i,
            UART_RTS_i  => UART_RTS_i,
            GPIO_LEDS_o => GPIO_LEDS_o,
            GPIO_SW_i   => GPIO_SW_i,
            GPIO_BTN_i  => GPIO_BTN_i,
            PMOD_JA_io  => PMOD_JA_io,
            PMOD_JB_io  => PMOD_JB_io,
            PMOD_JC_io  => PMOD_JC_io,
            PMOD_JD_io  => PMOD_JD_io,
            RGB0_o      => RGB0_o,
            RGB1_o      => RGB1_o,
            VGA_HS_o    => VGA_HS_o,
            VGA_VS_o    => VGA_VS_o,
            VGA_R_o     => VGA_R_o,
            VGA_G_o     => VGA_G_o,
            VGA_B_o     => VGA_B_o,
            SEG_CAT_o   => SEG_CAT_o,
            SEG_DP_o    => SEG_DP_o,
            SEG_AN_o    => SEG_AN_o,
            SD_SCK_o    => SD_SCK_o,
            SD_CMD_o    => SD_CMD_o,
            SD_DAT0_i   => SD_DAT0_i,
            SD_DAT_o    => SD_DAT_o,
            SD_RESET_o  => SD_RESET_o,
            SD_CD_i     => SD_CD_i,
            ACL_SCLK_o  => ACL_SCLK_o,
            ACL_MOSI_o  => ACL_MOSI_o,
            ACL_MISO_i  => ACL_MISO_i,
            ACL_CSN_o   => ACL_CSN_o,
            TMP_SCL_io  => TMP_SCL_io,
            TMP_SDA_io  => TMP_SDA_io,
            AUD_PWM_o   => AUD_PWM_o,
            AUD_SD_o    => AUD_SD_o,
            ddr_awid       => s_ddr_awid,
            ddr_awaddr     => s_ddr_awaddr,
            ddr_awlen      => s_ddr_awlen,
            ddr_awsize     => s_ddr_awsize,
            ddr_awburst    => s_ddr_awburst,
            ddr_awcache    => s_ddr_awcache,
            ddr_awprot     => s_ddr_awprot,
            ddr_awvalid    => s_ddr_awvalid,
            ddr_awready    => s_ddr_awready,
            ddr_wdata      => s_ddr_wdata,
            ddr_wstrb      => s_ddr_wstrb,
            ddr_wlast      => s_ddr_wlast,
            ddr_wvalid     => s_ddr_wvalid,
            ddr_wready     => s_ddr_wready,
            ddr_bid        => s_ddr_bid,
            ddr_bresp      => s_ddr_bresp,
            ddr_bvalid     => s_ddr_bvalid,
            ddr_bready     => s_ddr_bready,
            ddr_arid       => s_ddr_arid,
            ddr_araddr     => s_ddr_araddr,
            ddr_arlen      => s_ddr_arlen,
            ddr_arsize     => s_ddr_arsize,
            ddr_arburst    => s_ddr_arburst,
            ddr_arcache    => s_ddr_arcache,
            ddr_arprot     => s_ddr_arprot,
            ddr_arvalid    => s_ddr_arvalid,
            ddr_arready    => s_ddr_arready,
            ddr_rid        => s_ddr_rid,
            ddr_rdata      => s_ddr_rdata,
            ddr_rresp      => s_ddr_rresp,
            ddr_rlast      => s_ddr_rlast,
            ddr_rvalid     => s_ddr_rvalid,
            ddr_rready     => s_ddr_rready,
            ddr_calib_i => r_calib_sync(1)
        );

    -- ============================================================================================================
    -- 200 MHz para o MIG: MMCM com VCO de 1.000 MHz (100 MHz × 10), saída dividida por 5
    -- ============================================================================================================
    U_MMCM: MMCME2_BASE
        generic map (
            CLKIN1_PERIOD    => 10.0,
            CLKFBOUT_MULT_F  => 10.0,
            DIVCLK_DIVIDE    => 1,
            CLKOUT0_DIVIDE_F => 5.0
        )
        port map (
            CLKIN1   => CLK_i,
            CLKFBIN  => s_mmcm_fb,
            CLKFBOUT => s_mmcm_fb,
            CLKOUT0  => s_clk200_ub,
            LOCKED   => s_mmcm_locked,
            PWRDWN   => '0',
            RST      => '0'
        );

    U_BUFG200: BUFG port map (I => s_clk200_ub, O => s_clk200);

    -- ============================================================================================================
    -- Conversor de relógio AXI4: SoC → ui_clk
    -- ============================================================================================================
    -- O lado do SoC sai do reset alguns ciclos depois do MMCM travar e do MIG sair do reset dele
    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            if s_mmcm_locked = '0' then
                r_soc_rst_n <= (others => '0');
            else
                r_soc_rst_n <= r_soc_rst_n(2 downto 0) & '1';
            end if;
            r_calib_sync <= r_calib_sync(0) & s_calib;
        end if;
    end process;

    U_CDC: ddr2_cdc
        port map (
            s_axi_aclk     => CLK_i,
            s_axi_aresetn  => r_soc_rst_n(3),
            s_axi_awid      => s_ddr_awid,
            s_axi_awaddr    => s_ddr_awaddr,
            s_axi_awlen     => s_ddr_awlen,
            s_axi_awsize    => s_ddr_awsize,
            s_axi_awburst   => s_ddr_awburst,
            s_axi_awcache   => s_ddr_awcache,
            s_axi_awprot    => s_ddr_awprot,
            s_axi_awvalid   => s_ddr_awvalid,
            s_axi_awready   => s_ddr_awready,
            s_axi_wdata     => s_ddr_wdata,
            s_axi_wstrb     => s_ddr_wstrb,
            s_axi_wlast     => s_ddr_wlast,
            s_axi_wvalid    => s_ddr_wvalid,
            s_axi_wready    => s_ddr_wready,
            s_axi_bid       => s_ddr_bid,
            s_axi_bresp     => s_ddr_bresp,
            s_axi_bvalid    => s_ddr_bvalid,
            s_axi_bready    => s_ddr_bready,
            s_axi_arid      => s_ddr_arid,
            s_axi_araddr    => s_ddr_araddr,
            s_axi_arlen     => s_ddr_arlen,
            s_axi_arsize    => s_ddr_arsize,
            s_axi_arburst   => s_ddr_arburst,
            s_axi_arcache   => s_ddr_arcache,
            s_axi_arprot    => s_ddr_arprot,
            s_axi_arvalid   => s_ddr_arvalid,
            s_axi_arready   => s_ddr_arready,
            s_axi_rid       => s_ddr_rid,
            s_axi_rdata     => s_ddr_rdata,
            s_axi_rresp     => s_ddr_rresp,
            s_axi_rlast     => s_ddr_rlast,
            s_axi_rvalid    => s_ddr_rvalid,
            s_axi_rready    => s_ddr_rready,
            s_axi_awlock   => "0",
            s_axi_awregion => "0000",
            s_axi_awqos    => "0000",
            s_axi_arlock   => "0",
            s_axi_arregion => "0000",
            s_axi_arqos    => "0000",
            m_axi_aclk     => s_ui_clk,
            m_axi_aresetn  => not s_ui_rst,
            m_axi_awid      => s_mig_awid,
            m_axi_awaddr    => s_mig_awaddr,
            m_axi_awlen     => s_mig_awlen,
            m_axi_awsize    => s_mig_awsize,
            m_axi_awburst   => s_mig_awburst,
            m_axi_awcache   => s_mig_awcache,
            m_axi_awprot    => s_mig_awprot,
            m_axi_awvalid   => s_mig_awvalid,
            m_axi_awready   => s_mig_awready,
            m_axi_wdata     => s_mig_wdata,
            m_axi_wstrb     => s_mig_wstrb,
            m_axi_wlast     => s_mig_wlast,
            m_axi_wvalid    => s_mig_wvalid,
            m_axi_wready    => s_mig_wready,
            m_axi_bid       => s_mig_bid,
            m_axi_bresp     => s_mig_bresp,
            m_axi_bvalid    => s_mig_bvalid,
            m_axi_bready    => s_mig_bready,
            m_axi_arid      => s_mig_arid,
            m_axi_araddr    => s_mig_araddr,
            m_axi_arlen     => s_mig_arlen,
            m_axi_arsize    => s_mig_arsize,
            m_axi_arburst   => s_mig_arburst,
            m_axi_arcache   => s_mig_arcache,
            m_axi_arprot    => s_mig_arprot,
            m_axi_arvalid   => s_mig_arvalid,
            m_axi_arready   => s_mig_arready,
            m_axi_rid       => s_mig_rid,
            m_axi_rdata     => s_mig_rdata,
            m_axi_rresp     => s_mig_rresp,
            m_axi_rlast     => s_mig_rlast,
            m_axi_rvalid    => s_mig_rvalid,
            m_axi_rready    => s_mig_rready,
            m_axi_awlock   => open,
            m_axi_awregion => open,
            m_axi_awqos    => open,
            m_axi_arlock   => open,
            m_axi_arregion => open,
            m_axi_arqos    => open
        );

    -- ============================================================================================================
    -- MIG
    -- ============================================================================================================
    U_MIG: ddr2_mig
        port map (
            ddr2_dq             => ddr2_dq,
            ddr2_dqs_n          => ddr2_dqs_n,
            ddr2_dqs_p          => ddr2_dqs_p,
            ddr2_addr           => ddr2_addr,
            ddr2_ba             => ddr2_ba,
            ddr2_ras_n          => ddr2_ras_n,
            ddr2_cas_n          => ddr2_cas_n,
            ddr2_we_n           => ddr2_we_n,
            ddr2_ck_p           => ddr2_ck_p,
            ddr2_ck_n           => ddr2_ck_n,
            ddr2_cke            => ddr2_cke,
            ddr2_cs_n           => ddr2_cs_n,
            ddr2_dm             => ddr2_dm,
            ddr2_odt            => ddr2_odt,
            sys_clk_i           => s_clk200,
            ui_clk              => s_ui_clk,
            ui_clk_sync_rst     => s_ui_rst,
            mmcm_locked         => open,
            aresetn             => not s_ui_rst,
            app_sr_req          => '0',
            app_ref_req         => '0',
            app_zq_req          => '0',
            app_sr_active       => open,
            app_ref_ack         => open,
            app_zq_ack          => open,
            s_axi_awid      => s_mig_awid,
            s_axi_awaddr    => s_mig_awaddr,
            s_axi_awlen     => s_mig_awlen,
            s_axi_awsize    => s_mig_awsize,
            s_axi_awburst   => s_mig_awburst,
            s_axi_awcache   => s_mig_awcache,
            s_axi_awprot    => s_mig_awprot,
            s_axi_awvalid   => s_mig_awvalid,
            s_axi_awready   => s_mig_awready,
            s_axi_wdata     => s_mig_wdata,
            s_axi_wstrb     => s_mig_wstrb,
            s_axi_wlast     => s_mig_wlast,
            s_axi_wvalid    => s_mig_wvalid,
            s_axi_wready    => s_mig_wready,
            s_axi_bid       => s_mig_bid,
            s_axi_bresp     => s_mig_bresp,
            s_axi_bvalid    => s_mig_bvalid,
            s_axi_bready    => s_mig_bready,
            s_axi_arid      => s_mig_arid,
            s_axi_araddr    => s_mig_araddr,
            s_axi_arlen     => s_mig_arlen,
            s_axi_arsize    => s_mig_arsize,
            s_axi_arburst   => s_mig_arburst,
            s_axi_arcache   => s_mig_arcache,
            s_axi_arprot    => s_mig_arprot,
            s_axi_arvalid   => s_mig_arvalid,
            s_axi_arready   => s_mig_arready,
            s_axi_rid       => s_mig_rid,
            s_axi_rdata     => s_mig_rdata,
            s_axi_rresp     => s_mig_rresp,
            s_axi_rlast     => s_mig_rlast,
            s_axi_rvalid    => s_mig_rvalid,
            s_axi_rready    => s_mig_rready,
            s_axi_awlock        => "0",
            s_axi_awqos         => "0000",
            s_axi_arlock        => "0",
            s_axi_arqos         => "0000",
            init_calib_complete => s_calib,
            sys_rst             => not s_mmcm_locked
        );

end architecture;
