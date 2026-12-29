------------------------------------------------------------------------------------------------------------------
--
-- File: apb_to_bus.vhd
--
-- Descrição : Escravo APB que conduz um periférico do barramento legado (vld/rdy), sem lógica sequencial.
--
--             É a ponte de migração da #49: cada periférico de controle entra no APB por um destes, sem ser
--             alterado, até ganhar a sua interface APB nativa (#51).
--
--               vld     = PSEL and PENABLE   (só na fase de acesso: um pedido por transação)
--               PREADY  = rdy
--               PSLVERR = 0
--
--             O vld cai depois de cada acesso (o APB volta à preparação ou ao repouso), que é o que os
--             periféricos esperam para distinguir dois pedidos seguidos.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.bus_pkg.all;

entity apb_to_bus is
    port (
        apb_i     : in  apb_req_t;
        apb_o     : out apb_rsp_t;

        bus_req_o : out bus_req_t;
        bus_rsp_i : in  bus_rsp_t
    );
end entity;

architecture rtl of apb_to_bus is
begin

    bus_req_o.vld  <= apb_i.psel and apb_i.penable;
    bus_req_o.addr <= apb_i.paddr;
    bus_req_o.data <= apb_i.pwdata;
    bus_req_o.we   <= apb_i.pstrb when apb_i.pwrite = '1' else "0000";

    apb_o.prdata  <= bus_rsp_i.data;
    apb_o.pready  <= bus_rsp_i.rdy;
    apb_o.pslverr <= '0';

end architecture;
