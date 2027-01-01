------------------------------------------------------------------------------------------------------------------
-- 
-- File: soc_top.vhd
-- 
--   ███████╗ ██████╗  ██████╗    ████████╗ ██████╗ ██████╗ 
--   ██╔════╝██╔═══██╗██╔════╝    ╚══██╔══╝██╔═══██╗██╔══██╗
--   ███████╗██║   ██║██║            ██║   ██║   ██║██████╔╝
--   ╚════██║██║   ██║██║            ██║   ██║   ██║██╔═══╝ 
--   ███████║╚██████╔╝╚██████╗       ██║   ╚██████╔╝██║     
--   ╚══════╝ ╚═════╝  ╚═════╝       ╚═╝    ╚═════╝ ╚═╝     
-- 
-- Descrição : Top-level do SoC RISC-V.
--             Integra o núcleo processador com memórias e periféricos reais.
--
--             Interconexão (v2.0, docs/soc/axi4-lite.md):
--               - o roteador leva as buscas à porta A da ROM ou da RAM, e os dados da ROM e da RAM às portas de dados
--                 delas, direto (a ROM fica fora do crossbar);
--               - a RAM tem 4 bancos (banked_ram): os dados da CPU e a leitura e a escrita do DMA disputam cada banco
--                 em rodízio, e só se esperam quando pedem o mesmo banco;
--               - os demais dados da CPU e o DMA passam pelo crossbar AXI4-Lite (gerenciadores: DMA leitura, DMA
--                 escrita e CPU), com arbitragem em rodízio por subordinado;
--               - no crossbar: a porta AXI da RAM (para o DMA), VGA, NPU e a ponte para o APB;
--               - no APB: os periféricos de controle (UART, UART2, GPIO, cartão SD, DMA, CLINT, PLIC e sysid).
-- 
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.soc_map_pkg.all;
use work.riscv_uarch_pkg.all;     -- C_CORE_ID: o núcleo sintetizado (o pipeline muda a busca e o depurador)
use work.bus_pkg.all;

entity soc_top is
    generic (
        INIT_FILE : string  := "build/fpga/boot/bootloader.hex";
        -- Padrões vindos de soc_config.yml (soc_map_pkg); os generics só existem para testes e sínteses avulsas
        CLK_FREQ  : integer := C_CLK_FREQ;
        BAUD_RATE : integer := C_UART_BAUD;
        BAUD_RATE_UART2 : integer := C_UART2_BAUD;  -- UART2 no Pmod JA (ex.: ponte Bluetooth com um ESP32)
        BUILD_ID  : std_logic_vector(31 downto 0) := x"00000000";  -- Commit do bitstream (build.tcl), lido no sysid
        -- A placa tem DDR2 (definido pelo board.tcl, pelo topo da placa). Sem ela, a região 0xC responde DECERR e
        -- o bit da DDR2 no FEATURES do sysid fica em 0.
        G_DDR2    : boolean := false
    );
    port (
        CLK_i       : in  std_logic;         
        Reset_i     : in  std_logic;         
        
        UART_TX_o   : out std_logic;         
        UART_RX_i   : in  std_logic;         
        UART_RTS_i  : in  std_logic;         

        GPIO_LEDS_o : out std_logic_vector(15 downto 0);
        GPIO_SW_i   : in  std_logic_vector(15 downto 0);
        GPIO_BTN_i  : in  std_logic_vector( 3 downto 0) := (others => '0');   -- BTNU, BTND, BTNL, BTNR

        -- Pmods JA..JD (bit i = pino i da porta: pinos 1-4 e 7-10 do conector)
        PMOD_JA_io  : inout std_logic_vector(7 downto 0);
        PMOD_JB_io  : inout std_logic_vector(7 downto 0);
        PMOD_JC_io  : inout std_logic_vector(7 downto 0);
        PMOD_JD_io  : inout std_logic_vector(7 downto 0);

        -- LEDs RGB LD16 e LD17 (bit 0 = R, 1 = G, 2 = B)
        RGB0_o      : out std_logic_vector(2 downto 0);
        RGB1_o      : out std_logic_vector(2 downto 0);

        VGA_HS_o    : out std_logic;
        VGA_VS_o    : out std_logic;
        VGA_R_o     : out std_logic_vector(3 downto 0);
        VGA_G_o     : out std_logic_vector(3 downto 0);
        VGA_B_o     : out std_logic_vector(3 downto 0);

        -- Displays de 7 segmentos (ativos em nível baixo)
        SEG_CAT_o   : out std_logic_vector(6 downto 0);                       -- CA..CG
        SEG_DP_o    : out std_logic;
        SEG_AN_o    : out std_logic_vector(7 downto 0);

        -- Slot de microSD (modo SPI)
        SD_SCK_o    : out std_logic;
        SD_CMD_o    : out std_logic;                                          -- MOSI
        SD_DAT0_i   : in  std_logic := '1';                                   -- MISO
        SD_DAT_o    : out std_logic_vector(3 downto 1);                       -- DAT3 = CS; DAT1 e DAT2 em 1
        SD_RESET_o  : out std_logic;                                          -- 1 = cartão sem alimentação
        SD_CD_i     : in  std_logic := '1';                                   -- 0 = cartão no slot

        -- Acelerômetro da placa (ADXL362), no chip select 0 do SPI
        ACL_SCLK_o  : out std_logic;
        ACL_MOSI_o  : out std_logic;
        ACL_MISO_i  : in  std_logic := '1';
        ACL_CSN_o   : out std_logic;

        -- Sensor de temperatura da placa (ADT7420), no I²C: dreno aberto, com pull-up
        TMP_SCL_io  : inout std_logic;
        TMP_SDA_io  : inout std_logic;

        -- Saída de áudio mono (filtro e amplificador da placa): o PWM só puxa para 0 ou solta
        AUD_PWM_o   : out std_logic;
        AUD_SD_o    : out std_logic;                                          -- 1 = amplificador ligado

        -- DDR2: porta AXI4 de 128 bits para o MIG, que fica no topo da placa (nexys_a7_top), e o fim da
        -- calibração dele, já no relógio do SoC. Sem DDR2 (G_DDR2 = false), as saídas ficam em repouso.
        ddr_awid      : out std_logic_vector(3 downto 0);
        ddr_awaddr    : out std_logic_vector(26 downto 0);
        ddr_awlen     : out std_logic_vector(7 downto 0);
        ddr_awsize    : out std_logic_vector(2 downto 0);
        ddr_awburst   : out std_logic_vector(1 downto 0);
        ddr_awcache   : out std_logic_vector(3 downto 0);
        ddr_awprot    : out std_logic_vector(2 downto 0);
        ddr_awvalid   : out std_logic;
        ddr_awready   : in  std_logic := '0';
        ddr_wdata     : out std_logic_vector(127 downto 0);
        ddr_wstrb     : out std_logic_vector(15 downto 0);
        ddr_wlast     : out std_logic;
        ddr_wvalid    : out std_logic;
        ddr_wready    : in  std_logic := '0';
        ddr_bid       : in  std_logic_vector(3 downto 0) := (others => '0');
        ddr_bresp     : in  std_logic_vector(1 downto 0) := (others => '0');
        ddr_bvalid    : in  std_logic := '0';
        ddr_bready    : out std_logic;
        ddr_arid      : out std_logic_vector(3 downto 0);
        ddr_araddr    : out std_logic_vector(26 downto 0);
        ddr_arlen     : out std_logic_vector(7 downto 0);
        ddr_arsize    : out std_logic_vector(2 downto 0);
        ddr_arburst   : out std_logic_vector(1 downto 0);
        ddr_arcache   : out std_logic_vector(3 downto 0);
        ddr_arprot    : out std_logic_vector(2 downto 0);
        ddr_arvalid   : out std_logic;
        ddr_arready   : in  std_logic := '0';
        ddr_rid       : in  std_logic_vector(3 downto 0) := (others => '0');
        ddr_rdata     : in  std_logic_vector(127 downto 0) := (others => '0');
        ddr_rresp     : in  std_logic_vector(1 downto 0) := (others => '0');
        ddr_rlast     : in  std_logic := '0';
        ddr_rvalid    : in  std_logic := '0';
        ddr_rready    : out std_logic;
        ddr_calib_i   : in  std_logic := '0'
    );
