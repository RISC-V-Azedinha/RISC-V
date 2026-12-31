------------------------------------------------------------------------------------------------------------------
-- File: ddr2_ctrl.vhd
--
-- Controlador da DDR2, lado do SoC (etapa 2a do plano da memória, #106): o subordinado AXI4-Lite da região 0xC,
-- traduzido para a porta AXI4 de 128 bits do MIG (que fica fora do SoC, no topo da placa, atrás de um conversor
-- de relógio).
--
-- Nesta etapa ainda não há cache: cada acesso de 32 bits vira uma transação AXI4 de uma batida (len = 0) de
-- 16 bytes, com a palavra na faixa certa dos 128 bits:
--   - leitura: o endereço é alinhado a 16 bytes, e a resposta devolve a faixa addr[3:2] dos 128 bits;
--   - escrita: o dado é repetido nas quatro faixas e o wstrb vai só para a faixa addr[3:2].
--
-- Leitura e escrita são independentes, com uma transação de cada por vez. Um endereço além do tamanho da memória
-- (addr[27:G_ADDR_WIDTH] diferente de zero) responde DECERR sem ir ao MIG.
--
-- Antes da calibração do MIG terminar, as transações ficam esperando o MIG; o software consulta o bit da DDR2 no
-- sysid antes de usá-la.
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.bus_pkg.all;

entity ddr2_ctrl is
    generic (
        G_ADDR_WIDTH : natural := 27                              -- 128 MB
    );
    port (
        clk_i     : in  std_logic;
        rst_i     : in  std_logic;

        -- Subordinado AXI4-Lite (crossbar)
        s_axil_i  : in  axil_req_t;
        s_axil_o  : out axil_rsp_t;

        -- Gerenciador AXI4 de 128 bits (MIG, pelo conversor de relógio)
        m_axi_o   : out axi4_req_t;
        m_axi_i   : in  axi4_rsp_t
    );
end entity;

architecture rtl of ddr2_ctrl is

    -- Leitura
    signal r_rd_busy : std_logic := '0';                              -- Transação de leitura em andamento
    signal r_ar_vld  : std_logic := '0';                              -- AR pendente no MIG
    signal r_rv      : std_logic := '0';                              -- Resposta pronta para o crossbar
    signal r_ar_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal r_rdata   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_rresp   : std_logic_vector( 1 downto 0) := C_AXI_OKAY;

    -- Escrita
    signal r_wr_busy : std_logic := '0';
    signal r_aw_vld  : std_logic := '0';                              -- AW pendente no MIG
    signal r_w_vld   : std_logic := '0';                              -- W pendente no MIG
    signal r_bv      : std_logic := '0';
    signal r_aw_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal r_wdata   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_wstrb   : std_logic_vector( 3 downto 0) := (others => '0');
    signal r_bresp   : std_logic_vector( 1 downto 0) := C_AXI_OKAY;

    signal s_ar_hs   : std_logic;
    signal s_aw_hs   : std_logic;

    function fora(addr : std_logic_vector(31 downto 0)) return boolean is
    begin
        return unsigned(addr(27 downto G_ADDR_WIDTH)) /= 0;
    end function;

    function alinha(addr : std_logic_vector(31 downto 0)) return std_logic_vector is
    begin
        return addr(C_AXI4_ADDR_W - 1 downto 4) & "0000";
    end function;

begin

    -- Um pedido novo só com o canal livre; a escrita aceita endereço e dado juntos
    s_ar_hs <= s_axil_i.arvalid and not r_rd_busy;
    s_aw_hs <= s_axil_i.awvalid and s_axil_i.wvalid and not r_wr_busy;

    s_axil_o.arready <= not r_rd_busy;
    s_axil_o.rvalid  <= r_rv;
    s_axil_o.rdata   <= r_rdata;
    s_axil_o.rresp   <= r_rresp;
    s_axil_o.awready <= s_aw_hs;
    s_axil_o.wready  <= s_aw_hs;
    s_axil_o.bvalid  <= r_bv;
    s_axil_o.bresp   <= r_bresp;

    -- AXI4: uma batida de 16 bytes, INCR, ID 0
    m_axi_o.awid    <= (others => '0');
    m_axi_o.awaddr  <= alinha(r_aw_addr);
    m_axi_o.awlen   <= (others => '0');
    m_axi_o.awsize  <= "100";
    m_axi_o.awburst <= "01";
    m_axi_o.awcache <= "0011";
    m_axi_o.awprot  <= "000";
    m_axi_o.awvalid <= r_aw_vld;
    m_axi_o.wdata   <= r_wdata & r_wdata & r_wdata & r_wdata;
    m_axi_o.wlast   <= '1';
    m_axi_o.wvalid  <= r_w_vld;
    m_axi_o.bready  <= r_wr_busy and not r_aw_vld and not r_w_vld and not r_bv;
    m_axi_o.arid    <= (others => '0');
    m_axi_o.araddr  <= alinha(r_ar_addr);
    m_axi_o.arlen   <= (others => '0');
    m_axi_o.arsize  <= "100";
    m_axi_o.arburst <= "01";
    m_axi_o.arcache <= "0011";
    m_axi_o.arprot  <= "000";
    m_axi_o.arvalid <= r_ar_vld;
    m_axi_o.rready  <= r_rd_busy and not r_ar_vld and not r_rv;

    -- wstrb só na faixa da palavra
    process(r_wstrb, r_aw_addr)
    begin
        m_axi_o.wstrb <= (others => '0');
        for i in 0 to 3 loop
            if unsigned(r_aw_addr(3 downto 2)) = i then
                m_axi_o.wstrb(4 * i + 3 downto 4 * i) <= r_wstrb;
            end if;
        end loop;
    end process;

    process(clk_i)
        variable v_lane : natural range 0 to 3;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_rd_busy <= '0'; r_ar_vld <= '0'; r_rv <= '0';
                r_wr_busy <= '0'; r_aw_vld <= '0'; r_w_vld <= '0'; r_bv <= '0';
            else
                -- ---------------------------------------------------------------- leitura
                if s_ar_hs = '1' then
                    r_rd_busy <= '1';
                    r_ar_addr <= s_axil_i.araddr;
                    if fora(s_axil_i.araddr) then
                        r_rv    <= '1';                                   -- Fora da memória: DECERR na hora
                        r_rdata <= (others => '0');
                        r_rresp <= C_AXI_DECERR;
                    else
                        r_ar_vld <= '1';
                    end if;
                end if;
                if r_ar_vld = '1' and m_axi_i.arready = '1' then
                    r_ar_vld <= '0';
                end if;
                if r_rd_busy = '1' and r_ar_vld = '0' and r_rv = '0' and m_axi_i.rvalid = '1' then
                    v_lane  := to_integer(unsigned(r_ar_addr(3 downto 2)));
                    r_rdata <= m_axi_i.rdata(32 * v_lane + 31 downto 32 * v_lane);
                    r_rresp <= m_axi_i.rresp;
                    r_rv    <= '1';
                end if;
                if r_rv = '1' and s_axil_i.rready = '1' then
                    r_rv      <= '0';
                    r_rd_busy <= '0';
                end if;

                -- ---------------------------------------------------------------- escrita
                if s_aw_hs = '1' then
                    r_wr_busy <= '1';
                    r_aw_addr <= s_axil_i.awaddr;
                    r_wdata   <= s_axil_i.wdata;
                    r_wstrb   <= s_axil_i.wstrb;
                    if fora(s_axil_i.awaddr) then
                        r_bv    <= '1';
                        r_bresp <= C_AXI_DECERR;
                    else
                        r_aw_vld <= '1';
                        r_w_vld  <= '1';
                    end if;
                end if;
                if r_aw_vld = '1' and m_axi_i.awready = '1' then
                    r_aw_vld <= '0';
                end if;
                if r_w_vld = '1' and m_axi_i.wready = '1' then
                    r_w_vld <= '0';
                end if;
                if r_wr_busy = '1' and r_aw_vld = '0' and r_w_vld = '0' and r_bv = '0' and m_axi_i.bvalid = '1' then
                    r_bresp <= m_axi_i.bresp;
                    r_bv    <= '1';
                end if;
                if r_bv = '1' and s_axil_i.bready = '1' then
                    r_bv      <= '0';
                    r_wr_busy <= '0';
                end if;
            end if;
        end if;
    end process;

end architecture;
