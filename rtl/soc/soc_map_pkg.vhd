------------------------------------------------------------------------------------------------------------------
--
-- File: soc_map_pkg.vhd
--
-- ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
-- "make soc-config".
--
-- Descrição : Mapa de memória do SoC: escravos da interconexão, decodificação de endereços, endereços base,
--             fontes de interrupção da PLIC, habilitação de cada periférico e parâmetros.
--             Cada escravo ocupa uma região de 256 MB, escolhida pelo nibble superior do endereço.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

package soc_map_pkg is

    -- Frequência do relógio do sistema (Hz)
    constant C_CLK_FREQ : integer := 100000000;

    -- Escravos da interconexão (SLV_NONE = endereço não mapeado)
    type slave_t is (SLV_NONE, SLV_ROM, SLV_RAM, SLV_UART, SLV_GPIO, SLV_VGA, SLV_NPU, SLV_DMA, SLV_CLINT, SLV_PLIC, SLV_SD, SLV_UART2);

    -- Subtipo usado como índice dos arrays do barramento
    subtype valid_slave_t is slave_t range SLV_ROM to SLV_UART2;

    -- Endereços base
    constant C_BASE_ROM     : std_logic_vector(31 downto 0) := x"00000000";
    constant C_BASE_RAM     : std_logic_vector(31 downto 0) := x"80000000";
    constant C_BASE_UART    : std_logic_vector(31 downto 0) := x"10000000";
    constant C_BASE_GPIO    : std_logic_vector(31 downto 0) := x"20000000";
    constant C_BASE_VGA     : std_logic_vector(31 downto 0) := x"30000000";
    constant C_BASE_NPU     : std_logic_vector(31 downto 0) := x"90000000";
    constant C_BASE_DMA     : std_logic_vector(31 downto 0) := x"40000000";
    constant C_BASE_CLINT   : std_logic_vector(31 downto 0) := x"50000000";
    constant C_BASE_PLIC    : std_logic_vector(31 downto 0) := x"60000000";
    constant C_BASE_SD      : std_logic_vector(31 downto 0) := x"70000000";
    constant C_BASE_UART2   : std_logic_vector(31 downto 0) := x"A0000000";

    -- Periféricos presentes na síntese (false = fora do SoC; o acesso responde zero na hora)
    constant C_EN_ROM       : boolean := true;
    constant C_EN_RAM       : boolean := true;
    constant C_EN_UART      : boolean := true;
    constant C_EN_GPIO      : boolean := true;
    constant C_EN_VGA       : boolean := true;
    constant C_EN_NPU       : boolean := true;
    constant C_EN_DMA       : boolean := true;
    constant C_EN_CLINT     : boolean := true;
    constant C_EN_PLIC      : boolean := true;
    constant C_EN_SD        : boolean := true;
    constant C_EN_UART2     : boolean := true;

    -- Fontes de interrupção da PLIC (0 = sem interrupção)
    constant C_IRQ_UART     : natural := 1;
    constant C_IRQ_GPIO     : natural := 4;
    constant C_IRQ_NPU      : natural := 3;
    constant C_IRQ_DMA      : natural := 2;
    constant C_IRQ_UART2    : natural := 5;

    -- Parâmetros dos periféricos
    constant C_UART_BAUD : integer := 921600;
    constant C_UART2_BAUD : integer := 115200;

    -- Escravo que atende um endereço
    function decodifica(addr : std_logic_vector(31 downto 0)) return slave_t;

end package;

package body soc_map_pkg is

    function decodifica(addr : std_logic_vector(31 downto 0)) return slave_t is
    begin
        case addr(31 downto 28) is
            when x"0" => return SLV_ROM;
            when x"1" => return SLV_UART;
            when x"2" => return SLV_GPIO;
            when x"3" => return SLV_VGA;
            when x"4" => return SLV_DMA;
            when x"5" => return SLV_CLINT;
            when x"6" => return SLV_PLIC;
            when x"7" => return SLV_SD;
            when x"8" => return SLV_RAM;
            when x"9" => return SLV_NPU;
            when x"A" => return SLV_UART2;
            when others => return SLV_NONE;
        end case;
    end function;

end package body;
