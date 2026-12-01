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
        
        -- === Interface com o Processador (CPU) === --------------------------------------------------------------
        
        we_i    : in  std_logic;                       -- Sinal de escrita 
        addr_i  : in  std_logic_vector(16 downto 0);   -- Endereço de 17 bits (320x240 = 76800 endereços)
        data_i  : in  std_logic_vector(31 downto 0);   -- Dados de 32 bits para escrita
        data_o  : out std_logic_vector(31 downto 0);   -- Dados de 32 bits lidos
        vld_i   : in  std_logic;
        rdy_o   : out std_logic;
        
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
    signal s_vsync    : std_logic;                         -- Sinal interno de VSYNC
    
    signal vram_addr  : std_logic_vector(16 downto 0);     -- Endereço para a Video RAM
    signal vram_data  : std_logic_vector(7 downto 0);      -- Dados lidos da Video RAM
    signal s_vram_we  : std_logic;
    
    -- Sinal para o dado alinhado

    signal s_data_aligned : std_logic_vector(7 downto 0);  -- Dado alinhado para escrita na VRAM
    signal r_rdy          : std_logic := '0';              -- Sinal de Ready interno para handshake

    -- Estágio de escrita registrado: desacopla a decodificação de qual tile de BRAM
    -- escrever (video_ram é grande o bastante para ser inferida em várias primitivas
    -- BRAM, cuja seleção depende do endereço) do mesmo ciclo do pedido no barramento.
    -- rdy_o continua tendo o mesmo timing de antes (não afeta a banda do mestre);
    -- só a escrita física na VRAM passa a ocorrer 1 ciclo depois do aceite.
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

    -- Atribuição contínua para a saída do barramento
    rdy_o <= r_rdy;

    -- ESTÁGIO DE CAPTURA: registra o pedido de escrita aceito neste ciclo -----------------------------------------
    -- (mesma condição de aceite do Edge Guard original; só passou a alimentar registradores
    -- em vez de ir direto para a VRAM)

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if rst_i = '1' then
                    r_we_a   <= '0';
                    r_addr_a <= (others => '0');
                    r_data_a <= (others => '0');
                else
                    r_we_a   <= we_i and vld_i and not r_rdy;
                    r_addr_a <= addr_i;
                    r_data_a <= data_i;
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
        vram_addr <= std_logic_vector(to_unsigned(y_scaled * 320 + x_scaled, 17));

    -- Lógica de Saída de Cor para o Monitor VGA

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if video_on = '1' then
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

    -- Interface de Leitura e Handshake (RDY/VLD) -----------------------------------------------------------------

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if rst_i = '1' then
                    r_rdy  <= '0';
                    data_o <= (others => '0');
                else
                    -- Default (Pulso de 1 ciclo)
                    r_rdy  <= '0';
                    data_o <= (others => '0');

                    -- EDGE GUARD: Executa se for válido E ainda não foi respondido
                    if vld_i = '1' and r_rdy = '0' then
                        -- Handshake Atômico
                        r_rdy <= '1';
                        
                        -- Leitura de Registradores (Ex: VSYNC)
                        if we_i = '0' then
                            if addr_i = "11111111111111111" then -- Endereço 0x1FFFF
                                data_o <= (0 => s_vsync, others => '0'); 
                            end if;
                        end if;
                        
                        -- Escritas na VRAM são tratadas pelo s_vram_we combinacional.
                    end if;
                end if;
            end if;
        end process;

    ---------------------------------------------------------------------------------------------------------------

end architecture; -- rtl

-------------------------------------------------------------------------------------------------------------------