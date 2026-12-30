/*
 * test_hazards.c - Teste ponta a ponta dos hazards do processor_top pipeline.
 *
 * Cada caso é um trecho em assembly com as instruções na distância exata que se quer testar:
 *   1. encaminhamento EX/MEM -> EX e MEM/WB -> EX, para rs1 e rs2, e a escrita antes da leitura no banco;
 *      o mais recente vence; x0 nunca é encaminhado;
 *   2. load-use: load seguido de ULA (rs1 e rs2), de store (dado e endereço), de desvio, de JALR e de MUL;
 *   3. dado de store vindo da ULA; load logo depois de um store no mesmo endereço;
 *   4. desvios e JALR atrás de uma dependência; o endereço de retorno do JAL e do JALR; a previsão BTFN
 *      (desvio para trás previsto tomado em ID), inclusive errada e com exceção no caminho previsto;
 *   5. CSR-use e operando de CSR encaminhado;
 *   6. extensão M: dependências antes e depois, e operações seguidas;
 *   7. exceções no caminho errado (instrução ilegal e ECALL atrás de um desvio tomado ou de um JAL): o trap
 *      não pode acontecer; exceção precisa: a instrução anterior ao ECALL conclui, a seguinte só depois;
 *   8. FENCE.I: código escrito na memória e executado em seguida.
 *
 * Em caso de erro, escreve um código em MMIO_FAIL: o testbench marca a falha e encerra.
 */

#include <stdint.h>

#define CONSOLE   (*((volatile char *)0x10000000))
#define MMIO_HALT (*((volatile int  *)0x10000008))
#define MMIO_FAIL (*((volatile int  *)0x1000000C))
#define INT_OUT   (*((volatile int  *)0x10000004))

#define csr_read(csr) ({ uint32_t __v; asm volatile ("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, v) asm volatile ("csrw " #csr ", %0" :: "r"((uint32_t)(v)))

volatile uint32_t g_traps, g_mcause;
volatile uint32_t g_mem[4];
uint32_t g_codigo[4] __attribute__((aligned(16)));

static void print_str(const char *s) { while (*s) CONSOLE = *s++; }

static void falha(int codigo) {
    MMIO_FAIL = codigo;
    for (;;) { }
}

static void confere(uint32_t obtido, uint32_t esperado, int codigo) {
    if (obtido != esperado) {
        INT_OUT = (int)obtido;
        falha(codigo);
    }
}

/* Conta o trap e volta para mepc + 4 */
void __attribute__((naked, aligned(4))) trap_handler(void) {
    asm volatile (
        "addi sp, sp, -8         \n"
        "sw   t0, 0(sp)          \n"
        "sw   t1, 4(sp)          \n"
        "la   t0, g_traps        \n"
        "lw   t1, 0(t0)          \n"
        "addi t1, t1, 1          \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mcause         \n"
        "la   t0, g_mcause       \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mepc           \n"
        "addi t1, t1, 4          \n"
        "csrw mepc, t1           \n"
        "lw   t1, 4(sp)          \n"
        "lw   t0, 0(sp)          \n"
        "addi sp, sp, 8          \n"
        "mret                    \n"
    );
}

