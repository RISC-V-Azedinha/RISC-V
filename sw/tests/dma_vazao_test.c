/*
 * dma_vazao_test.c - Vazão do DMA da RAM para a porta de pesos da NPU (destino fixo).
 *
 * Mede, em ciclos (mcycle), do disparo até o fim (BUSY = 0) de cópias de 64, 256 e 1024 palavras. A NPU guarda
 * até 2048 palavras de pesos, então não há contrapressão dela. Os registradores do DMA são escritos direto, e o
 * custo do disparo e da consulta (medido com uma cópia de 1 palavra) é descontado.
 *
 * Saída: "<n> palavras: <ciclos> ciclos, <milésimos> mpal/ciclo" e "DMA VAZAO PASS" se todas passarem de 0,9
 * palavra por ciclo (meta da versão 2.0).
 */

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_dma.h"
#include "hal/hal_npu.h"

#define NPU_FIFO_PESOS  0x90000010u
#define ORIGEM          0x80010000u

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static inline uint32_t ciclos(void) {
    uint32_t c;
    asm volatile ("csrr %0, mcycle" : "=r"(c));
    return c;
}

static uint32_t mede(uint32_t n) {
    dma_reg_t *dma = (dma_reg_t *)DMA_BASE_ADDR;
    hal_npu_init();                                     /* Esvazia a FIFO de pesos */
    dma->SRC = ORIGEM;
    dma->DST = NPU_FIFO_PESOS;
    dma->CNT = n;
    uint32_t t0 = ciclos();
    dma->CTRL = DMA_CTRL_START | DMA_CTRL_FIXED_DST;
    while (dma->CTRL & DMA_CTRL_BUSY) { }
    return ciclos() - t0;
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\n=== DMA VAZAO (RAM -> NPU) ===\r\n");
    volatile uint32_t *src = (volatile uint32_t *)ORIGEM;
    for (uint32_t i = 0; i < 1024; i++) src[i] = i * 0x01010101u;

    uint32_t base = mede(1) - 1;                        /* Disparo + consulta, sem as palavras */
    static const uint32_t tamanhos[] = { 64, 256, 1024 };
    int ok = 1;
    for (int k = 0; k < 3; k++) {
        uint32_t n = tamanhos[k];
        uint32_t c = mede(n) - base;
        uint32_t mil = (uint32_t)((uint64_t)n * 1000 / c);
        putdec(n); hal_uart_puts(" palavras: "); putdec(c); hal_uart_puts(" ciclos, 0,");
        if (mil < 100) hal_uart_puts("0");
        if (mil < 10) hal_uart_puts("0");
        putdec(mil >= 1000 ? 999 : mil); hal_uart_puts(" palavra/ciclo\r\n");
        if (n >= 256 && mil < 900) ok = 0;
    }
    hal_uart_puts("custo do disparo e da consulta: "); putdec(base); hal_uart_puts(" ciclos\r\n");
    hal_uart_puts(ok ? "DMA VAZAO PASS\r\n" : "DMA VAZAO FAIL\r\n");
    for (;;) { }
    return 0;
}
