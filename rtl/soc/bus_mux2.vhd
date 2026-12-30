------------------------------------------------------------------------------------------------------------------
--
-- File: bus_mux2.vhd
--
-- Descrição : Dois gerenciadores do barramento legado (vld/rdy) num subordinado, com prioridade fixa e posse travada.
--
--             Usado na porta B da RAM: o gerenciador A é o adaptador AXI4-Lite (o DMA chega por ele) e o B é a CPU,
--             que acessa a RAM direto. A prioridade do A é a de antes da migração (DMA primeiro). Um pedido
--             que já começou e espera o rdy mantém o subordinado até terminar, mesmo que o outro gerenciador peça.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.bus_pkg.all;

entity bus_mux2 is
    port (
        clk_i   : in  std_logic;
        rst_i   : in  std_logic;

        a_req_i : in  bus_req_t;          -- Gerenciador prioritário
        a_rsp_o : out bus_rsp_t;
        b_req_i : in  bus_req_t;
        b_rsp_o : out bus_rsp_t;

        s_req_o : out bus_req_t;
        s_rsp_i : in  bus_rsp_t
    );
end entity;

architecture rtl of bus_mux2 is

    type owner_t is (OWN_NONE, OWN_A, OWN_B);

    signal r_lock : owner_t := OWN_NONE;
    signal s_own  : owner_t;

begin

    s_own <= r_lock when r_lock /= OWN_NONE else
             OWN_A  when a_req_i.vld = '1' else
             OWN_B  when b_req_i.vld = '1' else
             OWN_NONE;

    s_req_o <= a_req_i when s_own = OWN_A else
               b_req_i when s_own = OWN_B else
               C_BUS_REQ_IDLE;

    a_rsp_o.data <= s_rsp_i.data;
    a_rsp_o.rdy  <= s_rsp_i.rdy when s_own = OWN_A else '0';
    b_rsp_o.data <= s_rsp_i.data;
    b_rsp_o.rdy  <= s_rsp_i.rdy when s_own = OWN_B else '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_lock <= OWN_NONE;
            elsif s_own /= OWN_NONE and s_rsp_i.rdy = '0' then
                r_lock <= s_own;
            else
                r_lock <= OWN_NONE;
            end if;
        end if;
    end process;

end architecture;
