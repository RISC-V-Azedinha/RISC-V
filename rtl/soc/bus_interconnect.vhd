------------------------------------------------------------------------------------------------------------------
-- 
-- File: bus_interconnect.vhd
-- 
--  ██████╗ ██╗   ██╗███████╗ 
--  ██╔══██╗██║   ██║██╔════╝ 
--  ██████╔╝██║   ██║███████╗ 
--  ██╔══██╗██║   ██║╚════██║ 
--  ██████╔╝╚██████╔╝███████║ 
--  ╚═════╝  ╚═════╝ ╚══════╝ 
-- 
-- Descrição : Interconectador de Barramento (Crossbar) para o SoC RISC-V.
--             Arquitetura Dual-Master + Sticky Arbitration refatorada usando
--             Records e Arrays (VHDL-2008).
-- 
------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.soc_map_pkg.all;
use work.bus_pkg.all;

entity bus_interconnect is
    port (
        -- ========================================================================================
        -- SINAIS GERAIS DO SISTEMA
        -- ========================================================================================
        clk_i               : in  std_logic;
        rst_i               : in  std_logic;

        -- ========================================================================================
        -- INTERFACE CORE: IMem (Instruções - Porta A) - Bypassa o Crossbar principal
        -- ========================================================================================
        imem_addr_i         : in  std_logic_vector(31 downto 0);
        imem_data_o         : out std_logic_vector(31 downto 0);
        imem_vld_i          : in  std_logic; 
        imem_rdy_o          : out std_logic;

        -- ========================================================================================
        -- INTERFACE CROSSBAR: MESTRES DE DADOS (Portas B)
        -- ========================================================================================
        -- Master 0: CPU
        cpu_addr_i          : in  std_logic_vector(31 downto 0);
        cpu_data_i          : in  std_logic_vector(31 downto 0);
        cpu_we_i            : in  std_logic_vector( 3 downto 0);
        cpu_vld_i           : in  std_logic;
        cpu_data_o          : out std_logic_vector(31 downto 0);
        cpu_rdy_o           : out std_logic;

        -- Master 1: DMA Read (Apenas Leitura)
        dma_rd_addr_i       : in  std_logic_vector(31 downto 0);
        dma_rd_vld_i        : in  std_logic;
        dma_rd_data_o       : out std_logic_vector(31 downto 0);
        dma_rd_rdy_o        : out std_logic;

        -- Master 2: DMA Write (Apenas Escrita)
        dma_wr_addr_i       : in  std_logic_vector(31 downto 0);
        dma_wr_data_i       : in  std_logic_vector(31 downto 0);
        dma_wr_we_i         : in  std_logic;
        dma_wr_vld_i        : in  std_logic;
        dma_wr_rdy_o        : out std_logic;

        -- ========================================================================================
        -- PORTA A DAS MEMÓRIAS (busca de instruções, fora do crossbar)
        -- ========================================================================================
        rom_addr_a_o        : out std_logic_vector(31 downto 0);
        rom_data_a_i        : in  std_logic_vector(31 downto 0);
        rom_vld_a_o         : out std_logic;
        rom_rdy_a_i         : in  std_logic;

        ram_addr_a_o        : out std_logic_vector(31 downto 0);
        ram_data_a_i        : in  std_logic_vector(31 downto 0);
        ram_vld_a_o         : out std_logic;
        ram_rdy_a_i         : in  std_logic;

        -- ========================================================================================
        -- ESCRAVOS DO CROSSBAR (um pedido e uma resposta por escravo do mapa de memória)
        -- ========================================================================================
        -- O endereço vai inteiro; cada escravo usa só os bits de offset de que precisa.
        slv_req_o           : out bus_req_arr_t;
        slv_rsp_i           : in  bus_rsp_arr_t
    );
end entity;

architecture rtl of bus_interconnect is

    -- ========================================================================================
    -- DEFINIÇÕES DE TIPOS E ABSTRAÇÕES
    -- ========================================================================================
    type master_id_t is (MST_NONE, MST_DMA_RD, MST_DMA_WR, MST_CPU);

    -- Subtipo válido para usar como índice de Array
    subtype valid_master_t is master_id_t range MST_DMA_RD to MST_CPU;

    -- Arrays dos mestres (os dos escravos, bus_req_arr_t e bus_rsp_arr_t, vêm de bus_pkg)
    type master_req_arr_t is array (valid_master_t) of bus_req_t;
    type master_rsp_arr_t is array (valid_master_t) of bus_rsp_t;

    type owner_arr_t is array (valid_slave_t) of master_id_t;

    -- Alvo decodificado de cada mestre (calculado uma única vez por avaliação)
    type master_target_arr_t is array (valid_master_t) of slave_t;

    -- ========================================================================================
    -- SINAIS INTERNOS
    -- ========================================================================================
    signal m_req : master_req_arr_t;
    signal m_rsp : master_rsp_arr_t;
    signal s_req : bus_req_arr_t;
    signal s_rsp : bus_rsp_arr_t;

    -- Registros de Arbitragem (Locks)
    signal owner_reg, owner_comb : owner_arr_t;

    -- Decodificador do IMEM
    signal imem_slv : slave_t;


begin

    -- ========================================================================================
    -- 1. IMEM (FETCH) - Caminho Exclusivo e Isolado
    -- ========================================================================================
    imem_slv     <= decodifica(imem_addr_i) when imem_vld_i = '1' else SLV_NONE;
    
    rom_addr_a_o <= imem_addr_i;
    ram_addr_a_o <= imem_addr_i;
    rom_vld_a_o  <= imem_vld_i when imem_slv = SLV_ROM else '0';
    ram_vld_a_o  <= imem_vld_i when imem_slv = SLV_RAM else '0';
    
    imem_data_o  <= rom_data_a_i when imem_slv = SLV_ROM else
                    ram_data_a_i when imem_slv = SLV_RAM else (others => '0');
                    
    imem_rdy_o   <= rom_rdy_a_i  when imem_slv = SLV_ROM else
                    ram_rdy_a_i  when imem_slv = SLV_RAM else '0';

    -- ========================================================================================
    -- 2. MAPEAMENTO: ENTRADAS FÍSICAS -> ARRAYS DE MESTRES
    -- ========================================================================================
    -- Master 0: CPU
    m_req(MST_CPU).addr <= cpu_addr_i;
    m_req(MST_CPU).data <= cpu_data_i;
    m_req(MST_CPU).we   <= cpu_we_i;
    m_req(MST_CPU).vld  <= cpu_vld_i;
    cpu_data_o          <= m_rsp(MST_CPU).data;
    cpu_rdy_o           <= m_rsp(MST_CPU).rdy;

    -- Master 1: DMA Read
    m_req(MST_DMA_RD).addr <= dma_rd_addr_i;
    m_req(MST_DMA_RD).data <= (others => '0');
    m_req(MST_DMA_RD).we   <= "0000";
    m_req(MST_DMA_RD).vld  <= dma_rd_vld_i;
    dma_rd_data_o          <= m_rsp(MST_DMA_RD).data;
    dma_rd_rdy_o           <= m_rsp(MST_DMA_RD).rdy;

    -- Master 2: DMA Write
    m_req(MST_DMA_WR).addr <= dma_wr_addr_i;
    m_req(MST_DMA_WR).data <= dma_wr_data_i;
    m_req(MST_DMA_WR).we   <= (others => dma_wr_we_i); -- Replicado para os 4 bytes
    m_req(MST_DMA_WR).vld  <= dma_wr_vld_i;
    dma_wr_rdy_o           <= m_rsp(MST_DMA_WR).rdy;

    -- ========================================================================================
    -- 3. MAPEAMENTO: ARRAYS DE ESCRAVOS <-> PORTAS
    -- ========================================================================================
    slv_req_o <= s_req;
    s_rsp     <= slv_rsp_i;

    -- ========================================================================================
    -- 4. O CORAÇÃO DO CROSSBAR: ROTEAMENTO E ARBITRAGEM COMBINACIONAL (VHDL-2008 'all')
    --
    -- Reestruturado para indexação ESTÁTICA por escravo (em vez de um laço por mestre que
    -- mutava um único array 'v_owner' indexado por um alvo dependente de dado). Na versão
    -- anterior, a dependência RAW da variável forçava o sintetizador a encadear em série a
    -- avaliação dos 3 mestres sobre o array inteiro de 9 posições, mesmo quando cada mestre
    -- mirava um escravo diferente - isso criava caminhos combinacionais artificiais entre
    -- owner_reg de escravos sem relação nenhuma entre si (ex.: contador do DMA acoplado à
    -- lógica de posse do PLIC), e o place&route espalhava esse cone por todo o chip.
    --
    -- Aqui, cada escravo 's' é uma constante de laço (unrolled em elaboração), então a
    -- comparação decodifica(addr) = s é estática por instância - sem dependência cruzada
    -- entre escravos. Prioridade mantida IDÊNTICA à anterior: sticky lock > DMA_RD > DMA_WR
    -- > CPU (validada por sim/soc/unit/test_bus_interconnect.py).
    -- ========================================================================================
    process(all)
        variable v_mtarget : master_target_arr_t;
        variable v_owner   : master_id_t;
    begin
        -- Decodifica o alvo de cada mestre uma única vez (evita recomputar 9x por mestre)
        for m in valid_master_t loop
            if m_req(m).vld = '1' then
                v_mtarget(m) := decodifica(m_req(m).addr);
            else
                v_mtarget(m) := SLV_NONE;
            end if;
        end loop;

        -- Estado padrão dos mestres: rdy='1' se ocioso ou se bateu em endereço não mapeado
        -- (Bus Fault - evita deadlock), rdy='0' se está com um pedido válido pendente.
        for m in valid_master_t loop
            m_rsp(m).data <= (others => '0');
            if m_req(m).vld = '1' and v_mtarget(m) /= SLV_NONE then
                m_rsp(m).rdy <= '0'; -- Aguarda ser atendido
            else
                m_rsp(m).rdy <= '1'; -- Ocioso ou Bus Fault
            end if;
        end loop;

        -- Arbitragem e roteamento POR ESCRAVO (índice estático 's')
        for s in valid_slave_t loop

            s_req(s).addr <= (others => '0');
            s_req(s).data <= (others => '0');
            s_req(s).we   <= (others => '0');
            s_req(s).vld  <= '0';

            if owner_reg(s) /= MST_NONE then
                v_owner := owner_reg(s);                    -- Trava sticky (transação em curso)
            elsif v_mtarget(MST_DMA_RD) = s then
                v_owner := MST_DMA_RD;
            elsif v_mtarget(MST_DMA_WR) = s then
                v_owner := MST_DMA_WR;
            elsif v_mtarget(MST_CPU) = s then
                v_owner := MST_CPU;
            else
                v_owner := MST_NONE;
            end if;

            owner_comb(s) <= v_owner;

            if v_owner /= MST_NONE then
                s_req(s)        <= m_req(v_owner);   -- Conecta os sinais de ida
                m_rsp(v_owner)  <= s_rsp(s);          -- Conecta os sinais de volta
            end if;

        end loop;

    end process;

    -- ========================================================================================
    -- 5. TRAVA SEQUENCIAL (STICKY LOCK)
    -- ========================================================================================
    -- Exceção à convenção de reset síncrono (CONTRIBUTING.md): aqui o reset é assíncrono de propósito.
    -- A trava fica no cone crítico DMA <-> crossbar; com reset síncrono, o rst_i entra na lógica de dados
    -- de owner_reg e a síntese deixa de fechar 100 MHz (medido: WNS -0,068 ns contra +0,018 ns assim).
    process(clk_i, rst_i)
    begin
        if rst_i = '1' then
            owner_reg <= (others => MST_NONE);
        elsif rising_edge(clk_i) then
            for s in valid_slave_t loop
                if owner_comb(s) /= MST_NONE then
                    -- Se o periférico ainda não terminou a transação (wait state), retém a trava
                    if s_rsp(s).rdy = '0' then
                        owner_reg(s) <= owner_comb(s);
                    else
                        owner_reg(s) <= MST_NONE;
                    end if;
                else
                    owner_reg(s) <= MST_NONE;
                end if;
            end loop;
        end if;
    end process;

end architecture; -- rtl

-- ========================================================================================