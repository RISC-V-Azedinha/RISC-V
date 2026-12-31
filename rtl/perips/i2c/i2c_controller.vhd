------------------------------------------------------------------------------------------------------------------
--
-- File: i2c_controller.vhd
--
-- Descrição : Controlador I²C mestre de uso geral, subordinado APB (sem estados de espera).
--
--             O software monta cada transação com comandos de um byte, no modelo dos controladores I²C mais
--             comuns: START (ou START repetido), WRITE ou READ de um byte com o bit de reconhecimento, e STOP,
--             combinados numa só escrita em CMD (ex.: START + WRITE do endereço; READ + NACK + STOP no último
--             byte). As linhas são de dreno aberto: o controlador só puxa para 0 ou solta, e quem as leva a 1 é o
--             pull-up. O escravo pode segurar o SCL em 0 (clock stretching), e o controlador espera. Perder a
--             arbitragem (outro mestre puxa o SDA enquanto ele o solta) aborta o comando.
--
--             Registradores (offset):
--               0x00 DATA   escrita: byte a enviar no próximo WRITE; leitura: último byte recebido num READ
--               0x04 CTRL   bit 0 EN: liga o controlador (desligado, as linhas ficam soltas)
--                           bit 1 PMOD: usa também as linhas do Pmod (quem instancia decide quais)
--               0x08 DIV    quarto do período do SCL em ciclos, menos 1: f_SCL = f_clk / (4 (DIV + 1) + 4); os 4
--                           ciclos a mais são o tempo de ver o SCL subir pelo sincronizador, a mesma espera do clock
--                           stretching (após o reset: 99,6 kHz)
--               0x0C CMD    (escrita; ignorada com BUSY) bit 0 START, bit 1 STOP, bit 2 WRITE, bit 3 READ,
--                           bit 4 NACK (no READ: responde NACK, para o último byte), executados nessa ordem:
--                           START, WRITE ou READ, STOP
--               0x10 STATUS bit 0 BUSY, bit 1 NACK (o escravo não reconheceu o último WRITE), bit 2 ARB (arbitragem
--                           perdida), bit 3 BUS (barramento ocupado: entre um START e um STOP), bit 4 DONE (um
--                           comando terminou), bit 5 SCL e bit 6 SDA (nível das linhas); escrever 1 limpa ARB e DONE
--               0x14 IE     bit 0 DONE, bit 1 ERRO (NACK ou arbitragem perdida, ao fim do comando)
--
-- Autor     : [André Maiolini]
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity i2c_controller is
    generic (
        CLK_FREQ : integer := 100_000_000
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

        -- Linhas (dreno aberto): *_low_o = 1 puxa a linha para 0; *_i é o nível do pino
        scl_low_o  : out std_logic;
        sda_low_o  : out std_logic;
        scl_i      : in  std_logic;
        sda_i      : in  std_logic;

        irq_o      : out std_logic;
        pmod_o     : out std_logic                            -- Bit PMOD de CTRL
    );
end entity;

architecture rtl of i2c_controller is

    constant DIV_RESET : integer := CLK_FREQ / (4 * 100_000) - 1;

    type state_t is (S_IDLE, S_START, S_BIT, S_STOP);
    signal r_state  : state_t := S_IDLE;
    signal r_phase  : integer range 0 to 3 := 0;
    signal r_qcnt   : unsigned(15 downto 0) := (others => '0');

    signal r_en, r_pmod : std_logic := '0';
    signal r_div    : unsigned(15 downto 0) := to_unsigned(DIV_RESET, 16);
    signal r_ie     : std_logic_vector(1 downto 0) := (others => '0');
    signal r_txd    : std_logic_vector(7 downto 0) := (others => '0');
    signal r_rxd    : std_logic_vector(7 downto 0) := (others => '0');

    -- Comando pendente
    signal r_c_start, r_c_stop, r_c_write, r_c_read, r_c_nack : std_logic := '0';

    signal r_sh     : std_logic_vector(7 downto 0) := (others => '0');
    signal r_bit    : integer range 0 to 8 := 0;
    signal r_reading: std_logic := '0';

    signal r_scl_low, r_sda_low : std_logic := '0';
    signal r_scl_s, r_sda_s : std_logic_vector(1 downto 0) := "11";   -- Sincronizadores de 2 flip-flops
    signal r_sda_ant : std_logic := '1';

    signal r_busy, r_nack, r_arb, r_bus, r_done : std_logic := '0';
    signal r_prdata : std_logic_vector(31 downto 0) := (others => '0');

    signal scl, sda : std_logic;

