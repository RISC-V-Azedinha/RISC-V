/*
 * test_wfi.c - Teste ponta a ponta da instrução WFI no processor_top multiciclo.
 *
 * O testebench dispara o timer (Irq_Timer_i) com atraso quando o programa escreve (atraso << 8) | 1 em
 * IRQ_TRIGGER. O programa confere, com o mcycle, que o núcleo realmente ficou parado no WFI:
 *   1. mstatus.MIE = 0: o WFI espera a interrupção, acorda e segue sem trap.
 *   2. mstatus.MIE = 1: o WFI espera, acorda e a interrupção é tomada com mepc = instrução seguinte ao WFI.
 *   3. Interrupção já pendente: o WFI não espera e conta uma vez no minstret, como um NOP.
 *
 * Em caso de erro, escreve um código em MMIO_FAIL: o testbench marca a falha e encerra.
 */

#include <stdint.h>

#define CONSOLE     (*((volatile char     *)0x10000000))
#define MMIO_FAIL   (*((volatile int      *)0x1000000C))
#define IRQ_TRIGGER (*((volatile uint32_t *)0x20000000))

#define MSTATUS_MIE (1u << 3)
#define MIP_MTIP    (1u << 7)
#define CAUSE_MTI   0x80000007u

#define ATRASO      2000u       /* ciclos entre o pedido e o pulso do timer */

#define csr_read(csr) ({ uint32_t __v; asm volatile ("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, v) asm volatile ("csrw " #csr ", %0" :: "r"((uint32_t)(v)))
#define csr_set(csr, v)   asm volatile ("csrs " #csr ", %0" :: "r"((uint32_t)(v)))
#define csr_clear(csr, v) asm volatile ("csrc " #csr ", %0" :: "r"((uint32_t)(v)))

/* Preenchidos pelo tratador */
volatile uint32_t g_traps, g_mcause, g_mepc;

static void print_str(const char *s) { while (*s) CONSOLE = *s++; }

static void falha(int codigo) {
    MMIO_FAIL = codigo;
    for (;;) { }
}

/* Tratador: conta o trap, guarda mcause/mepc e desliga o mie (o pulso do testbench dura 30 ciclos) */
void __attribute__((naked, aligned(4))) trap_handler(void) {
    asm volatile (
        "addi sp, sp, -8     \n"
        "sw   t0, 0(sp)      \n"
        "sw   t1, 4(sp)      \n"
        "la   t0, g_traps    \n"
        "lw   t1, 0(t0)      \n"
        "addi t1, t1, 1      \n"
        "sw   t1, 0(t0)      \n"
        "csrr t1, mcause     \n"
        "la   t0, g_mcause   \n"
        "sw   t1, 0(t0)      \n"
        "csrr t1, mepc       \n"
        "la   t0, g_mepc     \n"
        "sw   t1, 0(t0)      \n"
        "csrw mie, zero      \n"
        "lw   t1, 4(sp)      \n"
        "lw   t0, 0(sp)      \n"
        "addi sp, sp, 8      \n"
        "mret                \n"
    );
}

/* Espera o pulso do testbench terminar */
static void espera_mtip_baixar(void) {
    while (csr_read(mip) & MIP_MTIP) { }
}

int main(void) {
    csr_write(mtvec, (uint32_t)&trap_handler);
    csr_clear(mstatus, MSTATUS_MIE);

    /* 1. MIE = 0: espera, acorda e segue sem trap -------------------------------------------------- */
    print_str("WFI: MIE=0\n");
    csr_write(mie, MIP_MTIP);
    IRQ_TRIGGER = (ATRASO << 8) | 1;
    uint32_t c0, c1, mip;
    asm volatile ("csrr %0, mcycle \n wfi \n csrr %1, mip \n csrr %2, mcycle"
                  : "=r"(c0), "=r"(mip), "=r"(c1));
    if (g_traps != 0)                      falha(10);        /* MIE = 0: não pode haver trap */
    if (c1 - c0 < ATRASO - 200)            falha(11);        /* não esperou */
    if (c1 - c0 > ATRASO + 200)            falha(12);        /* demorou a acordar */
    if (!(mip & MIP_MTIP))                 falha(13);        /* acordou sem a interrupção pendente */
    espera_mtip_baixar();

    /* 2. MIE = 1: espera e a interrupção é tomada com mepc = instrução seguinte ------------------- */
    print_str("WFI: MIE=1\n");
    uint32_t apos_wfi;
    csr_write(mie, MIP_MTIP);
    IRQ_TRIGGER = (ATRASO << 8) | 1;
    c0 = csr_read(mcycle);
    csr_set(mstatus, MSTATUS_MIE);
    asm volatile ("wfi            \n"
                  "1:             \n"
                  "la   %0, 1b    \n" : "=r"(apos_wfi));
    csr_clear(mstatus, MSTATUS_MIE);
    c1 = csr_read(mcycle);
    if (g_traps != 1)                      falha(20);
    if (g_mcause != CAUSE_MTI)             falha(21);
    if (g_mepc != apos_wfi)                falha(22);        /* o WFI já tinha sido concluído */
    if (c1 - c0 < ATRASO - 200)            falha(23);
    espera_mtip_baixar();

    /* 3. Interrupção já pendente: não espera e conta como uma instrução --------------------------- */
    print_str("WFI: IRQ pendente\n");
    uint32_t i0, i1, base, com_wfi;
    asm volatile ("csrr %0, minstret \n nop \n csrr %1, minstret" : "=r"(i0), "=r"(i1));
    base = i1 - i0;
    csr_write(mie, MIP_MTIP);
    IRQ_TRIGGER = 0x10 | 1;                                     /* pulso longo: fica pendente no WFI */
    while (!(csr_read(mip) & MIP_MTIP)) { }
    asm volatile ("csrr %0, mcycle   \n"
                  "csrr %1, minstret \n"
                  "wfi               \n"
                  "csrr %2, minstret \n"
                  "csrr %3, mcycle   \n" : "=r"(c0), "=r"(i0), "=r"(i1), "=r"(c1));
    com_wfi = i1 - i0;
    if (c1 - c0 > 40)                      falha(30);        /* esperou sem precisar */
    if (com_wfi != base)                   falha(31);        /* minstret: WFI conta uma vez, como o NOP */
    if (g_traps != 1)                      falha(32);
    csr_write(mie, 0);
    espera_mtip_baixar();

    print_str("WFI OK\n");
    return 0;
}