end entity;

architecture rtl of soc_top is

    -- === Sinais da CPU ==========================================================================================
    signal s_cpu_imem_addr   : std_logic_vector(31 downto 0);
    signal s_cpu_imem_data   : std_logic_vector(31 downto 0);
    signal s_cpu_imem_vld    : std_logic;
    signal s_cpu_imem_rdy    : std_logic;
    signal s_cpu_imem_err    : std_logic;

    signal s_cpu_dmem_addr   : std_logic_vector(31 downto 0);
    signal s_cpu_dmem_wdata  : std_logic_vector(31 downto 0);
    signal s_cpu_dmem_rdata  : std_logic_vector(31 downto 0);
    signal s_cpu_dmem_we     : std_logic_vector( 3 downto 0);
    signal s_cpu_dmem_vld    : std_logic;
    signal s_cpu_dmem_rdy    : std_logic;
    signal s_cpu_dmem_err    : std_logic;

    -- === Memórias: instruções (porta A) e dados da CPU, direto do roteador ======================================
    signal s_rom_a_req, s_ram_a_req   : bus_req_t;
    signal s_rom_a_rsp, s_ram_a_rsp   : bus_rsp_t;
    signal s_rom_b_req, s_ram_d_req   : bus_req_t;
    signal s_rom_b_rsp, s_ram_d_rsp   : bus_rsp_t;

    -- === AXI4-Lite: gerenciadores (0 = DMA leitura, 1 = DMA escrita, 2 = CPU) e subordinados =============================
    constant C_M_DMA_RD               : natural := 0;
    constant C_M_DMA_WR               : natural := 1;
    constant C_M_CPU                  : natural := 2;
    signal s_axm_req                  : axil_req_vec_t(0 to 2);
    signal s_axm_rsp                  : axil_rsp_vec_t(0 to 2);
    signal s_axs_req                  : axil_req_arr_t;
    signal s_axs_rsp                  : axil_rsp_arr_t;

    -- === APB ====================================================================================================
    signal s_apb_req                  : apb_req_arr_t;
    signal s_apb_rsp                  : apb_rsp_arr_t;

    -- === Barramento legado: um pedido e uma resposta por subordinado (saída dos adaptadores) ======================

    signal s_npu_rst_n                : std_logic;

    -- === Auxiliares =============================================================================================
    signal s_irq_external             : std_logic;
    signal s_irq_timer                : std_logic;
    signal s_irq_soft                 : std_logic;
    signal s_mtime                    : std_logic_vector(63 downto 0);

    signal s_uart_irq                 : std_logic;
    signal s_dma_irq                  : std_logic;
    signal s_npu_irq                  : std_logic;
    signal s_plic_sources             : std_logic_vector(31 downto 0);
    signal s_gpio_irq                 : std_logic;
    signal s_uart2_irq                : std_logic;

    -- Pmods: valor, habilitação de saída (tri-state) e leitura de cada pino
    signal s_ja_o, s_jb_o, s_jc_o, s_jd_o     : std_logic_vector(7 downto 0);
    signal s_ja_oe, s_jb_oe, s_jc_oe, s_jd_oe : std_logic_vector(7 downto 0);

    -- UART2 no Pmod JA: quando habilitada (bit EN), toma os pinos 2 (TX) e 3 (RX); senão, são GPIO
    signal s_uart2_en                 : std_logic;
    signal s_uart2_tx, s_uart2_rx     : std_logic;
    signal s_ja_pin_o, s_ja_pin_oe    : std_logic_vector(7 downto 0);

    -- SPI (CS 0: acelerômetro da placa; com PMOD, os CS 1 a 3 e o barramento no Pmod JB), I²C (sensor de
    -- temperatura da placa; com PMOD, também o Pmod JC) e as 4 saídas PWM do temporizador (com PMOD, no Pmod JD)
    signal s_spi_irq, s_i2c_irq, s_timer_irq : std_logic;
    signal s_spi_sck, s_spi_mosi, s_spi_miso, s_spi_pmod : std_logic;
    signal s_spi_cs_n                 : std_logic_vector(3 downto 0);
    signal s_i2c_scl_low, s_i2c_sda_low, s_i2c_scl, s_i2c_sda, s_i2c_pmod : std_logic;
    signal s_pwm                      : std_logic_vector(3 downto 0);
    signal s_pwm_pmod, s_pwm_audio    : std_logic;
    signal s_jb_pin_o, s_jb_pin_oe, s_jc_pin_o, s_jc_pin_oe, s_jd_pin_o, s_jd_pin_oe : std_logic_vector(7 downto 0);

    -- === Controle de DEBUG ======================================================================================
    constant C_PIPE : boolean := C_CORE_ID = 3;   -- Núcleo pipeline

    signal s_soc_en                   : std_logic;
    signal s_dbg_pc                   : std_logic_vector(31 downto 0);
    signal s_dbg_bkp                  : std_logic;
    signal s_soc_en_sys               : std_logic := '1'; -- PIPELINE: Atraso de 1 ciclo para periféricos
    signal s_is_fetch_stage           : std_logic;
    signal s_dbg_wake                 : std_logic;
    signal s_debug_rst                : std_logic;
    signal s_sys_rst                  : std_logic;
    -- Reset dos periféricos APB, registrado e com um flip-flop por periférico (ver o processo abaixo)
    signal r_per_rst                  : std_logic_vector(0 to 9) := (others => '1');
    attribute keep : string;
    attribute keep of r_per_rst : signal is "true";

    -- === DDR2 ===================================================================================================
    constant C_HAS_DDR2 : boolean := C_EN_DDR2 and G_DDR2;
    -- Blocos que dependem da placa ("board: true") e que ela não tem saem do FEATURES
    function features_da_placa return std_logic_vector is
    begin
        if C_HAS_DDR2 then
            return C_SOC_FEATURES;
        end if;
        return C_SOC_FEATURES and not C_SOC_FEATURES_BOARD;
    end function;
    signal s_ddr_req                  : axi4_req_t;
    signal s_ddr_cpu_req              : bus_req_t;
    signal s_ddr_cpu_rsp              : bus_rsp_t;
    signal s_ddr_if_req               : bus_req_t;
    signal s_ddr_if_rsp               : bus_rsp_t;
    signal s_ddr_rsp                  : axi4_rsp_t;
    signal s_sysid_status             : std_logic_vector(31 downto 0);

    signal s_uart_rx_soc              : std_logic;
    signal s_uart_rx_debug            : std_logic;
    signal s_uart_tx_soc              : std_logic;
    signal s_uart_tx_debug            : std_logic;
    signal s_uart_tx_busy             : std_logic;      -- UART do SoC no meio de um byte
    signal s_dbg_tx_sel               : std_logic;      -- A linha TX está com o depurador

    signal s_debug_reg_addr           : std_logic_vector(4 downto 0);
    signal s_debug_reg_data           : std_logic_vector(31 downto 0);
    signal s_dbg_boot_addr            : std_logic_vector(31 downto 0);
    signal s_dbg_reg_clr              : std_logic;
    signal s_dbg_wdata                : std_logic_vector(31 downto 0);
    signal s_dbg_reg_we               : std_logic;
    signal s_dbg_pc_we                : std_logic;
    signal s_dbg_csr_sel              : std_logic;
    signal s_dbg_csr_addr             : std_logic_vector(11 downto 0);
    signal s_dbg_csr_data             : std_logic_vector(31 downto 0);
    signal s_dbg_ebreak_en            : std_logic;
    signal s_dbg_ebreak               : std_logic;

    -- Acesso do depurador à memória pela porta de dados do núcleo (com o núcleo parado)
    signal s_dbg_mem_sel              : std_logic;
    signal s_dbg_mem_vld              : std_logic;
    signal s_dbg_mem_addr             : std_logic_vector(31 downto 0);
    signal s_dbg_mem_wdata            : std_logic_vector(31 downto 0);
    signal s_dbg_mem_we               : std_logic_vector( 3 downto 0);
    signal s_rt_dmem_addr             : std_logic_vector(31 downto 0);
    signal s_rt_dmem_wdata            : std_logic_vector(31 downto 0);
    signal s_rt_dmem_we               : std_logic_vector( 3 downto 0);
    signal s_rt_dmem_vld              : std_logic;

