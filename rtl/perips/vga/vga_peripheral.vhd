------------------------------------------------------------------------------------------------------------------
-- 
-- File: vga_peripheral.vhd
-- 
-- ██╗   ██╗ ██████╗  █████╗ 
-- ██║   ██║██╔════╝ ██╔══██╗
-- ██║   ██║██║  ███╗███████║
-- ╚██╗ ██╔╝██║   ██║██╔══██║
--  ╚████╔╝ ╚██████╔╝██║  ██║
--   ╚═══╝   ╚═════╝ ╚═╝  ╚═╝
-- 
-- Descrição : Controlador do Periférico VGA para o SoC RISC-V.
--             Subordinado AXI4-Lite: aceita uma escrita por ciclo (AW e W juntos) e responde em B e R pelos
--             próprios registradores. Escrita de um byte na VRAM, escolhido por addr[1:0]; a única leitura é o
--             VSYNC (palavra 0x1FFFC, bit 0 e byte 3, para a leitura de byte em 0x1FFFF).
--             WSTRB e PROT são ignorados e a resposta é sempre OKAY.
-- 
-- Autor     : [André Maiolini]
-- Data      : [02/01/2026]    
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------------------------------------------
-- ENTIDADE: Definição da interface do Controlador do Periférico VGA
-------------------------------------------------------------------------------------------------------------------

entity vga_peripheral is
    generic (
        CLK_FREQ : integer := 100_000_000                    -- Relógio do sistema (ver vga_sync)
    );
    port (

        -- === Sinais de Controle === -----------------------------------------------------------------------------

        clk_i         : in  std_logic;                       -- Clock de entrada (100MHz)
        rst_i         : in  std_logic;                       -- Sinal de reset
        
        -- === AXI4-Lite (subordinado) === -----------------------------------------------------------------------------
        s_axil_awaddr   : in  std_logic_vector(31 downto 0);
        s_axil_awprot   : in  std_logic_vector(2 downto 0) := "000";
        s_axil_awvalid  : in  std_logic;
        s_axil_awready  : out std_logic;
        s_axil_wdata    : in  std_logic_vector(31 downto 0);
        s_axil_wstrb    : in  std_logic_vector(3 downto 0) := "1111";
        s_axil_wvalid   : in  std_logic;
        s_axil_wready   : out std_logic;
        s_axil_bresp    : out std_logic_vector(1 downto 0);
        s_axil_bvalid   : out std_logic;
        s_axil_bready   : in  std_logic;
        s_axil_araddr   : in  std_logic_vector(31 downto 0);
        s_axil_arprot   : in  std_logic_vector(2 downto 0) := "000";
        s_axil_arvalid  : in  std_logic;
        s_axil_arready  : out std_logic;
        s_axil_rdata    : out std_logic_vector(31 downto 0);
        s_axil_rresp    : out std_logic_vector(1 downto 0);
        s_axil_rvalid   : out std_logic;
        s_axil_rready   : in  std_logic;

        -- === Interface Física (VGA Monitor) === -----------------------------------------------------------------

        vga_hs_o    : out std_logic;                       -- Sinal de sincronismo horizontal
        vga_vs_o    : out std_logic;                       -- Sinal de sincronismo vertical
        vga_r_o     : out std_logic_vector(3 downto 0);    -- Sinal de cor vermelha (4 bits)
        vga_g_o     : out std_logic_vector(3 downto 0);    -- Sinal de cor verde (4 bits)
        vga_b_o     : out std_logic_vector(3 downto 0)     -- Sinal de cor azul (4 bits)
    
    );
end entity;

-------------------------------------------------------------------------------------------------------------------
-- Arquitetura: Definição do comportamento do Controlador do Periférico VGA
-------------------------------------------------------------------------------------------------------------------

-- Abstrai a comunicação usando o conceito de MMIO (Memory-Mapped I/O).
-- O processador acessa o periférico VGA através de endereços específicos na memória.
-- A VRAM é mapeada em um espaço de 17 bits (0x00000 a 0x1FFFF).

