------------------------------------------------------------------------------------------------------------------
--
-- File: muldiv_unit.vhd
--
--   ███╗   ███╗██╗   ██╗██╗     ██████╗ ██╗██╗   ██╗
--   ████╗ ████║██║   ██║██║     ██╔══██╗██║██║   ██║
--   ██╔████╔██║██║   ██║██║     ██║  ██║██║██║   ██║
--   ██║╚██╔╝██║██║   ██║██║     ██║  ██║██║╚██╗ ██╔╝
--   ██║ ╚═╝ ██║╚██████╔╝███████╗██████╔╝██║ ╚████╔╝
--   ╚═╝     ╚═╝ ╚═════╝ ╚══════╝╚═════╝ ╚═╝  ╚═══╝
--
-- Descrição : Unidade de multiplicação e divisão da extensão M (RV32M).
--
--             Executa MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM e REMU (opcode OP, funct7 = 0000001;
--             a operação vem do funct3). É uma unidade multiciclo com handshake start/done:
--
--               * start_i fica em '1' enquanto a FSM está no estado de execução da instrução; a unidade só
--                 aceita uma operação nova quando está ociosa;
--               * done_o sobe quando o resultado (result_o, registrado) está pronto e permanece em '1' até
--                 start_i cair. Assim o resultado não se perde se a CPU for congelada pelo debugger
--                 (soc_en_i = '0') no meio da operação.
--
--             Multiplicação: operandos estendidos para 33 bits (com ou sem sinal, conforme a instrução) e
--             produto de 66 bits com registradores antes e depois do multiplicador, que o Vivado absorve nos
--             DSP48 (AREG/BREG, MREG/PREG). Latência: 4 ciclos até done_o.
--
--             Divisão: algoritmo restaurador sobre os módulos dos operandos, um bit de quociente por ciclo,
--             com o sinal corrigido no fim. Latência: 34 ciclos até done_o. Os casos especiais seguem a
--             especificação (sem exceções):
--               * divisor zero: quociente = todos os bits em 1 (-1), resto = dividendo (1 ciclo);
--               * estouro (-2^31 / -1): quociente = -2^31, resto = 0 (sai naturalmente do algoritmo).
--
-- Autor     : [André Maiolini]
-- Data      : [28/12/2026]
--
-------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------------------------------------------
-- ENTIDADE
-------------------------------------------------------------------------------------------------------------------

entity muldiv_unit is
    port (
        Clk_i     : in  std_logic;
        Reset_i   : in  std_logic;                     -- Reset síncrono
        Start_i   : in  std_logic;                     -- '1' enquanto a FSM espera o resultado
        Funct3_i  : in  std_logic_vector(2 downto 0);  -- Operação (MUL=000 ... REMU=111)
        A_i       : in  std_logic_vector(31 downto 0); -- rs1
        B_i       : in  std_logic_vector(31 downto 0); -- rs2
        Result_o  : out std_logic_vector(31 downto 0); -- Resultado (registrado)
        Done_o    : out std_logic                      -- Resultado pronto (nível, até Start_i cair)
    );
end entity muldiv_unit;

-------------------------------------------------------------------------------------------------------------------
-- ARQUITETURA
-------------------------------------------------------------------------------------------------------------------

architecture rtl of muldiv_unit is

    type t_state is (S_IDLE, S_MUL_1, S_MUL_2, S_MUL_3, S_DIV, S_DIV_FIX, S_DONE);
    signal r_state : t_state := S_IDLE;

    -- Operação registrada no início (Funct3_i pode mudar depois, quando a FSM já está em outro estado)
    signal r_funct3 : std_logic_vector(2 downto 0) := (others => '0');

    -- Multiplicação: operandos de 33 bits e produto de 66 bits (registradores para inferência nos DSP48)
    signal r_mul_a  : signed(32 downto 0) := (others => '0');
    signal r_mul_b  : signed(32 downto 0) := (others => '0');
    signal r_mul_p  : signed(65 downto 0) := (others => '0');
    signal r_mul_p2 : signed(65 downto 0) := (others => '0');

    -- Divisão restauradora
    signal r_div_rem   : unsigned(32 downto 0) := (others => '0'); -- Resto parcial (33 bits)
    signal r_div_quo   : unsigned(31 downto 0) := (others => '0'); -- Dividendo que vira quociente
    signal r_div_den   : unsigned(31 downto 0) := (others => '0'); -- |divisor|
    signal r_div_cnt   : unsigned(5 downto 0)  := (others => '0'); -- Bits restantes
    signal r_neg_quo   : std_logic := '0';                         -- Inverter o sinal do quociente
    signal r_neg_rem   : std_logic := '0';                         -- Inverter o sinal do resto

    signal r_result : std_logic_vector(31 downto 0) := (others => '0');

    -- Módulo de um valor de 32 bits interpretado com ou sem sinal
    function magnitude(v : std_logic_vector(31 downto 0); is_signed : boolean) return unsigned is
    begin
        if is_signed and v(31) = '1' then
            return unsigned(-signed(v));               -- -(-2^31) = 2^31 em 32 bits sem sinal: correto
        else
            return unsigned(v);
        end if;
    end function;

