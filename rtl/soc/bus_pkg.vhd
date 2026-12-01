------------------------------------------------------------------------------------------------------------------
--
-- File: bus_pkg.vhd
--
-- Descrição : Tipos e funções do barramento do SoC.
--
--             Toda transação entre um mestre (CPU, DMA) e um escravo (memórias e periféricos) usa os mesmos
--             dois records: bus_req_t (pedido) e bus_rsp_t (resposta). A interconexão entrega a cada escravo
--             um bus_req_t e recebe dele um bus_rsp_t, em arrays indexados pelo tipo slave_t. Assim, ligar um
--             escravo novo no soc_top é preencher uma posição desses arrays.
--
--             Protocolo (igual ao usado pelos periféricos desde o início):
--               - vld = '1' marca um pedido; we /= "0000" indica escrita (máscara de bytes) e "0000", leitura;
--               - o escravo responde com rdy = '1' no ciclo em que o pedido termina (dado de leitura em data);
--               - enquanto rdy = '0', o pedido é mantido estável e a interconexão retém o escravo para o mestre.
--
--             O mapa de memória (slave_t e decodifica) mora em soc_map_pkg, gerado a partir de soc_config.yml.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.soc_map_pkg.all;

package bus_pkg is

    -- Pedido de um mestre a um escravo
    type bus_req_t is record
        addr : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0);
        we   : std_logic_vector( 3 downto 0);   -- Máscara de bytes: "0000" = leitura
        vld  : std_logic;
    end record;

    -- Resposta de um escravo
    type bus_rsp_t is record
        data : std_logic_vector(31 downto 0);
        rdy  : std_logic;
    end record;

    -- Pedido ocioso
    constant C_BUS_REQ_IDLE : bus_req_t := (addr => (others => '0'), data => (others => '0'), we => (others => '0'), vld => '0');

    -- Resposta de um escravo ausente (desabilitado na configuração): conclui na hora, lendo zero,
    -- para que um acesso a ele nunca trave o barramento
    constant C_BUS_RSP_NONE : bus_rsp_t := (data => (others => '0'), rdy => '1');

    -- Arrays indexados pelos escravos do mapa de memória
    type bus_req_arr_t is array (valid_slave_t) of bus_req_t;
    type bus_rsp_arr_t is array (valid_slave_t) of bus_rsp_t;
    type bus_sl_arr_t  is array (valid_slave_t) of std_logic;

    -- '1' se o pedido é uma escrita (qualquer byte habilitado)
    function bus_is_write(req : bus_req_t) return std_logic;

end package;

package body bus_pkg is

    function bus_is_write(req : bus_req_t) return std_logic is
    begin
        if req.we /= "0000" then
            return '1';
        end if;
        return '0';
    end function;

end package body;