architecture rtl of vga_peripheral is

    -- Sinais internos

    signal pixel_x    : integer range 0 to 799;            -- Contador horizontal completo
    signal pixel_y    : integer range 0 to 524;            -- Contador vertical completo
    signal video_on   : std_logic;                         -- Sinal de área ativa de vídeo
    signal r_video_on : std_logic := '0';                  -- video_on atrasado como o endereço registrado
    signal s_vsync    : std_logic;                         -- Sinal interno de VSYNC
    
    signal vram_addr  : std_logic_vector(16 downto 0);     -- Endereço para a Video RAM
    signal vram_data  : std_logic_vector(7 downto 0);      -- Dados lidos da Video RAM
    signal s_vram_we  : std_logic;
    
    -- Sinal para o dado alinhado

    signal s_data_aligned : std_logic_vector(7 downto 0);  -- Dado alinhado para escrita na VRAM
    -- AXI4-Lite
    signal s_wr_acc       : std_logic;                     -- AW e W aceitos neste ciclo
    signal s_rd_acc       : std_logic;                     -- AR aceito neste ciclo
    signal r_bvalid       : std_logic := '0';
    signal r_rvalid       : std_logic := '0';
    signal r_rdata        : std_logic_vector(31 downto 0) := (others => '0');

    -- Estágio de escrita registrado: desacopla a decodificação de qual tile de BRAM
    -- escrever (video_ram é grande o bastante para ser inferida em várias primitivas
    -- BRAM, cuja seleção depende do endereço) do mesmo ciclo do pedido no barramento.
    -- A escrita física na VRAM ocorre 1 ciclo depois do aceite, sem afetar a vazão.
    signal r_we_a   : std_logic := '0';
    signal r_addr_a : std_logic_vector(16 downto 0) := (others => '0');
    signal r_data_a : std_logic_vector(31 downto 0) := (others => '0');

    -- Sinais para coordenadas escaladas

    -- A resolução da VRAM é 320x240, então é necessário escalar as coordenadas
    -- do VGA (640x480) para acessar a VRAM corretamente.

    -- Isso econômiza espaço na VRAM, já que cada pixel usa apenas 8 bits (RRRGGGBB).
    -- As coordenadas são divididas por 2 para fazer o escalonamento.

    signal x_scaled   : integer range 0 to 400;            -- Coordenada X escalada para 320x240
    signal y_scaled   : integer range 0 to 300;            -- Coordenada Y escalada para 320x240

