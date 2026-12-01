------------------------------------------------------------------------------------------------------------------
--
-- File: soc_map_pkg.vhd
--
-- Descrição : Mapa de memória do SoC: a lista de escravos da interconexão e a decodificação de endereços.
--             Cada escravo ocupa uma região de 256 MB, escolhida pelo nibble superior do endereço.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

package soc_map_pkg is

    -- Escravos da interconexão (SLV_NONE = endereço não mapeado)
    type slave_t is (SLV_NONE, SLV_ROM, SLV_RAM, SLV_UART, SLV_GPIO, SLV_VGA, SLV_NPU, SLV_DMA, SLV_CLINT, SLV_PLIC, SLV_SD, SLV_UART2);

    -- Subtipo usado como índice dos arrays do barramento
    subtype valid_slave_t is slave_t range SLV_ROM to SLV_UART2;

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
