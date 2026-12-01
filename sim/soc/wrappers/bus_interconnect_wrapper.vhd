------------------------------------------------------------------------------------------------------------------
--
-- File: bus_interconnect_wrapper.vhd
--
-- Descrição : Wrapper de simulação da interconexão. O Cocotb (via VPI do GHDL) não acessa portas do tipo
--             record/array de records, então este wrapper expõe cada escravo em portas planas (endereço já
--             fatiado no offset de cada periférico e we reduzido a um bit), como o teste unitário espera.
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity bus_interconnect_wrapper is
    port (
        clk_i               : in  std_logic;
        rst_i               : in  std_logic;

        -- IMem
        imem_addr_i         : in  std_logic_vector(31 downto 0);
        imem_data_o         : out std_logic_vector(31 downto 0);
        imem_vld_i          : in  std_logic;
        imem_rdy_o          : out std_logic;

        -- Mestres
        cpu_addr_i          : in  std_logic_vector(31 downto 0);
        cpu_data_i          : in  std_logic_vector(31 downto 0);
        cpu_we_i            : in  std_logic_vector( 3 downto 0);
        cpu_vld_i           : in  std_logic;
        cpu_data_o          : out std_logic_vector(31 downto 0);
        cpu_rdy_o           : out std_logic;

        dma_rd_addr_i       : in  std_logic_vector(31 downto 0);
        dma_rd_vld_i        : in  std_logic;
        dma_rd_data_o       : out std_logic_vector(31 downto 0);
        dma_rd_rdy_o        : out std_logic;

        dma_wr_addr_i       : in  std_logic_vector(31 downto 0);
        dma_wr_data_i       : in  std_logic_vector(31 downto 0);
        dma_wr_we_i         : in  std_logic;
        dma_wr_vld_i        : in  std_logic;
        dma_wr_rdy_o        : out std_logic;

        -- Boot ROM
        rom_addr_a_o        : out std_logic_vector(31 downto 0);
        rom_data_a_i        : in  std_logic_vector(31 downto 0);
        rom_addr_b_o        : out std_logic_vector(31 downto 0);
        rom_data_b_i        : in  std_logic_vector(31 downto 0);
        rom_vld_a_o         : out std_logic;
        rom_rdy_a_i         : in  std_logic;
        rom_vld_b_o         : out std_logic;
        rom_rdy_b_i         : in  std_logic;

        -- RAM
        ram_addr_a_o        : out std_logic_vector(31 downto 0);
        ram_data_a_i        : in  std_logic_vector(31 downto 0);
        ram_addr_b_o        : out std_logic_vector(31 downto 0);
        ram_data_b_i        : in  std_logic_vector(31 downto 0);
        ram_data_b_o        : out std_logic_vector(31 downto 0);
        ram_we_b_o          : out std_logic_vector( 3 downto 0);
        ram_vld_a_o         : out std_logic;
        ram_rdy_a_i         : in  std_logic;
        ram_vld_b_o         : out std_logic;
        ram_rdy_b_i         : in  std_logic;

        -- Periféricos
        uart_addr_o         : out std_logic_vector(3 downto 0);
        uart_data_i         : in  std_logic_vector(31 downto 0);
        uart_data_o         : out std_logic_vector(31 downto 0);
        uart_we_o           : out std_logic;
        uart_vld_o          : out std_logic;
        uart_rdy_i          : in  std_logic;

        gpio_addr_o         : out std_logic_vector(9 downto 0);
        gpio_data_i         : in  std_logic_vector(31 downto 0);
        gpio_data_o         : out std_logic_vector(31 downto 0);
        gpio_we_o           : out std_logic;
        gpio_vld_o          : out std_logic;
        gpio_rdy_i          : in  std_logic;

        vga_addr_o          : out std_logic_vector(16 downto 0);
        vga_data_i          : in  std_logic_vector(31 downto 0);
        vga_data_o          : out std_logic_vector(31 downto 0);
        vga_we_o            : out std_logic;
        vga_vld_o           : out std_logic;
        vga_rdy_i           : in  std_logic;

        npu_addr_o          : out std_logic_vector(31 downto 0);
        npu_data_i          : in  std_logic_vector(31 downto 0);
        npu_data_o          : out std_logic_vector(31 downto 0);
        npu_we_o            : out std_logic;
        npu_vld_o           : out std_logic;
        npu_rdy_i           : in  std_logic;

        dma_addr_o          : out std_logic_vector(3 downto 0);
        dma_data_i          : in  std_logic_vector(31 downto 0);
        dma_data_o          : out std_logic_vector(31 downto 0);
        dma_we_o            : out std_logic;
        dma_vld_o           : out std_logic;
        dma_rdy_i           : in  std_logic;

        clint_addr_o        : out std_logic_vector(4 downto 0);
        clint_data_i        : in  std_logic_vector(31 downto 0);
        clint_data_o        : out std_logic_vector(31 downto 0);
        clint_we_o          : out std_logic;
        clint_vld_o         : out std_logic;
        clint_rdy_i         : in  std_logic;

        plic_addr_o         : out std_logic_vector(23 downto 0);
        plic_data_i         : in  std_logic_vector(31 downto 0);
        plic_data_o         : out std_logic_vector(31 downto 0);
        plic_we_o           : out std_logic;
        plic_vld_o          : out std_logic;
        plic_rdy_i          : in  std_logic;

        sd_addr_o           : out std_logic_vector(3 downto 0);
        sd_data_i           : in  std_logic_vector(31 downto 0);
        sd_data_o           : out std_logic_vector(31 downto 0);
        sd_we_o             : out std_logic;
        sd_vld_o            : out std_logic;
        sd_rdy_i            : in  std_logic;

        uart2_addr_o        : out std_logic_vector(3 downto 0);
        uart2_data_i        : in  std_logic_vector(31 downto 0);
        uart2_data_o        : out std_logic_vector(31 downto 0);
        uart2_we_o          : out std_logic;
        uart2_vld_o         : out std_logic;
        uart2_rdy_i         : in  std_logic
    );
