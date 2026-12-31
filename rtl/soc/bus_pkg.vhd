------------------------------------------------------------------------------------------------------------------
--
-- File: bus_pkg.vhd
--
-- Descrição : Tipos e funções dos barramentos do SoC.
--
--             AXI4-Lite (crossbar): axil_req_t leva os sinais do gerenciador para o subordinado (canais AW, W e AR e os
--             READY de B e R); axil_rsp_t traz os do subordinado para o gerenciador. Os nomes são os da especificação
--             AXI4 (AMBA IHI 0022), em minúsculas. Cada canal transfere na borda em que VALID e READY valem 1;
--             VALID não pode depender de READY, e o conteúdo do canal fica estável enquanto VALID = 1 sem READY.
--
--             AXI4 (axi4_req_t e axi4_rsp_t): a porta de 128 bits com rajadas entre o controlador da DDR2 e o MIG.
--
--             APB (periféricos de controle, atrás da ponte): apb_req_t e apb_rsp_t, com os sinais do APB4
--             (AMBA IHI 0024). Uma transação tem a fase de preparação (PSEL = 1, PENABLE = 0) e a de acesso
--             (PSEL = PENABLE = 1), que dura até PREADY = 1.
--
--             Barramento local (vld/rdy): bus_req_t e bus_rsp_t, o protocolo das portas da ROM e da RAM e do
--             roteador do núcleo:
--               - vld = '1' marca um pedido; we /= "0000" indica escrita (máscara de bytes) e "0000", leitura;
--               - o subordinado responde com rdy = '1' no ciclo em que o pedido termina (dado de leitura em data);
--               - enquanto rdy = '0', o pedido é mantido estável.
--
--             O mapa de memória (subordinate_t, axi_subordinate_t, apb_subordinate_t e as funções de decodificação) mora em
--             soc_map_pkg, gerado a partir de soc_config.yml.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.soc_map_pkg.all;

package bus_pkg is

    -- =============================================================================================================
    -- AXI4-Lite
    -- =============================================================================================================

    -- Respostas (BRESP e RRESP)
    constant C_AXI_OKAY   : std_logic_vector(1 downto 0) := "00";
    constant C_AXI_SLVERR : std_logic_vector(1 downto 0) := "10";   -- Erro do subordinado (ex.: PSLVERR na ponte)
    constant C_AXI_DECERR : std_logic_vector(1 downto 0) := "11";   -- Endereço sem subordinado (crossbar ou ponte)

    -- Gerenciador → subordinado
    type axil_req_t is record
        awaddr  : std_logic_vector(31 downto 0);
        awprot  : std_logic_vector( 2 downto 0);
        awvalid : std_logic;
        wdata   : std_logic_vector(31 downto 0);
        wstrb   : std_logic_vector( 3 downto 0);
        wvalid  : std_logic;
        bready  : std_logic;
        araddr  : std_logic_vector(31 downto 0);
        arprot  : std_logic_vector( 2 downto 0);
        arvalid : std_logic;
        rready  : std_logic;
    end record;

    -- Subordinado → gerenciador
    type axil_rsp_t is record
        awready : std_logic;
        wready  : std_logic;
        bresp   : std_logic_vector( 1 downto 0);
        bvalid  : std_logic;
        arready : std_logic;
        rdata   : std_logic_vector(31 downto 0);
        rresp   : std_logic_vector( 1 downto 0);
        rvalid  : std_logic;
    end record;

    constant C_AXIL_REQ_IDLE : axil_req_t := (awaddr => (others => '0'), awprot => (others => '0'), awvalid => '0',
                                              wdata  => (others => '0'), wstrb  => (others => '0'), wvalid  => '0',
                                              bready => '0',
                                              araddr => (others => '0'), arprot => (others => '0'), arvalid => '0',
                                              rready => '0');

    constant C_AXIL_RSP_IDLE : axil_rsp_t := (awready => '0', wready => '0', bresp => C_AXI_OKAY, bvalid => '0',
                                              arready => '0', rdata => (others => '0'), rresp => C_AXI_OKAY,
                                              rvalid => '0');

    -- Gerenciadores do crossbar (índice = prioridade: 0 é o mais prioritário)
    type axil_req_vec_t is array (natural range <>) of axil_req_t;
    type axil_rsp_vec_t is array (natural range <>) of axil_rsp_t;

    -- Subordinados do crossbar (índice = axi_subordinate_t, do soc_map_pkg)
    type axil_req_arr_t is array (valid_axi_subordinate_t) of axil_req_t;
    type axil_rsp_arr_t is array (valid_axi_subordinate_t) of axil_rsp_t;

    -- =============================================================================================================
    -- AXI4 (só entre o controlador da DDR2 e o MIG: 128 bits, rajadas e IDs)
    -- =============================================================================================================

    constant C_AXI4_ADDR_W : natural := 27;                         -- 128 MB
    constant C_AXI4_DATA_W : natural := 128;                        -- Largura da porta do MIG (16 bits × 8, 4:1)
    constant C_AXI4_ID_W   : natural := 4;

    type axi4_req_t is record
        awid    : std_logic_vector(C_AXI4_ID_W - 1 downto 0);
        awaddr  : std_logic_vector(C_AXI4_ADDR_W - 1 downto 0);
        awlen   : std_logic_vector( 7 downto 0);
        awsize  : std_logic_vector( 2 downto 0);
        awburst : std_logic_vector( 1 downto 0);
        awcache : std_logic_vector( 3 downto 0);
        awprot  : std_logic_vector( 2 downto 0);
        awvalid : std_logic;
        wdata   : std_logic_vector(C_AXI4_DATA_W - 1 downto 0);
        wstrb   : std_logic_vector(C_AXI4_DATA_W / 8 - 1 downto 0);
        wlast   : std_logic;
        wvalid  : std_logic;
        bready  : std_logic;
        arid    : std_logic_vector(C_AXI4_ID_W - 1 downto 0);
        araddr  : std_logic_vector(C_AXI4_ADDR_W - 1 downto 0);
        arlen   : std_logic_vector( 7 downto 0);
        arsize  : std_logic_vector( 2 downto 0);
        arburst : std_logic_vector( 1 downto 0);
        arcache : std_logic_vector( 3 downto 0);
        arprot  : std_logic_vector( 2 downto 0);
        arvalid : std_logic;
        rready  : std_logic;
    end record;

    type axi4_rsp_t is record
        awready : std_logic;
        wready  : std_logic;
        bid     : std_logic_vector(C_AXI4_ID_W - 1 downto 0);
        bresp   : std_logic_vector( 1 downto 0);
        bvalid  : std_logic;
        arready : std_logic;
        rid     : std_logic_vector(C_AXI4_ID_W - 1 downto 0);
        rdata   : std_logic_vector(C_AXI4_DATA_W - 1 downto 0);
        rresp   : std_logic_vector( 1 downto 0);
        rlast   : std_logic;
        rvalid  : std_logic;
    end record;

    -- =============================================================================================================
    -- APB
    -- =============================================================================================================

    type apb_req_t is record
        psel    : std_logic;
        penable : std_logic;
        pwrite  : std_logic;
        paddr   : std_logic_vector(31 downto 0);
        pwdata  : std_logic_vector(31 downto 0);
        pstrb   : std_logic_vector( 3 downto 0);
        pprot   : std_logic_vector( 2 downto 0);
    end record;

    type apb_rsp_t is record
        prdata  : std_logic_vector(31 downto 0);
        pready  : std_logic;
        pslverr : std_logic;
    end record;

    constant C_APB_REQ_IDLE : apb_req_t := (psel => '0', penable => '0', pwrite => '0', paddr => (others => '0'),
                                            pwdata => (others => '0'), pstrb => (others => '0'),
                                            pprot => (others => '0'));

    -- Resposta de um periférico fora da síntese (a ponte nunca o seleciona; o valor só fecha o array)
    constant C_APB_RSP_IDLE : apb_rsp_t := (prdata => (others => '0'), pready => '1', pslverr => '0');

    -- Periféricos do APB (índice = apb_subordinate_t, do soc_map_pkg)
    type apb_req_arr_t is array (valid_apb_subordinate_t) of apb_req_t;
    type apb_rsp_arr_t is array (valid_apb_subordinate_t) of apb_rsp_t;

    -- =============================================================================================================
    -- Barramento local (vld/rdy)
    -- =============================================================================================================

    type bus_req_t is record
        addr : std_logic_vector(31 downto 0);
        data : std_logic_vector(31 downto 0);
        we   : std_logic_vector( 3 downto 0);   -- Máscara de bytes: "0000" = leitura
        vld  : std_logic;
    end record;

    type bus_rsp_t is record
        data : std_logic_vector(31 downto 0);
        rdy  : std_logic;
    end record;

    constant C_BUS_REQ_IDLE : bus_req_t := (addr => (others => '0'), data => (others => '0'), we => (others => '0'), vld => '0');
    constant C_BUS_RSP_NONE : bus_rsp_t := (data => (others => '0'), rdy => '1');

end package;
