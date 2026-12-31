/*
 * ddr2_test.c - Teste da DDR2 de 128 MB e da cache dela (etapas 2a e 2b do plano da memória, #106).
 *
 * Na Nexys A7:
 *   1. espera a calibração do controlador (bit DDR2_OK do sysid);
 *   2. linhas de endereço: escreve um valor diferente em cada endereço com um só bit ligado (4, 8, ..., 64 MB) e
 *      confere que nenhum sobrescreveu outro (linha de endereço presa ou trocada);
 *   3. bytes e meias palavras: escritas parciais numa palavra e nas vizinhas;
 *   4. os 128 MB inteiros: escreve uma sequência que depende do endereço e confere, medindo os ciclos por palavra;
 *   5. vazão do DMA: copia 16 KB da DDR2 para a RAM e confere;
 *   6. acertos da cache (etapa 2b): soma 4 KB já na cache e compara com a mesma soma na RAM;
 *   7. coerência: a CPU suja linhas na cache, o DMA copia da RAM por cima (acertos e faltas) e a CPU confere;
 *   8. código na DDR2 (etapa 2c): uma rotina escrita pela CPU (pelos dados) é executada de lá, e o tempo é
 *      comparado com o da mesma rotina na RAM.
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
#define CODIGO_DDR (SOC_DDR2_BASE + 0x100000u)   /* 1 MB adiante: fora das regiões das etapas anteriores */
#define CODIGO_RAM 0x80028000u                   /* depois do destino do DMA */
#define ACERTO_PAL 1024u                 /* 4 KB: cabem na cache de 8 KB */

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

    /* 6. Acertos: 4 KB lidos uma vez (vêm para a cache) e somados de novo; a mesma soma na RAM */
    volatile uint32_t *ram = (volatile uint32_t *)RAM_DST;
    uint32_t soma = 0, soma_r = 0;
    for (uint32_t i = 0; i < ACERTO_PAL; i++) soma += DDR2[i];
    c0 = ciclos();
    for (uint32_t i = 0; i < ACERTO_PAL; i++) soma_r += DDR2[i];
    uint32_t c_hit = ciclos() - c0;
    if (soma_r != soma) falha("acertos");
    c0 = ciclos();
    for (uint32_t i = 0; i < ACERTO_PAL; i++) soma_r += ram[i];
    uint32_t c_ram = ciclos() - c0;
    hal_uart_puts("acertos: "); putdec(ACERTO_PAL); hal_uart_puts(" leituras em "); putdec(c_hit);
    hal_uart_puts(" ciclos (na RAM: "); putdec(c_ram); hal_uart_puts(")\r\n");

    /* 7. Coerência: a CPU suja a primeira metade da região (linhas na cache), e o DMA copia por cima a região
     * inteira, vinda da RAM: escritas que acertam (metade suja) e que faltam (direto na DDR2) */
    for (uint32_t i = 0; i < DMA_PAL / 2; i++) DDR2[i] = ~padrao(i, semente);
    for (uint32_t i = 0; i < DMA_PAL; i++) ram[i] = padrao(i, semente ^ 0xA5A5A5A5u);
    dma->SRC = RAM_DST;
    dma->DST = SOC_DDR2_BASE;
    dma->CNT = DMA_PAL;
    dma->CTRL = DMA_CTRL_START;
    while (dma->CTRL & DMA_CTRL_BUSY) { }
    if (dma->CTRL & DMA_CTRL_ERROR) falha("DMA RAM -> DDR2 com erro");
    for (uint32_t i = 0; i < DMA_PAL; i++) if (DDR2[i] != padrao(i, semente ^ 0xA5A5A5A5u)) falha("coerencia");
    hal_uart_puts("coerencia CPU/DMA: ok\r\n");

    /* 8. Código na DDR2: soma de n a 1, num laço de 3 instruções (codificação conferida com o montador) */
    static const uint32_t rotina[] = {
        0x00000293u,    /* li   t0, 0       */
        0x00a282b3u,    /* add  t0, t0, a0  */
        0xfff50513u,    /* addi a0, a0, -1  */
        0xfe051ce3u,    /* bnez a0, -8      */
        0x00028513u,    /* mv   a0, t0      */
        0x00008067u,    /* ret              */
    };
    typedef uint32_t (*soma_t)(uint32_t);
    volatile uint32_t *cd = (volatile uint32_t *)CODIGO_DDR, *cr = (volatile uint32_t *)CODIGO_RAM;
    for (uint32_t i = 0; i < sizeof rotina / 4; i++) { cd[i] = rotina[i]; cr[i] = rotina[i]; }
    asm volatile (".word 0x0000100f" ::: "memory");   /* fence.i, sem depender do Zifencei no -march */
    const uint32_t n = 1000u, esperado = n * (n + 1u) / 2u;
    c0 = ciclos();
    uint32_t r1 = ((soma_t)CODIGO_DDR)(n);
    uint32_t c_ddr = ciclos() - c0;
    c0 = ciclos();
    uint32_t r2 = ((soma_t)CODIGO_RAM)(n);
    uint32_t c_cr = ciclos() - c0;
    if (r1 != esperado || r2 != esperado) falha("codigo na DDR2");
    hal_uart_puts("codigo na DDR2: ok; laco de "); putdec(n); hal_uart_puts(" voltas em "); putdec(c_ddr);
    hal_uart_puts(" ciclos (na RAM: "); putdec(c_cr); hal_uart_puts(")\r\n");

    hal_uart_puts("TESTE PASS\r\n");
    for (;;) { }
    return 0;
}
