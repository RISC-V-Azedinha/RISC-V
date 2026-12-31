------------------------------------------------------------------------------------------------------------------
--
-- File: soc_map_pkg.vhd
--
-- ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
-- "make soc-config".
--
-- Descrição : Mapa de memória do SoC: subordinados da interconexão, decodificação de endereços, endereços base,
--             fontes de interrupção da PLIC, habilitação de cada periférico e parâmetros.
--             O nibble superior do endereço escolhe a região de 256 MB. Uma memória ocupa a região inteira; os
--             periféricos ocupam janelas dentro de uma região (4 KB no APB), comparadas só nos bits acima da janela.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

package soc_map_pkg is

    -- Frequência do relógio do sistema (Hz)
    constant C_CLK_FREQ : integer := 100000000;

    -- Versão do SoC (maior << 16 | menor << 8 | correção) e periféricos presentes (bit i = i-ésimo subordinado)
    constant C_SOC_VERSION : std_logic_vector(31 downto 0) := x"00030100";
    constant C_SOC_FEATURES : std_logic_vector(31 downto 0) := x"0000FFFF";
    -- Bits de FEATURES que dependem da placa ("board: true"): o soc_top os zera se a placa não tiver o bloco
    constant C_SOC_FEATURES_BOARD : std_logic_vector(31 downto 0) := x"00001000";

    -- Subordinados da interconexão (SUB_NONE = endereço não mapeado)
    type subordinate_t is (SUB_NONE, SUB_ROM, SUB_RAM, SUB_UART, SUB_GPIO, SUB_VGA, SUB_NPU, SUB_DMA, SUB_CLINT, SUB_PLIC, SUB_SD, SUB_UART2, SUB_SYSID, SUB_DDR2, SUB_SPI, SUB_I2C, SUB_TIMER);

    -- Subtipo usado como índice dos arrays do barramento
    subtype valid_subordinate_t is subordinate_t range SUB_ROM to SUB_TIMER;

    -- Endereços base
    constant C_BASE_ROM   : std_logic_vector(31 downto 0) := x"00000000";
    constant C_BASE_RAM   : std_logic_vector(31 downto 0) := x"80000000";
    constant C_BASE_UART  : std_logic_vector(31 downto 0) := x"10000000";
    constant C_BASE_GPIO  : std_logic_vector(31 downto 0) := x"10002000";
    constant C_BASE_VGA   : std_logic_vector(31 downto 0) := x"20000000";
    constant C_BASE_NPU   : std_logic_vector(31 downto 0) := x"20020000";
    constant C_BASE_DMA   : std_logic_vector(31 downto 0) := x"10004000";
    constant C_BASE_CLINT : std_logic_vector(31 downto 0) := x"10005000";
    constant C_BASE_PLIC  : std_logic_vector(31 downto 0) := x"10400000";
    constant C_BASE_SD    : std_logic_vector(31 downto 0) := x"10003000";
    constant C_BASE_UART2 : std_logic_vector(31 downto 0) := x"10001000";
    constant C_BASE_SYSID : std_logic_vector(31 downto 0) := x"10006000";
    constant C_BASE_DDR2  : std_logic_vector(31 downto 0) := x"C0000000";
    constant C_BASE_SPI   : std_logic_vector(31 downto 0) := x"10007000";
    constant C_BASE_I2C   : std_logic_vector(31 downto 0) := x"10008000";
    constant C_BASE_TIMER : std_logic_vector(31 downto 0) := x"10009000";

    -- Periféricos presentes na síntese (false = fora do SoC; o acesso responde com erro de decodificação). Os de
    -- "board: true" dependem também da placa (generic do soc_top).
    constant C_EN_ROM   : boolean := true;
    constant C_EN_RAM   : boolean := true;
    constant C_EN_UART  : boolean := true;
    constant C_EN_GPIO  : boolean := true;
    constant C_EN_VGA   : boolean := true;
    constant C_EN_NPU   : boolean := true;
    constant C_EN_DMA   : boolean := true;
    constant C_EN_CLINT : boolean := true;
    constant C_EN_PLIC  : boolean := true;
    constant C_EN_SD    : boolean := true;
    constant C_EN_UART2 : boolean := true;
    constant C_EN_SYSID : boolean := true;
    constant C_EN_DDR2  : boolean := true;
    constant C_EN_SPI   : boolean := true;
    constant C_EN_I2C   : boolean := true;
    constant C_EN_TIMER : boolean := true;

    -- Fontes de interrupção da PLIC (0 = sem interrupção)
    constant C_IRQ_UART  : natural := 1;
    constant C_IRQ_GPIO  : natural := 4;
    constant C_IRQ_NPU   : natural := 3;
    constant C_IRQ_DMA   : natural := 2;
    constant C_IRQ_UART2 : natural := 5;
    constant C_IRQ_SPI   : natural := 6;
    constant C_IRQ_I2C   : natural := 7;
    constant C_IRQ_TIMER : natural := 8;

    -- Parâmetros dos periféricos
    constant C_UART_BAUD  : integer := 921600;
    constant C_UART2_BAUD : integer := 115200;

    -- Subordinados do crossbar AXI4-Lite (AXS_APB = ponte para o APB; AXS_NONE = DECERR no crossbar). Os de
    -- "bus: cpu" ficam fora: só o roteador da CPU os acessa, e o crossbar responde DECERR na região deles.
    type axi_subordinate_t is (AXS_NONE, AXS_RAM, AXS_VGA, AXS_NPU, AXS_DDR2, AXS_APB);
    subtype valid_axi_subordinate_t is axi_subordinate_t range AXS_RAM to AXS_APB;

    -- Subordinados do APB, atrás da ponte (APS_NONE = DECERR na ponte)
    type apb_subordinate_t is (APS_NONE, APS_UART, APS_GPIO, APS_DMA, APS_CLINT, APS_PLIC, APS_SD, APS_UART2, APS_SYSID, APS_SPI, APS_I2C, APS_TIMER);
    subtype valid_apb_subordinate_t is apb_subordinate_t range APS_UART to APS_TIMER;

    -- Subordinado que atende um endereço
    function decodifica(addr : std_logic_vector(31 downto 0)) return subordinate_t;

    -- Subordinado do crossbar: regiões do APB vão à ponte; subordinado AXI desabilitado ou região livre dá AXS_NONE
    function decodifica_axi(addr : std_logic_vector(31 downto 0)) return axi_subordinate_t;

    -- Subordinado do APB: periférico desabilitado ou região fora do APB dá APS_NONE
    function decodifica_apb(addr : std_logic_vector(31 downto 0)) return apb_subordinate_t;

    -- Atributos de região (PMA)
    function regiao_exec(addr : std_logic_vector(31 downto 0)) return boolean;   -- executável: aceita busca de instruções
    function regiao_cacheable(addr : std_logic_vector(31 downto 0)) return boolean;   -- pode ficar em cache
    function regiao_idempotent(addr : std_logic_vector(31 downto 0)) return boolean;   -- leitura sem efeito colateral: pode ser repetida ou antecipada

