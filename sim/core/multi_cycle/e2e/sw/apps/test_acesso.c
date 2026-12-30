/*
 * test_acesso.c - Teste ponta a ponta das exceções de acesso no processor_top multiciclo.
 *
 * O testbench (test_processor_top.py) responde com erro (rdy e err juntos) a qualquer acesso a partir de
 * 0xF0000000, nas duas portas, como o roteador e o crossbar do SoC fazem com uma região sem subordinado.
 * Confere, para cada caso, mcause, mtval (o endereço), mepc e o efeito na instrução:
 *   1. load  com erro: load access fault (5); o registrador de destino não muda;
 *   2. store com erro: store access fault (7);
 *   3. busca com erro: instruction access fault (1); mepc e mtval recebem o endereço da busca;
 *   4. minstret: um load com erro não conta como instrução concluída.
 *
 * Em caso de erro, escreve um código em MMIO_FAIL: o testbench marca a falha e encerra.
 */

#include <stdint.h>

#define CONSOLE   (*((volatile char *)0x10000000))
#define MMIO_HALT (*((volatile int  *)0x10000008))
#define MMIO_FAIL (*((volatile int  *)0x1000000C))
#define INT_OUT   (*((volatile int  *)0x10000004))

#define ERRO_BASE 0xF0000000u

#define csr_read(csr) ({ uint32_t __v; asm volatile ("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, v) asm volatile ("csrw " #csr ", %0" :: "r"((uint32_t)(v)))

/* Preenchidos pelo tratador */
volatile uint32_t g_traps, g_mcause, g_mtval, g_mepc;
/* Para onde o tratador volta depois de uma falha de busca (mepc + 4 também estaria fora da memória) */
volatile uint32_t g_retorno;

static void print_str(const char *s) { while (*s) CONSOLE = *s++; }

static void falha(int codigo) {
    MMIO_FAIL = codigo;
    for (;;) { }
}

/* Guarda mcause/mtval/mepc. Volta para g_retorno, se definido (falha de busca), ou para mepc + 4. */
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
        "csrr t1, mtval          \n"
        "la   t0, g_mtval        \n"
        "sw   t1, 0(t0)          \n"
        "csrr t1, mepc           \n"
        "la   t0, g_mepc         \n"
        "sw   t1, 0(t0)          \n"
        "addi t1, t1, 4          \n"
        "la   t0, g_retorno      \n"
        "lw   t0, 0(t0)          \n"
        "beqz t0, 1f             \n"
        "mv   t1, t0             \n"
        "la   t0, g_retorno      \n"
        "sw   zero, 0(t0)        \n"
        "1:                      \n"
        "csrw mepc, t1           \n"
        "lw   t1, 4(sp)          \n"
        "lw   t0, 0(sp)          \n"
        "addi sp, sp, 8          \n"
        "mret                    \n"
    );
}

int main(void) {
    csr_write(mtvec, (uint32_t)&trap_handler);

    /* 1. Load com erro ---------------------------------------------------------------------------------- */
    print_str("ACESSO: load\n");
    {
        uint32_t valor = 0x5A5A5A5A, pc;
        uint32_t addr = ERRO_BASE + 0x10;
        asm volatile ("la %0, 1f\n1: lw %1, 0(%2)" : "=&r"(pc), "+r"(valor) : "r"(addr));
        if (g_traps != 1)            falha(10);
        if (g_mcause != 5)           falha(11);
        if (g_mtval != addr)         falha(12);
        if (g_mepc != pc)            falha(13);
        if (valor != 0x5A5A5A5A)     falha(14);       /* sem write-back */
    }

    /* Load de byte e de meia palavra: mtval recebe o endereço exato, não o alinhado */
    {
        uint32_t addr = ERRO_BASE + 0x23;
        volatile uint8_t *p = (volatile uint8_t *)addr;
        (void)*p;
        if (g_traps != 2 || g_mcause != 5 || g_mtval != addr) falha(15);
    }

    /* 2. Store com erro --------------------------------------------------------------------------------- */
    print_str("ACESSO: store\n");
    {
        uint32_t pc, addr = ERRO_BASE + 0x40;
        asm volatile ("la %0, 1f\n1: sw %1, 0(%2)" : "=&r"(pc) : "r"(0x1234u), "r"(addr) : "memory");
        if (g_traps != 3)            falha(20);
        if (g_mcause != 7)           falha(21);
        if (g_mtval != addr)         falha(22);
        if (g_mepc != pc)            falha(23);
    }

    /* 3. Busca com erro: salta para a região de erro; o tratador volta para o rótulo 2 ------------------- */
    print_str("ACESSO: busca\n");
    {
        uint32_t alvo = ERRO_BASE + 0x100, volta;
        asm volatile (
            "la   %0, 2f        \n"
            "la   t0, g_retorno \n"
            "sw   %0, 0(t0)     \n"
            "jalr ra, 0(%1)     \n"
            "2:                 \n"
            : "=&r"(volta) : "r"(alvo) : "t0", "ra", "memory");
        if (g_traps != 4)            falha(30);
        if (g_mcause != 1)           falha(31);
        if (g_mtval != alvo)         falha(32);
        if (g_mepc != alvo)          falha(33);
    }

    /* 4. minstret: um lw com erro não conta. Com um lw válido, a diferença entre as leituras é 2 (csrr e
     *    lw). Com erro, é o csrr mais o tratador; a ECALL, que também não conta e passa pelo mesmo caminho
     *    do tratador, dá a mesma diferença. */
    print_str("ACESSO: minstret\n");
    {
        uint32_t i0, i1, i2, i3, e0, e1, dummy = 0, ok_addr = (uint32_t)&g_traps, err_addr = ERRO_BASE;
        asm volatile ("csrr %0, minstret\n lw %2, 0(%3)\n csrr %1, minstret"
                      : "=&r"(i0), "=&r"(i1), "=&r"(dummy) : "r"(ok_addr));
        asm volatile ("csrr %0, minstret\n lw %2, 0(%3)\n csrr %1, minstret"
                      : "=&r"(i2), "=&r"(i3), "+r"(dummy) : "r"(err_addr));
        if (g_traps != 5 || g_mcause != 5) falha(40);
        asm volatile ("csrr %0, minstret\n ecall\n csrr %1, minstret" : "=&r"(e0), "=&r"(e1));
        if (g_traps != 6 || g_mcause != 11) falha(41);
        if (i1 - i0 != 2) { INT_OUT = (int)(i1 - i0); falha(42); }
        if (i3 - i2 != e1 - e0) { INT_OUT = (int)(i3 - i2); INT_OUT = (int)(e1 - e0); falha(43); }
    }

    print_str("ACESSO: OK\n");
    MMIO_HALT = 1;
    for (;;) { }
    return 0;
}