end entity;

architecture sim of bus_interconnect_wrapper is

    signal s_req : bus_req_arr_t;
    signal s_rsp : bus_rsp_arr_t;

begin

    U_DUT: entity work.bus_interconnect
        port map (
            clk_i => clk_i, rst_i => rst_i,
            imem_addr_i => imem_addr_i, imem_data_o => imem_data_o, imem_vld_i => imem_vld_i, imem_rdy_o => imem_rdy_o,
            cpu_addr_i => cpu_addr_i, cpu_data_i => cpu_data_i, cpu_we_i => cpu_we_i, cpu_vld_i => cpu_vld_i,
            cpu_data_o => cpu_data_o, cpu_rdy_o => cpu_rdy_o,
            dma_rd_addr_i => dma_rd_addr_i, dma_rd_vld_i => dma_rd_vld_i, dma_rd_data_o => dma_rd_data_o, dma_rd_rdy_o => dma_rd_rdy_o,
            dma_wr_addr_i => dma_wr_addr_i, dma_wr_data_i => dma_wr_data_i, dma_wr_we_i => dma_wr_we_i,
            dma_wr_vld_i => dma_wr_vld_i, dma_wr_rdy_o => dma_wr_rdy_o,
            rom_addr_a_o => rom_addr_a_o, rom_data_a_i => rom_data_a_i, rom_vld_a_o => rom_vld_a_o, rom_rdy_a_i => rom_rdy_a_i,
            ram_addr_a_o => ram_addr_a_o, ram_data_a_i => ram_data_a_i, ram_vld_a_o => ram_vld_a_o, ram_rdy_a_i => ram_rdy_a_i,
            slv_req_o => s_req, slv_rsp_i => s_rsp
        );

    -- Respostas
    s_rsp(SLV_ROM)   <= (data => rom_data_b_i, rdy => rom_rdy_b_i);
    s_rsp(SLV_RAM)   <= (data => ram_data_b_i, rdy => ram_rdy_b_i);
    s_rsp(SLV_UART)  <= (data => uart_data_i,  rdy => uart_rdy_i);
    s_rsp(SLV_GPIO)  <= (data => gpio_data_i,  rdy => gpio_rdy_i);
    s_rsp(SLV_VGA)   <= (data => vga_data_i,   rdy => vga_rdy_i);
    s_rsp(SLV_NPU)   <= (data => npu_data_i,   rdy => npu_rdy_i);
    s_rsp(SLV_DMA)   <= (data => dma_data_i,   rdy => dma_rdy_i);
    s_rsp(SLV_CLINT) <= (data => clint_data_i, rdy => clint_rdy_i);
    s_rsp(SLV_PLIC)  <= (data => plic_data_i,  rdy => plic_rdy_i);
    s_rsp(SLV_SD)    <= (data => sd_data_i,    rdy => sd_rdy_i);
    s_rsp(SLV_UART2) <= (data => uart2_data_i, rdy => uart2_rdy_i);

    -- Pedidos
    rom_addr_b_o <= s_req(SLV_ROM).addr;
    rom_vld_b_o  <= s_req(SLV_ROM).vld;

    ram_addr_b_o <= s_req(SLV_RAM).addr;
    ram_data_b_o <= s_req(SLV_RAM).data;
    ram_we_b_o   <= s_req(SLV_RAM).we;
    ram_vld_b_o  <= s_req(SLV_RAM).vld;

    uart_addr_o  <= s_req(SLV_UART).addr(3 downto 0);   uart_data_o  <= s_req(SLV_UART).data;
    uart_we_o    <= bus_is_write(s_req(SLV_UART));      uart_vld_o   <= s_req(SLV_UART).vld;

    gpio_addr_o  <= s_req(SLV_GPIO).addr(9 downto 0);   gpio_data_o  <= s_req(SLV_GPIO).data;
    gpio_we_o    <= bus_is_write(s_req(SLV_GPIO));      gpio_vld_o   <= s_req(SLV_GPIO).vld;

    vga_addr_o   <= s_req(SLV_VGA).addr(16 downto 0);   vga_data_o   <= s_req(SLV_VGA).data;
    vga_we_o     <= bus_is_write(s_req(SLV_VGA));       vga_vld_o    <= s_req(SLV_VGA).vld;

    npu_addr_o   <= s_req(SLV_NPU).addr;                npu_data_o   <= s_req(SLV_NPU).data;
    npu_we_o     <= bus_is_write(s_req(SLV_NPU));       npu_vld_o    <= s_req(SLV_NPU).vld;

    dma_addr_o   <= s_req(SLV_DMA).addr(3 downto 0);    dma_data_o   <= s_req(SLV_DMA).data;
    dma_we_o     <= bus_is_write(s_req(SLV_DMA));       dma_vld_o    <= s_req(SLV_DMA).vld;

    clint_addr_o <= s_req(SLV_CLINT).addr(4 downto 0);  clint_data_o <= s_req(SLV_CLINT).data;
    clint_we_o   <= bus_is_write(s_req(SLV_CLINT));     clint_vld_o  <= s_req(SLV_CLINT).vld;

    plic_addr_o  <= s_req(SLV_PLIC).addr(23 downto 0);  plic_data_o  <= s_req(SLV_PLIC).data;
    plic_we_o    <= bus_is_write(s_req(SLV_PLIC));      plic_vld_o   <= s_req(SLV_PLIC).vld;

    sd_addr_o    <= s_req(SLV_SD).addr(3 downto 0);     sd_data_o    <= s_req(SLV_SD).data;
    sd_we_o      <= bus_is_write(s_req(SLV_SD));        sd_vld_o     <= s_req(SLV_SD).vld;

    uart2_addr_o <= s_req(SLV_UART2).addr(3 downto 0);  uart2_data_o <= s_req(SLV_UART2).data;
    uart2_we_o   <= bus_is_write(s_req(SLV_UART2));     uart2_vld_o  <= s_req(SLV_UART2).vld;

end architecture;
