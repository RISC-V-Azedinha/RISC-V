// sd_test.c - Cartão microSD como dispositivo de blocos (hal_sd).
//
// Sem apagar nada do cartão:
//   1. inicializa e mostra o tamanho e a tabela de partições (MBR), e procura o último bloco legível (há
//      cartões falsificados que anunciam mais do que têm);
//   2. mede a leitura de 1 MB do início do cartão, em blocos de 64 (CMD18);
//   3. nos últimos 64 blocos do cartão: guarda o conteúdo, grava um padrão (CMD25 e CMD24), lê de volta e
//      confere, e grava o conteúdo original de novo.
// Uma queda de energia no passo 3 deixa os últimos 64 blocos com o padrão; num cartão formatado no computador,
// é o fim da partição, quase sempre livre.
//
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Placa: make upload SW=sd_test.

#include <stdint.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_sd.h"

#define LOTE     64u                            /* Blocos por comando (32 KB) */

static uint8_t g_orig[LOTE * HAL_SD_BLOCO];
static uint8_t g_buf[LOTE * HAL_SD_BLOCO];

static inline uint32_t ciclos(void) { uint32_t v; asm volatile ("csrr %0, mcycle" : "=r"(v)); return v; }

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static void puthex8(uint32_t v) {
    static const char d[] = "0123456789ABCDEF";
    hal_uart_putc(d[(v >> 4) & 0xF]);
    hal_uart_putc(d[v & 0xF]);
}

static void falha(const char *m, int r) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(m);
    hal_uart_puts(" (");
    putdec((uint32_t)-r);
    hal_uart_puts(")\r\n");
    while (1);
}

static uint32_t le32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }

/* KB/s a partir de bytes e ciclos a 100 MHz */
static void taxa(uint32_t bytes, uint32_t c) {
    uint32_t dmms = c / (SOC_CLK_HZ / 10000u);             /* Décimos de milissegundo (sem divisão de 64 bits) */
    putdec((bytes >> 10) * 10000u / (dmms ? dmms : 1));
    hal_uart_puts(" KB/s\r\n");
}

static uint32_t padrao(uint32_t i, uint32_t semente) { return (i * 2654435761u) ^ semente; }

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsd_test: cartao microSD (hal_sd)\r\n");

    if (!hal_sd_presente()) { hal_uart_puts("sem cartao no slot\r\n"); falha("sem cartao", 1); }
    uint32_t c0 = ciclos();
    int r = hal_sd_init();
    if (r != HAL_SD_OK) falha("init", r);
    uint32_t n = hal_sd_blocos();
    hal_uart_puts("inicializado em ");
    putdec((ciclos() - c0) / (SOC_CLK_HZ / 1000u));
    hal_uart_puts(" ms; ");
    putdec(n >> 11);
    hal_uart_puts(" MB (");
    putdec(n);
    hal_uart_puts(" blocos)\r\n");

    // 1. MBR
    r = hal_sd_ler(0, g_buf, 1);
    if (r != HAL_SD_OK) falha("ler MBR", r);
    if (g_buf[510] == 0x55 && g_buf[511] == 0xAA) {
        for (int i = 0; i < 4; i++) {
            const uint8_t *e = g_buf + 446 + 16 * i;
            if (e[4] == 0) continue;
            hal_uart_puts("particao ");
            putdec(i + 1);
            hal_uart_puts(": tipo 0x");
            puthex8(e[4]);
            hal_uart_puts(", bloco ");
            putdec(le32(e + 8));
            hal_uart_puts(", ");
            putdec(le32(e + 12) >> 11);
            hal_uart_puts(" MB\r\n");
        }
    } else {
        hal_uart_puts("sem tabela de particoes\r\n");
    }

    // 2. Leitura de 1 MB
    c0 = ciclos();
    for (uint32_t b = 0; b < 2048; b += LOTE) {
        r = hal_sd_ler(b, g_buf, LOTE);
        if (r != HAL_SD_OK) falha("leitura de 1 MB", r);
    }
    hal_uart_puts("leitura (CMD18): ");
    taxa(1u << 20, ciclos() - c0);

    // Capacidade real: há cartões que anunciam mais do que têm. Busca binária pelo último bloco que o cartão lê
    // sem acusar "fora da faixa" (o CMD13 do hal_sd)
    uint32_t lo = 0, hi = n;
    while (hi - lo > 1) {
        uint32_t m = lo + (hi - lo) / 2;
        if (hal_sd_ler(m, g_buf, 1) == HAL_SD_OK) lo = m; else hi = m;
    }
    if (hi != n) {
        hal_uart_puts("ATENCAO: o cartao so le ate o bloco ");
        putdec(lo);
        hal_uart_puts(" (");
        putdec((lo + 1) >> 11);
        hal_uart_puts(" MB), menos do que anuncia\r\n");
    }
    if (hal_sd_ler(n, g_buf, 1) != HAL_SD_FORA) falha("bloco alem do fim aceito", 1);

    // 3. Escrita nos últimos blocos legíveis, com o conteúdo restaurado no fim
    uint32_t base = lo + 1 - LOTE;
    r = hal_sd_ler(base, g_orig, LOTE);
    if (r != HAL_SD_OK) falha("guardar", r);

    uint32_t semente = ciclos();
    uint32_t *w = (uint32_t *)g_buf;
    for (uint32_t i = 0; i < LOTE * HAL_SD_BLOCO / 4; i++) w[i] = padrao(i, semente);
    c0 = ciclos();
    r = hal_sd_escrever(base, g_buf, LOTE);
    uint32_t c = ciclos() - c0;
    if (r != HAL_SD_OK) falha("escrita CMD25", r);
    hal_uart_puts("escrita (CMD25): ");
    taxa(LOTE * HAL_SD_BLOCO, c);

    w[5] ^= 0xFFFFFFFFu;                                   /* Um bloco avulso por cima (CMD24) */
    r = hal_sd_escrever(base, g_buf, 1);
    if (r != HAL_SD_OK) falha("escrita CMD24", r);

    for (uint32_t i = 0; i < LOTE * HAL_SD_BLOCO / 4; i++) w[i] = 0;
    r = hal_sd_ler(base, g_buf, LOTE);
    if (r != HAL_SD_OK) falha("leitura de volta", r);
    int erros = 0;
    for (uint32_t i = 0; i < LOTE * HAL_SD_BLOCO / 4; i++) {
        uint32_t e = padrao(i, semente) ^ (i == 5 ? 0xFFFFFFFFu : 0);
        if (w[i] != e) erros++;
    }

    r = hal_sd_escrever(base, g_orig, LOTE);
    if (r != HAL_SD_OK) falha("restaurar", r);
    r = hal_sd_ler(base, g_buf, LOTE);
    if (r != HAL_SD_OK) falha("conferir restauro", r);
    for (uint32_t i = 0; i < LOTE * HAL_SD_BLOCO; i++)
        if (g_buf[i] != g_orig[i]) falha("restauro diferente", 2);

    if (erros) falha("padrao lido diferente", erros);
    hal_uart_puts("escrita e leitura conferidas; conteudo original restaurado\r\n");
    hal_uart_puts("TESTE PASS\r\n");
    while (1);
}
