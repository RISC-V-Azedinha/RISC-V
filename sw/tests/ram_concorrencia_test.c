/*
 * ram_concorrencia_test.c - A CPU e o DMA na RAM ao mesmo tempo (etapa 1 do plano da memória, #107).
 *
 * Mede, com o mcycle e o minstret:
 *   1. a CPU sozinha: um laço de loads e stores num vetor da RAM;
 *   2. o DMA sozinho: uma cópia RAM -> RAM de 16 K palavras;
 *   3. os dois juntos: o DMA começa a cópia e a CPU roda o mesmo laço, inteiro dentro da cópia (o laço é curto
 *      para isso); depois a CPU espera o DMA terminar, só consultando o registrador dele (pelo APB, fora da RAM).
 *
 * Com a RAM de porta única para os dados (o bus_mux2, DMA primeiro), a CPU para enquanto o DMA copia. Com a RAM
 * em bancos, os dois só se esperam quando pedem o mesmo banco no mesmo ciclo.
 *
 * Saída: os ciclos de cada fase, o CPI do laço e a vazão do DMA, e "TESTE PASS" se as duas cópias conferirem.
 */

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_dma.h"

#define ORIGEM   0x80010000u
#define DESTINO  0x80020000u
#define PALAVRAS (16u * 1024u)
#define VETOR    512u
#define VOLTAS   1u

static volatile uint32_t g_vetor[VETOR];

static inline uint32_t ciclos(void)     { uint32_t v; asm volatile ("csrr %0, mcycle"   : "=r"(v)); return v; }
static inline uint32_t instrucoes(void) { uint32_t v; asm volatile ("csrr %0, minstret" : "=r"(v)); return v; }

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

/* Imprime a/b com duas casas */
static void putrazao(uint32_t a, uint32_t b) {
    uint32_t c = (uint32_t)((uint64_t)a * 100 / b);
    putdec(c / 100);
    hal_uart_putc(',');
    if (c % 100 < 10) hal_uart_putc('0');
    putdec(c % 100);
}

/* Laço de memória: cada iteração lê duas palavras e escreve uma */
static uint32_t __attribute__((noinline)) laco(void) {
    uint32_t acc = 0;
    for (uint32_t v = 0; v < VOLTAS; v++) {
        for (uint32_t i = 1; i < VETOR; i++) {
            uint32_t x = g_vetor[i] * 3u + g_vetor[i - 1];
            g_vetor[i] = x;
            acc ^= x;
        }
    }
    return acc;
}

static void dma_inicia(void) {
    dma_reg_t *dma = (dma_reg_t *)DMA_BASE_ADDR;
    dma->SRC = ORIGEM;
    dma->DST = DESTINO;
    dma->CNT = PALAVRAS;
    dma->CTRL = DMA_CTRL_START;
}

static int dma_ocupado(void) {
    return ((dma_reg_t *)DMA_BASE_ADDR)->CTRL & DMA_CTRL_BUSY;
}

static int confere_copia(uint32_t semente) {
    volatile uint32_t *dst = (volatile uint32_t *)DESTINO;
    for (uint32_t i = 0; i < PALAVRAS; i++)
        if (dst[i] != i * 2654435761u + semente) return 0;
    return 1;
}

static void prepara(uint32_t semente) {
    volatile uint32_t *src = (volatile uint32_t *)ORIGEM;
    volatile uint32_t *dst = (volatile uint32_t *)DESTINO;
    for (uint32_t i = 0; i < PALAVRAS; i++) { src[i] = i * 2654435761u + semente; dst[i] = 0; }
    for (uint32_t i = 0; i < VETOR; i++) g_vetor[i] = i;
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\n=== RAM: CPU E DMA AO MESMO TEMPO ===\r\n");
    int ok = 1;

    /* 1. CPU sozinha */
    prepara(1);
    uint32_t i0 = instrucoes(), c0 = ciclos();
    uint32_t chk1 = laco();
    uint32_t c_cpu = ciclos() - c0, n_cpu = instrucoes() - i0;

    /* 2. DMA sozinho */
    c0 = ciclos();
    dma_inicia();
    while (dma_ocupado()) { }
    uint32_t c_dma = ciclos() - c0;
    ok &= confere_copia(1);

    /* 3. Os dois juntos */
    prepara(2);
    c0 = ciclos();
    dma_inicia();
    i0 = instrucoes();
    uint32_t c1 = ciclos();
    uint32_t chk2 = laco();
    uint32_t c_cpu2 = ciclos() - c1, n_cpu2 = instrucoes() - i0;
    int dentro = dma_ocupado();                          /* O laço terminou antes da cópia? */
    while (dma_ocupado()) { }
    uint32_t c_dma2 = ciclos() - c0;
    ok &= confere_copia(2) && chk1 == chk2;

    hal_uart_puts("cpu sozinha: "); putdec(c_cpu); hal_uart_puts(" ciclos, CPI "); putrazao(c_cpu, n_cpu);
    hal_uart_puts("\r\ndma sozinho: "); putdec(PALAVRAS); hal_uart_puts(" palavras em "); putdec(c_dma);
    hal_uart_puts(" ciclos ("); putrazao(PALAVRAS, c_dma); hal_uart_puts(" palavra/ciclo)\r\n");
    hal_uart_puts("cpu com dma: "); putdec(c_cpu2); hal_uart_puts(" ciclos, CPI "); putrazao(c_cpu2, n_cpu2);
    hal_uart_puts(" (x"); putrazao(c_cpu2, c_cpu); hal_uart_puts(")\r\n");
    hal_uart_puts("dma com cpu: "); putdec(c_dma2); hal_uart_puts(" ciclos ("); putrazao(PALAVRAS, c_dma2);
    hal_uart_puts(" palavra/ciclo)\r\n");
    if (!dentro) hal_uart_puts("aviso: o laco terminou depois da copia\r\n");
    hal_uart_puts(ok ? "TESTE PASS\r\n" : "TESTE FAIL\r\n");
    for (;;) { }
    return 0;
}
