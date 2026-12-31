// fs_test.c - Armazenamento (fs.h): FAT, LittleFS, chave-valor e relógio, num disco na DDR2.
//
// Não usa o cartão: as partições ficam num disco de 14 MB na DDR2 (fs_disco_ram), acessado só pelo DMA. O
// mesmo código roda sobre o cartão com fs_usar(&fs_disco_sd).
//
//   1. formata (MBR, FAT de 8 MB e LittleFS de 2 MB) e monta;
//   2. FAT: diretório, arquivo de 64 KB (gravado, lido e conferido, com a taxa), CSV com f_printf, data do
//      arquivo pelo relógio, listagem; deixa /OLA.TXT para o computador conferir;
//   3. LittleFS: chave-valor (texto, número, troca por um valor maior e por um menor, apagar) e um arquivo de
//      20 KB;
//   4. relógio: acerta 2026-12-31 23:59:58 e confere a virada do ano;
//   5. desmonta, monta de novo e confere que tudo continua lá.
//
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Depois, fica num modo de ponte pela UART, para o computador
// ler e gravar setores do disco (tools de verificação):
//   'D' bloco n  -> n blocos de 512 bytes e a soma (32 bits) dos bytes
//   'W' bloco n  -> para cada bloco: 512 bytes do computador, resposta 'K'
//   'L'          -> monta de novo, lista a raiz da FAT e mostra /PC.TXT
// (bloco e n em 32 bits little endian). Placa (Nexys A7): make upload SW=fs_test.

#include <stdint.h>
#include <string.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_soc.h"
#include "fs.h"
#include "kv.h"
#include "relogio.h"

#define DISCO_BASE      (SOC_DDR2_BASE + (64u << 20))   /* 64 MB dentro da DDR2: a CPU não usa essa faixa */
#define DISCO_BLOCOS    (14u << 11)                     /* 14 MB */

static uint8_t g_buf[4096] __attribute__((aligned(4)));
static uint8_t g_cmp[4096] __attribute__((aligned(4)));

static inline uint32_t ciclos(void) { uint32_t v; asm volatile ("csrr %0, mcycle" : "=r"(v)); return v; }

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static void falha(const char *m, int r) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(m);
    hal_uart_puts(" (");
    if (r < 0) { hal_uart_putc('-'); r = -r; }
    putdec((uint32_t)r);
    hal_uart_puts(")\r\n");
    while (1);
}

static void confere(int ok, const char *m) { if (!ok) falha(m, 0); }

static void taxa(const char *o, uint32_t bytes, uint32_t c) {
    uint32_t dmms = c / (SOC_CLK_HZ / 10000u);
    hal_uart_puts(o);
    putdec((bytes >> 10) * 10000u / (dmms ? dmms : 1));
    hal_uart_puts(" KB/s\r\n");
}

static uint8_t padrao(uint32_t i) { return (uint8_t)((i * 37u) ^ (i >> 8)); }

static void testa_fat(void) {
    FIL f;
    UINT n;
    FRESULT r;

    DWORD livres;
    FATFS *fs;
    r = f_getfree("0:", &livres, &fs);
    if (r != FR_OK) falha("f_getfree", r);
    hal_uart_puts(fs_fat.fs_type == FS_FAT32 ? "FAT32" : fs_fat.fs_type == FS_FAT16 ? "FAT16" : "FAT12");
    hal_uart_puts(", ");
    putdec(livres * fs->csize / 2);
    hal_uart_puts(" KB livres\r\n");

    r = f_mkdir("/dados");
    if (r != FR_OK && r != FR_EXIST) falha("f_mkdir", r);

    // 64 KB em pedaços de 4 KB
    r = f_open(&f, "/dados/teste.bin", FA_WRITE | FA_CREATE_ALWAYS);
    if (r != FR_OK) falha("f_open escrita", r);
    uint32_t c0 = ciclos();
    for (uint32_t k = 0; k < 16; k++) {
        for (uint32_t i = 0; i < sizeof g_buf; i++) g_buf[i] = padrao(k * sizeof g_buf + i);
        r = f_write(&f, g_buf, sizeof g_buf, &n);
        if (r != FR_OK || n != sizeof g_buf) falha("f_write", r);
    }
    r = f_close(&f);
    if (r != FR_OK) falha("f_close", r);
    taxa("FAT, escrita de 64 KB: ", 65536, ciclos() - c0);

    r = f_open(&f, "/dados/teste.bin", FA_READ);
    if (r != FR_OK) falha("f_open leitura", r);
    confere(f_size(&f) == 65536, "tamanho");
    c0 = ciclos();
    for (uint32_t k = 0; k < 16; k++) {
        r = f_read(&f, g_buf, sizeof g_buf, &n);
        if (r != FR_OK || n != sizeof g_buf) falha("f_read", r);
        for (uint32_t i = 0; i < sizeof g_buf; i++)
            if (g_buf[i] != padrao(k * sizeof g_buf + i)) falha("conteudo da FAT", (int)(k * 4096 + i));
    }
    taxa("FAT, leitura de 64 KB: ", 65536, ciclos() - c0);
    f_close(&f);

    // CSV, com o texto pelo f_printf; a data do arquivo vem do relógio
    r = f_open(&f, "/dados/log.csv", FA_WRITE | FA_CREATE_ALWAYS);
    if (r != FR_OK) falha("f_open csv", r);
    f_printf(&f, "amostra,valor\n");
    for (int i = 0; i < 5; i++) f_printf(&f, "%d,%d\n", i, i * i);
    f_close(&f);
    FILINFO fi;
    r = f_stat("/dados/log.csv", &fi);
    if (r != FR_OK) falha("f_stat", r);
    confere(fi.fsize == 14 + 4 * 4 + 5, "tamanho do csv");      /* cabeçalho, "0,0\n" ... "4,16\n" */
    confere((fi.fdate >> 9) + 1980 == 2026 && ((fi.fdate >> 5) & 15) == 12 && (fi.fdate & 31) == 31,
            "data do arquivo");

    r = f_open(&f, "/OLA.TXT", FA_WRITE | FA_CREATE_ALWAYS);
    if (r != FR_OK) falha("f_open ola", r);
    f_puts("Escrito pela placa (FatFs no SoC RISC-V)\n", &f);
    f_close(&f);

    // Listagem
    DIR d;
    r = f_opendir(&d, "/dados");
    if (r != FR_OK) falha("f_opendir", r);
    int itens = 0;
    while (f_readdir(&d, &fi) == FR_OK && fi.fname[0]) itens++;
    f_closedir(&d);
    confere(itens == 2, "itens em /dados");
    hal_uart_puts("FAT: ok\r\n");
}

