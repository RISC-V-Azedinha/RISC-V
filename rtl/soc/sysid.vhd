-------------------------------------------------------------------------------------------------------------
-- File: sysid.vhd
--
-- Descrição : Identificação do SoC: diz ao software (e ao depurador) qual SoC está na placa.
--             Subordinado APB somente leitura, sem estados de espera. Os valores são constantes da síntese, menos
--             o STATUS:
--
--             0x00 ID        "AZED" (0x44455A41): confirma que há um SoC RISC-V Azedinha com sysid
--             0x04 VERSION   versão do SoC, maior << 16 | menor << 8 | correção (soc_config.yml)
--             0x08 CLK_HZ    frequência do relógio do sistema
--             0x0C FEATURES  periféricos presentes: bit i = i-ésimo subordinado de soc_config.yml
--             0x10 CORE      núcleo sintetizado: 1 monociclo, 2 multiciclo, 3 pipeline (C_CORE_ID do núcleo)
--             0x14 BUILD     commit do bitstream (8 dígitos hexadecimais do git, passados pelo build.tcl;
--                            0 numa simulação ou síntese avulsa)
--             0x18 STATUS    estado do hardware: bit 0 = DDR2 calibrada e pronta para uso (0 sem DDR2)
--
--             As outras posições leem 0. Uma escrita responde com erro (PSLVERR): a CPU recebe uma exceção de
--             acesso, o que denuncia um ponteiro errado em vez de engoli-lo.
--
-------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.soc_map_pkg.all;
use work.riscv_uarch_pkg.all;

entity sysid is
    generic (
        CLK_FREQ : integer                       := C_CLK_FREQ;
        CORE_ID  : natural                       := C_CORE_ID;
        BUILD_ID : std_logic_vector(31 downto 0) := x"00000000";
        FEATURES : std_logic_vector(31 downto 0) := C_SOC_FEATURES    -- O soc_top zera os blocos que a placa não tem
    );
    port (
        -- APB (subordinado, sem estados de espera)
        psel_i      : in  std_logic;
        penable_i   : in  std_logic;
        pwrite_i    : in  std_logic;
        paddr_i     : in  std_logic_vector(4 downto 0);
        pwdata_i    : in  std_logic_vector(31 downto 0);
        prdata_o    : out std_logic_vector(31 downto 0);
        pready_o    : out std_logic;
        pslverr_o   : out std_logic;

        status_i    : in  std_logic_vector(31 downto 0) := (others => '0')
    );
end entity;

architecture rtl of sysid is

    constant C_ID : std_logic_vector(31 downto 0) := x"44455A41";   -- "AZED" na ordem da memória

begin

    pready_o  <= '1';
    pslverr_o <= psel_i and pwrite_i;

    with paddr_i(4 downto 2) select prdata_o <=
        C_ID                                               when "000",
        C_SOC_VERSION                                      when "001",
        std_logic_vector(to_unsigned(CLK_FREQ, 32))        when "010",
        FEATURES                                           when "011",
        std_logic_vector(to_unsigned(CORE_ID, 32))         when "100",
        BUILD_ID                                           when "101",
        status_i                                           when "110",
        (others => '0')                                    when others;

end architecture;
