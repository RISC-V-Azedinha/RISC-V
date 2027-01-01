------------------------------------------------------------------------------------------------------------------
--
-- File: spi_controller.vhd
--
-- Descrição : Controlador SPI mestre de uso geral, subordinado APB.
--
--             Modos 0 a 3 (CPOL e CPHA), ordem dos bits configurável, divisor de relógio, NUM_CS chip selects
--             controlados pelo software, FIFOs de transmissão e de recepção e interrupção. O registrador DATA
--             aceita o DMA nos modos de destino fixo (enviar um bloco) e de origem fixa (receber um bloco): uma
--             escrita com a FIFO de transmissão cheia, ou uma leitura com a de recepção vazia e bytes ainda a
--             caminho, espera com PREADY em 0 até haver espaço ou dado. Cada palavra do DMA leva um byte.
--
--             Registradores (offset):
--               0x00 DATA   escrita: põe o byte (bits 7:0) na FIFO de transmissão
--                           leitura: tira um byte da FIFO de recepção; bit 8 = 1 se havia byte (VALID)
--               0x04 CTRL   bit 0 EN: liga o controlador (desligado, nada é transmitido e os pinos ficam em repouso)
--                           bit 1 CPOL: nível do SCK em repouso
--                           bit 2 CPHA: 0 = amostra na primeira borda do bit; 1 = na segunda
--                           bit 3 LSB: 1 = bit menos significativo primeiro
--                           bit 4 RXOFF: não guarda os bytes recebidos (só transmissão, ex.: uma tela)
--                           bit 5 PMOD: usa também os pinos do Pmod (quem instancia decide quais)
--                           bit 8 FLUSH (só escrita): esvazia as duas FIFOs e zera COUNT
--               0x08 DIV    meio período do SCK em ciclos, menos 1: f_SCK = f_clk / (2 (DIV + 1)); mínimo 1,
--                           porque o MISO passa por um registrador antes de ser amostrado (após o reset: 1 MHz)
--               0x0C CS     bit i = 1: chip select i ativo (pino em nível baixo)
--               0x10 STATUS bit 0 BUSY (há byte transmitindo, na FIFO ou em COUNT), bit 1 TX_FULL, bit 2 TX_EMPTY,
--                           bit 3 RX_VALID, bit 4 RX_FULL, bit 5 RX_OVF (byte perdido com a FIFO cheia; escrever 1
--                           limpa), bits 12:8 ocupação da FIFO de transmissão, bits 20:16 da de recepção
--               0x14 IE     bit 0 DONE (nada a transmitir), bit 1 TX_HALF (transmissão até a metade),
--                           bit 2 RX_HALF (recepção da metade para cima); a interrupção fica ativa enquanto uma
--                           condição habilitada valer
--               0x18 COUNT  escrita: número de bytes de enchimento (0xFF) a enviar quando a FIFO de transmissão
--                           esvazia, para só receber (ex.: o DMA lendo um bloco); leitura: quantos faltam
--
-- Autor     : [André Maiolini]
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spi_controller is
    generic (
        CLK_FREQ   : integer := 100_000_000;
        NUM_CS     : integer range 1 to 4 := 4;
        FIFO_DEPTH : integer := 16                            -- Potência de 2, até 16
    );
    port (
        clk_i      : in  std_logic;
        rst_i      : in  std_logic;

        -- APB (subordinado)
        psel_i     : in  std_logic;
        penable_i  : in  std_logic;
        pwrite_i   : in  std_logic;
        paddr_i    : in  std_logic_vector(4 downto 0);
        pwdata_i   : in  std_logic_vector(31 downto 0);
        prdata_o   : out std_logic_vector(31 downto 0);
        pready_o   : out std_logic;
        pslverr_o  : out std_logic;

        -- Barramento SPI
        sck_o      : out std_logic;
        mosi_o     : out std_logic;
        miso_i     : in  std_logic;
        cs_n_o     : out std_logic_vector(NUM_CS - 1 downto 0);

        irq_o      : out std_logic;
        pmod_o     : out std_logic                            -- Bit PMOD de CTRL
    );
end entity;

