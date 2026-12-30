-------------------------------------------------------------------------------------------------------------
-- File: clint.vhd
--
--   ██████╗██╗     ██╗███╗   ██╗████████╗
--  ██╔════╝██║     ██║████╗  ██║╚══██╔══╝
--  ██║     ██║     ██║██╔██╗ ██║   ██║   
--  ██║     ██║     ██║██║╚██╗██║   ██║   
--  ╚██████╗███████╗██║██║ ╚████║   ██║   
--   ╚═════╝╚══════╝╚═╝╚═╝  ╚═══╝   ╚═╝   
--
-- Descrição : Core Local Interruptor (Compacto) para RISC-V Single Core
--             Subordinado APB sem estados de espera.
--
-- Autor     : [André Maiolini]
-- Data      : [31/01/2026]   
--
-------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------------------------------------
-- ENTIDADE
-------------------------------------------------------------------------------------------------------------
entity clint is
    port (
        clk_i       : in  std_logic;
        rst_i       : in  std_logic;
        soc_en_i    : in  std_logic;
        
        -- APB (subordinado, sem estados de espera)
        psel_i      : in  std_logic;
        penable_i   : in  std_logic;
        pwrite_i    : in  std_logic;
        paddr_i     : in  std_logic_vector(4 downto 0);
        pwdata_i    : in  std_logic_vector(31 downto 0);
        prdata_o    : out std_logic_vector(31 downto 0);
        pready_o    : out std_logic;
        pslverr_o   : out std_logic;

        irq_timer_o : out std_logic;
        irq_soft_o  : out std_logic;

        mtime_o     : out std_logic_vector(63 downto 0)   -- Para o CSR time do núcleo
    );
end entity;

-------------------------------------------------------------------------------------------------------------
-- ARQUITETURA
-------------------------------------------------------------------------------------------------------------
architecture rtl of clint is

    signal r_mtime    : unsigned(63 downto 0);
    signal r_mtimecmp : unsigned(63 downto 0);
    signal r_msip     : std_logic;

    signal r_prdata   : std_logic_vector(31 downto 0) := (others => '0');
    signal r_irq_timer: std_logic := '0';

begin

    -- Comparação registrada: tira o comparador de 64 bits do caminho até o PC do núcleo. A interrupção sobe e
    -- desce um ciclo depois do mtime/mtimecmp, o que o software não percebe: a resposta da escrita no
    -- mtimecmp leva mais que isso para voltar à CPU.
    irq_timer_o <= r_irq_timer;
    irq_soft_o  <= r_msip;
    mtime_o     <= std_logic_vector(r_mtime);
    
    pready_o    <= '1';
    pslverr_o   <= '0';
    prdata_o    <= r_prdata;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_mtime    <= (others => '0');
                r_mtimecmp <= (others => '1');
                r_msip     <= '0';
                r_prdata   <= (others => '0');
                r_irq_timer <= '0';
            else
                r_irq_timer <= '1' when r_mtime >= r_mtimecmp else '0';

                if soc_en_i = '1' then
                    r_mtime <= r_mtime + 1;
                end if;

                -- APB: o dado de leitura é registrado na fase SETUP; a escrita acontece na fase ACCESS
                -- (depois do incremento acima, para prevalecer sobre ele)
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    case paddr_i is
                        when "00000" => r_prdata <= (0 => r_msip, others => '0');
                        when "01000" => r_prdata <= std_logic_vector(r_mtimecmp(31 downto 0));
                        when "01100" => r_prdata <= std_logic_vector(r_mtimecmp(63 downto 32));
                        when "10000" => r_prdata <= std_logic_vector(r_mtime(31 downto 0));
                        when "10100" => r_prdata <= std_logic_vector(r_mtime(63 downto 32));
                        when others  => r_prdata <= (others => '0');
                    end case;
                end if;

                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' then
                    case paddr_i is
                        when "00000" => r_msip <= pwdata_i(0);
                        when "01000" => r_mtimecmp(31 downto 0)  <= unsigned(pwdata_i);
                        when "01100" => r_mtimecmp(63 downto 32) <= unsigned(pwdata_i);
                        when "10000" => r_mtime(31 downto 0)     <= unsigned(pwdata_i);
                        when "10100" => r_mtime(63 downto 32)    <= unsigned(pwdata_i);
                        when others  => null;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture;