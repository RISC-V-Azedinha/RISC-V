// lfs_queda_test.c - O LittleFS (e o chave-valor) depois de resets no meio das escritas.
//
// Disco de 14 MB na DDR2 (fs_disco_ram, só pelo DMA): as escritas vão direto à memória e sobrevivem a um reset
// da CPU, como as de um cartão a uma queda de energia. O computador reseta a placa em momentos aleatórios
// (tools: upload.py reseta pelo controlador de depuração) e manda o programa de novo; a cada início, o programa
// confere o que ficou:
//   - /serie tem os números 1, 2, ..., k (4 bytes cada), sem buracos nem lixo;
//   - a chave "n" do chave-valor vale k ou k - 1 (o reset pode cair entre as duas gravações);
//   - /bloco (8 KB, refeito a cada volta) está inteiro: a soma no começo confere com o resto.
// Depois continua o laço: acrescenta k + 1 a /serie, grava "n" e refaz /bloco, e escreve "ok n=<k+1>" só depois
// das três gravações. Um valor anunciado tem de estar lá depois do reset.
//
// No primeiro início, o computador manda 'N' (até 1 s depois do "N?") para formatar do zero.
// Saídas: "consistente n=<k> serie=<k'>" ou "TESTE FAIL <motivo>".

#include <stdint.h>
#include <string.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_soc.h"
#include "fs.h"
#include "kv.h"

#define DISCO_BASE      (SOC_DDR2_BASE + (96u << 20))
#define DISCO_BLOCOS    (14u << 11)
#define BLOCO_PALAVRAS  2048u

static uint32_t g_bloco[BLOCO_PALAVRAS];
static fs_lfs_arq_t g_arq;

static inline uint32_t ciclos(void) { uint32_t v; asm volatile ("csrr %0, mcycle" : "=r"(v)); return v; }

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static void falha(const char *m, uint32_t v) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(m);
    hal_uart_puts(" ");
    putdec(v);
    hal_uart_puts("\r\n");
    while (1);
}

/* /serie: confere 1..k e devolve k */
static uint32_t confere_serie(void) {
    int e = fs_lfs_abrir(&g_arq, "/serie", LFS_O_RDONLY);
    if (e == LFS_ERR_NOENT) return 0;
    if (e) falha("abrir /serie", (uint32_t)-e);
    lfs_soff_t tam = lfs_file_size(&fs_lfs, &g_arq.arq);
    if (tam < 0 || tam % 4) falha("tamanho de /serie", (uint32_t)tam);
    uint32_t k = (uint32_t)tam / 4, v;
    for (uint32_t i = 1; i <= k; i++) {
        if (lfs_file_read(&fs_lfs, &g_arq.arq, &v, 4) != 4) falha("ler /serie", i);
        if (v != i) falha("valor em /serie", i);
    }
    lfs_file_close(&fs_lfs, &g_arq.arq);
    return k;
}

static void confere_bloco(void) {
    int e = fs_lfs_abrir(&g_arq, "/bloco", LFS_O_RDONLY);
    if (e == LFS_ERR_NOENT) return;
    if (e) falha("abrir /bloco", (uint32_t)-e);
    if (lfs_file_read(&fs_lfs, &g_arq.arq, g_bloco, sizeof g_bloco) != (lfs_ssize_t)sizeof g_bloco)
        falha("ler /bloco", 0);
    lfs_file_close(&fs_lfs, &g_arq.arq);
    uint32_t soma = 0;
    for (uint32_t i = 1; i < BLOCO_PALAVRAS; i++) soma += g_bloco[i] * i;
    if (soma != g_bloco[0]) falha("soma de /bloco", soma);
}

static void grava_bloco(uint32_t semente) {
    uint32_t soma = 0;
    for (uint32_t i = 1; i < BLOCO_PALAVRAS; i++) {
        semente = semente * 1664525u + 1013904223u;
        g_bloco[i] = semente;
        soma += semente * i;
    }
    g_bloco[0] = soma;
    if (fs_lfs_abrir(&g_arq, "/bloco", LFS_O_WRONLY | LFS_O_CREAT | LFS_O_TRUNC)) falha("abrir /bloco", 1);
    if (lfs_file_write(&fs_lfs, &g_arq.arq, g_bloco, sizeof g_bloco) != (lfs_ssize_t)sizeof g_bloco)
        falha("gravar /bloco", 0);
    if (lfs_file_close(&fs_lfs, &g_arq.arq)) falha("fechar /bloco", 0);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nlfs_queda_test\r\n");
    if (!hal_soc_has(SOC_FEATURE_DDR2)) falha("sem DDR2", 0);
    uint32_t t0 = ciclos();
    while (!(SYSID_REG_STATUS & 1u) && ciclos() - t0 < SOC_CLK_HZ / 10);

    fs_usar(fs_disco_ram(DISCO_BASE, DISCO_BLOCOS));
    hal_uart_puts("N?\r\n");
    int novo = 0;
    t0 = ciclos();
    while (ciclos() - t0 < SOC_CLK_HZ) if (hal_uart_kbhit() && hal_uart_getc() == 'N') { novo = 1; break; }

    int r = novo ? fs_formatar(2) : fs_montar();
    if (r != FS_OK) falha("montar", (uint32_t)-r);

    uint32_t k = confere_serie();
    uint32_t n = kv_get_u32("n", 0);
    if (n != k && n + 1 != k) falha("n fora de /serie", n);
    confere_bloco();
    hal_uart_puts("consistente n=");
    putdec(n);
    hal_uart_puts(" serie=");
    putdec(k);
    hal_uart_puts("\r\n");

    for (;;) {
        k++;
        if (fs_lfs_abrir(&g_arq, "/serie", LFS_O_WRONLY | LFS_O_CREAT | LFS_O_APPEND)) falha("abrir /serie", 1);
        if (lfs_file_write(&fs_lfs, &g_arq.arq, &k, 4) != 4) falha("gravar /serie", k);
        if (lfs_file_close(&fs_lfs, &g_arq.arq)) falha("fechar /serie", k);
        if (kv_set_u32("n", k) != KV_OK) falha("kv_set", k);
        grava_bloco(k);
        hal_uart_puts("ok n=");
        putdec(k);
        hal_uart_puts("\r\n");
    }
}