int main(void) {
    uint32_t r, s;
    volatile uint32_t *m = g_mem;

    csr_write(mtvec, (uint32_t)&trap_handler);

    /* 1. Encaminhamento ------------------------------------------------------------------------------------ */
    print_str("HAZARDS: encaminhamento\n");
    asm volatile ("li t0, 5 \n addi %0, t0, 3" : "=r"(r) :: "t0");                       /* EX/MEM, rs1 */
    confere(r, 8, 10);
    asm volatile ("li t2, 1 \n li t0, 5 \n sub %0, t2, t0" : "=r"(r) :: "t0", "t2");     /* EX/MEM rs2, MEM/WB rs1 */
    confere(r, (uint32_t)-4, 11);
    asm volatile ("li t0, 7 \n nop \n add %0, t0, t0" : "=r"(r) :: "t0");                /* MEM/WB */
    confere(r, 14, 12);
    asm volatile ("li t0, 9 \n nop \n nop \n add %0, zero, t0" : "=r"(r) :: "t0");      /* banco: escreve e lê */
    confere(r, 9, 13);
    asm volatile ("li t0, 1 \n li t0, 2 \n add %0, t0, t0" : "=r"(r) :: "t0");           /* o mais recente vence */
    confere(r, 4, 14);
    asm volatile ("li t0, 1 \n nop \n li t0, 3 \n add %0, t0, t0" : "=r"(r) :: "t0");   /* EX/MEM sobre MEM/WB */
    confere(r, 6, 15);
    asm volatile ("addi zero, zero, 5 \n add %0, zero, zero" : "=r"(r));                 /* x0 não encaminha */
    confere(r, 0, 16);
    asm volatile ("li t0, 3 \n slli t0, t0, 4 \n addi t0, t0, 1 \n xori %0, t0, 0xF" : "=r"(r) :: "t0");
    confere(r, 0x3E, 17);                                                                 /* cadeia */

    /* 2. Load-use ------------------------------------------------------------------------------------------ */
    print_str("HAZARDS: load-use\n");
    m[0] = 41; m[1] = 0; m[2] = 0;
    asm volatile ("lw t0, 0(%1) \n addi %0, t0, 1" : "=r"(r) : "r"(m) : "t0");
    confere(r, 42, 20);
    asm volatile ("li t2, 100 \n lw t0, 0(%1) \n sub %0, t2, t0" : "=r"(r) : "r"(m) : "t0", "t2");
    confere(r, 59, 21);
    asm volatile ("lw t0, 0(%0) \n sw t0, 4(%0)" :: "r"(m) : "t0", "memory");            /* dado do store */
    confere(m[1], 41, 22);
    m[3] = (uint32_t)&m[2];
    asm volatile ("li t2, 77 \n lw t0, 12(%0) \n sw t2, 0(t0)" :: "r"(m) : "t0", "t2", "memory"); /* endereço */
    confere(m[2], 77, 23);
    asm volatile ("li %0, 0 \n lw t0, 0(%1) \n li t2, 41 \n beq t0, t2, 1f \n li %0, 2 \n j 2f \n"
                  "1: li %0, 1 \n 2:" : "=&r"(r) : "r"(m) : "t0", "t2");                  /* load -> desvio */
    confere(r, 1, 24);
    asm volatile ("li %0, 0 \n lw t0, 0(%1) \n beq t0, zero, 1f \n li %0, 1 \n 1:"
                  : "=&r"(r) : "r"(m) : "t0");                                            /* desvio não tomado */
    confere(r, 1, 25);
    asm volatile ("la t2, 1f \n sw t2, 4(%1) \n li %0, 0 \n lw t0, 4(%1) \n jalr zero, 0(t0) \n"
                  "li %0, 2 \n j 2f \n 1: li %0, 1 \n 2:" : "=&r"(r) : "r"(m) : "t0", "t2", "memory");
    confere(r, 1, 26);                                                                    /* load -> JALR */
    asm volatile ("lw t0, 0(%1) \n mul %0, t0, t0" : "=r"(r) : "r"(m) : "t0");             /* load -> MUL */
    confere(r, 41 * 41, 27);

    /* 3. Stores -------------------------------------------------------------------------------------------- */
    print_str("HAZARDS: stores\n");
    asm volatile ("li t0, 0x1234 \n sw t0, 8(%0)" :: "r"(m) : "t0", "memory");
    confere(m[2], 0x1234, 30);
    asm volatile ("addi t0, %0, 8 \n li t2, 0x55 \n sb t2, 1(t0)" :: "r"(m) : "t0", "t2", "memory");
    confere(m[2], 0x5534, 31);
    asm volatile ("li t0, 0xCAFE \n sw t0, 0(%1) \n lw %0, 0(%1)" : "=&r"(r) : "r"(m) : "t0", "memory");
    confere(r, 0xCAFE, 32);                                                               /* store -> load */
    asm volatile ("li t0, 0xBEEF \n sh t0, 0(%1) \n lhu t2, 0(%1) \n addi %0, t2, 1"
                  : "=&r"(r) : "r"(m) : "t0", "t2", "memory");
    confere(r, 0xBEF0, 33);

    /* 4. Desvios, JAL e JALR ------------------------------------------------------------------------------- */
    print_str("HAZARDS: desvios\n");
    asm volatile ("li %0, 0 \n li t0, 3 \n bne t0, zero, 1f \n li %0, 2 \n j 2f \n 1: li %0, 1 \n 2:"
                  : "=&r"(r) :: "t0");
    confere(r, 1, 40);
    asm volatile ("li %0, 1 \n li t0, 0 \n bne t0, zero, 1f \n j 2f \n 1: li %0, 2 \n 2:" : "=&r"(r) :: "t0");
    confere(r, 1, 41);
    asm volatile ("li %0, 0 \n li t0, -1 \n li t2, 1 \n blt t0, t2, 1f \n li %0, 2 \n j 2f \n 1: li %0, 1 \n 2:"
                  : "=&r"(r) :: "t0", "t2");
    confere(r, 1, 42);
    asm volatile ("li %0, 0 \n li t0, -1 \n li t2, 1 \n bltu t0, t2, 1f \n li %0, 1 \n 1:"
                  : "=&r"(r) :: "t0", "t2");
    confere(r, 1, 43);
    asm volatile ("jal t0, 1f \n 1: auipc t2, 0 \n sub %0, t2, t0" : "=r"(r) :: "t0", "t2"); /* link do JAL */
    confere(r, 0, 44);
    asm volatile ("la t2, 1f \n jalr t0, 0(t2) \n 2: nop \n 1: la t2, 2b \n sub %0, t2, t0"
                  : "=r"(r) :: "t0", "t2");                                               /* link do JALR */
    confere(r, 0, 45);
    asm volatile ("li %0, 0 \n jal zero, 1f \n li %0, 5 \n li %0, 6 \n 1: addi %0, %0, 1" : "=&r"(r));
    confere(r, 1, 46);                                                                    /* JAL descarta */
    asm volatile ("li %0, 0 \n li t0, 1 \n 1: addi %0, %0, 2 \n addi t0, t0, 1 \n li t2, 6 \n blt t0, t2, 1b"
                  : "=&r"(r) :: "t0", "t2");                                              /* laço */
    confere(r, 10, 47);
    asm volatile ("li %0, 0 \n li t0, 1 \n beq t0, t0, 1f \n 1: bne t0, zero, 2f \n li %0, 9 \n"
                  "2: addi %0, %0, 1" : "=&r"(r) :: "t0");                                /* desvios seguidos */
    confere(r, 1, 48);
    /* Previsão BTFN: desvio para trás é previsto tomado em ID; EX corrige quando ele não é tomado */
    asm volatile ("li %0, 0 \n j 2f \n 1: li %0, 9 \n j 3f \n 2: li t0, 1 \n beq t0, zero, 1b \n"
                  "addi %0, %0, 1 \n 3:" : "=&r"(r) :: "t0");                            /* previsão errada */
    confere(r, 1, 49);
    asm volatile ("li %0, 0 \n li t2, 3 \n 1: addi %0, %0, 1 \n sw %0, 0(%1) \n lw t0, 0(%1) \n bne t0, t2, 1b"
                  : "=&r"(r) : "r"(m) : "t0", "t2", "memory");                            /* laço com load-use */
    confere(r, 3, 50);
    asm volatile ("li %0, 0 \n li t0, 4 \n 1: addi t0, t0, -1 \n jal zero, 2f \n li %0, 99 \n 2: addi %0, %0, 1 \n"
                  "bne t0, zero, 1b" : "=&r"(r) :: "t0");                                 /* JAL dentro do laço */
    confere(r, 4, 51);
    s = g_traps;
    asm volatile ("li t0, 1 \n j 2f \n 1: ecall \n .word 0 \n 2: beq t0, zero, 1b \n nop" ::: "t0");
    confere(g_traps, s, 52);                                                              /* trap no caminho previsto */

    /* 5. CSRs ---------------------------------------------------------------------------------------------- */
    print_str("HAZARDS: csr\n");
    asm volatile ("li t0, 0x55 \n csrw mscratch, t0 \n csrr t2, mscratch \n addi %0, t2, 1"
                  : "=r"(r) :: "t0", "t2");                                               /* operando e CSR-use */
    confere(r, 0x56, 50);
    asm volatile ("csrrwi t0, mscratch, 3 \n add %0, t0, t0" : "=r"(r) :: "t0");
    confere(r, 0xAA, 51);
    asm volatile ("csrr t0, mscratch \n sw t0, 0(%0)" :: "r"(m) : "t0", "memory");          /* CSR -> store */
    confere(m[0], 3, 52);
    asm volatile ("csrr t0, minstret \n csrr t2, minstret \n sub %0, t2, t0" : "=r"(r) :: "t0", "t2");
    confere(r, 1, 53);

    /* 6. Extensão M ---------------------------------------------------------------------------------------- */
    print_str("HAZARDS: muldiv\n");
    asm volatile ("li t0, 6 \n li t2, 7 \n mul t0, t0, t2 \n addi %0, t0, 1" : "=r"(r) :: "t0", "t2");
    confere(r, 43, 60);
    asm volatile ("li t0, 6 \n li t2, 7 \n mul t0, t0, t2 \n mul %0, t0, t2" : "=r"(r) :: "t0", "t2");
    confere(r, 294, 61);
    asm volatile ("li t0, 6 \n li t2, 7 \n mul t0, t0, t2 \n div %0, t0, t2" : "=r"(r) :: "t0", "t2");
    confere(r, 6, 62);
    asm volatile ("li t0, 100 \n li t2, 7 \n rem t0, t0, t2 \n sw t0, 0(%1) \n lw %0, 0(%1)"
                  : "=&r"(r) : "r"(m) : "t0", "t2", "memory");
    confere(r, 2, 63);
    asm volatile ("li t0, 9 \n li t2, 3 \n divu t0, t0, t2 \n li %0, 0 \n bne t0, t2, 1f \n li %0, 1 \n 1:"
                  : "=&r"(r) :: "t0", "t2");                                              /* M -> desvio */
    confere(r, 1, 64);

    /* 7. Exceções ------------------------------------------------------------------------------------------ */
    print_str("HAZARDS: excecoes\n");
    s = g_traps;
    asm volatile ("li t0, 1 \n bne t0, zero, 1f \n .word 0x00000000 \n ecall \n .word 0xFFFFFFFF \n 1:" ::: "t0");
    asm volatile ("j 1f \n .word 0x00000000 \n ecall \n 1:");
    asm volatile ("la t0, 1f \n jalr zero, 0(t0) \n ecall \n .word 0 \n 1:" ::: "t0");
    confere(g_traps, s, 70);                                                              /* nenhum trap */
    asm volatile ("li %0, 1 \n ecall \n addi %0, %0, 10" : "=&r"(r));                     /* exceção precisa */
    confere(g_traps, s + 1, 71);
    confere(g_mcause, 11, 72);
    confere(r, 11, 73);
    asm volatile ("li %0, 0 \n addi %0, %0, 1 \n .word 0x00000000 \n addi %0, %0, 2" : "=&r"(r));
    confere(g_traps, s + 2, 74);
    confere(g_mcause, 2, 75);
    confere(r, 3, 76);

    /* 8. FENCE.I ------------------------------------------------------------------------------------------- */
    print_str("HAZARDS: fence.i\n");
    g_codigo[0] = 0x02A00513u;                                   /* addi a0, zero, 42 */
    g_codigo[1] = 0x00008067u;                                   /* ret */
    asm volatile (".word 0x0000100F" ::: "memory");   /* fence.i */
    r = ((uint32_t (*)(void))g_codigo)();
    confere(r, 42, 80);
    g_codigo[0] = 0x02B00513u;                                   /* addi a0, zero, 43 */
    asm volatile (".word 0x0000100F" ::: "memory");   /* fence.i */
    r = ((uint32_t (*)(void))g_codigo)();
    confere(r, 43, 81);

    print_str("HAZARDS: OK\n");
    MMIO_HALT = 1;
    for (;;) { }
    return 0;
}
