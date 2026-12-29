/*
 * test_csrs_maquina.c - Teste ponta a ponta dos CSRs de máquina no processor_top pipeline.
 *
 * Executa as instruções reais (csrr/csrw/csrs/csrc) e confere:
 *   1. Identificação: misa = RV32IM, mhartid/mvendorid/marchid/mimpid = 0, misa ignora escrita.
 *   2. mscratch: leitura e escrita nas três operações.
 *   3. minstret: conta exatamente uma vez por instrução concluída (trecho de N instruções conhecidas),
 *      não conta ECALL; instret espelha minstret.
 *   4. mcycle: avança uma vez por ciclo (no pipeline, sem hazards, uma instrução por ciclo) e é gravável; cycle espelha mcycle.
 *   5. mtval: recebe a instrução ilegal; zero após ECALL.
 *   6. Escrever em CSR somente leitura (cycle, mhartid) gera instrução ilegal; csrr nele não.
 *   7. time/timeh legíveis sem exceção (o valor depende de quem liga o mtime; aqui não é conferido).
 *
 * Em caso de erro, escreve um código em MMIO_FAIL: o testbench marca a falha e encerra.
 */

#include <stdint.h>

#define CONSOLE   (*((volatile char *)0x10000000))
#define INT_OUT   (*((volatile int  *)0x10000004))
#define MMIO_FAIL (*((volatile int  *)0x1000000C))

#define csr_read(csr) ({ uint32_t __v; asm volatile ("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, v) asm volatile ("csrw " #csr ", %0" :: "r"((uint32_t)(v)))
#define csr_set(csr, v)   asm volatile ("csrs " #csr ", %0" :: "r"((uint32_t)(v)))
#define csr_clear(csr, v) asm volatile ("csrc " #csr ", %0" :: "r"((uint32_t)(v)))

/* Preenchidos pelo tratador de traps */
volatile uint32_t g_traps, g_mcause, g_mtval, g_mepc, g_instret_entrada;

static void print_str(const char *s) { while (*s) CONSOLE = *s++; }

static void falha(int codigo) {
    MMIO_FAIL = codigo;
    for (;;) { }
}

/* Tratador: guarda o minstret na entrada e mcause/mtval/mepc; pula a instrução que causou o trap.
 * As duas primeiras instruções são fixas: o teste do minstret conta com elas (csrw + csrr). */
void __attribute__((naked, aligned(4))) trap_handler(void) {
    asm volatile (
        "csrw mscratch, t0       \n"
        "csrr t0, minstret       \n"
        "addi sp, sp, -8         \n"
        "sw   t1, 4(sp)          \n"
        "la   t1, g_instret_entrada \n"
        "sw   t0, 0(t1)          \n"
        "csrr t0, mscratch       \n"
        "sw   t0, 0(sp)          \n"
        "la   t0, g_traps        \n"
        "lw   t1, 0(t0)          \n"
        "addi t1, t1, 1          \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mcause         \n"
        "la   t0, g_mcause       \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mtval          \n"
        "la   t0, g_mtval        \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mepc           \n"
        "la   t0, g_mepc         \n"
        "sw   t1, 0(t0)          \n"
        "addi t1, t1, 4          \n"
        "csrw mepc, t1           \n"
        "lw   t1, 4(sp)          \n"
        "lw   t0, 0(sp)          \n"
        "addi sp, sp, 8          \n"
        "mret                    \n"
    );
}

/* Executa a instrução de 32 bits 'instr' no endereço do rótulo e confere o trap de instrução ilegal */
#define ESPERA_ILEGAL(codigo, instr_asm, instr_bin)                                   \
    do {                                                                              \
        uint32_t antes = g_traps, pc;                                                 \
        asm volatile ("la %0, 1f\n1: " instr_asm : "=&r"(pc));                        \
        if (g_traps != antes + 1)  falha(codigo);                                     \
        if (g_mcause != 2)         falha(codigo + 1);                                 \
        if (g_mtval != (instr_bin)) falha(codigo + 2);                                \
        if (g_mepc != pc)          falha(codigo + 3);                                 \
    } while (0)