architecture rtl of spi_controller is

    constant DIV_RESET : integer := CLK_FREQ / (2 * 1_000_000) - 1;
    function clog2(n : integer) return integer is
        variable r : integer := 0;
    begin
        while 2 ** r < n loop r := r + 1; end loop;
        return r;
    end function;
    constant AW        : integer := clog2(FIFO_DEPTH);         -- Bits do endereço da FIFO
    constant LVL_BITS  : integer := AW + 1;                    -- Ocupação de 0 a FIFO_DEPTH

    type fifo_t is array (0 to FIFO_DEPTH - 1) of std_logic_vector(7 downto 0);
    signal tx_mem, rx_mem : fifo_t;
    signal tx_rd, tx_wr, rx_rd, rx_wr : unsigned(LVL_BITS - 1 downto 0) := (others => '0');
    signal tx_lvl, rx_lvl : unsigned(LVL_BITS - 1 downto 0);
    signal tx_empty, tx_full, rx_empty, rx_full : std_logic;

    -- Configuração
    signal r_en, r_cpol, r_cpha, r_lsb, r_rxoff, r_pmod : std_logic := '0';
    signal r_div    : unsigned(15 downto 0) := to_unsigned(DIV_RESET, 16);
    signal r_cs     : std_logic_vector(NUM_CS - 1 downto 0) := (others => '0');
    signal r_ie     : std_logic_vector(2 downto 0) := (others => '0');
    signal r_count  : unsigned(15 downto 0) := (others => '0');
    signal r_ovf    : std_logic := '0';

    -- Máquina do byte
    signal r_act    : std_logic := '0';                        -- Byte em curso
    signal r_lead   : std_logic := '0';                        -- 0: a próxima borda é a primeira do bit
    signal r_hcnt   : unsigned(15 downto 0) := (others => '0');
    signal r_bit    : integer range 0 to 7 := 0;
    signal r_sh     : std_logic_vector(7 downto 0) := (others => '1');
    signal r_rx     : std_logic_vector(7 downto 0) := (others => '0');
    signal r_sck    : std_logic := '0';
    signal r_mosi   : std_logic := '1';
    signal r_miso   : std_logic := '1';

    signal busy     : std_logic;
    signal r_prdata : std_logic_vector(31 downto 0) := (others => '0');
    signal s_wait   : std_logic;
    signal s_data_rd, s_data_wr : std_logic;

    function to_sl(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;

    function rev(v : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(7 downto 0);
    begin
        for i in 0 to 7 loop r(i) := v(7 - i); end loop;
        return r;
    end function;

begin

    tx_lvl   <= tx_wr - tx_rd;
    rx_lvl   <= rx_wr - rx_rd;
    tx_empty <= '1' when tx_lvl = 0 else '0';
    tx_full  <= '1' when tx_lvl = FIFO_DEPTH else '0';
    rx_empty <= '1' when rx_lvl = 0 else '0';
    rx_full  <= '1' when rx_lvl = FIFO_DEPTH else '0';
    busy     <= '1' when r_act = '1' or tx_empty = '0' or r_count /= 0 else '0';

    -- Estados de espera do DATA: só com o controlador ligado (desligado, nada andaria e o barramento travaria)
    s_data_rd <= '1' when psel_i = '1' and penable_i = '1' and pwrite_i = '0' and paddr_i(4 downto 2) = "000" else '0';
    s_data_wr <= '1' when psel_i = '1' and penable_i = '1' and pwrite_i = '1' and paddr_i(4 downto 2) = "000" else '0';
    s_wait    <= '1' when r_en = '1' and ((s_data_wr = '1' and tx_full = '1') or
                                         (s_data_rd = '1' and rx_empty = '1' and busy = '1' and r_rxoff = '0')) else '0';

    pready_o  <= not s_wait;
    pslverr_o <= '0';
    -- DATA sai direto da cabeça da FIFO (a leitura pode ter esperado); os demais, do registro feito na preparação
    prdata_o  <= (31 downto 9 => '0') & '1' & rx_mem(to_integer(rx_rd(AW - 1 downto 0)))
                     when paddr_i(4 downto 2) = "000" and rx_empty = '0' else
                 (others => '0') when paddr_i(4 downto 2) = "000" else r_prdata;

    sck_o  <= r_sck when r_en = '1' else r_cpol;
    mosi_o <= r_mosi;
    cs_n_o <= not r_cs when r_en = '1' else (others => '1');
    pmod_o <= r_pmod and r_en;

    process(clk_i)
        variable v_tx_pop, v_rx_push : boolean;
        variable v_byte              : std_logic_vector(7 downto 0);
        variable v_rx                : std_logic_vector(7 downto 0);
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                tx_rd <= (others => '0'); tx_wr <= (others => '0');
                rx_rd <= (others => '0'); rx_wr <= (others => '0');
                r_en <= '0'; r_cpol <= '0'; r_cpha <= '0'; r_lsb <= '0'; r_rxoff <= '0'; r_pmod <= '0';
                r_div <= to_unsigned(DIV_RESET, 16);
                r_cs <= (others => '0'); r_ie <= (others => '0'); r_count <= (others => '0'); r_ovf <= '0';
                r_act <= '0'; r_lead <= '0'; r_hcnt <= (others => '0'); r_bit <= 0;
                r_sh <= (others => '1'); r_rx <= (others => '0');
                r_sck <= '0'; r_mosi <= '1'; r_miso <= '1';
                r_prdata <= (others => '0');
                irq_o <= '0';
            else
                r_miso    <= miso_i;                           -- Síncrono ao SCK: um registrador (no IOB) basta
                v_tx_pop  := false;
                v_rx_push := false;

                -- Byte em curso ------------------------------------------------------------------------------
                if r_act = '0' then
                    r_sck <= r_cpol;
                    if r_en = '1' and (tx_empty = '0' or r_count /= 0) then
                        if tx_empty = '0' then
                            v_byte   := tx_mem(to_integer(tx_rd(AW - 1 downto 0)));
                            v_tx_pop := true;
                        else
                            v_byte  := x"FF";
                            r_count <= r_count - 1;
                        end if;
                        if r_lsb = '1' then v_byte := rev(v_byte); end if;
                        if r_cpha = '0' then                   -- CPHA 0: o primeiro bit já sai antes da 1ª borda
                            r_mosi <= v_byte(7);
                            r_sh   <= v_byte(6 downto 0) & '1';
                        else
                            r_sh   <= v_byte;
                        end if;
                        r_act  <= '1';
                        r_lead <= '0';
                        r_bit  <= 0;
                        r_hcnt <= (others => '0');
                    end if;
                elsif r_hcnt >= r_div and r_hcnt >= 1 then
                    r_hcnt <= (others => '0');
                    r_sck  <= not r_sck;
                    r_lead <= not r_lead;
                    if r_lead = '0' then                       -- Primeira borda do bit
                        if r_cpha = '0' then
                            r_rx <= r_rx(6 downto 0) & r_miso;
                        else
                            r_mosi <= r_sh(7);
                            r_sh   <= r_sh(6 downto 0) & '1';
                        end if;
                    else                                       -- Segunda borda: fim do bit
                        v_rx := r_rx;
                        if r_cpha = '1' then
                            v_rx := r_rx(6 downto 0) & r_miso;
                            r_rx <= v_rx;
                        elsif r_bit /= 7 then
                            r_mosi <= r_sh(7);
                            r_sh   <= r_sh(6 downto 0) & '1';
                        end if;
                        if r_bit = 7 then
                            r_act <= '0';
                            if r_rxoff = '0' then
                                if rx_full = '1' then
                                    r_ovf <= '1';
                                else
                                    if r_lsb = '1' then v_rx := rev(v_rx); end if;
                                    rx_mem(to_integer(rx_wr(AW - 1 downto 0))) <= v_rx;
                                    v_rx_push := true;
                                end if;
                            end if;
                        else
                            r_bit <= r_bit + 1;
                        end if;
                    end if;
                else
                    r_hcnt <= r_hcnt + 1;
                end if;

                if v_tx_pop then tx_rd <= tx_rd + 1; end if;
                if v_rx_push then rx_wr <= rx_wr + 1; end if;

                -- APB ----------------------------------------------------------------------------------------
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= (others => '0');
                    case paddr_i(4 downto 2) is
                        when "001" => r_prdata(5 downto 0) <= r_pmod & r_rxoff & r_lsb & r_cpha & r_cpol & r_en;
                        when "010" => r_prdata(15 downto 0) <= std_logic_vector(r_div);
                        when "011" => r_prdata(NUM_CS - 1 downto 0) <= r_cs;
                        when "100" =>
                            r_prdata(5 downto 0) <= r_ovf & rx_full & (not rx_empty) & tx_empty & tx_full & busy;
                            r_prdata(8 + LVL_BITS - 1 downto 8)   <= std_logic_vector(tx_lvl);
                            r_prdata(16 + LVL_BITS - 1 downto 16) <= std_logic_vector(rx_lvl);
                        when "101" => r_prdata(2 downto 0) <= r_ie;
                        when "110" => r_prdata(15 downto 0) <= std_logic_vector(r_count);
                        when others => null;
                    end case;
                end if;

                if s_data_rd = '1' and s_wait = '0' and rx_empty = '0' then
                    rx_rd <= rx_rd + 1;
                end if;

                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' and s_wait = '0' then
                    case paddr_i(4 downto 2) is
                        when "000" =>
                            if tx_full = '0' then
                                tx_mem(to_integer(tx_wr(AW - 1 downto 0))) <= pwdata_i(7 downto 0);
                                tx_wr <= tx_wr + 1;
                            end if;
                        when "001" =>
                            r_en <= pwdata_i(0); r_cpol <= pwdata_i(1); r_cpha <= pwdata_i(2);
                            r_lsb <= pwdata_i(3); r_rxoff <= pwdata_i(4); r_pmod <= pwdata_i(5);
                            if pwdata_i(8) = '1' then
                                tx_rd <= tx_wr; rx_rd <= rx_wr; r_count <= (others => '0');
                            end if;
                        when "010" => r_div <= unsigned(pwdata_i(15 downto 0));
                        when "011" => r_cs  <= pwdata_i(NUM_CS - 1 downto 0);
                        when "100" => if pwdata_i(5) = '1' then r_ovf <= '0'; end if;
                        when "101" => r_ie  <= pwdata_i(2 downto 0);
                        when "110" => r_count <= unsigned(pwdata_i(15 downto 0));
                        when others => null;
                    end case;
                end if;

                -- Interrupção (nível) ------------------------------------------------------------------------
                irq_o <= (r_ie(0) and not busy) or
                         (r_ie(1) and to_sl(tx_lvl <= FIFO_DEPTH / 2)) or
                         (r_ie(2) and to_sl(rx_lvl >= FIFO_DEPTH / 2));
            end if;
        end if;
    end process;

end architecture; -- rtl

------------------------------------------------------------------------------------------------------------------
