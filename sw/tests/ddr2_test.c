/*
 * ddr2_test.c - Teste da DDR2 de 128 MB (etapa 2a do plano da memória, #106).
 *
 * Na Nexys A7:
 *   1. espera a calibração do controlador (bit DDR2_OK do sysid);
 *   2. linhas de endereço: escreve um valor diferente em cada endereço com um só bit ligado (4, 8, ..., 64 MB) e
 *      confere que nenhum sobrescreveu outro (linha de endereço presa ou trocada);
 *   3. bytes e meias palavras: escritas parciais numa palavra e nas vizinhas;
 *   4. os 128 MB inteiros: escreve uma sequência que depende do endereço e confere, medindo os ciclos por palavra;
 *   5. vazão do DMA: copia 16 KB da DDR2 para a RAM e confere.
 *
 * Na Nexys 4 (sem DDR2): o bit da DDR2 no sysid está em 0, e um acesso à região 0xC gera exceção de acesso.
 *
 * Saída: "TESTE PASS" ou "TESTE FAIL <etapa>".
 */

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_dma.h"
#include "hal/hal_irq.h"
#include "hal/hal_soc.h"

#define DDR2      ((volatile uint32_t *)SOC_DDR2_BASE)
#ifdef DDR2_SIM
/* Simulação (make test-sw-soc SW=ddr2_test DDR2=1 APP_DEFS=-DDDR2_SIM): as linhas de endereço continuam cobrindo os
 * 128 MB, mas a varredura completa fica em 16 KB */
#define VARREDURA (16u * 1024u / 4u)
#define BLOCO     (4u * 1024u / 4u)
#define DMA_PAL   256u
#else
#define VARREDURA (SOC_DDR2_SIZE / 4u)
#define BLOCO     (16u * 1024u * 1024u / 4u)            /* Palavras por bloco de 16 MB, para o progresso */
#define DMA_PAL   4096u
#endif
#define PALAVRAS  (SOC_DDR2_SIZE / 4u)
#define RAM_DST   0x80020000u

static volatile uint32_t g_mcause;

static inline uint32_t ciclos(void) { uint32_t v; asm volatile ("csrr %0, mcycle" : "=r"(v)); return v; }

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static void puthex(uint32_t v) {
    static const char d[] = "0123456789ABCDEF";
    hal_uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc(d[(v >> i) & 0xF]);
}

static void falha(const char *etapa) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(etapa);
    hal_uart_puts("\r\n");
    for (;;) { }
}

static inline uint32_t padrao(uint32_t i, uint32_t semente) { return (i * 2654435761u) ^ semente; }

/* Exceção de acesso: guarda a causa e continua na instrução seguinte (load/store de 4 bytes) */
uint32_t hal_irq_exception(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    g_mcause = mcause;
    return mepc + 4;
}

static void sem_ddr2(void) {
    hal_uart_puts("placa sem DDR2: a regiao 0xC deve gerar excecao\r\n");
    g_mcause = 0;
    volatile uint32_t x = DDR2[0];
    (void)x;
    if (g_mcause != 5) falha("load em 0xC sem excecao");
    g_mcause = 0;
    DDR2[1] = 0x1234;
    if (g_mcause != 7) falha("store em 0xC sem excecao");
    hal_uart_puts("TESTE PASS\r\n");
    for (;;) { }
}

