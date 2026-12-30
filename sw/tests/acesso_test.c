/*
 * acesso_test.c - Exceções de acesso na placa (v2.0: crossbar AXI4-Lite e ponte APB).
 *
 * Um acesso a uma região sem subordinado volta com DECERR do crossbar e vira exceção no núcleo. O programa define
 * o seu hal_irq_exception (o padrão da HAL informa e para), guarda a causa e continua. Confere:
 *   1. load  em 0xB0000000: load access fault (mcause 5), mtval = endereço, destino inalterado;
 *   2. store em 0xB0000004: store access fault (mcause 7);
 *   3. salto para 0xB0000100: instruction access fault (mcause 1), mepc = mtval = endereço;
 *   4. os periféricos continuam respondendo depois das exceções.
 */

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_irq.h"

#define REGIAO_VAZIA 0xB0000000u

volatile uint32_t g_traps, g_mcause, g_mepc, g_mtval;
volatile uint32_t g_retorno;                 /* Onde continuar depois de uma falha de busca */

uint32_t hal_irq_exception(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    g_traps++;
    g_mcause = mcause;
    g_mepc   = mepc;
    g_mtval  = mtval;
    if (g_retorno) {
        uint32_t r = g_retorno;
        g_retorno = 0;
        return r;
    }
    return mepc + 4;                         /* Pula o load/store que falhou */
}

static void puthex(uint32_t v) {
    static const char dig[] = "0123456789ABCDEF";
    hal_uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc(dig[(v >> i) & 0xF]);
}

static int confere(const char *nome, uint32_t traps, uint32_t mcause, uint32_t mtval) {
    int ok = g_traps == traps && g_mcause == mcause && g_mtval == mtval;
    hal_uart_puts(ok ? "  [OK]   " : "  [ERRO] ");
    hal_uart_puts(nome);
    hal_uart_puts(": mcause ");
    puthex(g_mcause);
    hal_uart_puts(", mtval ");
    puthex(g_mtval);
    hal_uart_puts("\r\n");
    return ok ? 0 : 1;
}

int main(void) {
    hal_uart_init();
    hal_irq_init();                          /* mtvec -> despachante do BSP */
    hal_uart_puts("\r\n=== ACESSO TEST (excecoes de acesso) ===\r\n");
    int erros = 0;

    /* 1. Load */
    uint32_t valor = 0x5A5A5A5A;
    asm volatile ("lw %0, 0(%1)" : "+r"(valor) : "r"(REGIAO_VAZIA) : "memory");
    erros += confere("load", 1, 5, REGIAO_VAZIA);
    if (valor != 0x5A5A5A5A) { hal_uart_puts("  [ERRO] o load com erro escreveu no registrador\r\n"); erros++; }

    /* 2. Store */
    asm volatile ("sw %0, 0(%1)" :: "r"(0x1234u), "r"(REGIAO_VAZIA + 4) : "memory");
    erros += confere("store", 2, 7, REGIAO_VAZIA + 4);

    /* 3. Busca: o tratador volta para o rótulo 2 */
    uint32_t volta;
    asm volatile (
        "la   %0, 2f        \n"
        "la   t0, g_retorno \n"
        "sw   %0, 0(t0)     \n"
        "jalr ra, 0(%1)     \n"
        "2:                 \n"
        : "=&r"(volta) : "r"(REGIAO_VAZIA + 0x100) : "t0", "ra", "memory");
    erros += confere("busca", 3, 1, REGIAO_VAZIA + 0x100);
    if (g_mepc != REGIAO_VAZIA + 0x100) { hal_uart_puts("  [ERRO] mepc da falha de busca\r\n"); erros++; }

    /* 4. O sistema continua de pé */
    hal_uart_puts("  UART respondendo depois das excecoes\r\n");

    hal_uart_puts(erros == 0 ? "ACESSO TEST PASS\r\n" : "ACESSO TEST FAIL\r\n");
    for (;;) { }
    return 0;
}
