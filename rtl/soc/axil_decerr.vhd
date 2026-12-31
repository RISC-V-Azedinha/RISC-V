------------------------------------------------------------------------------------------------------------------
-- File: axil_decerr.vhd
--
-- Subordinado AXI4-Lite que responde DECERR a tudo: ocupa a porta do crossbar de um bloco que a placa não tem
-- (ex.: a DDR2 na Nexys 4). Uma transação de cada tipo por vez: a resposta sai no ciclo seguinte ao endereço
-- (na escrita, ao endereço e ao dado), e o canal fica livre quando ela é aceita. A leitura devolve 0.
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.bus_pkg.all;

entity axil_decerr is
    port (
        clk_i    : in  std_logic;
        rst_i    : in  std_logic;
        s_axil_i : in  axil_req_t;
        s_axil_o : out axil_rsp_t
    );
end entity;

architecture rtl of axil_decerr is
    signal r_rv : std_logic := '0';
    signal r_bv : std_logic := '0';
    signal s_aw : std_logic;
begin

    s_aw <= s_axil_i.awvalid and s_axil_i.wvalid and not r_bv;

    s_axil_o.arready <= not r_rv;
    s_axil_o.rvalid  <= r_rv;
    s_axil_o.rdata   <= (others => '0');
    s_axil_o.rresp   <= C_AXI_DECERR;
    s_axil_o.awready <= s_aw;
    s_axil_o.wready  <= s_aw;
    s_axil_o.bvalid  <= r_bv;
    s_axil_o.bresp   <= C_AXI_DECERR;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_rv <= '0';
                r_bv <= '0';
            else
                if r_rv = '0' and s_axil_i.arvalid = '1' then
                    r_rv <= '1';
                elsif r_rv = '1' and s_axil_i.rready = '1' then
                    r_rv <= '0';
                end if;
                if s_aw = '1' then
                    r_bv <= '1';
                elsif r_bv = '1' and s_axil_i.bready = '1' then
                    r_bv <= '0';
                end if;
            end if;
        end if;
    end process;

end architecture;