int main(void) {
    hal_uart_init();
    hal_irq_init();                                         /* mtvec -> despachante do BSP (exceções) */
    hal_uart_puts("\r\n=== DDR2 TEST ===\r\n");

    if (!hal_soc_has(SOC_FEATURE_DDR2)) sem_ddr2();

    /* 1. Calibração */
    uint32_t c0 = ciclos();
    if (!hal_soc_ddr2_ready(1000)) falha("calibracao");
    hal_uart_puts("calibrada (espera de "); putdec((ciclos() - c0) / (SOC_CLK_HZ / 1000000u)); hal_uart_puts(" us)\r\n");

    /* 2. Linhas de endereço: palavra 0 e as palavras 2^k */
    DDR2[0] = 0xA5A5A5A5u;
    for (uint32_t k = 1; k < PALAVRAS; k <<= 1) DDR2[k] = ~k;
    if (DDR2[0] != 0xA5A5A5A5u) falha("linha de endereco (palavra 0)");
    for (uint32_t k = 1; k < PALAVRAS; k <<= 1) {
        if (DDR2[k] != ~k) { hal_uart_puts("palavra "); puthex(k); hal_uart_puts("\r\n"); falha("linha de endereco"); }
    }
    hal_uart_puts("linhas de endereco: ok\r\n");

    /* 3. Bytes e meias palavras */
    DDR2[16] = 0x11111111u; DDR2[17] = 0x22222222u; DDR2[18] = 0x33333333u;
    volatile uint8_t  *b = (volatile uint8_t  *)&DDR2[17];
    volatile uint16_t *h = (volatile uint16_t *)&DDR2[17];
    b[0] = 0xAA; b[3] = 0xDD; h[0] = h[0];
    if (DDR2[17] != 0xDD2222AAu || DDR2[16] != 0x11111111u || DDR2[18] != 0x33333333u) falha("bytes");
    h[1] = 0xBEEF;
    if (DDR2[17] != 0xBEEF22AAu || b[1] != 0x22) falha("meias palavras");
    hal_uart_puts("bytes e meias palavras: ok\r\n");

    /* 4. Os 128 MB */
    const uint32_t semente = 0x5EED0000u ^ ciclos();
    hal_uart_puts("escrevendo 128 MB");
    c0 = ciclos();
    for (uint32_t i = 0; i < VARREDURA; i++) {
        DDR2[i] = padrao(i, semente);
        if ((i & (BLOCO - 1)) == BLOCO - 1) hal_uart_putc('.');
    }
    uint32_t c_esc = ciclos() - c0;
    hal_uart_puts("\r\nconferindo");
    c0 = ciclos();
    for (uint32_t i = 0; i < VARREDURA; i++) {
        uint32_t v = DDR2[i];
        if (v != padrao(i, semente)) {
            hal_uart_puts("\r\nendereco "); puthex(SOC_DDR2_BASE + 4 * i);
            hal_uart_puts(" leu "); puthex(v); hal_uart_puts(" esperava "); puthex(padrao(i, semente)); hal_uart_puts("\r\n");
            falha("128 MB");
        }
        if ((i & (BLOCO - 1)) == BLOCO - 1) hal_uart_putc('.');
    }
    uint32_t c_lei = ciclos() - c0;
    hal_uart_puts("\r\nvarredura: ok; ciclos por palavra (com o laco): escrita ");
    putdec(c_esc / (VARREDURA / 100)); hal_uart_puts("/100, leitura "); putdec(c_lei / (VARREDURA / 100)); hal_uart_puts("/100\r\n");

    /* 5. DMA DDR2 -> RAM */
    volatile uint32_t *dst = (volatile uint32_t *)RAM_DST;
    for (uint32_t i = 0; i < DMA_PAL; i++) dst[i] = 0;
    dma_reg_t *dma = (dma_reg_t *)DMA_BASE_ADDR;
    dma->SRC = SOC_DDR2_BASE;
    dma->DST = RAM_DST;
    dma->CNT = DMA_PAL;
    c0 = ciclos();
    dma->CTRL = DMA_CTRL_START;
    while (dma->CTRL & DMA_CTRL_BUSY) { }
    uint32_t c_dma = ciclos() - c0;
    if (dma->CTRL & DMA_CTRL_ERROR) falha("DMA com erro");
    for (uint32_t i = 0; i < DMA_PAL; i++) if (dst[i] != padrao(i, semente)) falha("DMA");
    hal_uart_puts("DMA DDR2 -> RAM: "); putdec(DMA_PAL); hal_uart_puts(" palavras em "); putdec(c_dma);
    hal_uart_puts(" ciclos\r\n");

    hal_uart_puts("TESTE PASS\r\n");
    for (;;) { }
    return 0;
}
