------------------------------------------------------------------------------------------------------------------
-- File: nexys4_top.vhd
--
-- Topo da Nexys 4: só o SoC. A placa não tem DDR2 (a memória externa dela é uma Cellular RAM), então o SoC vai
-- com G_DDR2 = false: a região 0xC responde com erro (DECERR) e o bit da DDR2 no sysid fica em 0.
--
-- O build.tcl escolhe o topo pela placa (<placa>_top). As portas são as do soc_top, com os mesmos nomes do XDC.
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity nexys4_top is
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
        AUD_SD_o    : out std_logic
    );
end entity;

architecture rtl of nexys4_top is
begin

    U_SOC: entity work.soc_top
        generic map (INIT_FILE => INIT_FILE, BUILD_ID => BUILD_ID, G_DDR2 => false)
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
            AUD_SD_o    => AUD_SD_o
        );

end architecture;