int main(void) {
    csr_write(mtvec, (uint32_t)&trap_handler);

    /* 1. Identificação ------------------------------------------------------------------------------- */
    print_str("CSRS: identificacao\n");
    if (csr_read(misa) != 0x40001100u) falha(10);           /* MXL=1, I e M */
    if (csr_read(mhartid)   != 0)       falha(11);
    if (csr_read(mvendorid) != 0)       falha(12);
    if (csr_read(marchid)   != 0)       falha(13);
    if (csr_read(mimpid)    != 0)       falha(14);
    csr_write(misa, 0);                                     /* WARL: ignorada, sem trap */
    if (csr_read(misa) != 0x40001100u) falha(15);
    if (g_traps != 0)                   falha(16);

    /* 2. mscratch --------------------------------------------------------------------------------------- */
    print_str("CSRS: mscratch\n");          /* (antes de qualquer trap: o tratador usa o mscratch) */
    csr_write(mscratch, 0xDEADBEEF);
    if (csr_read(mscratch) != 0xDEADBEEFu) falha(20);
    csr_clear(mscratch, 0x0000FFFF);
    csr_set(mscratch, 0x00000123);
    if (csr_read(mscratch) != 0xDEAD0123u) falha(21);
    uint32_t antigo;
    asm volatile ("csrrw %0, mscratch, %1" : "=r"(antigo) : "r"(0x12345678u));
    if (antigo != 0xDEAD0123u || csr_read(mscratch) != 0x12345678u) falha(22);

    /* 3. minstret: o trecho abaixo tem exatamente 1 (csrr inicial) + 10 (nops) instruções antes do csrr
     *    final; a diferença lida é 11. Não pode haver nada do compilador entre as duas leituras. */
    print_str("CSRS: minstret\n");
    uint32_t i0, i1;
    asm volatile (
        "csrr %0, minstret \n"
        "nop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\n"
        "csrr %1, minstret \n"
        : "=&r"(i0), "=&r"(i1));
    if (i1 - i0 != 11) { INT_OUT = (int)(i1 - i0); falha(30); }

    /* ECALL não conta como concluída. Entre a leitura antes da ECALL e a leitura na entrada do tratador,
     * concluem-se só o csrr inicial e o "csrw mscratch" do tratador: diferença 2 (seria 3 se contasse). */
    uint32_t a, b;
    uint32_t traps_antes = g_traps;
    asm volatile ("csrr %0, minstret\n ecall" : "=&r"(a) :: "memory");
    if (g_traps != traps_antes + 1 || g_mcause != 11) falha(31);
    if (g_instret_entrada - a != 2) { INT_OUT = (int)(g_instret_entrada - a); falha(32); }

    /* Mesma referência para uma instrução que conclui (nop): diferença 2 entre as leituras */
    asm volatile ("csrr %0, minstret\n nop \n csrr %1, minstret" : "=&r"(a), "=&r"(b));
    if (b - a != 2) falha(33);

    /* instret espelha o minstret: leituras consecutivas diferem de 1 */
    asm volatile ("csrr %0, instret\n csrr %1, minstret" : "=&r"(a), "=&r"(b));
    if (b - a != 1) falha(34);

    /* minstret gravável, 64 bits */
    csr_write(minstreth, 5);
    csr_write(minstret, 0xFFFFFFF0);
    if (csr_read(minstreth) != 5) falha(35);
    asm volatile ("nop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop\nnop");
    if (csr_read(minstreth) != 6) falha(36);              /* passou do carry */

    /* 4. mcycle -------------------------------------------------------------------------------------- */
    print_str("CSRS: mcycle\n");
    uint32_t k0, k1;
    asm volatile ("csrr %0, mcycle\n nop\nnop\nnop\nnop\nnop\n csrr %1, mcycle" : "=&r"(k0), "=&r"(k1));
    if (k1 - k0 != 6) { INT_OUT = (int)(k1 - k0); falha(40); }  /* pipeline: uma instrução por ciclo */
    csr_write(mcycleh, 0x00000ABC);
    if (csr_read(mcycleh) != 0xABC)        falha(41);
    if (csr_read(cycleh)  != 0xABC)        falha(42);
    asm volatile ("csrr %0, cycle\n csrr %1, mcycle" : "=&r"(a), "=&r"(b));
    if (b - a == 0 || b - a > 10)          falha(43);       /* espelho: só os ciclos de uma instrução */

    /* 5. mtval ---------------------------------------------------------------------------------------- */
    print_str("CSRS: mtval\n");
    ESPERA_ILEGAL(50, ".word 0xFFFFFFFF", 0xFFFFFFFFu);              /* opcode ilegal */
    ESPERA_ILEGAL(54, ".word 0x80002073", 0x80002073u);              /* csrr x0, 0x800 (inexistente) */
    asm volatile ("ecall");
    if (g_mtval != 0) falha(58);                                     /* ECALL: mtval = 0 */

    /* 6. Somente leitura ------------------------------------------------------------------------------ */
    print_str("CSRS: somente leitura\n");
    ESPERA_ILEGAL(60, "csrw cycle, zero",       0xC0001073u);        /* csrrw x0, cycle, x0 */
    ESPERA_ILEGAL(64, "csrs mhartid, sp",       0xF1412073u);        /* csrrs x0, mhartid, sp */
    ESPERA_ILEGAL(68, "csrrwi zero, instret, 0", 0xC0205073u);       /* CSRRWI sempre escreve */
    uint32_t t = g_traps;
    asm volatile ("csrrs zero, cycle, zero");                        /* só leitura: válido */
    asm volatile ("csrrci zero, mhartid, 0");                        /* uimm = 0: só leitura */
    if (g_traps != t) falha(72);

    /* 7. time ----------------------------------------------------------------------------------------- */
    (void)csr_read(time);
    (void)csr_read(timeh);
    if (g_traps != t) falha(73);

    print_str("CSRS OK\n");
    return 0;
}