begin

    scl <= r_scl_s(1);
    sda <= r_sda_s(1);

    scl_low_o <= r_scl_low and r_en;
    sda_low_o <= r_sda_low and r_en;
    pmod_o    <= r_pmod and r_en;
    pready_o  <= '1';
    pslverr_o <= '0';
    prdata_o  <= r_prdata;

    process(clk_i)
        variable v_tick : boolean;

    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_state <= S_IDLE; r_phase <= 0; r_qcnt <= (others => '0');
                r_en <= '0'; r_pmod <= '0'; r_div <= to_unsigned(DIV_RESET, 16); r_ie <= (others => '0');
                r_txd <= (others => '0'); r_rxd <= (others => '0');
                r_c_start <= '0'; r_c_stop <= '0'; r_c_write <= '0'; r_c_read <= '0'; r_c_nack <= '0';
                r_sh <= (others => '0'); r_bit <= 0; r_reading <= '0';
                r_scl_low <= '0'; r_sda_low <= '0';
                r_scl_s <= "11"; r_sda_s <= "11"; r_sda_ant <= '1';
                r_busy <= '0'; r_nack <= '0'; r_arb <= '0'; r_bus <= '0'; r_done <= '0';
                r_prdata <= (others => '0');
                irq_o <= '0';
            else
                r_scl_s <= r_scl_s(0) & scl_i;
                r_sda_s <= r_sda_s(0) & sda_i;
                r_sda_ant <= sda;

                -- Ocupação do barramento vista nas linhas (outro mestre): START = SDA cai com SCL em 1; STOP = sobe
                if scl = '1' and r_sda_ant = '1' and sda = '0' then r_bus <= '1'; end if;
                if scl = '1' and r_sda_ant = '0' and sda = '1' then r_bus <= '0'; end if;

                -- Quarto de período: nas fases com o SCL solto, só conta depois que ele sobe (clock stretching)
                v_tick := false;
                if r_state /= S_IDLE then
                    if r_scl_low = '0' and scl = '0' then
                        r_qcnt <= (others => '0');
                    elsif r_qcnt >= r_div then
                        r_qcnt <= (others => '0');
                        v_tick := true;
                    else
                        r_qcnt <= r_qcnt + 1;
                    end if;
                end if;

                case r_state is
                    when S_IDLE =>
                        r_qcnt <= (others => '0');
                        if r_busy = '1' then
                            r_phase <= 0;
                            if r_c_start = '1' then
                                r_c_start <= '0';
                                r_state   <= S_START;
                            elsif r_c_write = '1' or r_c_read = '1' then
                                r_reading <= r_c_read;
                                r_sh      <= r_txd when r_c_write = '1' else x"FF";
                                r_c_write <= '0';
                                r_c_read  <= '0';
                                r_bit     <= 0;
                                r_state   <= S_BIT;
                            elsif r_c_stop = '1' then
                                r_c_stop <= '0';
                                r_state  <= S_STOP;
                            else
                                r_busy <= '0';
                                r_done <= '1';
                            end if;
                        end if;

                    -- START (também o repetido): solta o SDA, solta o SCL, puxa o SDA, puxa o SCL
                    when S_START =>
                        case r_phase is
                            when 0 => r_sda_low <= '0';
                            when 1 => r_scl_low <= '0';
                            when 2 => r_sda_low <= '1';
                            when others => r_scl_low <= '1';
                        end case;
                        if v_tick then
                            if r_phase = 1 and sda = '0' then             -- Outro mestre segura o SDA
                                r_arb <= '1'; r_state <= S_IDLE; r_busy <= '0'; r_done <= '1';
                                r_scl_low <= '0'; r_sda_low <= '0';
                                r_c_write <= '0'; r_c_read <= '0'; r_c_stop <= '0';
                            elsif r_phase = 3 then
                                r_bus <= '1'; r_state <= S_IDLE;
                            else
                                r_phase <= r_phase + 1;
                            end if;
                        end if;

                    -- Um bit (8 de dado e o de reconhecimento): dado com o SCL em 0, SCL solto, amostra, SCL em 0
                    when S_BIT =>
                        case r_phase is
                            when 0 =>
                                r_scl_low <= '1';
                                if r_bit < 8 then
                                    r_sda_low <= not r_sh(7);
                                elsif r_reading = '1' then
                                    r_sda_low <= not r_c_nack;               -- ACK = SDA em 0
                                else
                                    r_sda_low <= '0';                        -- Solta para o escravo responder
                                end if;
                            when 1 => r_scl_low <= '0';
                            when 2 => null;
                            when others => r_scl_low <= '1';
                        end case;
                        if v_tick then
                            if r_phase = 2 then
                                if r_bit < 8 then
                                    r_sh <= r_sh(6 downto 0) & sda;
                                    if r_reading = '0' and r_sh(7) = '1' and sda = '0' then
                                        r_arb <= '1'; r_state <= S_IDLE; r_busy <= '0'; r_done <= '1';
                                        r_scl_low <= '0'; r_sda_low <= '0';
                                        r_c_stop <= '0';
                                    end if;
                                elsif r_reading = '0' then
                                    r_nack <= sda;
                                end if;
                                r_phase <= 3;
                            elsif r_phase = 3 then
                                r_phase <= 0;
                                if r_bit = 8 then
                                    if r_reading = '1' then r_rxd <= r_sh; end if;
                                    r_sda_low <= '0';
                                    r_c_nack  <= '0';
                                    r_state   <= S_IDLE;
                                else
                                    r_bit <= r_bit + 1;
                                end if;
                            else
                                r_phase <= r_phase + 1;
                            end if;
                        end if;

                    -- STOP: SCL e SDA em 0, solta o SCL, solta o SDA, espera o tempo livre do barramento
                    when S_STOP =>
                        case r_phase is
                            when 0 => r_scl_low <= '1'; r_sda_low <= '1';
                            when 1 => r_scl_low <= '0';
                            when 2 => r_sda_low <= '0';
                            when others => null;
                        end case;
                        if v_tick then
                            if r_phase = 3 then
                                r_bus <= '0'; r_state <= S_IDLE;
                            else
                                r_phase <= r_phase + 1;
                            end if;
                        end if;
                end case;

                -- APB ----------------------------------------------------------------------------------------
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= (others => '0');
                    case paddr_i(4 downto 2) is
                        when "000" => r_prdata(7 downto 0) <= r_rxd;
                        when "001" => r_prdata(1 downto 0) <= r_pmod & r_en;
                        when "010" => r_prdata(15 downto 0) <= std_logic_vector(r_div);
                        when "100" => r_prdata(6 downto 0) <= sda & scl & r_done & r_bus & r_arb & r_nack & r_busy;
                        when "101" => r_prdata(1 downto 0) <= r_ie;
                        when others => null;
                    end case;
                end if;

                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' then
                    case paddr_i(4 downto 2) is
                        when "000" => r_txd <= pwdata_i(7 downto 0);
                        when "001" => r_en <= pwdata_i(0); r_pmod <= pwdata_i(1);
                        when "010" => r_div <= unsigned(pwdata_i(15 downto 0));
                        when "011" =>
                            if r_busy = '0' and r_en = '1' and pwdata_i(3 downto 0) /= "0000" then
                                r_c_start <= pwdata_i(0); r_c_stop <= pwdata_i(1);
                                r_c_write <= pwdata_i(2); r_c_read <= pwdata_i(3) and not pwdata_i(2);
                                r_c_nack  <= pwdata_i(4);
                                if pwdata_i(2) = '1' then r_nack <= '0'; end if;
                                r_busy <= '1';
                                r_done <= '0';
                            end if;
                        when "100" =>
                            if pwdata_i(2) = '1' then r_arb  <= '0'; end if;
                            if pwdata_i(4) = '1' then r_done <= '0'; end if;
                        when "101" => r_ie <= pwdata_i(1 downto 0);
                        when others => null;
                    end case;
                end if;

                irq_o <= (r_ie(0) and r_done) or (r_ie(1) and r_done and (r_nack or r_arb));
            end if;
        end if;
    end process;

end architecture; -- rtl

------------------------------------------------------------------------------------------------------------------
