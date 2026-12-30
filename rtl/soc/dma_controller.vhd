------------------------------------------------------------------------------------------------------------------
--
-- File: dma_controller.vhd
--
-- ██████╗ ███╗   ███╗ █████╗ 
-- ██╔══██╗████╗ ████║██╔══██╗
-- ██║  ██║██╔████╔██║███████║
-- ██║  ██║██║╚██╔╝██║██╔══██║
-- ██████╔╝██║ ╚═╝ ██║██║  ██║
-- ╚═════╝ ╚═╝     ╚═╝╚═╝  ╚═╝
--                            
-- Descrição : Controlador de DMA 1D (memória → memória e memória → periférico), gerenciador AXI4-Lite.
--
--             Dois motores independentes, cada um com até G_MAX_PEND transações pendentes (sem rajadas):
--               - leitura (AR/R): lê da origem e enche uma FIFO de 32 palavras;
--               - escrita (AW/W/B): esvazia a FIFO no destino.
--             Com transações pendentes, a latência dos register slices do crossbar fica escondida e a vazão
--             chega perto de uma palavra por ciclo.
--
--             A leitura só emite um endereço se houver lugar reservado na FIFO para o dado (r_space conta as
--             posições livres menos as leituras em andamento), então o R é sempre aceito (RREADY = 1).
--
--             Registradores de configuração (subordinado APB sem estados de espera):
--               0x0 SRC   endereço de origem
--               0x4 DST   endereço de destino
--               0x8 LEN   número de palavras; lido, dá as palavras que faltam escrever
--               0xC CTRL  escrita: bit 0 inicia, bit 1 destino fixo, bit 2 origem fixa
--                         leitura: bit 0 ocupado, bits 1 e 2 como escritos, bit 3 erro
--
--             Erro: um RRESP ou BRESP de erro (DECERR ou SLVERR) para a transferência: nenhum endereço novo é
--             emitido, as transações pendentes terminam, e o DMA acende o bit de erro e gera a interrupção de
--             fim. O bit de erro se apaga no próximo início.
--
--             soc_en_i = 0 (CPU congelada pelo depurador): nenhum endereço novo é emitido.
--
-- Autor     : André Maiolini
--
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.bus_pkg.all;

entity dma_controller is
    generic (
        G_MAX_PEND : positive := 8      -- Cobre a ida e volta pelo crossbar (~7 ciclos com os slices)
    );
    port (
        clk_i       : in  std_logic;
        rst_i       : in  std_logic;
        soc_en_i    : in  std_logic;

        -- Configuração: APB (subordinado, sem estados de espera)
        psel_i      : in  std_logic;
        penable_i   : in  std_logic;
        pwrite_i    : in  std_logic;
        paddr_i     : in  std_logic_vector(3 downto 0);
        pwdata_i    : in  std_logic_vector(31 downto 0);
        prdata_o    : out std_logic_vector(31 downto 0);
        pready_o    : out std_logic;
        pslverr_o   : out std_logic;

        -- Gerenciador AXI4-Lite de leitura (só AR e R) e de escrita (só AW, W e B)
        m_rd_o      : out axil_req_t;
        m_rd_i      : in  axil_rsp_t;
        m_wr_o      : out axil_req_t;
        m_wr_i      : in  axil_rsp_t;

        irq_done_o  : out std_logic
    );
end entity;

architecture rtl of dma_controller is

    subtype pend_t is integer range 0 to G_MAX_PEND;

    -- Configuração
    signal r_src_addr       : unsigned(31 downto 0) := (others => '0');
    signal r_dst_addr       : unsigned(31 downto 0) := (others => '0');
    signal r_ctrl_fixed_dst : std_logic := '0';
    signal r_ctrl_fixed_src : std_logic := '0';
    signal r_busy           : std_logic := '0';
    signal r_err            : std_logic := '0';
    signal r_prdata         : std_logic_vector(31 downto 0) := (others => '0');
    signal s_rdata          : std_logic_vector(31 downto 0);

    -- Contadores: leituras e escritas a emitir, escritas a confirmar (LEN lido) e pendentes
    signal r_rd_left    : unsigned(31 downto 0) := (others => '0');
    signal r_rd_left_nz : std_logic := '0';                    -- r_rd_left /= 0, pré-calculado
    signal r_wr_left    : unsigned(31 downto 0) := (others => '0');
    signal r_wr_left_nz : std_logic := '0';
    signal r_wr_count   : unsigned(31 downto 0) := (others => '0');
    signal r_rd_out     : pend_t := 0;
    signal r_wr_out     : pend_t := 0;

    -- FIFO (memória distribuída, leitura assíncrona)
    type fifo_t is array (0 to 31) of std_logic_vector(31 downto 0);
    signal r_fifo       : fifo_t;
    signal r_fifo_wr    : unsigned(4 downto 0) := (others => '0');
    signal r_fifo_rd    : unsigned(4 downto 0) := (others => '0');
    signal r_fifo_count : unsigned(5 downto 0) := (others => '0');
    signal r_space      : unsigned(5 downto 0) := to_unsigned(32, 6);   -- Livres e não reservadas

    -- Estágio de entrada do dado lido (corta o caminho R → FIFO)
    signal r_in_valid : std_logic := '0';
    signal r_in_data  : std_logic_vector(31 downto 0) := (others => '0');

    -- Canais de escrita registrados
    signal r_awvalid : std_logic := '0';
    signal r_awaddr  : std_logic_vector(31 downto 0) := (others => '0');
    signal r_wvalid  : std_logic := '0';
    signal r_wdata   : std_logic_vector(31 downto 0) := (others => '0');

    signal s_arvalid : std_logic;
    signal s_ar_hs   : std_logic;
    signal s_r_hs    : std_logic;
    signal s_b_hs    : std_logic;

begin

    pready_o  <= '1';
    pslverr_o <= '0';
    prdata_o  <= r_prdata;

    -- Leitura: um endereço por ciclo enquanto houver o que ler, lugar na FIFO e transações livres
    s_arvalid <= '1' when r_busy = '1' and r_err = '0' and r_rd_left_nz = '1' and r_rd_out < G_MAX_PEND and
                          r_space /= 0 and soc_en_i = '1' else '0';
    s_ar_hs   <= s_arvalid and m_rd_i.arready;
    s_r_hs    <= m_rd_i.rvalid;                                 -- RREADY = 1: o lugar já está reservado
    s_b_hs    <= m_wr_i.bvalid;                                 -- BREADY = 1

    m_rd_o <= (araddr => std_logic_vector(r_src_addr), arprot => "000", arvalid => s_arvalid, rready => '1',
               awaddr => (others => '0'), awprot => "000", awvalid => '0',
               wdata => (others => '0'), wstrb => "0000", wvalid => '0', bready => '0');

    m_wr_o <= (awaddr => r_awaddr, awprot => "000", awvalid => r_awvalid,
               wdata => r_wdata, wstrb => "1111", wvalid => r_wvalid, bready => '1',
               araddr => (others => '0'), arprot => "000", arvalid => '0', rready => '0');

    process(clk_i)
        variable v_push, v_pop : boolean;
        variable v_aw_free     : boolean;
        variable v_w_free      : boolean;
        variable v_rd_out      : integer;
        variable v_wr_out      : integer;
        variable v_space       : unsigned(5 downto 0);
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_src_addr       <= (others => '0');
                r_dst_addr       <= (others => '0');
                r_ctrl_fixed_dst <= '0';
                r_ctrl_fixed_src <= '0';
                r_busy           <= '0';
                r_err            <= '0';
                r_prdata         <= (others => '0');
                r_rd_left        <= (others => '0');
                r_rd_left_nz     <= '0';
                r_wr_left        <= (others => '0');
                r_wr_left_nz     <= '0';
                r_wr_count       <= (others => '0');
                r_rd_out         <= 0;
                r_wr_out         <= 0;
                r_fifo_wr        <= (others => '0');
                r_fifo_rd        <= (others => '0');
                r_fifo_count     <= (others => '0');
                r_space          <= to_unsigned(32, 6);
                r_in_valid       <= '0';
                r_awvalid        <= '0';
                r_wvalid         <= '0';
                irq_done_o       <= '0';
            else
                v_push     := false;
                v_pop      := false;
                v_rd_out   := r_rd_out;
                v_wr_out   := r_wr_out;
                v_space    := r_space;
                irq_done_o <= '0';

                -- 1. Configuração pelo APB: leitura registrada na fase SETUP, escrita na fase ACCESS (ignorada
                --    durante uma transferência)
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    r_prdata <= s_rdata;
                end if;
                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' then
                    if r_busy = '0' then
                        case paddr_i is
                            when x"0" => r_src_addr <= unsigned(pwdata_i);
                            when x"4" => r_dst_addr <= unsigned(pwdata_i);
                            when x"8" =>
                                r_rd_left    <= unsigned(pwdata_i);
                                r_wr_left    <= unsigned(pwdata_i);
                                r_wr_count   <= unsigned(pwdata_i);
                                r_rd_left_nz <= '1' when unsigned(pwdata_i) /= 0 else '0';
                                r_wr_left_nz <= '1' when unsigned(pwdata_i) /= 0 else '0';
                            when x"C" =>
                                if pwdata_i(0) = '1' then
                                    r_busy       <= '1';
                                    r_err        <= '0';
                                    r_fifo_wr    <= (others => '0');
                                    r_fifo_rd    <= (others => '0');
                                    r_fifo_count <= (others => '0');
                                    v_space      := to_unsigned(32, 6);
                                end if;
                                r_ctrl_fixed_dst <= pwdata_i(1);
                                r_ctrl_fixed_src <= pwdata_i(2);
                            when others => null;
                        end case;
                    end if;
                end if;

                -- 2. Motor de leitura
                if r_in_valid = '1' then
                    r_fifo(to_integer(r_fifo_wr)) <= r_in_data;
                    r_fifo_wr <= r_fifo_wr + 1;
                    v_push    := true;
                end if;
                r_in_valid <= '0';
                r_in_data  <= m_rd_i.rdata;

                if s_ar_hs = '1' then
                    if r_ctrl_fixed_src = '0' then
                        r_src_addr <= r_src_addr + 4;
                    end if;
                    r_rd_left    <= r_rd_left - 1;
                    r_rd_left_nz <= '0' when r_rd_left = 1 else '1';
                    v_rd_out     := v_rd_out + 1;
                    v_space      := v_space - 1;
                end if;

                if s_r_hs = '1' then
                    v_rd_out := v_rd_out - 1;
                    if m_rd_i.rresp(1) = '1' then
                        r_err <= '1';                           -- O dado com erro não entra na FIFO
                    else
                        r_in_valid <= '1';
                    end if;
                end if;

                -- 3. Motor de escrita: AW e W saem juntos; cada um fica válido até o seu aceite
                v_aw_free := r_awvalid = '0' or m_wr_i.awready = '1';
                v_w_free  := r_wvalid  = '0' or m_wr_i.wready  = '1';
                if v_aw_free and v_w_free and r_busy = '1' and r_err = '0' and r_wr_left_nz = '1' and
                   r_fifo_count /= 0 and r_wr_out < G_MAX_PEND and soc_en_i = '1' then
                    r_awvalid <= '1';
                    r_wvalid  <= '1';
                    r_awaddr  <= std_logic_vector(r_dst_addr);
                    r_wdata   <= r_fifo(to_integer(r_fifo_rd));
                    r_fifo_rd <= r_fifo_rd + 1;
                    v_pop     := true;
                    v_space   := v_space + 1;
                    if r_ctrl_fixed_dst = '0' then
                        r_dst_addr <= r_dst_addr + 4;
                    end if;
                    r_wr_left    <= r_wr_left - 1;
                    r_wr_left_nz <= '0' when r_wr_left = 1 else '1';
                    v_wr_out     := v_wr_out + 1;
                else
                    if m_wr_i.awready = '1' then
                        r_awvalid <= '0';
                    end if;
                    if m_wr_i.wready = '1' then
                        r_wvalid <= '0';
                    end if;
                end if;

                if s_b_hs = '1' then
                    v_wr_out   := v_wr_out - 1;
                    r_wr_count <= r_wr_count - 1;
                    if m_wr_i.bresp(1) = '1' then
                        r_err <= '1';
                    elsif r_wr_count = 1 and r_err = '0' then
                        r_busy     <= '0';                      -- Última escrita confirmada
                        irq_done_o <= '1';
                    end if;
                end if;

                -- 4. Fim por erro: espera as transações pendentes
                if r_busy = '1' and r_err = '1' and r_rd_out = 0 and r_wr_out = 0 and
                   r_awvalid = '0' and r_wvalid = '0' and s_r_hs = '0' and s_b_hs = '0' then
                    r_busy     <= '0';
                    irq_done_o <= '1';
                end if;

                -- Transferência de tamanho zero: termina sem interrupção, como antes
                if r_busy = '1' and r_wr_count = 0 and r_wr_out = 0 and r_err = '0' then
                    r_busy <= '0';
                end if;

                -- 5. Estado da FIFO
                if v_push and not v_pop then
                    r_fifo_count <= r_fifo_count + 1;
                elsif v_pop and not v_push then
                    r_fifo_count <= r_fifo_count - 1;
                end if;
                r_rd_out <= v_rd_out;
                r_wr_out <= v_wr_out;
                r_space  <= v_space;
            end if;
        end if;
    end process;

    s_rdata <= std_logic_vector(r_src_addr) when paddr_i = x"0" else
               std_logic_vector(r_dst_addr) when paddr_i = x"4" else
               std_logic_vector(r_wr_count) when paddr_i = x"8" else
               (0 => r_busy, 1 => r_ctrl_fixed_dst, 2 => r_ctrl_fixed_src, 3 => r_err, others => '0')
                   when paddr_i = x"C" else
               (others => '0');

end architecture;
