------------------------------------------------------------------------------------------------------------------
--
-- File: cpu_mem_router.vhd
--
-- Descrição : Roteador das duas portas de memória do núcleo (instruções e dados).
--
--             Instruções: vão à porta A da Boot ROM ou da RAM, ou à porta de busca da cache da DDR2, direto.
--             Na DDR2, uma busca que falta fica sem resposta, e o núcleo pipeline a refaz. Uma busca fora de região executável
--             (atributo "exec" do soc_config.yml) termina na hora com erro: instruction access fault.
--
--             Dados: os da RAM (região 0x8) vão à porta D dela, direto, com a latência de hoje (memória local,
--             como uma TCM). Os da Boot ROM (região 0x0, só leitura) vão à porta B dela, também direto: só a CPU usa
--             essa porta, e a ROM fica fora do crossbar. A ROM responde no ciclo seguinte; uma escrita termina sem
--             efeito. Os da DDR2 (região 0xC, com G_DDR2) vão à porta da CPU na cache do controlador, direto,
--             com a latência da RAM nos acertos; um endereço além dos 128 MB segue pelo crossbar (DECERR).
--             Os demais viram transações AXI4-Lite no gerenciador da CPU: um acesso por vez, com o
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
        PIPE_IF : boolean := false;            -- Busca em pipeline (resposta das instruções no ciclo seguinte)
        G_DDR2  : boolean := false             -- Há DDR2: os dados da região 0xC vão à porta da CPU na cache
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

        -- Portas A (instruções) da Boot ROM e da RAM
        rom_a_req_o  : out bus_req_t;
        rom_a_rsp_i  : in  bus_rsp_t;
        ram_a_req_o  : out bus_req_t;
        ram_a_rsp_i  : in  bus_rsp_t;

        -- Porta B da Boot ROM (dados) e porta D da RAM (dados da CPU, pelo árbitro dos bancos)
        rom_b_req_o  : out bus_req_t;
        rom_b_rsp_i  : in  bus_rsp_t;
        ram_b_req_o  : out bus_req_t;
        ram_b_rsp_i  : in  bus_rsp_t;

        -- Portas da CPU na cache da DDR2 (região 0xC): dados e busca de instruções
        ddr_req_o    : out bus_req_t;
        ddr_rsp_i    : in  bus_rsp_t := C_BUS_RSP_NONE;
        ddr_if_req_o : out bus_req_t;
        ddr_if_rsp_i : in  bus_rsp_t := C_BUS_RSP_NONE;

        -- Gerenciador AXI4-Lite da CPU
        m_axil_o     : out axil_req_t;
        m_axil_i     : in  axil_rsp_t
    );
end entity;

architecture rtl of cpu_mem_router is

    type state_t is (S_IDLE, S_WAIT_R, S_WAIT_B);

    signal r_state   : state_t := S_IDLE;
    signal r_aw_done : std_logic := '0';
    signal r_w_done  : std_logic := '0';

    signal s_if_sub  : subordinate_t;
    signal s_if_ok   : boolean;
    signal s_if_ddr  : boolean;            -- Busca na DDR2 (há DDR2 e o endereço cabe nos 128 MB)
    signal s_if_mem  : boolean;            -- Busca numa memória que existe (ROM, RAM ou DDR2)
    signal s_d_ram   : std_logic;
    signal s_d_rom   : std_logic;
    signal s_d_ddr   : std_logic;
    signal s_d_axi   : std_logic;          -- Nenhum dos diretos: o dado vem do AXI4-Lite
    signal r_rom_rsp : std_logic := '0';  -- Ciclo da resposta da ROM (o pedido atendido ainda está na porta)
    signal s_axi_rd  : std_logic;          -- Pedido de leitura para o AXI, em repouso
    signal s_axi_wr  : std_logic;          -- Pedido de escrita para o AXI, em repouso
    signal s_aw_hs   : std_logic;
    signal s_w_hs    : std_logic;
    -- Busca em pipeline: de onde vem a resposta deste ciclo e se ela é um erro
    signal r_if_rom  : std_logic := '0';
    signal r_if_ram  : std_logic := '0';
    signal r_if_ddr  : std_logic := '0';
    signal r_if_err  : std_logic := '0';