static void testa_lfs(void) {
    char s[40];
    confere(kv_get("nada", s, sizeof s) == KV_NAO_EXISTE, "kv inexistente");
    confere(kv_set("nome", "azedinha", 8) == KV_OK, "kv_set");
    confere(kv_get("nome", s, sizeof s) == 8 && memcmp(s, "azedinha", 8) == 0, "kv_get");
    confere(kv_set("nome", "processador RISC-V", 18) == KV_OK, "kv_set maior");
    confere(kv_get("nome", s, sizeof s) == 18 && memcmp(s, "processador RISC-V", 18) == 0, "kv_get maior");
    confere(kv_set("nome", "soc", 3) == KV_OK, "kv_set menor");
    confere(kv_get("nome", s, sizeof s) == 3 && memcmp(s, "soc", 3) == 0, "kv_get menor");
    confere(kv_set_u32("contador", 41) == KV_OK && kv_get_u32("contador", 0) == 41, "kv u32");
    confere(kv_set("apagar", "x", 1) == KV_OK && kv_del("apagar") == KV_OK, "kv_del");
    confere(kv_get("apagar", s, sizeof s) == KV_NAO_EXISTE, "kv apagado");
    confere(kv_set("a/b", "x", 1) == KV_ERRO, "chave com barra");

    static fs_lfs_arq_t a;
    confere(fs_lfs_abrir(&a, "/grande", LFS_O_WRONLY | LFS_O_CREAT | LFS_O_TRUNC) == 0, "lfs abrir");
    uint32_t c0 = ciclos();
    for (uint32_t k = 0; k < 5; k++) {
        for (uint32_t i = 0; i < sizeof g_buf; i++) g_buf[i] = padrao(k * sizeof g_buf + i + 7);
        confere(lfs_file_write(&fs_lfs, &a.arq, g_buf, sizeof g_buf) == (lfs_ssize_t)sizeof g_buf, "lfs write");
    }
    confere(lfs_file_close(&fs_lfs, &a.arq) == 0, "lfs close");
    taxa("LittleFS, escrita de 20 KB: ", 20480, ciclos() - c0);
    confere(fs_lfs_abrir(&a, "/grande", LFS_O_RDONLY) == 0, "lfs abrir leitura");
    for (uint32_t k = 0; k < 5; k++) {
        confere(lfs_file_read(&fs_lfs, &a.arq, g_cmp, sizeof g_cmp) == (lfs_ssize_t)sizeof g_cmp, "lfs read");
        for (uint32_t i = 0; i < sizeof g_cmp; i++)
            if (g_cmp[i] != padrao(k * sizeof g_cmp + i + 7)) falha("conteudo do LittleFS", (int)i);
    }
    lfs_file_close(&fs_lfs, &a.arq);
    hal_uart_puts("LittleFS e chave-valor: ok\r\n");
}