begin

    -- AXI4-Lite -----------------------------------------------------------------------------------------------
    -- Escrita: AW e W aceitos juntos, desde que a resposta B anterior já tenha saído (ou saia neste ciclo).
    -- Leitura: AR aceito com o R livre (ou sendo consumido). Uma transação de cada tipo por ciclo.
    s_wr_acc <= s_axil_awvalid and s_axil_wvalid and (not r_bvalid or s_axil_bready);
    s_rd_acc <= s_axil_arvalid and (not r_rvalid or s_axil_rready);

    s_axil_awready <= s_wr_acc;
    s_axil_wready  <= s_wr_acc;
    s_axil_bvalid  <= r_bvalid;
    s_axil_bresp   <= "00";
    s_axil_arready <= s_rd_acc;
    s_axil_rvalid  <= r_rvalid;
    s_axil_rdata   <= r_rdata;
    s_axil_rresp   <= "00";

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_bvalid <= '0';
                r_rvalid <= '0';
                r_rdata  <= (others => '0');
            else
                if s_wr_acc = '1' then
                    r_bvalid <= '1';
                elsif s_axil_bready = '1' then
                    r_bvalid <= '0';
                end if;

                if s_rd_acc = '1' then
                    r_rvalid <= '1';
                    r_rdata  <= (others => '0');
                    -- VSYNC na palavra 0x1FFFC-0x1FFFF, no bit 0 e no byte 3: atende o lw alinhado e o lbu em
                    -- 0x1FFFF (o compilador divide o lw desalinhado da HAL em leituras de byte, e a do 0x1FFFF
                    -- pega o byte 3 da palavra)
                    if s_axil_araddr(16 downto 2) = "111111111111111" then
                        r_rdata(0)  <= s_vsync;
                        r_rdata(24) <= s_vsync;
                    end if;
                elsif s_axil_rready = '1' then
                    r_rvalid <= '0';
                end if;
            end if;
        end if;
    end process;

    -- ESTÁGIO DE CAPTURA: registra a escrita aceita neste ciclo ---------------------------------------------------
        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if rst_i = '1' then
                    r_we_a   <= '0';
                    r_addr_a <= (others => '0');
                    r_data_a <= (others => '0');
                else
                    r_we_a   <= s_wr_acc;
                    r_addr_a <= s_axil_awaddr(16 downto 0);
                    r_data_a <= s_axil_wdata;
                end if;
            end if;
        end process;
    s_vram_we <= r_we_a;

    -- LÓGICA DE ALINHAMENTO (MUX) --------------------------------------------------------------------------------

    -- Escolhe o byte certo baseado nos 2 últimos bits do endereço (já registrado)

        process(r_addr_a, r_data_a)
        begin
            case r_addr_a(1 downto 0) is
                when "00"   => s_data_aligned <= r_data_a(7 downto 0);
                when "01"   => s_data_aligned <= r_data_a(15 downto 8);
                when "10"   => s_data_aligned <= r_data_a(23 downto 16);
                when "11"   => s_data_aligned <= r_data_a(31 downto 24);
                when others => s_data_aligned <= (others => '0');
            end case;
        end process;

    -- Instância da Memória (usa o dado alinhado e já registrado) -------------------------------------------------

        U_VRAM: entity work.video_ram
            port map (
                clk_i     => clk_i,
                we_a    => s_vram_we,
                addr_a  => r_addr_a,
                data_a  => s_data_aligned,
                addr_b  => vram_addr,
                data_b  => vram_data
            );

    -- Instância do Sync Generator --------------------------------------------------------------------------------

        U_SYNC: entity work.vga_sync
            generic map ( CLK_FREQ => CLK_FREQ )
            port map (
                clk_i      => clk_i,
                rst_i      => rst_i,
                h_count  => pixel_x,
                v_count  => pixel_y,
                h_sync   => vga_hs_o,
                v_sync   => s_vsync,
                video_on => video_on
            );

    -- Sinal interno na saída -------------------------------------------------------------------------------------
        
        vga_vs_o <= s_vsync;

    -- Lógica de Endereço de Leitura e Saída de Cor ---------------------------------------------------------------
        
    -- -- Cálculo do processo de upscaling das coordenadas (divisão por 2),
    -- -- para mapear as coordenadas de 640x480 para 320x240.

    -- -- Como a resolução 640x480 tem o dobro de pixels em ambas as direções,
    -- -- cada coordenada é dividida por 2 para que cada pixel da memória seja "esticado"
    -- -- para ocupar 2 pixels na tela.

        x_scaled <= pixel_x / 2;
        y_scaled <= pixel_y / 2;
    -- O endereço é registrado: os BRAMs da memória de vídeo ficam espalhados pelo chip, e o fio do contador até
    -- eles era o caminho crítico do SoC (8,6 ns só de roteamento). Um pixel dura 4 ciclos do relógio, então o
    -- ciclo a mais não muda a imagem; o video_on atrasa junto, para o apagamento continuar alinhado com a cor.

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                vram_addr  <= std_logic_vector(to_unsigned(y_scaled * 320 + x_scaled, 17));
                r_video_on <= video_on;
            end if;
        end process;

    -- Lógica de Saída de Cor para o Monitor VGA

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if r_video_on = '1' then
                    vga_r_o <= vram_data(7 downto 5) & "0";
                    vga_g_o <= vram_data(4 downto 2) & "0";
                    vga_b_o <= vram_data(1 downto 0) & "00";
                else
                    vga_r_o <= (others => '0');
                    vga_g_o <= (others => '0');
                    vga_b_o <= (others => '0');
                end if;
            end if;
        end process;

    ---------------------------------------------------------------------------------------------------------------

end architecture; -- rtl

-------------------------------------------------------------------------------------------------------------------