------------------------------------------------------------------------------------------------------------------
-- File: plic.vhd
--
--  ██████╗ ██╗     ██╗ ██████╗
--  ██╔══██╗██║     ██║██╔════╝
--  ██████╔╝██║     ██║██║     
--  ██╔═══╝ ██║     ██║██║     
--  ██║     ███████╗██║╚██████╗
--  ╚═╝     ╚══════╝╚═╝ ╚═════╝
--                       
-- Descrição : Mini-PLIC (Platform-Level Interrupt Controller) para RISC-V.
--             Subordinado APB sem estados de espera; o claim marca o ID lido na fase SETUP.
--
-- Autor     : [André Maiolini]
-- Data      : [31/01/2026]   
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity plic is
    generic (
        NUM_SOURCES : integer := 4
    );
    port (
        clk_i         : in  std_logic;
        rst_i       : in  std_logic;

        -- APB (subordinado, sem estados de espera)
        psel_i        : in  std_logic;
        penable_i     : in  std_logic;
        pwrite_i      : in  std_logic;
        paddr_i       : in  std_logic_vector(23 downto 0);
        pwdata_i      : in  std_logic_vector(31 downto 0);
        prdata_o      : out std_logic_vector(31 downto 0);
        pready_o      : out std_logic;
        pslverr_o     : out std_logic;

        Irq_Sources_i : in  std_logic_vector(31 downto 0);
        Irq_Req_o     : out std_logic 
    );
end entity;

architecture rtl of plic is

    type t_priority_array is array (0 to 31) of unsigned(2 downto 0);
    signal r_priorities : t_priority_array;
    signal r_pending    : std_logic_vector(31 downto 0);
    signal r_enable     : std_logic_vector(31 downto 0);
    signal r_threshold  : unsigned(2 downto 0);
    signal r_gateway_claimed : std_logic_vector(31 downto 0);

    signal s_max_id     : integer range 0 to 31;
    signal s_max_prio   : unsigned(2 downto 0);
    -- Pedido de interrupção registrado: a arbitragem das 31 fontes ia direto ao mip da CPU e daí à FSM e
    -- aos contadores (caminho crítico do SoC). A interrupção chega 1 ciclo depois, sem efeito prático.
    signal r_irq_req    : std_logic := '0';

    -- APB: dado de leitura registrado na fase SETUP. No claim, é o próprio ID que a fase ACCESS marca como
    -- atendido, então a resposta e o efeito da leitura não divergem mesmo que a arbitragem mude entre as fases.
    signal r_prdata     : std_logic_vector(31 downto 0) := (others => '0');
    signal s_claim_id   : integer range 0 to 31;

begin

    pready_o   <= '1';
    pslverr_o  <= '0';
    prdata_o   <= r_prdata;
    s_claim_id <= to_integer(unsigned(r_prdata(4 downto 0)));

    -- Arbiter
    process(r_pending, r_enable, r_priorities, r_threshold)
        variable v_max_prio : unsigned(2 downto 0);
        variable v_max_id   : integer;
    begin
        v_max_prio := r_threshold;
        v_max_id   := 0;
        for i in 1 to 31 loop
            if r_pending(i) = '1' and r_enable(i) = '1' then
                if r_priorities(i) > v_max_prio then
                    v_max_prio := r_priorities(i);
                    v_max_id   := i;
                end if;
            end if;
        end loop;
        s_max_id   <= v_max_id;
        s_max_prio <= v_max_prio;
    end process;

    Irq_Req_o <= r_irq_req;

    -- Lógica Síncrona
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_pending         <= (others => '0');
                r_gateway_claimed <= (others => '0');
                r_enable          <= (others => '0');
                r_threshold       <= (others => '0');
                for k in 0 to 31 loop r_priorities(k) <= (others => '0'); end loop;
                r_prdata  <= (others => '0');
                r_irq_req <= '0';
            else
                r_irq_req <= '1' when s_max_id /= 0 else '0';

                -- Gateway
                for i in 1 to 31 loop
                    if Irq_Sources_i(i) = '1' and r_gateway_claimed(i) = '0' then
                        r_pending(i) <= '1';
                    end if;
                end loop;

                -- APB: leitura registrada na fase SETUP --------------------------------------------------------
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= (others => '0');
                    if paddr_i = x"200004" then
                        r_prdata <= std_logic_vector(to_unsigned(s_max_id, 32));
                    elsif paddr_i(23 downto 12) = x"000" then
                        r_prdata(2 downto 0) <= std_logic_vector(r_priorities(to_integer(unsigned(paddr_i(6 downto 2)))));
                    elsif paddr_i = x"001000" then
                        r_prdata <= r_pending;
                    elsif paddr_i = x"002000" then
                        r_prdata <= r_enable;
                    elsif paddr_i = x"200000" then
                        r_prdata(2 downto 0) <= std_logic_vector(r_threshold);
                    end if;
                end if;

                -- APB: fase ACCESS -----------------------------------------------------------------------------
                if psel_i = '1' and penable_i = '1' then
                    if pwrite_i = '1' then
                        if paddr_i = x"200004" then
                            r_gateway_claimed(to_integer(unsigned(pwdata_i(4 downto 0)))) <= '0';      -- Complete
                        elsif paddr_i(23 downto 12) = x"000" then
                            r_priorities(to_integer(unsigned(paddr_i(6 downto 2)))) <= unsigned(pwdata_i(2 downto 0));
                        elsif paddr_i = x"002000" then
                            r_enable <= pwdata_i;
                        elsif paddr_i = x"200000" then
                            r_threshold <= unsigned(pwdata_i(2 downto 0));
                        end if;
                    elsif paddr_i = x"200004" and s_claim_id /= 0 then                              -- Claim
                        r_pending(s_claim_id)         <= '0';
                        r_gateway_claimed(s_claim_id) <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture;