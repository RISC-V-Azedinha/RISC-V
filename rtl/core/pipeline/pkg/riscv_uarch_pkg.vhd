------------------------------------------------------------------------------------------------------------------
--
-- File: riscv_uarch_pkg.vhd
--
-- ██╗   ██╗ █████╗ ██████╗  ██████╗██╗  ██╗
-- ██║   ██║██╔══██╗██╔══██╗██╔════╝██║  ██║
-- ██║   ██║███████║██████╔╝██║     ███████║
-- ██║   ██║██╔══██║██╔══██╗██║     ██╔══██║
-- ╚██████╔╝██║  ██║██║  ██║╚██████╗██║  ██║
--  ╚═════╝ ╚═╝  ╚═╝╚═╝  ╚═╝ ╚═════╝╚═╝  ╚═╝
--
-- Descrição : Pacote com as especificações da microarquitetura pipeline (cinco estágios): os sinais de
--             controle de uma instrução decodificada e os registradores de pipeline (ID/EX, EX/MEM, MEM/WB).
--
-- Autor     : [André Maiolini]
-- Data      : [29/12/2026]
--
-------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package riscv_uarch_pkg is

    -- Identificação do núcleo, lida pelo software no registrador CORE do sysid (1 monociclo, 2 multiciclo,
    -- 3 pipeline). Cada núcleo tem a própria cópia deste pacote, então o valor acompanha o núcleo sintetizado.
    constant C_CORE_ID : natural := 3;   -- pipeline

    -- === SINAIS DE CONTROLE DE UMA INSTRUÇÃO (gerados em ID e levados pelos registradores de pipeline) ==========
    type t_ctrl is record
        reg_write  : std_logic;                       -- Escreve rd no WB
        mem_read   : std_logic;                       -- Load
        mem_write  : std_logic;                       -- Store
        branch     : std_logic;                       -- Desvio condicional (decidido em EX)
        jal        : std_logic;                       -- JAL (redireciona em ID)
        jalr       : std_logic;                       -- JALR (redireciona em EX)
        muldiv     : std_logic;                       -- Extensão M (unidade multiciclo em EX)
        csr        : std_logic;                       -- Zicsr (lido e escrito em MEM)
        mret       : std_logic;                       -- MRET (no commit)
        wfi        : std_logic;                       -- WFI (espera em MEM)
        fencei     : std_logic;                       -- FENCE.I (descarta as instruções mais novas no commit)
        ebreak     : std_logic;                       -- EBREAK (trap ou parada do depurador, decidido em MEM)
        alu_op     : std_logic_vector(1 downto 0);    -- 00 soma, 10 tipo R, 11 tipo I (alu_control)
        alu_src_a  : std_logic_vector(1 downto 0);    -- 00 rs1, 01 PC (AUIPC), 10 zero (LUI)
        alu_src_b  : std_logic;                       -- 0 rs2, 1 imediato
        link       : std_logic;                       -- O resultado é PC + 4 (JAL, JALR)
    end record;

    constant C_CTRL_NOP : t_ctrl := (
        reg_write => '0', mem_read => '0', mem_write => '0', branch => '0', jal => '0', jalr => '0',
        muldiv => '0', csr => '0', mret => '0', wfi => '0', fencei => '0', ebreak => '0',
        alu_op => "00", alu_src_a => "00", alu_src_b => '0', link => '0'
    );

    -- === ID/EX ==================================================================================================
    type t_idex is record
        valid  : std_logic;
        pc     : std_logic_vector(31 downto 0);
        instr  : std_logic_vector(31 downto 0);
        target : std_logic_vector(31 downto 0);       -- Para onde EX desvia: PC + imm, ou PC + 4 se previsto tomado
        pred   : std_logic;                           -- Desvio previsto como tomado em ID (BTFN)
        rs1v   : std_logic_vector(31 downto 0);
        rs2v   : std_logic_vector(31 downto 0);
        imm    : std_logic_vector(31 downto 0);
        ctrl   : t_ctrl;
        exc    : std_logic;                           -- Exceção já anotada (busca ou decodificação)
        cause  : std_logic_vector(3 downto 0);
    end record;

    -- === EX/MEM =================================================================================================
    type t_exmem is record
        valid  : std_logic;
        pc     : std_logic_vector(31 downto 0);
        instr  : std_logic_vector(31 downto 0);       -- Para o MTVAL, o funct3 da LSU e o endereço do CSR
        result : std_logic_vector(31 downto 0);       -- ULA, unidade M, PC + 4, endereço ou operando do CSR
        sdata  : std_logic_vector(31 downto 0);       -- Dado do store (rs2, já encaminhado)
        ctrl   : t_ctrl;
        exc    : std_logic;
        cause  : std_logic_vector(3 downto 0);
        bkp    : std_logic;                           -- Breakpoint do depurador (visto em EX)
        acc    : std_logic;                           -- Load ou store sem exceção anotada (pedido em MEM)
    end record;

    -- === MEM/WB =================================================================================================
    type t_memwb is record
        valid  : std_logic;                           -- Escreve no banco (instrução concluída com rd)
        rd     : std_logic_vector(4 downto 0);
        data   : std_logic_vector(31 downto 0);       -- Resultado, dado lido ou valor do CSR, já escolhido
    end record;

end package riscv_uarch_pkg;
