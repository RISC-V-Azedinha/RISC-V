------------------------------------------------------------------------------------------------------------------
-- 
-- File: uart_controller.vhd
-- 
-- ██╗   ██╗ █████╗ ██████╗ ████████╗
-- ██║   ██║██╔══██╗██╔══██╗╚══██╔══╝
-- ██║   ██║███████║██████╔╝   ██║   
-- ██║   ██║██╔══██║██╔══██╗   ██║   
-- ╚██████╔╝██║  ██║██║  ██║   ██║   
--  ╚═════╝ ╚═╝  ╚═╝╚═╝  ╚═╝   ╚═╝   
-- 
-- Descrição : Módulo Controlador UART (TX + RX)
--             Subordinado APB sem estados de espera: o dado de leitura é registrado na fase SETUP e a
--             escrita acontece na fase ACCESS (uma vez por transação).
--             Registrador EN (0x8), usado pela UART2 para tomar os pinos do Pmod.
-- 
-- Autor     : [André Maiolini]
-- Data      : [01/01/2026]     
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------------------------------------------
-- ENTIDADE: Definição da interface do Controlador UART
-------------------------------------------------------------------------------------------------------------------

entity uart_controller is
    generic (
        CLK_FREQ    : integer := 100_000_000;                -- Configurado para 100 MHz
        BAUD_RATE   : integer := 115_200;                    -- 115200 bps
        FIFO_DEPTH  : integer := 64                          -- Buffer para 64 caracteres
    );
    port (

        -- Sinais de controle (sincronismo)

        clk_i         : in  std_logic;
        rst_i         : in  std_logic;

        -- APB (subordinado)

        psel_i      : in  std_logic;
        penable_i   : in  std_logic;
        pwrite_i    : in  std_logic;
        paddr_i     : in  std_logic_vector( 3 downto 0);     -- Apenas o offset (0x0, 0x4, 0x8)
        pwdata_i    : in  std_logic_vector(31 downto 0);
        prdata_o    : out std_logic_vector(31 downto 0);
        pready_o    : out std_logic;
        pslverr_o   : out std_logic;

        -- Pinos Físicos

        uart_tx_pin : out std_logic;
        uart_rx_pin : in  std_logic;

        -- Sinal de Interrupção

        irq_o       : out std_logic;                         -- Ativo Alto quando há dados na FIFO

        -- Habilitação (registrador EN, 0x8): quem instancia decide o que ela liga

        en_o        : out std_logic;

        -- Transmitindo um byte (ou prestes a começar): o depurador só toma a linha TX entre dois bytes

        tx_busy_o   : out std_logic
    
    );
end entity;

-------------------------------------------------------------------------------------------------------------------
-- Arquitetura: Implementação comportamental da interface do Controlador UART
-------------------------------------------------------------------------------------------------------------------

architecture rtl of uart_controller is

    -- Cálculo do período de um bit em ciclos de clock
    constant c_bit_period : integer := CLK_FREQ / BAUD_RATE;
    
    -- DEFINIÇÃO DA FIFO (Buffer First-In First-Out)
    type t_fifo_mem is array (0 to FIFO_DEPTH-1) of std_logic_vector(7 downto 0);

    signal r_fifo         : t_fifo_mem;                      -- Memória da FIFO
    signal r_head         : integer range 0 to FIFO_DEPTH-1; -- Onde RX escreve
    signal r_tail         : integer range 0 to FIFO_DEPTH-1; -- Onde CPU lê
    signal r_count        : integer range 0 to FIFO_DEPTH;   -- Quantos itens tem
    
    signal w_fifo_full    : std_logic;                       -- Flag de FIFO cheia
    signal w_fifo_empty   : std_logic;                       -- Flag de FIFO vazia
    signal w_wr_en        : std_logic;                       -- Enable de escrita na FIFO (pelo RX)
    signal w_rd_en        : std_logic;                       -- Enable de leitura na FIFO (pelo CPU)
    signal w_flush_cmd    : std_logic;                       -- Comando de Flush (limpeza) 

    -- Sinais TX
    type t_tx_state is (TX_IDLE, TX_START, TX_DATA, TX_STOP);
    signal tx_state       : t_tx_state;
    signal tx_timer       : integer range 0 to c_bit_period;
    signal tx_bit_idx     : integer range 0 to 7;
    signal tx_shifter     : std_logic_vector(7 downto 0);
    signal tx_busy_flag   : std_logic;
    signal tx_start_pulse : std_logic;
    signal r_tx_data_latch: std_logic_vector(7 downto 0);

    -- Sinais RX
    type t_rx_state is (RX_IDLE, RX_START, RX_DATA, RX_STOP);
    signal rx_state       : t_rx_state;
    signal rx_timer       : integer range 0 to c_bit_period;
    signal rx_bit_idx     : integer range 0 to 7;
    signal rx_shifter     : std_logic_vector(7 downto 0);
    signal rx_pin_sync    : std_logic_vector(1 downto 0);
    signal rx_bit_val     : std_logic;

    -- APB
    signal s_wr           : std_logic;                       -- Escrita na fase ACCESS
    signal s_tx_busy      : std_logic;                       -- Ocupada, já contando o byte recém-escrito
    signal r_prdata       : std_logic_vector(31 downto 0) := (others => '0');

    -- Registrador EN (0x8): bit 0 = EN
    signal r_en           : std_logic := '0';