static void testa_relogio(void) {
    relogio_t t;
    char s[20];
    confere(!relogio_ler_texto("2026-02-30 10:00:00", &t), "data invalida aceita");
    confere(relogio_ler_texto("2026-12-31 23:59:58", &t) && relogio_acertar(&t), "acertar");
    uint32_t c0 = ciclos();
    while (ciclos() - c0 < 3u * SOC_CLK_HZ);
    confere(relogio_agora(&t), "agora");
    relogio_texto(&t, s);
    hal_uart_puts("relogio: ");
    hal_uart_puts(s);
    hal_uart_puts("\r\n");
    confere(t.ano == 2027 && t.mes == 1 && t.dia == 1 && t.hora == 0 && t.min == 0 && t.seg == 1, "virada do ano");
    confere(relogio_salvar(), "relogio_salvar");
    uint32_t e;
    confere(kv_get("relogio", &e, sizeof e) == 4 && e == relogio_epoch(), "relogio no LittleFS");
}

static void testa_remontagem(void) {
    fs_desmontar();
    int r = fs_montar();
    if (r != FS_OK) falha("montar de novo", r);
    FILINFO fi;
    confere(f_stat("/dados/teste.bin", &fi) == FR_OK && fi.fsize == 65536, "arquivo da FAT depois de montar");
    char s[8];
    confere(kv_get("nome", s, sizeof s) == 3 && memcmp(s, "soc", 3) == 0, "kv depois de montar");
    confere(kv_get_u32("contador", 0) == 41, "u32 depois de montar");
    hal_uart_puts("remontagem: ok\r\n");
}

/* ------------------------------------------------------------------------------------------------------------ */
/* Ponte pela UART                                                                                              */
/* ------------------------------------------------------------------------------------------------------------ */

static uint32_t rx32(void) {
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) v |= (uint32_t)(uint8_t)hal_uart_getc() << (8 * i);
    return v;
}

static void lista(void) {
    int r = fs_montar();
    if (r != FS_OK) { hal_uart_puts("montar: erro\r\n"); return; }
    DIR d;
    FILINFO fi;
    if (f_opendir(&d, "/") == FR_OK) {
        while (f_readdir(&d, &fi) == FR_OK && fi.fname[0]) {
            hal_uart_puts(fi.fattrib & AM_DIR ? "  [dir] " : "  ");
            hal_uart_puts(fi.fname);
            hal_uart_puts(" ");
            putdec(fi.fsize);
            hal_uart_puts("\r\n");
        }
        f_closedir(&d);
    }
    FIL f;
    UINT n;
    if (f_open(&f, "/PC.TXT", FA_READ) == FR_OK) {
        hal_uart_puts("PC.TXT: ");
        while (f_read(&f, g_buf, 64, &n) == FR_OK && n) for (UINT i = 0; i < n; i++) hal_uart_putc(g_buf[i]);
        f_close(&f);
        hal_uart_puts("\r\n");
    }
    hal_uart_puts("FIM_L\r\n");
}

static void ponte(void) {
    const fs_disco_t *d = fs_disco();
    for (;;) {
        char c = hal_uart_getc();
        if (c == 'D') {
            uint32_t b = rx32(), n = rx32(), soma = 0;
            for (uint32_t i = 0; i < n; i++) {
                d->ler(b + i, g_buf, 1);
                for (uint32_t k = 0; k < HAL_SD_BLOCO; k++) { hal_uart_putc((char)g_buf[k]); soma += g_buf[k]; }
            }
            for (int k = 0; k < 4; k++) hal_uart_putc((char)(soma >> (8 * k)));
        } else if (c == 'W') {
            uint32_t b = rx32(), n = rx32();
            fs_desmontar();
            for (uint32_t i = 0; i < n; i++) {
                for (uint32_t k = 0; k < HAL_SD_BLOCO; k++) g_buf[k] = (uint8_t)hal_uart_getc();
                d->escrever(b + i, g_buf, 1);
                hal_uart_putc('K');
            }
        } else if (c == 'L') {
            lista();
        }
    }
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nfs_test: FAT, LittleFS, chave-valor e relogio (disco na DDR2)\r\n");
    if (!hal_soc_has(SOC_FEATURE_DDR2)) { hal_uart_puts("placa sem DDR2\r\n"); falha("sem DDR2", 0); }
    uint32_t t0 = ciclos();
    while (!(SYSID_REG_STATUS & 1u) && ciclos() - t0 < SOC_CLK_HZ / 10);      /* Calibração do MIG */

    fs_usar(fs_disco_ram(DISCO_BASE, DISCO_BLOCOS));
    relogio_t t;
    relogio_ler_texto("2026-12-31 12:00:00", &t);
    relogio_acertar(&t);

    uint32_t c0 = ciclos();
    int r = fs_formatar(2);
    if (r != FS_OK) falha("fs_formatar", r);
    hal_uart_puts("formatado e montado em ");
    putdec((ciclos() - c0) / (SOC_CLK_HZ / 1000u));
    hal_uart_puts(" ms\r\n");

    testa_fat();
    testa_lfs();
    testa_relogio();
    testa_remontagem();
    hal_uart_puts("TESTE PASS\r\n");
    ponte();
}