end package;

package body soc_map_pkg is

    function decodifica(addr : std_logic_vector(31 downto 0)) return subordinate_t is
    begin
        case addr(31 downto 28) is
            when x"0" => return SUB_ROM;
            when x"1" =>
                if addr(27 downto 12) = "0000000000000000" then return SUB_UART; end if;   -- uart
                if addr(27 downto 12) = "0000000000000001" then return SUB_UART2; end if;   -- uart2
                if addr(27 downto 12) = "0000000000000010" then return SUB_GPIO; end if;   -- gpio
                if addr(27 downto 12) = "0000000000000011" then return SUB_SD; end if;   -- sd
                if addr(27 downto 12) = "0000000000000100" then return SUB_DMA; end if;   -- dma
                if addr(27 downto 12) = "0000000000000101" then return SUB_CLINT; end if;   -- clint
                if addr(27 downto 12) = "0000000000000110" then return SUB_SYSID; end if;   -- sysid
                if addr(27 downto 12) = "0000000000000111" then return SUB_SPI; end if;   -- spi
                if addr(27 downto 12) = "0000000000001000" then return SUB_I2C; end if;   -- i2c
                if addr(27 downto 12) = "0000000000001001" then return SUB_TIMER; end if;   -- timer
                if addr(27 downto 22) = "000001" then return SUB_PLIC; end if;   -- plic
                return SUB_NONE;
            when x"2" =>
                if addr(27 downto 17) = "00000000000" then return SUB_VGA; end if;   -- vga
                if addr(27 downto 12) = "0000000000100000" then return SUB_NPU; end if;   -- npu
                return SUB_NONE;
            when x"8" => return SUB_RAM;
            when x"C" => return SUB_DDR2;
            when others => return SUB_NONE;
        end case;
    end function;

    function decodifica_axi(addr : std_logic_vector(31 downto 0)) return axi_subordinate_t is
    begin
        case addr(31 downto 28) is
            when x"1" => return AXS_APB;
            when x"2" =>
                if addr(27 downto 17) = "00000000000" then return AXS_VGA; end if;   -- vga
                if addr(27 downto 12) = "0000000000100000" then return AXS_NPU; end if;   -- npu
                return AXS_NONE;
            when x"8" => return AXS_RAM;
            when x"C" => return AXS_DDR2;
            when others => return AXS_NONE;
        end case;
    end function;

    function decodifica_apb(addr : std_logic_vector(31 downto 0)) return apb_subordinate_t is
    begin
        case addr(31 downto 28) is
            when x"1" =>
                if addr(27 downto 12) = "0000000000000000" then return APS_UART; end if;   -- uart
                if addr(27 downto 12) = "0000000000000001" then return APS_UART2; end if;   -- uart2
                if addr(27 downto 12) = "0000000000000010" then return APS_GPIO; end if;   -- gpio
                if addr(27 downto 12) = "0000000000000011" then return APS_SD; end if;   -- sd
                if addr(27 downto 12) = "0000000000000100" then return APS_DMA; end if;   -- dma
                if addr(27 downto 12) = "0000000000000101" then return APS_CLINT; end if;   -- clint
                if addr(27 downto 12) = "0000000000000110" then return APS_SYSID; end if;   -- sysid
                if addr(27 downto 12) = "0000000000000111" then return APS_SPI; end if;   -- spi
                if addr(27 downto 12) = "0000000000001000" then return APS_I2C; end if;   -- i2c
                if addr(27 downto 12) = "0000000000001001" then return APS_TIMER; end if;   -- timer
                if addr(27 downto 22) = "000001" then return APS_PLIC; end if;   -- plic
                return APS_NONE;
            when others => return APS_NONE;
        end case;
    end function;

    function regiao_exec(addr : std_logic_vector(31 downto 0)) return boolean is
    begin
        case addr(31 downto 28) is
            when x"0" => return true;
            when x"8" => return true;
            when x"C" => return true;
            when others => return false;
        end case;
    end function;

    function regiao_cacheable(addr : std_logic_vector(31 downto 0)) return boolean is
    begin
        case addr(31 downto 28) is
            when x"0" => return true;
            when x"8" => return true;
            when x"C" => return true;
            when others => return false;
        end case;
    end function;

    function regiao_idempotent(addr : std_logic_vector(31 downto 0)) return boolean is
    begin
        case addr(31 downto 28) is
            when x"0" => return true;
            when x"8" => return true;
            when x"C" => return true;
            when others => return false;
        end case;
    end function;

end package body;