begin

    -- =============================================================================================================
    -- Instruções
    -- =============================================================================================================

    s_if_sub <= decodifica(imem_addr_i);
    s_if_ok  <= regiao_exec(imem_addr_i);
    s_if_ddr <= G_DDR2 and s_if_sub = SUB_DDR2 and imem_addr_i(27) = '0';
    s_if_mem <= s_if_ok and (s_if_sub = SUB_ROM or s_if_sub = SUB_RAM or s_if_ddr);

    rom_a_req_o.addr <= imem_addr_i;
    rom_a_req_o.data <= (others => '0');
    rom_a_req_o.we   <= "0000";
    rom_a_req_o.vld  <= imem_vld_i when s_if_sub = SUB_ROM and s_if_ok else '0';

    ram_a_req_o.addr <= imem_addr_i;
    ram_a_req_o.data <= (others => '0');
    ram_a_req_o.we   <= "0000";
    ram_a_req_o.vld  <= imem_vld_i when s_if_sub = SUB_RAM and s_if_ok else '0';

    ddr_if_req_o.addr <= imem_addr_i;
    ddr_if_req_o.data <= (others => '0');
    ddr_if_req_o.we   <= "0000";
    ddr_if_req_o.vld  <= imem_vld_i when s_if_ddr and s_if_ok else '0';

    GEN_IF_MULTI: if not PIPE_IF generate
        imem_data_o <= rom_a_rsp_i.data  when s_if_sub = SUB_ROM else
                       ram_a_rsp_i.data  when s_if_sub = SUB_RAM else
                       ddr_if_rsp_i.data when s_if_ddr else
                       (others => '0');
        imem_rdy_o  <= imem_vld_i        when not s_if_mem else
                       rom_a_rsp_i.rdy   when s_if_sub = SUB_ROM else
                       ram_a_rsp_i.rdy   when s_if_sub = SUB_RAM else
                       ddr_if_rsp_i.rdy;
        imem_err_o  <= '0' when s_if_mem else imem_vld_i;
    end generate;

    GEN_IF_PIPE: if PIPE_IF generate
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                r_if_rom <= '0';
                r_if_ram <= '0';
                r_if_ddr <= '0';
                r_if_err <= '0';
                if rst_i = '0' and imem_vld_i = '1' then
                    if s_if_ok and s_if_sub = SUB_ROM then
                        r_if_rom <= '1';
                    elsif s_if_ok and s_if_sub = SUB_RAM then
                        r_if_ram <= '1';
                    elsif s_if_ok and s_if_ddr then
                        r_if_ddr <= '1';
                    else
                        r_if_err <= '1';
                    end if;
                end if;
            end if;
        end process;

        -- AND-OR com as escolhas registradas (só uma ligada): um nível de lógica até o núcleo
        imem_data_o <= (rom_a_rsp_i.data  and (31 downto 0 => r_if_rom)) or
                       (ram_a_rsp_i.data  and (31 downto 0 => r_if_ram)) or
                       (ddr_if_rsp_i.data and (31 downto 0 => r_if_ddr));
        imem_rdy_o  <= (r_if_rom and rom_a_rsp_i.rdy) or (r_if_ram and ram_a_rsp_i.rdy) or
                       (r_if_ddr and ddr_if_rsp_i.rdy) or r_if_err;
        imem_err_o  <= r_if_err;
    end generate;

    -- =============================================================================================================
    -- Dados: RAM e ROM diretas, ou AXI4-Lite
    -- =============================================================================================================

    s_d_ram <= '1' when decodifica(dmem_addr_i) = SUB_RAM else '0';
    s_d_rom <= '1' when decodifica(dmem_addr_i) = SUB_ROM else '0';
    s_d_ddr <= '1' when G_DDR2 and decodifica(dmem_addr_i) = SUB_DDR2 and dmem_addr_i(27) = '0' else '0';

    -- DDR2: como a porta D da RAM (a cache guarda o pedido que acabou de responder)
    ddr_req_o.addr <= dmem_addr_i;
    ddr_req_o.data <= dmem_data_i;
    ddr_req_o.we   <= dmem_we_i;
    ddr_req_o.vld  <= dmem_vld_i and s_d_ddr;

    -- ROM: o rdy dela é o vld do ciclo anterior. A guarda (r_rom_rsp) não deixa o pedido que acabou de ser
    -- respondido, ainda na porta, virar um acesso novo.
    rom_b_req_o.addr <= dmem_addr_i;
    rom_b_req_o.data <= (others => '0');
    rom_b_req_o.we   <= "0000";
    rom_b_req_o.vld  <= dmem_vld_i and s_d_rom and not r_rom_rsp;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_rom_rsp <= '0';
            else
                r_rom_rsp <= dmem_vld_i and s_d_rom and not r_rom_rsp;
            end if;
        end if;
    end process;

    ram_b_req_o.addr <= dmem_addr_i;
    ram_b_req_o.data <= dmem_data_i;
    ram_b_req_o.we   <= dmem_we_i;
    ram_b_req_o.vld  <= dmem_vld_i and s_d_ram;

    s_axi_rd <= '1' when r_state = S_IDLE and dmem_vld_i = '1' and s_d_ram = '0' and s_d_rom = '0' and s_d_ddr = '0' and dmem_we_i = "0000" else '0';
    s_axi_wr <= '1' when r_state = S_IDLE and dmem_vld_i = '1' and s_d_ram = '0' and s_d_rom = '0' and s_d_ddr = '0' and dmem_we_i /= "0000" else '0';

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

    -- AND-OR (os destinos são exclusivos), sem a cadeia de prioridade entre eles
    s_d_axi     <= not (s_d_ram or s_d_rom or s_d_ddr);
    dmem_data_o <= (ram_b_rsp_i.data and (31 downto 0 => s_d_ram)) or
                   (rom_b_rsp_i.data and (31 downto 0 => s_d_rom)) or
                   (ddr_rsp_i.data   and (31 downto 0 => s_d_ddr)) or
                   (m_axil_i.rdata   and (31 downto 0 => s_d_axi));
    dmem_rdy_o  <= ram_b_rsp_i.rdy  when s_d_ram = '1' else
                   r_rom_rsp        when s_d_rom = '1' else
                   ddr_rsp_i.rdy    when s_d_ddr = '1' else
                   m_axil_i.rvalid  when r_state = S_WAIT_R else
                   m_axil_i.bvalid  when r_state = S_WAIT_B else
                   '0';
    dmem_err_o  <= m_axil_i.rresp(1) when r_state = S_WAIT_R and s_d_ram = '0' and s_d_rom = '0' and s_d_ddr = '0' else
                   m_axil_i.bresp(1) when r_state = S_WAIT_B and s_d_ram = '0' and s_d_rom = '0' and s_d_ddr = '0' else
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
