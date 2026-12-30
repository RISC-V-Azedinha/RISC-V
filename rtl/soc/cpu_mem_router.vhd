------------------------------------------------------------------------------------------------------------------
--
-- File: cpu_mem_router.vhd
--
-- Descrição : Roteador das duas portas de memória do núcleo (instruções e dados).
--
--             Instruções: vão à porta A da Boot ROM ou da RAM, direto. Uma busca fora de região executável
--             (atributo "exec" do soc_config.yml) termina na hora com erro: instruction access fault.
--
--             Dados: os da RAM (região 0x8) vão à porta B dela, direto, com a latência de hoje (memória local,
--             como uma TCM). Os demais viram transações AXI4-Lite no mestre da CPU: um acesso por vez, com o
--             RRESP/BRESP de erro virando load/store access fault no núcleo.
--
--             Interface de dados do núcleo: o pedido (vld, endereço, dado e máscara de bytes) fica estável até
--             rdy = 1; err = 1 junto com rdy marca o erro.
--
--             Instruções com PIPE_IF (núcleo pipeline): um pedido por ciclo, e a resposta, inclusive o erro de
--             região não executável, vem sempre no ciclo seguinte. A escolha da resposta (ROM ou RAM) e o erro
--             são registrados junto com o pedido, porque o endereço já é outro quando a resposta chega.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity cpu_mem_router is
    generic (
        PIPE_IF : boolean := false             -- Busca em pipeline (resposta das instruções no ciclo seguinte)
    );
    port (
        clk_i        : in  std_logic;
        rst_i        : in  std_logic;

        -- Porta de instruções do núcleo
        imem_addr_i  : in  std_logic_vector(31 downto 0);
        imem_vld_i   : in  std_logic;
        imem_data_o  : out std_logic_vector(31 downto 0);
        imem_rdy_o   : out std_logic;
        imem_err_o   : out std_logic;

        -- Porta de dados do núcleo
        dmem_addr_i  : in  std_logic_vector(31 downto 0);
        dmem_data_i  : in  std_logic_vector(31 downto 0);
        dmem_we_i    : in  std_logic_vector( 3 downto 0);
        dmem_vld_i   : in  std_logic;
        dmem_data_o  : out std_logic_vector(31 downto 0);
        dmem_rdy_o   : out std_logic;
        dmem_err_o   : out std_logic;
        -- Leitura antecipada (pipeline): vai só à porta B da RAM, quando o pedido normal não a usa
        dmem_pre_addr_i : in  std_logic_vector(31 downto 0) := (others => '0');
        dmem_pre_vld_i  : in  std_logic := '0';
        ram_b_spec_o    : out std_logic;       -- O pedido da porta B neste ciclo é a leitura antecipada

        -- Portas A (instruções) da Boot ROM e da RAM
        rom_a_req_o  : out bus_req_t;
        rom_a_rsp_i  : in  bus_rsp_t;
        ram_a_req_o  : out bus_req_t;
        ram_a_rsp_i  : in  bus_rsp_t;

        -- Porta B da RAM, lado da CPU (passa pelo multiplexador com o DMA)
        ram_b_req_o  : out bus_req_t;
        ram_b_rsp_i  : in  bus_rsp_t;

        -- Mestre AXI4-Lite da CPU
        m_axil_o     : out axil_req_t;
        m_axil_i     : in  axil_rsp_t
    );
end entity;

architecture rtl of cpu_mem_router is

    type state_t is (S_IDLE, S_WAIT_R, S_WAIT_B);

    signal r_state   : state_t := S_IDLE;
    signal r_aw_done : std_logic := '0';
    signal r_w_done  : std_logic := '0';

    signal s_if_slv  : slave_t;
    signal s_if_ok   : boolean;
    signal s_d_ram   : std_logic;
    signal s_axi_rd  : std_logic;          -- Pedido de leitura para o AXI, em repouso
    signal s_axi_wr  : std_logic;          -- Pedido de escrita para o AXI, em repouso
    signal s_aw_hs   : std_logic;
    signal s_w_hs    : std_logic;
    -- Busca em pipeline: de onde vem a resposta deste ciclo e se ela é um erro
    signal r_if_rom  : std_logic := '0';
    signal r_if_ram  : std_logic := '0';
    signal r_if_err  : std_logic := '0';

begin

    -- =============================================================================================================
    -- Instruções
    -- =============================================================================================================

    s_if_slv <= decodifica(imem_addr_i);
    s_if_ok  <= regiao_exec(imem_addr_i);

    rom_a_req_o.addr <= imem_addr_i;
    rom_a_req_o.data <= (others => '0');
    rom_a_req_o.we   <= "0000";
    rom_a_req_o.vld  <= imem_vld_i when s_if_slv = SLV_ROM and s_if_ok else '0';

    ram_a_req_o.addr <= imem_addr_i;
    ram_a_req_o.data <= (others => '0');
    ram_a_req_o.we   <= "0000";
    ram_a_req_o.vld  <= imem_vld_i when s_if_slv = SLV_RAM and s_if_ok else '0';

    GEN_IF_MULTI: if not PIPE_IF generate
        imem_data_o <= rom_a_rsp_i.data when s_if_slv = SLV_ROM else
                       ram_a_rsp_i.data when s_if_slv = SLV_RAM else
                       (others => '0');
        imem_rdy_o  <= imem_vld_i       when not s_if_ok    else
                       rom_a_rsp_i.rdy  when s_if_slv = SLV_ROM else
                       ram_a_rsp_i.rdy  when s_if_slv = SLV_RAM else
                       imem_vld_i;
        imem_err_o  <= '0' when s_if_ok and (s_if_slv = SLV_ROM or s_if_slv = SLV_RAM) else imem_vld_i;
    end generate;

    GEN_IF_PIPE: if PIPE_IF generate
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                r_if_rom <= '0';
                r_if_ram <= '0';
                r_if_err <= '0';
                if rst_i = '0' and imem_vld_i = '1' then
                    if s_if_ok and s_if_slv = SLV_ROM then
                        r_if_rom <= '1';
                    elsif s_if_ok and s_if_slv = SLV_RAM then
                        r_if_ram <= '1';
                    else
                        r_if_err <= '1';
                    end if;
                end if;
            end if;
        end process;

        imem_data_o <= rom_a_rsp_i.data when r_if_rom = '1' else
                       ram_a_rsp_i.data when r_if_ram = '1' else
                       (others => '0');
        imem_rdy_o  <= (r_if_rom and rom_a_rsp_i.rdy) or (r_if_ram and ram_a_rsp_i.rdy) or r_if_err;
        imem_err_o  <= r_if_err;
    end generate;

    -- =============================================================================================================
    -- Dados: RAM direta ou AXI4-Lite
    -- =============================================================================================================

    s_d_ram <= '1' when decodifica(dmem_addr_i) = SLV_RAM else '0';

    -- Sem pedido normal, a porta B recebe a leitura antecipada do núcleo, mesmo que o endereço não seja da RAM
    -- (ler a RAM não tem efeito colateral). Só registradores escolhem; o endereço antecipado chega tarde.
    ram_b_req_o.addr <= dmem_addr_i when dmem_vld_i = '1' else dmem_pre_addr_i;
    ram_b_req_o.data <= dmem_data_i;
    ram_b_req_o.we   <= dmem_we_i   when dmem_vld_i = '1' else "0000";
    ram_b_req_o.vld  <= (dmem_vld_i and s_d_ram) or (dmem_pre_vld_i and not dmem_vld_i);
    ram_b_spec_o     <= dmem_pre_vld_i and not dmem_vld_i;

    s_axi_rd <= '1' when r_state = S_IDLE and dmem_vld_i = '1' and s_d_ram = '0' and dmem_we_i = "0000" else '0';
    s_axi_wr <= '1' when r_state = S_IDLE and dmem_vld_i = '1' and s_d_ram = '0' and dmem_we_i /= "0000" else '0';

    m_axil_o.araddr  <= dmem_addr_i;
    m_axil_o.arprot  <= "000";                 -- Acesso de dados, privilegiado não, seguro
    m_axil_o.arvalid <= s_axi_rd;
    m_axil_o.awaddr  <= dmem_addr_i;
    m_axil_o.awprot  <= "000";
    m_axil_o.awvalid <= s_axi_wr and not r_aw_done;
    m_axil_o.wdata   <= dmem_data_i;
    m_axil_o.wstrb   <= dmem_we_i;
    m_axil_o.wvalid  <= s_axi_wr and not r_w_done;
    m_axil_o.rready  <= '1' when r_state = S_WAIT_R else '0';
    m_axil_o.bready  <= '1' when r_state = S_WAIT_B else '0';

    s_aw_hs <= s_axi_wr and not r_aw_done and m_axil_i.awready;
    s_w_hs  <= s_axi_wr and not r_w_done  and m_axil_i.wready;

    dmem_data_o <= ram_b_rsp_i.data when s_d_ram = '1' else m_axil_i.rdata;
    dmem_rdy_o  <= ram_b_rsp_i.rdy  when s_d_ram = '1' else
                   m_axil_i.rvalid  when r_state = S_WAIT_R else
                   m_axil_i.bvalid  when r_state = S_WAIT_B else
                   '0';
    dmem_err_o  <= m_axil_i.rresp(1) when r_state = S_WAIT_R and s_d_ram = '0' else
                   m_axil_i.bresp(1) when r_state = S_WAIT_B and s_d_ram = '0' else
                   '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_state   <= S_IDLE;
                r_aw_done <= '0';
                r_w_done  <= '0';
            else
                case r_state is
                    when S_IDLE =>
                        if s_axi_rd = '1' and m_axil_i.arready = '1' then
                            r_state <= S_WAIT_R;
                        end if;
                        if s_axi_wr = '1' then
                            if (r_aw_done = '1' or s_aw_hs = '1') and (r_w_done = '1' or s_w_hs = '1') then
                                r_state   <= S_WAIT_B;
                                r_aw_done <= '0';
                                r_w_done  <= '0';
                            else
                                r_aw_done <= r_aw_done or s_aw_hs;
                                r_w_done  <= r_w_done  or s_w_hs;
                            end if;
                        end if;
                    when S_WAIT_R =>
                        if m_axil_i.rvalid = '1' then
                            r_state <= S_IDLE;
                        end if;
                    when S_WAIT_B =>
                        if m_axil_i.bvalid = '1' then
                            r_state <= S_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

end architecture;
