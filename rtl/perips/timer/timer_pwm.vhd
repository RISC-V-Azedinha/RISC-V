------------------------------------------------------------------------------------------------------------------
--
-- File: timer_pwm.vhd
--
-- Descrição : Temporizador de uso geral com NUM_CH saídas PWM, subordinado APB (sem estados de espera).
--
--             Um contador de 32 bits, com pré-escala, conta de 0 a PERIOD e recomeça (modo periódico) ou para
--             (modo único). Cada canal compara o contador com o seu DUTY: a saída fica em 1 enquanto COUNT < DUTY
--             (DUTY = 0: sempre 0; DUTY > PERIOD: sempre 1), invertida pelo bit do canal em POL. PERIOD e DUTY são
--             duplicados: a escrita vai para uma cópia, que passa a valer no fim do período (ou na hora, com o
--             temporizador parado), de modo que mudar o ciclo de trabalho nunca gera um pulso cortado.
--
--             f_PWM = f_clk / ((PRESC + 1) (PERIOD + 1)); ciclo de trabalho = DUTY / (PERIOD + 1).
--
--             Registradores (offset):
--               0x00 CTRL   bit 0 EN: conta; bit 1 PMOD: as saídas vão também aos pinos do Pmod; bit 2 AUDIO: o
--                           canal 0 vai também à saída de áudio da placa; bit 3 ONESHOT: para (EN = 0) no fim do
--                           período
--               0x04 PRESC  o contador avança a cada PRESC + 1 ciclos (16 bits)
--               0x08 PERIOD último valor do contador (o período tem PERIOD + 1 passos)
--               0x0C COUNT  valor do contador; escrever o altera
--               0x10 STATUS bit 0 WRAP: o contador passou de PERIOD a 0; bit 4 + i CMP: o contador chegou ao DUTY do
--                           canal i; escrever 1 limpa
--               0x14 IE     os mesmos bits de STATUS: a interrupção fica ativa enquanto um bit habilitado valer 1
--               0x18 POL    bit i = 1: inverte a saída do canal i
--               0x20 + 4i   DUTY do canal i
--
-- Autor     : [André Maiolini]
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity timer_pwm is
    generic (
        NUM_CH : integer range 1 to 4 := 4
    );
    port (
        clk_i      : in  std_logic;
        rst_i      : in  std_logic;

        -- APB (subordinado)
        psel_i     : in  std_logic;
        penable_i  : in  std_logic;
        pwrite_i   : in  std_logic;
        paddr_i    : in  std_logic_vector(5 downto 0);
        pwdata_i   : in  std_logic_vector(31 downto 0);
        prdata_o   : out std_logic_vector(31 downto 0);
        pready_o   : out std_logic;
        pslverr_o  : out std_logic;

        pwm_o      : out std_logic_vector(NUM_CH - 1 downto 0);
        irq_o      : out std_logic;
        pmod_o     : out std_logic;                           -- Bit PMOD de CTRL
        audio_o    : out std_logic                            -- Bit AUDIO de CTRL
    );
end entity;

architecture rtl of timer_pwm is

    type u32_arr is array (0 to NUM_CH - 1) of unsigned(31 downto 0);

    signal r_en, r_pmod, r_audio, r_one : std_logic := '0';
    signal r_presc, r_pcnt : unsigned(15 downto 0) := (others => '0');
    signal r_period, r_period_nx : unsigned(31 downto 0) := (others => '0');
    signal r_count  : unsigned(31 downto 0) := (others => '0');
    signal r_duty, r_duty_nx : u32_arr := (others => (others => '0'));
    signal r_pol    : std_logic_vector(NUM_CH - 1 downto 0) := (others => '0');
    signal r_wrap   : std_logic := '0';
    signal r_cmp    : std_logic_vector(NUM_CH - 1 downto 0) := (others => '0');
    signal r_ie     : std_logic_vector(4 + NUM_CH - 1 downto 0) := (others => '0');
    signal r_prdata : std_logic_vector(31 downto 0) := (others => '0');

