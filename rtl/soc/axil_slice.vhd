------------------------------------------------------------------------------------------------------------------
--
-- File: axil_slice.vhd
--
-- Descrição : Register slice com skid buffer para um canal VALID/READY de largura qualquer.
--
--             Corta o caminho combinacional nos dois sentidos: a saída (m_valid_o e m_data_o) sai de um
--             registrador, e o READY de volta (s_ready_o) também. Sustenta uma transferência por ciclo, ao custo
--             de um ciclo de latência.
--
--             Como o READY de entrada é registrado, ele só cai um ciclo depois de a saída travar. O dado que
--             chega nesse ciclo vai para o registrador de reserva (skid); o READY fica em 0 até ele ser
--             entregue.
--
--             Com G_EN = false, o canal passa direto (sem registro e sem latência).
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;

entity axil_slice is
    generic (
        G_WIDTH : positive := 32;
        G_EN    : boolean  := true
    );
    port (
        clk_i     : in  std_logic;
        rst_i     : in  std_logic;

        -- Entrada (lado do emissor)
        s_valid_i : in  std_logic;
        s_ready_o : out std_logic;
        s_data_i  : in  std_logic_vector(G_WIDTH-1 downto 0);

        -- Saída (lado do receptor)
        m_valid_o : out std_logic;
        m_ready_i : in  std_logic;
        m_data_o  : out std_logic_vector(G_WIDTH-1 downto 0)
    );
end entity;

architecture rtl of axil_slice is

    signal r_out_vld  : std_logic := '0';
    signal r_out      : std_logic_vector(G_WIDTH-1 downto 0) := (others => '0');
    signal r_skid_vld : std_logic := '0';
    signal r_skid     : std_logic_vector(G_WIDTH-1 downto 0) := (others => '0');

begin

    GEN_PASS: if not G_EN generate
        m_valid_o <= s_valid_i;
        m_data_o  <= s_data_i;
        s_ready_o <= m_ready_i;
    end generate;

    GEN_REG: if G_EN generate

        m_valid_o <= r_out_vld;
        m_data_o  <= r_out;
        s_ready_o <= not r_skid_vld;

        process(clk_i)
        begin
            if rising_edge(clk_i) then
                if rst_i = '1' then
                    r_out_vld  <= '0';
                    r_skid_vld <= '0';
                else
                    if r_out_vld = '0' or m_ready_i = '1' then
                        -- Saída livre (vazia ou entregue neste ciclo): o skid tem prioridade, depois a entrada
                        if r_skid_vld = '1' then
                            r_out      <= r_skid;
                            r_out_vld  <= '1';
                            r_skid_vld <= '0';
                        else
                            r_out      <= s_data_i;
                            r_out_vld  <= s_valid_i;
                        end if;
                    elsif s_valid_i = '1' and r_skid_vld = '0' then
                        -- Saída presa e READY ainda em 1: guarda o que chegou
                        r_skid     <= s_data_i;
                        r_skid_vld <= '1';
                    end if;
                end if;
            end if;
        end process;

    end generate;

end architecture;