begin

    -- Status da FIFO ---------------------------------------------------------------------------------------------
    w_fifo_full  <= '1' when r_count = FIFO_DEPTH else '0';
    w_fifo_empty <= '1' when r_count = 0 else '0';

    -- Lógica de Interrupção --------------------------------------------------------------------------------------
    irq_o <= not w_fifo_empty;

    -- Sincronizador RX -------------------------------------------------------------------------------------------
    rx_bit_val <= rx_pin_sync(1);
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            rx_pin_sync <= rx_pin_sync(0) & uart_rx_pin;
        end if;
    end process;

    -- Gerenciamento da FIFO --------------------------------------------------------------------------------------
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' or w_flush_cmd = '1' then
                r_head  <= 0;
                r_tail  <= 0;
                r_count <= 0;
            else
                -- ESCRITA (RX Hardware inserindo dados)
                if w_wr_en = '1' and w_fifo_full = '0' then
                    r_fifo(r_head) <= rx_shifter; -- Grava o byte que acabou de chegar
                    if r_head = FIFO_DEPTH - 1 then
                        r_head <= 0;
                    else
                        r_head <= r_head + 1;
                    end if;
                end if;

                -- LEITURA (CPU removendo dados via comando)
                if w_rd_en = '1' and w_fifo_empty = '0' then
                    if r_tail = FIFO_DEPTH - 1 then
                        r_tail <= 0;
                    else
                        r_tail <= r_tail + 1;
                    end if;
                end if;

                -- CONTADOR DE ITENS
                if w_wr_en = '1' and w_rd_en = '0' and w_fifo_full = '0' then
                    r_count <= r_count + 1;
                elsif w_wr_en = '0' and w_rd_en = '1' and w_fifo_empty = '0' then
                    r_count <= r_count - 1;
                end if;
            end if;
        end if;
    end process;

    -- 1. TX STATE MACHINE ----------------------------------------------------------------------------------------
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                tx_state <= TX_IDLE;
                uart_tx_pin <= '1';
                tx_busy_flag <= '0';
                tx_timer <= 0;
                tx_bit_idx <= 0;
                tx_shifter <= (others => '0');
            else
                case tx_state is
                    when TX_IDLE =>
                        uart_tx_pin <= '1';
                        if tx_start_pulse = '1' then
                            tx_shifter   <= r_tx_data_latch;
                            tx_state     <= TX_START;
                            tx_busy_flag <= '1';
                        else
                            tx_busy_flag <= '0';
                        end if;
                        tx_timer <= 0;

                    when TX_START =>
                        uart_tx_pin <= '0';
                        tx_busy_flag <= '1';
                        if tx_timer < c_bit_period - 1 then
                            tx_timer <= tx_timer + 1;
                        else
                            tx_timer <= 0;
                            tx_state <= TX_DATA;
                            tx_bit_idx <= 0;
                        end if;

                    when TX_DATA =>
                        uart_tx_pin <= tx_shifter(tx_bit_idx);
                        if tx_timer < c_bit_period - 1 then
                            tx_timer <= tx_timer + 1;
                        else
                            tx_timer <= 0;
                            if tx_bit_idx < 7 then
                                tx_bit_idx <= tx_bit_idx + 1;
                            else
                                tx_state <= TX_STOP;
                            end if;
                        end if;

                    when TX_STOP =>
                        uart_tx_pin <= '1';
                        if tx_timer < c_bit_period - 1 then
                            tx_timer <= tx_timer + 1;
                        else
                            tx_state <= TX_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- 2. RX STATE MACHINE ----------------------------------------------------------------------------------------
    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                rx_state <= RX_IDLE;
                rx_timer <= 0;
                rx_bit_idx <= 0;
                rx_shifter <= (others => '0');
                w_wr_en    <= '0';
            else
                w_wr_en <= '0';

                case rx_state is
                    when RX_IDLE =>
                        rx_timer <= 0;
                        rx_bit_idx <= 0;
                        if rx_bit_val = '0' then rx_state <= RX_START; end if;

                    when RX_START =>
                        if rx_timer < (c_bit_period / 2) - 1 then
                            rx_timer <= rx_timer + 1;
                        else
                            rx_timer <= 0;
                            if rx_bit_val = '0' then rx_state <= RX_DATA;
                            else rx_state <= RX_IDLE; end if;
                        end if;

                    when RX_DATA =>
                        if rx_timer < c_bit_period - 1 then
                            rx_timer <= rx_timer + 1;
                        else
                            rx_timer <= 0;
                            rx_shifter(rx_bit_idx) <= rx_bit_val;
                            if rx_bit_idx < 7 then rx_bit_idx <= rx_bit_idx + 1;
                            else rx_state <= RX_STOP; end if;
                        end if;

                    when RX_STOP =>
                        if rx_timer < c_bit_period - 1 then
                            rx_timer <= rx_timer + 1;
                        else
                            w_wr_en  <= '1'; 
                            rx_state <= RX_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- 3. INTERFACE APB --------------------------------------------------------------------------------------------
    -- Sem estados de espera: PREADY fica sempre em 1. O dado de leitura é registrado na fase SETUP (PSEL = 1,
    -- PENABLE = 0) e apresentado na fase ACCESS; a escrita acontece na fase ACCESS, uma vez por transação.
    -- O efeito de uma escrita já aparece na fase SETUP da transação seguinte, mesmo colada a ela: POP e FLUSH
    -- agem no próprio ciclo do ACCESS, e a UART conta como ocupada desde o pulso de início da transmissão.

    pready_o  <= '1';
    pslverr_o <= '0';
    prdata_o  <= r_prdata;
    en_o      <= r_en;
    tx_busy_o <= s_tx_busy;

    s_wr      <= psel_i and penable_i and pwrite_i;
    s_tx_busy <= tx_busy_flag or tx_start_pulse;

    -- Comandos da FIFO de recepção (registrador 0x4): POP (bit 0) e FLUSH (bit 2)
    w_rd_en     <= s_wr and pwdata_i(0) when unsigned(paddr_i) = 4 else '0';
    w_flush_cmd <= s_wr and pwdata_i(2) when unsigned(paddr_i) = 4 else '0';

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_prdata        <= (others => '0');
                tx_start_pulse  <= '0';
                r_tx_data_latch <= (others => '0');
                r_en            <= '0';
            else

                tx_start_pulse  <= '0';                       -- Pulso de 1 ciclo

                -- SETUP: registra o dado de leitura
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= (others => '0');
                    case to_integer(unsigned(paddr_i)) is
                        when 0 =>
                            r_prdata(7 downto 0) <= r_fifo(r_tail);
                        when 4 =>
                            r_prdata(0) <= s_tx_busy;
                            r_prdata(1) <= not w_fifo_empty;
                        when 8 =>
                            r_prdata(0) <= r_en;
                        when others => null;
                    end case;
                end if;

                -- ACCESS: escrita
                if s_wr = '1' then
                    if unsigned(paddr_i) = 0 then
                        -- Transmitir (TX): ignorada com a UART ocupada
                        if s_tx_busy = '0' then
                            tx_start_pulse  <= '1';
                            r_tx_data_latch <= pwdata_i(7 downto 0);
                        end if;

                    elsif unsigned(paddr_i) = 8 then
                        -- Registrador EN: habilitação
                        r_en <= pwdata_i(0);
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------------------------------------------

end architecture; -- rtl

------------------------------------------------------------------------------------------------------------------