begin

    -- ============================================================================================================
    -- PIPELINE DO SINAL DE DEBUG (QUEBRA O CRITICAL PATH)
    -- ============================================================================================================
    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            s_soc_en_sys <= s_soc_en;
        end if;
    end process;

    -- ============================================================================================================
    -- CONTROLE DE RESET E INTERRUPÇÕES
    -- ============================================================================================================
    s_sys_rst <= Reset_i OR s_debug_rst;

    -- O reset vai a milhares de flip-flops espalhados pelo chip: saindo de um único LUT, era um dos caminhos
    -- críticos. Os periféricos APB recebem uma cópia registrada cada (1 ciclo a mais, antes de qualquer acesso do
    -- núcleo), e o Vivado posiciona cada flip-flop perto do seu periférico.
    process(CLK_i)
    begin
        if rising_edge(CLK_i) then
            r_per_rst <= (others => s_sys_rst);
        end if;
    end process;

    -- Fontes da PLIC: os números vêm de soc_config.yml (C_IRQ_*); um periférico fora da síntese fica em '0'.
    -- Registradas: a lógica de interrupção dos periféricos não chega à PLIC no mesmo ciclo (1 ciclo de latência,
    -- irrelevante diante do tratamento de uma interrupção).
    process(CLK_i)
    begin
      if rising_edge(CLK_i) then
        s_plic_sources               <= (others => '0');
        s_plic_sources(C_IRQ_UART)   <= s_uart_irq;
        s_plic_sources(C_IRQ_DMA)    <= s_dma_irq;
        s_plic_sources(C_IRQ_NPU)    <= s_npu_irq;
        s_plic_sources(C_IRQ_GPIO)   <= s_gpio_irq;
        s_plic_sources(C_IRQ_UART2)  <= s_uart2_irq;
        s_plic_sources(C_IRQ_SPI)    <= s_spi_irq;
        s_plic_sources(C_IRQ_I2C)    <= s_i2c_irq;
        s_plic_sources(C_IRQ_TIMER)  <= s_timer_irq;
      end if;
    end process;

    -- ============================================================================================================
    -- MULTIPLEXAÇÃO FÍSICA DE DEBUG VIA RTS
    -- ============================================================================================================
    s_uart_rx_soc   <= UART_RX_i when UART_RTS_i = '0' else '1';
    s_uart_rx_debug <= UART_RX_i when UART_RTS_i = '1' else '1';
    
    -- O TX fica com o SoC, a não ser quando o depurador vai falar (resposta a um comando ou aviso de parada):
    -- assim a saída do programa não se perde com o núcleo rodando e o RTS ainda no depurador, e o depurador
    -- só toma a linha entre dois bytes do SoC (ver tx_sel_o no debug_controller)
    UART_TX_o       <= s_uart_tx_debug when s_dbg_tx_sel = '1' else s_uart_tx_soc;

    -- ============================================================================================================
    -- DEBUG CONTROLLER
    -- ============================================================================================================
    U_DEBUG: entity work.debug_controller
        generic map (
            CLK_FREQ         => CLK_FREQ,
            BAUD_RATE        => BAUD_RATE,
            PIPELINE         => C_PIPE
        )
        port map (
            clk_i            => CLK_i,
            rst_i            => Reset_i,
            dbg_boot_addr_o  => s_dbg_boot_addr,
            dbg_reg_clr_o    => s_dbg_reg_clr,
            uart_rx_i        => s_uart_rx_debug,
            uart_tx_o        => s_uart_tx_debug,
            uart_rts_i       => UART_RTS_i,
            is_fetch_stage_i => s_is_fetch_stage,
            soc_en_o         => s_soc_en,
            dbg_wake_o       => s_dbg_wake,
            dbg_pc_i         => s_dbg_pc,
            dbg_bkp_o        => s_dbg_bkp,
            debug_rst_o      => s_debug_rst,
            soc_tx_busy_i    => s_uart_tx_busy,
            tx_sel_o         => s_dbg_tx_sel,
            ebreak_en_o      => s_dbg_ebreak_en,
            ebreak_i         => s_dbg_ebreak,
            dmem_addr_i      => s_cpu_dmem_addr,
            dmem_we_i        => s_cpu_dmem_we,
            dmem_vld_i       => s_cpu_dmem_vld,
            dmem_rdy_i       => s_cpu_dmem_rdy,
            reg_addr_o       => s_debug_reg_addr,
            reg_data_i       => s_debug_reg_data,
            pc_i             => s_cpu_imem_addr,
            wdata_o          => s_dbg_wdata,
            reg_we_o         => s_dbg_reg_we,
            pc_we_o          => s_dbg_pc_we,
            csr_sel_o        => s_dbg_csr_sel,
            csr_addr_o       => s_dbg_csr_addr,
            csr_data_i       => s_dbg_csr_data,
            mem_sel_o        => s_dbg_mem_sel,
            mem_vld_o        => s_dbg_mem_vld,
            mem_addr_o       => s_dbg_mem_addr,
            mem_wdata_o      => s_dbg_mem_wdata,
            mem_we_o         => s_dbg_mem_we,
            mem_rdata_i      => s_cpu_dmem_rdata,
            mem_rdy_i        => s_cpu_dmem_rdy,
            mem_err_i        => s_cpu_dmem_err
        );

    -- Com o núcleo parado (na busca, sem acesso a dados), o depurador usa a porta de dados dele: vê o mesmo mapa
    -- de memória, pelo mesmo roteador. As respostas vão aos dois; o núcleo congelado as ignora.
    s_rt_dmem_addr  <= s_dbg_mem_addr  when s_dbg_mem_sel = '1' else s_cpu_dmem_addr;
    s_rt_dmem_wdata <= s_dbg_mem_wdata when s_dbg_mem_sel = '1' else s_cpu_dmem_wdata;
    s_rt_dmem_we    <= s_dbg_mem_we    when s_dbg_mem_sel = '1' else s_cpu_dmem_we;
    s_rt_dmem_vld   <= s_dbg_mem_vld   when s_dbg_mem_sel = '1' else s_cpu_dmem_vld;

    -- ============================================================================================================
    -- NÚCLEO PROCESSADOR (CPU)
    -- ============================================================================================================
    U_CORE: entity work.processor_top
        port map (
            CLK_i               => CLK_i,
            Reset_i             => s_sys_rst,
            dbg_boot_addr_i     => s_dbg_boot_addr,
            dbg_reg_clr_i       => s_dbg_reg_clr,
            soc_en_i            => s_soc_en, -- MANTÉM COMBINACIONAL para travagem instantânea do PC
            is_fetch_stage_o    => s_is_fetch_stage,
            dbg_wake_i          => s_dbg_wake,
            dbg_pc_o            => s_dbg_pc,
            dbg_bkp_i           => s_dbg_bkp,
            debug_reg_addr_i    => s_debug_reg_addr,
            debug_reg_data_o    => s_debug_reg_data,
            debug_wdata_i       => s_dbg_wdata,
            debug_reg_we_i      => s_dbg_reg_we,
            debug_pc_we_i       => s_dbg_pc_we,
            debug_csr_sel_i     => s_dbg_csr_sel,
            debug_csr_addr_i    => s_dbg_csr_addr,
            debug_csr_data_o    => s_dbg_csr_data,
            dbg_ebreak_en_i     => s_dbg_ebreak_en,
            dbg_ebreak_o        => s_dbg_ebreak,
            IMem_addr_o         => s_cpu_imem_addr,
            IMem_data_i         => s_cpu_imem_data,
            IMem_vld_o          => s_cpu_imem_vld, 
            IMem_rdy_i          => s_cpu_imem_rdy,
            IMem_err_i          => s_cpu_imem_err,
            DMem_addr_o         => s_cpu_dmem_addr,
            DMem_data_o         => s_cpu_dmem_wdata,
            DMem_data_i         => s_cpu_dmem_rdata,
            DMem_we_o           => s_cpu_dmem_we,
            DMem_rdy_i          => s_cpu_dmem_rdy,
            DMem_err_i          => s_cpu_dmem_err,
            DMem_vld_o          => s_cpu_dmem_vld,
            Irq_External_i      => s_irq_external,
            Irq_Timer_i         => s_irq_timer,
            Irq_Software_i      => s_irq_soft,
            Mtime_i             => s_mtime
        );

    -- ============================================================================================================
    -- DMA CONTROLLER (Dual-Manager)
    -- ============================================================================================================
    GEN_DMA: if C_EN_DMA generate
        U_DMA: entity work.dma_controller
            port map (
                clk_i       => CLK_i,
                rst_i       => s_sys_rst,
                soc_en_i    => s_soc_en_sys, -- PIPELINE: Resolve a Violação de Timing de -4.271ns
            
                -- Configuração (APB)
                psel_i      => s_apb_req(APS_DMA).psel,
                penable_i   => s_apb_req(APS_DMA).penable,
                pwrite_i    => s_apb_req(APS_DMA).pwrite,
                paddr_i     => s_apb_req(APS_DMA).paddr(3 downto 0),
                pwdata_i    => s_apb_req(APS_DMA).pwdata,
                prdata_o    => s_apb_rsp(APS_DMA).prdata,
                pready_o    => s_apb_rsp(APS_DMA).pready,
                pslverr_o   => s_apb_rsp(APS_DMA).pslverr,
            
                -- Manager Read (Source)
                m_rd_o      => s_axm_req(C_M_DMA_RD),
                m_rd_i      => s_axm_rsp(C_M_DMA_RD),
                m_wr_o      => s_axm_req(C_M_DMA_WR),
                m_wr_i      => s_axm_rsp(C_M_DMA_WR),
                irq_done_o  => s_dma_irq
            );
    end generate;
    GEN_DMA_OFF: if not C_EN_DMA generate
        s_apb_rsp(APS_DMA)       <= C_APB_RSP_IDLE;     -- A ponte já responde DECERR
        s_axm_req(C_M_DMA_RD)    <= C_AXIL_REQ_IDLE;
        s_axm_req(C_M_DMA_WR)    <= C_AXIL_REQ_IDLE;
        s_dma_irq                <= '0';
    end generate;

    -- ============================================================================================================
    -- ROTEADOR DAS PORTAS DO NÚCLEO
    -- ============================================================================================================
    U_ROUTER: entity work.cpu_mem_router
        generic map (PIPE_IF => C_PIPE, G_DDR2 => C_HAS_DDR2)
        port map (
            clk_i       => CLK_i,
            rst_i       => s_sys_rst,
            imem_addr_i => s_cpu_imem_addr,
            imem_vld_i  => s_cpu_imem_vld,
            imem_data_o => s_cpu_imem_data,
            imem_rdy_o  => s_cpu_imem_rdy,
            imem_err_o  => s_cpu_imem_err,
            dmem_addr_i => s_rt_dmem_addr,
            dmem_data_i => s_rt_dmem_wdata,
            dmem_we_i   => s_rt_dmem_we,
            dmem_vld_i  => s_rt_dmem_vld,
            dmem_data_o => s_cpu_dmem_rdata,
            dmem_rdy_o  => s_cpu_dmem_rdy,
            dmem_err_o  => s_cpu_dmem_err,
            rom_a_req_o => s_rom_a_req,
            rom_a_rsp_i => s_rom_a_rsp,
            ram_a_req_o => s_ram_a_req,
            ram_a_rsp_i => s_ram_a_rsp,
            rom_b_req_o => s_rom_b_req,
            rom_b_rsp_i => s_rom_b_rsp,
            ram_b_req_o => s_ram_d_req,
            ram_b_rsp_i => s_ram_d_rsp,
            ddr_req_o   => s_ddr_cpu_req,
            ddr_rsp_i   => s_ddr_cpu_rsp,
            ddr_if_req_o => s_ddr_if_req,
            ddr_if_rsp_i => s_ddr_if_rsp,
            m_axil_o    => s_axm_req(C_M_CPU),
            m_axil_i    => s_axm_rsp(C_M_CPU)
        );

    -- ============================================================================================================
    -- CROSSBAR AXI4-LITE
    -- ============================================================================================================
    -- Slices também nos subordinados: sem eles, a arbitragem do crossbar chegava em lógica combinacional ao
    -- multiplexador da porta B da RAM e dali ao rdy da CPU (caminho crítico de 16 níveis, WNS -1,989 ns).
    -- Rodízio: nenhum gerenciador tem prioridade fixa, e um subordinado ocupado troca de dono quando outro espera.
    U_XBAR: entity work.axil_crossbar
        generic map (G_NM => 3, G_SLICE_SUB => true, G_ROUND_ROBIN => true)
        port map (
            clk_i   => CLK_i,
            rst_i   => s_sys_rst,
            m_req_i => s_axm_req,
            m_rsp_o => s_axm_rsp,
            s_req_o => s_axs_req,
            s_rsp_i => s_axs_rsp
        );

    -- ============================================================================================================
    -- PONTE AXI4-LITE → APB
    -- ============================================================================================================
    U_APB_BRIDGE: entity work.axil_to_apb_bridge
        port map (
            clk_i    => CLK_i,
            rst_i    => s_sys_rst,
            s_axil_i => s_axs_req(AXS_APB),
            s_axil_o => s_axs_rsp(AXS_APB),
            apb_o    => s_apb_req,
            apb_i    => s_apb_rsp
        );

    -- Os periféricos de controle são subordinados APB nativos, ligados direto às saídas da ponte (abaixo).

    -- A NPU e a VGA são subordinados AXI4-Lite nativos, ligados direto ao crossbar; a RAM também (banked_ram).

    -- ============================================================================================================
    -- COMPONENTES DO SISTEMA
    -- ============================================================================================================
    -- Cada periférico de controle recebe as saídas APB da ponte (s_apb_req/s_apb_rsp), com o endereço fatiado
    -- no próprio offset. PSTRB e PPROT não são usados: os periféricos tratam toda escrita como de 32 bits.

    U_ROM: entity work.boot_rom
        generic map ( INIT_FILE => INIT_FILE )
        port map (
            clk_i      => CLK_i,
            vld_a_i  => s_rom_a_req.vld, rdy_a_o  => s_rom_a_rsp.rdy, addr_a_i => s_rom_a_req.addr, data_a_o => s_rom_a_rsp.data,
            vld_b_i  => s_rom_b_req.vld, addr_b_i => s_rom_b_req.addr,
            data_b_o => s_rom_b_rsp.data, rdy_b_o  => s_rom_b_rsp.rdy
        );

    -- RAM em 4 bancos: busca (porta A), dados da CPU e a porta AXI do DMA, com um árbitro por banco
    U_RAM: entity work.banked_ram
        generic map (G_ADDR_WIDTH => 16, G_PIPE_A => C_PIPE)
        port map (
            clk_i    => CLK_i,
            rst_i    => s_sys_rst,
            i_req_i  => s_ram_a_req,
            i_rsp_o  => s_ram_a_rsp,
            d_req_i  => s_ram_d_req,
            d_rsp_o  => s_ram_d_rsp,
            s_axil_i => s_axs_req(AXS_RAM),
            s_axil_o => s_axs_rsp(AXS_RAM)
        );

    U_UART : entity work.uart_controller
        generic map ( CLK_FREQ => CLK_FREQ, BAUD_RATE => BAUD_RATE )
        port map (
            clk_i => CLK_i, rst_i => r_per_rst(0),
            psel_i => s_apb_req(APS_UART).psel, penable_i => s_apb_req(APS_UART).penable, pwrite_i => s_apb_req(APS_UART).pwrite, paddr_i => s_apb_req(APS_UART).paddr(3 downto 0), pwdata_i => s_apb_req(APS_UART).pwdata, prdata_o => s_apb_rsp(APS_UART).prdata, pready_o => s_apb_rsp(APS_UART).pready, pslverr_o => s_apb_rsp(APS_UART).pslverr,
            uart_tx_pin => s_uart_tx_soc, uart_rx_pin => s_uart_rx_soc, irq_o => s_uart_irq,
            tx_busy_o => s_uart_tx_busy
        );

    GEN_UART2: if C_EN_UART2 generate
        U_UART2 : entity work.uart_controller
            generic map ( CLK_FREQ => CLK_FREQ, BAUD_RATE => BAUD_RATE_UART2 )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(1),
                psel_i => s_apb_req(APS_UART2).psel, penable_i => s_apb_req(APS_UART2).penable, pwrite_i => s_apb_req(APS_UART2).pwrite, paddr_i => s_apb_req(APS_UART2).paddr(3 downto 0), pwdata_i => s_apb_req(APS_UART2).pwdata, prdata_o => s_apb_rsp(APS_UART2).prdata, pready_o => s_apb_rsp(APS_UART2).pready, pslverr_o => s_apb_rsp(APS_UART2).pslverr,
                uart_tx_pin => s_uart2_tx, uart_rx_pin => s_uart2_rx, irq_o => s_uart2_irq, en_o => s_uart2_en
            );
    end generate;
    GEN_UART2_OFF: if not C_EN_UART2 generate
        s_apb_rsp(APS_UART2) <= C_APB_RSP_IDLE;
        s_uart2_tx  <= '1';
        s_uart2_irq <= '0';
        s_uart2_en  <= '0';                              -- Pinos do Pmod JA ficam com o GPIO
    end generate;

    GEN_GPIO: if C_EN_GPIO generate
        U_GPIO: entity work.gpio_controller
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(2),
                psel_i => s_apb_req(APS_GPIO).psel, penable_i => s_apb_req(APS_GPIO).penable, pwrite_i => s_apb_req(APS_GPIO).pwrite, paddr_i => s_apb_req(APS_GPIO).paddr(9 downto 0), pwdata_i => s_apb_req(APS_GPIO).pwdata, prdata_o => s_apb_rsp(APS_GPIO).prdata, pready_o => s_apb_rsp(APS_GPIO).pready, pslverr_o => s_apb_rsp(APS_GPIO).pslverr,
                irq_o => s_gpio_irq,
                ja_i => PMOD_JA_io, jb_i => PMOD_JB_io, jc_i => PMOD_JC_io, jd_i => PMOD_JD_io,
                ja_o => s_ja_o, jb_o => s_jb_o, jc_o => s_jc_o, jd_o => s_jd_o,
                ja_oe_o => s_ja_oe, jb_oe_o => s_jb_oe, jc_oe_o => s_jc_oe, jd_oe_o => s_jd_oe,
                gpio_leds => GPIO_LEDS_o, gpio_sw => GPIO_SW_i, gpio_btn => GPIO_BTN_i,
                seg_n_o => SEG_CAT_o, dp_n_o => SEG_DP_o, an_n_o => SEG_AN_o,
                rgb0_o => RGB0_o, rgb1_o => RGB1_o
            );
    end generate;
    GEN_GPIO_OFF: if not C_EN_GPIO generate
        s_apb_rsp(APS_GPIO) <= C_APB_RSP_IDLE;
        s_gpio_irq  <= '0';
        s_ja_o  <= (others => '0'); s_jb_o  <= (others => '0'); s_jc_o  <= (others => '0'); s_jd_o  <= (others => '0');
        s_ja_oe <= (others => '0'); s_jb_oe <= (others => '0'); s_jc_oe <= (others => '0'); s_jd_oe <= (others => '0');
        GPIO_LEDS_o <= (others => '0');
        SEG_CAT_o   <= (others => '1');                  -- Displays ativos em nível baixo: apagados
        SEG_DP_o    <= '1';
        SEG_AN_o    <= (others => '1');
        RGB0_o      <= (others => '0');
        RGB1_o      <= (others => '0');
    end generate;

    -- Multiplexação do Pmod JA: com a UART2 habilitada, o pino 2 (bit 1) é o TX e o pino 3 (bit 2) é o RX,
    -- como na interface UART do padrão Pmod (Tipo 3). Os demais pinos, e todos com a UART2 desabilitada,
    -- continuam com o GPIO. A leitura do GPIO (registrador IN) enxerga os pinos nos dois casos.
    process(all)
    begin
        s_ja_pin_o  <= s_ja_o;
        s_ja_pin_oe <= s_ja_oe;
        if s_uart2_en = '1' then
            s_ja_pin_o(1)  <= s_uart2_tx;
            s_ja_pin_oe(1) <= '1';
            s_ja_pin_oe(2) <= '0';
        end if;
    end process;

    s_uart2_rx <= PMOD_JA_io(2) when s_uart2_en = '1' else '1';     -- Desabilitada: linha em repouso

    -- Pmod JB com o SPI (bit PMOD): pinos 1 a 4 na interface SPI do padrão Pmod (Tipo 2: CS 1, MOSI, MISO,
    -- SCK), e os CS 2 e 3 nos pinos 7 e 8. Pmod JC com o I²C: pinos 3 (SCL) e 4 (SDA), como no Tipo 6, em dreno
    -- aberto. Pmod JD com o temporizador: as 4 saídas PWM nos pinos 1 a 4. Os demais pinos continuam com o GPIO.
    process(all)
    begin
        s_jb_pin_o <= s_jb_o; s_jb_pin_oe <= s_jb_oe;
        s_jc_pin_o <= s_jc_o; s_jc_pin_oe <= s_jc_oe;
        s_jd_pin_o <= s_jd_o; s_jd_pin_oe <= s_jd_oe;
        if s_spi_pmod = '1' then
            s_jb_pin_o(0) <= s_spi_cs_n(1); s_jb_pin_o(1) <= s_spi_mosi; s_jb_pin_o(3) <= s_spi_sck;
            s_jb_pin_o(4) <= s_spi_cs_n(2); s_jb_pin_o(5) <= s_spi_cs_n(3);
            s_jb_pin_oe(1 downto 0) <= "11"; s_jb_pin_oe(2) <= '0'; s_jb_pin_oe(5 downto 3) <= "111";
        end if;
        if s_i2c_pmod = '1' then
            s_jc_pin_o(3 downto 2)  <= "00";
            s_jc_pin_oe(2) <= s_i2c_scl_low; s_jc_pin_oe(3) <= s_i2c_sda_low;
        end if;
        if s_pwm_pmod = '1' then
            s_jd_pin_o(3 downto 0)  <= s_pwm;
            s_jd_pin_oe(3 downto 0) <= "1111";
        end if;
    end process;

    -- Tri-state dos Pmods: cada pino só é dirigido quando a sua direção é saída
    GEN_PMOD: for i in 0 to 7 generate
        PMOD_JA_io(i) <= s_ja_pin_o(i) when s_ja_pin_oe(i) = '1' else 'Z';
        PMOD_JB_io(i) <= s_jb_pin_o(i) when s_jb_pin_oe(i) = '1' else 'Z';
        PMOD_JC_io(i) <= s_jc_pin_o(i) when s_jc_pin_oe(i) = '1' else 'Z';
        PMOD_JD_io(i) <= s_jd_pin_o(i) when s_jd_pin_oe(i) = '1' else 'Z';
    end generate;

    -- Acelerômetro (CS 0) e Pmod JB compartilham o SCK e o MOSI; o MISO vem de quem está selecionado
    ACL_SCLK_o <= s_spi_sck;
    ACL_MOSI_o <= s_spi_mosi;
    ACL_CSN_o  <= s_spi_cs_n(0);
    s_spi_miso <= ACL_MISO_i when s_spi_cs_n(0) = '0' else
                  PMOD_JB_io(2) when s_spi_pmod = '1' else '1';

    -- I²C: as duas linhas físicas (placa e Pmod) formam um barramento só; cada uma tem o seu pull-up
    TMP_SCL_io <= '0' when s_i2c_scl_low = '1' else 'Z';
    TMP_SDA_io <= '0' when s_i2c_sda_low = '1' else 'Z';
    s_i2c_scl  <= TMP_SCL_io and (PMOD_JC_io(2) or not s_i2c_pmod);
    s_i2c_sda  <= TMP_SDA_io and (PMOD_JC_io(3) or not s_i2c_pmod);

    -- Áudio: o canal 0 do PWM, com o bit AUDIO; sem ele, o amplificador fica desligado
    AUD_PWM_o <= 'Z' when s_pwm_audio = '1' and s_pwm(0) = '1' else '0';
    AUD_SD_o  <= s_pwm_audio;

    GEN_VGA: if C_EN_VGA generate
        U_VGA: entity work.vga_peripheral
            generic map ( CLK_FREQ => CLK_FREQ )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(3),
                s_axil_awaddr  => s_axs_req(AXS_VGA).awaddr,
                s_axil_awprot  => s_axs_req(AXS_VGA).awprot,
                s_axil_awvalid => s_axs_req(AXS_VGA).awvalid,
                s_axil_awready => s_axs_rsp(AXS_VGA).awready,
                s_axil_wdata   => s_axs_req(AXS_VGA).wdata,
                s_axil_wstrb   => s_axs_req(AXS_VGA).wstrb,
                s_axil_wvalid  => s_axs_req(AXS_VGA).wvalid,
                s_axil_wready  => s_axs_rsp(AXS_VGA).wready,
                s_axil_bresp   => s_axs_rsp(AXS_VGA).bresp,
                s_axil_bvalid  => s_axs_rsp(AXS_VGA).bvalid,
                s_axil_bready  => s_axs_req(AXS_VGA).bready,
                s_axil_araddr  => s_axs_req(AXS_VGA).araddr,
                s_axil_arprot  => s_axs_req(AXS_VGA).arprot,
                s_axil_arvalid => s_axs_req(AXS_VGA).arvalid,
                s_axil_arready => s_axs_rsp(AXS_VGA).arready,
                s_axil_rdata   => s_axs_rsp(AXS_VGA).rdata,
                s_axil_rresp   => s_axs_rsp(AXS_VGA).rresp,
                s_axil_rvalid  => s_axs_rsp(AXS_VGA).rvalid,
                s_axil_rready  => s_axs_req(AXS_VGA).rready,
                vga_hs_o => VGA_HS_o, vga_vs_o => VGA_VS_o, vga_r_o => VGA_R_o, vga_g_o => VGA_G_o, vga_b_o => VGA_B_o
            );
    end generate;
    GEN_VGA_OFF: if not C_EN_VGA generate
        s_axs_rsp(AXS_VGA) <= C_AXIL_RSP_IDLE;          -- O decodificador já responde DECERR
        VGA_HS_o <= '1'; VGA_VS_o <= '1';
        VGA_R_o  <= (others => '0'); VGA_G_o <= (others => '0'); VGA_B_o <= (others => '0');
    end generate;

    U_CLINT: entity work.clint
        port map (
            clk_i => CLK_i, rst_i => r_per_rst(4), soc_en_i => s_soc_en_sys,
            psel_i => s_apb_req(APS_CLINT).psel, penable_i => s_apb_req(APS_CLINT).penable, pwrite_i => s_apb_req(APS_CLINT).pwrite, paddr_i => s_apb_req(APS_CLINT).paddr(4 downto 0), pwdata_i => s_apb_req(APS_CLINT).pwdata, prdata_o => s_apb_rsp(APS_CLINT).prdata, pready_o => s_apb_rsp(APS_CLINT).pready, pslverr_o => s_apb_rsp(APS_CLINT).pslverr,
            irq_timer_o => s_irq_timer, irq_soft_o => s_irq_soft, mtime_o => s_mtime
        );

    GEN_PLIC: if C_EN_PLIC generate
        U_PLIC: entity work.plic
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(5),
                psel_i => s_apb_req(APS_PLIC).psel, penable_i => s_apb_req(APS_PLIC).penable, pwrite_i => s_apb_req(APS_PLIC).pwrite, paddr_i => "00" & s_apb_req(APS_PLIC).paddr(21 downto 0), pwdata_i => s_apb_req(APS_PLIC).pwdata, prdata_o => s_apb_rsp(APS_PLIC).prdata, pready_o => s_apb_rsp(APS_PLIC).pready, pslverr_o => s_apb_rsp(APS_PLIC).pslverr,
                Irq_Sources_i => s_plic_sources, Irq_Req_o => s_irq_external
            );
    end generate;
    GEN_PLIC_OFF: if not C_EN_PLIC generate
        s_apb_rsp(APS_PLIC) <= C_APB_RSP_IDLE;
        s_irq_external <= '0';
    end generate;

    GEN_SD: if C_EN_SD generate
        U_SD: entity work.sd_spi
            generic map ( CLK_FREQ => CLK_FREQ )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(6),
                psel_i => s_apb_req(APS_SD).psel, penable_i => s_apb_req(APS_SD).penable, pwrite_i => s_apb_req(APS_SD).pwrite, paddr_i => s_apb_req(APS_SD).paddr(3 downto 0), pwdata_i => s_apb_req(APS_SD).pwdata, prdata_o => s_apb_rsp(APS_SD).prdata, pready_o => s_apb_rsp(APS_SD).pready, pslverr_o => s_apb_rsp(APS_SD).pslverr,
                sd_sck_o => SD_SCK_o, sd_mosi_o => SD_CMD_o, sd_miso_i => SD_DAT0_i, sd_cs_n_o => SD_DAT_o(3), sd_reset_o => SD_RESET_o, sd_cd_n_i => SD_CD_i
            );
    end generate;
    GEN_SD_OFF: if not C_EN_SD generate
        s_apb_rsp(APS_SD) <= C_APB_RSP_IDLE;
        SD_SCK_o    <= '0';
        SD_CMD_o    <= '1';
        SD_DAT_o(3) <= '1';                              -- CS inativo
        SD_RESET_o  <= '1';                              -- Cartão sem alimentação
    end generate;

    SD_DAT_o(2 downto 1) <= "11";                       -- Sem uso no modo SPI

    GEN_SPI: if C_EN_SPI generate
        U_SPI: entity work.spi_controller
            generic map ( CLK_FREQ => CLK_FREQ, NUM_CS => 4 )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(7),
                psel_i => s_apb_req(APS_SPI).psel, penable_i => s_apb_req(APS_SPI).penable, pwrite_i => s_apb_req(APS_SPI).pwrite, paddr_i => s_apb_req(APS_SPI).paddr(4 downto 0), pwdata_i => s_apb_req(APS_SPI).pwdata, prdata_o => s_apb_rsp(APS_SPI).prdata, pready_o => s_apb_rsp(APS_SPI).pready, pslverr_o => s_apb_rsp(APS_SPI).pslverr,
                sck_o => s_spi_sck, mosi_o => s_spi_mosi, miso_i => s_spi_miso, cs_n_o => s_spi_cs_n,
                irq_o => s_spi_irq, pmod_o => s_spi_pmod
            );
    end generate;
    GEN_SPI_OFF: if not C_EN_SPI generate
        s_apb_rsp(APS_SPI) <= C_APB_RSP_IDLE;
        s_spi_sck <= '0'; s_spi_mosi <= '0'; s_spi_cs_n <= (others => '1'); s_spi_irq <= '0'; s_spi_pmod <= '0';
    end generate;

    GEN_I2C: if C_EN_I2C generate
        U_I2C: entity work.i2c_controller
            generic map ( CLK_FREQ => CLK_FREQ )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(8),
                psel_i => s_apb_req(APS_I2C).psel, penable_i => s_apb_req(APS_I2C).penable, pwrite_i => s_apb_req(APS_I2C).pwrite, paddr_i => s_apb_req(APS_I2C).paddr(4 downto 0), pwdata_i => s_apb_req(APS_I2C).pwdata, prdata_o => s_apb_rsp(APS_I2C).prdata, pready_o => s_apb_rsp(APS_I2C).pready, pslverr_o => s_apb_rsp(APS_I2C).pslverr,
                scl_low_o => s_i2c_scl_low, sda_low_o => s_i2c_sda_low, scl_i => s_i2c_scl, sda_i => s_i2c_sda,
                irq_o => s_i2c_irq, pmod_o => s_i2c_pmod
            );
    end generate;
    GEN_I2C_OFF: if not C_EN_I2C generate
        s_apb_rsp(APS_I2C) <= C_APB_RSP_IDLE;
        s_i2c_scl_low <= '0'; s_i2c_sda_low <= '0'; s_i2c_irq <= '0'; s_i2c_pmod <= '0';
    end generate;

    GEN_TIMER: if C_EN_TIMER generate
        U_TIMER: entity work.timer_pwm
            generic map ( NUM_CH => 4 )
            port map (
                clk_i => CLK_i, rst_i => r_per_rst(9),
                psel_i => s_apb_req(APS_TIMER).psel, penable_i => s_apb_req(APS_TIMER).penable, pwrite_i => s_apb_req(APS_TIMER).pwrite, paddr_i => s_apb_req(APS_TIMER).paddr(5 downto 0), pwdata_i => s_apb_req(APS_TIMER).pwdata, prdata_o => s_apb_rsp(APS_TIMER).prdata, pready_o => s_apb_rsp(APS_TIMER).pready, pslverr_o => s_apb_rsp(APS_TIMER).pslverr,
                pwm_o => s_pwm, irq_o => s_timer_irq, pmod_o => s_pwm_pmod, audio_o => s_pwm_audio
            );
    end generate;
    GEN_TIMER_OFF: if not C_EN_TIMER generate
        s_apb_rsp(APS_TIMER) <= C_APB_RSP_IDLE;
        s_pwm <= (others => '0'); s_timer_irq <= '0'; s_pwm_pmod <= '0'; s_pwm_audio <= '0';
    end generate;

    -- Identificação do SoC (versão, relógio, periféricos, núcleo e commit), somente leitura
    U_SYSID: entity work.sysid
        generic map (CLK_FREQ => CLK_FREQ, BUILD_ID => BUILD_ID, FEATURES => features_da_placa)
        port map (
            status_i => s_sysid_status,
            psel_i => s_apb_req(APS_SYSID).psel, penable_i => s_apb_req(APS_SYSID).penable, pwrite_i => s_apb_req(APS_SYSID).pwrite, paddr_i => s_apb_req(APS_SYSID).paddr(4 downto 0), pwdata_i => s_apb_req(APS_SYSID).pwdata, prdata_o => s_apb_rsp(APS_SYSID).prdata, pready_o => s_apb_rsp(APS_SYSID).pready, pslverr_o => s_apb_rsp(APS_SYSID).pslverr
        );

    s_npu_rst_n <= not s_sys_rst;

    -- NPU: subordinado AXI4-Lite nativo, direto no crossbar. Escrita e leitura em canais independentes: o DMA
    -- pode carregar uma porta enquanto outro gerenciador esvazia a O_DATA no mesmo ciclo.

    GEN_NPU: if C_EN_NPU generate
        U_NPU: entity work.npu_axil
            generic map (
                DOUBLE_BUFFER => true
            )
            port map (
                clk            => CLK_i,
                rst_n          => s_npu_rst_n,
                soc_en_i       => s_soc_en_sys,
                s_axil_awaddr  => s_axs_req(AXS_NPU).awaddr,
                s_axil_awprot  => s_axs_req(AXS_NPU).awprot,
                s_axil_awvalid => s_axs_req(AXS_NPU).awvalid,
                s_axil_awready => s_axs_rsp(AXS_NPU).awready,
                s_axil_wdata   => s_axs_req(AXS_NPU).wdata,
                s_axil_wstrb   => s_axs_req(AXS_NPU).wstrb,
                s_axil_wvalid  => s_axs_req(AXS_NPU).wvalid,
                s_axil_wready  => s_axs_rsp(AXS_NPU).wready,
                s_axil_bresp   => s_axs_rsp(AXS_NPU).bresp,
                s_axil_bvalid  => s_axs_rsp(AXS_NPU).bvalid,
                s_axil_bready  => s_axs_req(AXS_NPU).bready,
                s_axil_araddr  => s_axs_req(AXS_NPU).araddr,
                s_axil_arprot  => s_axs_req(AXS_NPU).arprot,
                s_axil_arvalid => s_axs_req(AXS_NPU).arvalid,
                s_axil_arready => s_axs_rsp(AXS_NPU).arready,
                s_axil_rdata   => s_axs_rsp(AXS_NPU).rdata,
                s_axil_rresp   => s_axs_rsp(AXS_NPU).rresp,
                s_axil_rvalid  => s_axs_rsp(AXS_NPU).rvalid,
                s_axil_rready  => s_axs_req(AXS_NPU).rready,
                irq_done_o     => s_npu_irq
            );
    end generate;
    GEN_NPU_OFF: if not C_EN_NPU generate
        s_axs_rsp(AXS_NPU) <= C_AXIL_RSP_IDLE;          -- O decodificador já responde DECERR
        s_npu_irq <= '0';
    end generate;

    -- ============================================================================================================
    -- DDR2: a cache do controlador, com a porta da CPU (dados da região 0xC, direto do roteador) e a do DMA (no
    -- crossbar); as faltas vão ao MIG pela porta AXI4 de 128 bits
    -- ============================================================================================================
    GEN_DDR2: if C_HAS_DDR2 generate
        U_DDR2: entity work.ddr2_cache
            generic map (G_PIPE_I => C_PIPE)
            port map (
                clk_i    => CLK_i,
                rst_i    => s_sys_rst,
                cpu_req_i => s_ddr_cpu_req,
                cpu_rsp_o => s_ddr_cpu_rsp,
                if_req_i  => s_ddr_if_req,
                if_rsp_o  => s_ddr_if_rsp,
                s_axil_i => s_axs_req(AXS_DDR2),
                s_axil_o => s_axs_rsp(AXS_DDR2),
                m_axi_o  => s_ddr_req,
                m_axi_i  => s_ddr_rsp
            );
        s_sysid_status <= (0 => ddr_calib_i, others => '0');
    end generate;
    GEN_DDR2_OFF: if not C_HAS_DDR2 generate
        -- A placa não tem DDR2: a região 0xC continua indo a esta porta do crossbar, que responde DECERR
        GEN_DECERR: if C_EN_DDR2 generate
            U_DDR2_DECERR: entity work.axil_decerr
                port map (clk_i => CLK_i, rst_i => s_sys_rst, s_axil_i => s_axs_req(AXS_DDR2), s_axil_o => s_axs_rsp(AXS_DDR2));
        end generate;
        GEN_OFF: if not C_EN_DDR2 generate
            s_axs_rsp(AXS_DDR2) <= C_AXIL_RSP_IDLE;     -- O decodificador já responde DECERR
        end generate;
        s_ddr_req <= (awid => (others => '0'), awaddr => (others => '0'), awlen => (others => '0'),
                      awsize => (others => '0'), awburst => (others => '0'), awcache => (others => '0'),
                      awprot => (others => '0'), awvalid => '0', wdata => (others => '0'), wstrb => (others => '0'),
                      wlast => '0', wvalid => '0', bready => '0', arid => (others => '0'), araddr => (others => '0'),
                      arlen => (others => '0'), arsize => (others => '0'), arburst => (others => '0'),
                      arcache => (others => '0'), arprot => (others => '0'), arvalid => '0', rready => '0');
        s_sysid_status <= (others => '0');
        s_ddr_cpu_rsp  <= C_BUS_RSP_NONE;
        s_ddr_if_rsp   <= C_BUS_RSP_NONE;
    end generate;

    -- Porta AXI4 da DDR2 (sinais soltos: o simulador e o topo da placa não enxergam records)
    ddr_awid     <= s_ddr_req.awid;
    ddr_awaddr   <= s_ddr_req.awaddr;
    ddr_awlen    <= s_ddr_req.awlen;
    ddr_awsize   <= s_ddr_req.awsize;
    ddr_awburst  <= s_ddr_req.awburst;
    ddr_awcache  <= s_ddr_req.awcache;
    ddr_awprot   <= s_ddr_req.awprot;
    ddr_awvalid  <= s_ddr_req.awvalid;
    ddr_wdata    <= s_ddr_req.wdata;
    ddr_wstrb    <= s_ddr_req.wstrb;
    ddr_wlast    <= s_ddr_req.wlast;
    ddr_wvalid   <= s_ddr_req.wvalid;
    ddr_bready   <= s_ddr_req.bready;
    ddr_arid     <= s_ddr_req.arid;
    ddr_araddr   <= s_ddr_req.araddr;
    ddr_arlen    <= s_ddr_req.arlen;
    ddr_arsize   <= s_ddr_req.arsize;
    ddr_arburst  <= s_ddr_req.arburst;
    ddr_arcache  <= s_ddr_req.arcache;
    ddr_arprot   <= s_ddr_req.arprot;
    ddr_arvalid  <= s_ddr_req.arvalid;
    ddr_rready   <= s_ddr_req.rready;
    s_ddr_rsp.awready  <= ddr_awready;
    s_ddr_rsp.wready   <= ddr_wready;
    s_ddr_rsp.bid      <= ddr_bid;
    s_ddr_rsp.bresp    <= ddr_bresp;
    s_ddr_rsp.bvalid   <= ddr_bvalid;
    s_ddr_rsp.arready  <= ddr_arready;
    s_ddr_rsp.rid      <= ddr_rid;
    s_ddr_rsp.rdata    <= ddr_rdata;
    s_ddr_rsp.rresp    <= ddr_rresp;
    s_ddr_rsp.rlast    <= ddr_rlast;
    s_ddr_rsp.rvalid   <= ddr_rvalid;

end architecture;