begin

    Result_o <= r_result;
    Done_o   <= '1' when r_state = S_DONE else '0';

    process(Clk_i)
        variable v_signed  : boolean;
        variable v_shifted : unsigned(32 downto 0);
        variable v_diff    : unsigned(32 downto 0);
        variable v_product : signed(65 downto 0);
    begin
        if rising_edge(Clk_i) then
            if Reset_i = '1' then
                r_state  <= S_IDLE;
                r_result <= (others => '0');
            else
                case r_state is

                    -- Ocioso: captura operandos e operação ---------------------------------------------------
                    when S_IDLE =>
                        if Start_i = '1' then
                            r_funct3 <= Funct3_i;

                            if Funct3_i(2) = '0' then
                                -- MUL (000) e MULH (001): sinal x sinal; MULHSU (010): sinal x sem sinal;
                                -- MULHU (011): sem sinal x sem sinal
                                if Funct3_i = "011" then
                                    r_mul_a <= signed('0' & A_i);
                                else
                                    r_mul_a <= signed(A_i(31) & A_i);
                                end if;
                                if Funct3_i(1) = '1' then
                                    r_mul_b <= signed('0' & B_i);
                                else
                                    r_mul_b <= signed(B_i(31) & B_i);
                                end if;
                                r_state <= S_MUL_1;

                            else
                                -- DIV (100), DIVU (101), REM (110), REMU (111): funct3(0) = '1' é sem sinal
                                v_signed := Funct3_i(0) = '0';

                                if unsigned(B_i) = 0 then
                                    -- Divisão por zero: resultado definido pela especificação
                                    if Funct3_i(1) = '0' then
                                        r_result <= (others => '1');   -- DIV/DIVU: -1 (2^32 - 1)
                                    else
                                        r_result <= A_i;               -- REM/REMU: dividendo
                                    end if;
                                    r_state <= S_DONE;
                                else
                                    r_div_rem <= (others => '0');
                                    r_div_quo <= magnitude(A_i, v_signed);
                                    r_div_den <= magnitude(B_i, v_signed);
                                    r_div_cnt <= to_unsigned(32, r_div_cnt'length);
                                    if v_signed then
                                        r_neg_quo <= A_i(31) xor B_i(31);
                                        r_neg_rem <= A_i(31);
                                    else
                                        r_neg_quo <= '0';
                                        r_neg_rem <= '0';
                                    end if;
                                    r_state <= S_DIV;
                                end if;
                            end if;
                        end if;

                    -- Multiplicação: 3 estágios de registradores (DSP48: entrada -> M -> P) -----------------
                    when S_MUL_1 =>
                        r_mul_p <= r_mul_a * r_mul_b;
                        r_state <= S_MUL_2;

                    when S_MUL_2 =>
                        r_mul_p2 <= r_mul_p;
                        r_state  <= S_MUL_3;

                    when S_MUL_3 =>
                        v_product := r_mul_p2;
                        if r_funct3 = "000" then
                            r_result <= std_logic_vector(v_product(31 downto 0));   -- MUL: parte baixa
                        else
                            r_result <= std_logic_vector(v_product(63 downto 32));  -- MULH*: parte alta
                        end if;
                        r_state <= S_DONE;

                    -- Divisão restauradora: um bit do quociente por ciclo ------------------------------------
                    when S_DIV =>
                        v_shifted := r_div_rem(31 downto 0) & r_div_quo(31);
                        v_diff    := v_shifted - ('0' & r_div_den);
                        if v_diff(32) = '0' then                    -- Cabe: subtrai e o bit do quociente é 1
                            r_div_rem <= v_diff;
                            r_div_quo <= r_div_quo(30 downto 0) & '1';
                        else                                        -- Não cabe: restaura
                            r_div_rem <= v_shifted;
                            r_div_quo <= r_div_quo(30 downto 0) & '0';
                        end if;
                        r_div_cnt <= r_div_cnt - 1;
                        if r_div_cnt = 1 then
                            r_state <= S_DIV_FIX;
                        end if;

                    -- Correção de sinal e seleção quociente/resto -------------------------------------------
                    when S_DIV_FIX =>
                        if r_funct3(1) = '0' then                   -- DIV/DIVU: quociente
                            if r_neg_quo = '1' then
                                r_result <= std_logic_vector(-signed(r_div_quo));
                            else
                                r_result <= std_logic_vector(r_div_quo);
                            end if;
                        else                                        -- REM/REMU: resto
                            if r_neg_rem = '1' then
                                r_result <= std_logic_vector(-signed(r_div_rem(31 downto 0)));
                            else
                                r_result <= std_logic_vector(r_div_rem(31 downto 0));
                            end if;
                        end if;
                        r_state <= S_DONE;

                    -- Resultado pronto: espera a FSM liberar a unidade --------------------------------------
                    when S_DONE =>
                        if Start_i = '0' then
                            r_state <= S_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

end architecture rtl;