begin

    pready_o  <= '1';
    pslverr_o <= '0';
    prdata_o  <= r_prdata;
    pmod_o    <= r_pmod;
    audio_o   <= r_audio;

    process(clk_i)
        variable v_ch    : integer;
        variable v_load  : boolean;
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_en <= '0'; r_pmod <= '0'; r_audio <= '0'; r_one <= '0';
                r_presc <= (others => '0'); r_pcnt <= (others => '0');
                r_period <= (others => '0'); r_period_nx <= (others => '0');
                r_count <= (others => '0');
                r_duty <= (others => (others => '0')); r_duty_nx <= (others => (others => '0'));
                r_pol <= (others => '0'); r_wrap <= '0'; r_cmp <= (others => '0'); r_ie <= (others => '0');
                r_prdata <= (others => '0');
                pwm_o <= (others => '0');
                irq_o <= '0';
            else
                -- Contador ---------------------------------------------------------------------------------
                v_load := r_en = '0';                          -- Parado: as cópias valem na hora
                if r_en = '1' then
                    if r_pcnt >= r_presc then
                        r_pcnt <= (others => '0');
                        if r_count >= r_period then
                            r_count <= (others => '0');
                            r_wrap  <= '1';
                            v_load  := true;
                            if r_one = '1' then r_en <= '0'; end if;
                        else
                            r_count <= r_count + 1;
                        end if;
                        for i in 0 to NUM_CH - 1 loop
                            if r_count + 1 = r_duty(i) and r_count < r_period then r_cmp(i) <= '1'; end if;
                        end loop;
                    else
                        r_pcnt <= r_pcnt + 1;
                    end if;
                end if;
                if v_load then
                    r_period <= r_period_nx;
                    r_duty   <= r_duty_nx;
                end if;

                -- Saídas registradas
                for i in 0 to NUM_CH - 1 loop
                    if r_count < r_duty(i) then
                        pwm_o(i) <= not r_pol(i);
                    else
                        pwm_o(i) <= r_pol(i);
                    end if;
                end loop;

                -- APB ----------------------------------------------------------------------------------------
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= (others => '0');
                    case to_integer(unsigned(paddr_i(5 downto 2))) is
                        when 0 => r_prdata(3 downto 0) <= r_one & r_audio & r_pmod & r_en;
                        when 1 => r_prdata(15 downto 0) <= std_logic_vector(r_presc);
                        when 2 => r_prdata <= std_logic_vector(r_period_nx);
                        when 3 => r_prdata <= std_logic_vector(r_count);
                        when 4 => r_prdata(0) <= r_wrap; r_prdata(4 + NUM_CH - 1 downto 4) <= r_cmp;
                        when 5 => r_prdata(4 + NUM_CH - 1 downto 0) <= r_ie;
                        when 6 => r_prdata(NUM_CH - 1 downto 0) <= r_pol;
                        when 8 to 11 =>
                            v_ch := to_integer(unsigned(paddr_i(3 downto 2)));
                            if v_ch < NUM_CH then r_prdata <= std_logic_vector(r_duty_nx(v_ch)); end if;
                        when others => null;
                    end case;
                end if;

                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' then
                    case to_integer(unsigned(paddr_i(5 downto 2))) is
                        when 0 =>
                            r_en <= pwdata_i(0); r_pmod <= pwdata_i(1); r_audio <= pwdata_i(2); r_one <= pwdata_i(3);
                            if pwdata_i(0) = '1' and r_en = '0' then r_pcnt <= (others => '0'); end if;
                        when 1 => r_presc <= unsigned(pwdata_i(15 downto 0));
                        when 2 => r_period_nx <= unsigned(pwdata_i);
                        when 3 => r_count <= unsigned(pwdata_i);
                        when 4 =>
                            if pwdata_i(0) = '1' then r_wrap <= '0'; end if;
                            for i in 0 to NUM_CH - 1 loop
                                if pwdata_i(4 + i) = '1' then r_cmp(i) <= '0'; end if;
                            end loop;
                        when 5 => r_ie <= pwdata_i(4 + NUM_CH - 1 downto 0);
                        when 6 => r_pol <= pwdata_i(NUM_CH - 1 downto 0);
                        when 8 to 11 =>
                            v_ch := to_integer(unsigned(paddr_i(3 downto 2)));
                            if v_ch < NUM_CH then r_duty_nx(v_ch) <= unsigned(pwdata_i); end if;
                        when others => null;
                    end case;
                end if;

                irq_o <= '1' when (r_ie(0) and r_wrap) = '1' or (r_ie(4 + NUM_CH - 1 downto 4) and r_cmp) /= (r_cmp'range => '0')
                         else '0';
            end if;
        end if;
    end process;

end architecture; -- rtl

------------------------------------------------------------------------------------------------------------------
