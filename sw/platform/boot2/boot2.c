/**
 * @file boot2.c
 * @brief Estágio 2 do boot: carrega /boot/app.img da FAT do cartão.
 *
 * O estágio 1 (Boot ROM, sw/platform/bootloader/boot.c) espera ~1 s pela UART e, sem programa, carrega o que
 * está nos blocos fixos do cartão. Com o estágio 2 gravado ali (make boot2-sd), ele vem para o último 1 MB da
 * DDR2 (boot2.ld) e:
 *
 *   1. espera ~1 s pela UART, no mesmo protocolo do estágio 1. É por aqui que o upload.py --save grava um
 *      programa como /boot/app.img (o estágio 1 gravaria nos blocos fixos, por cima do estágio 2);
 *   2. sem programa pela UART, monta a FAT (partição 1) e carrega /boot/app.img, uma imagem segmentada (.img do
 *      make sw-fpga), conferindo a soma de cada segmento;
 *   3. executa fence.i e salta para a entrada.
 *
 * Sem cartão, sem FAT ou sem /boot/app.img válido, espera pela UART, como o estágio 1. Para trocar o programa,
 * basta copiar outro app.img para o cartão no computador.
 *
 * Só na Nexys A7 (a DDR2 é onde o estágio 2 roda). Na Nexys 4, o estágio 1 carrega o programa direto dos
 * blocos fixos, como antes.
 */

#include <stdint.h>
#include "memory_map.h"
#include "soc_config.h"
#include "hal/hal_uart.h"
#include "fs.h"
#include "ff.h"

#define APP_BASE        (SOC_RAM_BASE + 0x800)
#define APP_MAX         (SOC_RAM_SIZE - 0x800)
#define IMG_MAGIC       0x4D495652          /* "RVIM" */
#define IMG_MAX_SEG     8
#define SAVE_FLAG       0x80000000u
#define ESPERA_MS       1000u
#define TICKS_MS        (SOC_CLK_HZ / 1000u)
#define APP_IMG         "/boot/app.img"
#define APP_NOVO        "/boot/app.new"

extern char __boot2_inicio[];               /* boot2.ld: daqui ao fim da DDR2 é do estágio 2 */

static uint32_t g_entrada, g_nseg, g_seg[IMG_MAX_SEG][3];

static void puts_(const char *s) { hal_uart_puts(s); }

static uint8_t rx(void) { return (uint8_t)hal_uart_getc(); }

static uint32_t rx32(void) {
    uint32_t v = rx();
    v |= (uint32_t)rx() << 8;
    v |= (uint32_t)rx() << 16;
    v |= (uint32_t)rx() << 24;
    return v;
}

static uint32_t soma_rot(uint32_t s, uint32_t w) { return ((s << 1) | (s >> 31)) + w; }

static uint32_t soma(const volatile uint32_t *p, uint32_t palavras) {
    uint32_t s = 0;
    for (uint32_t i = 0; i < palavras; i++) s = soma_rot(s, p[i]);
    return s;
}

/* "CAFEBABE" pela UART; timeout_ms = 0: espera para sempre */
static int espera_magic(uint32_t timeout_ms) {
    static const uint8_t m[4] = {0xCA, 0xFE, 0xBA, 0xBE};
    uint32_t t0 = CLINT_MTIME_LO, ok = 0;
    while (ok < 4) {
        if (timeout_ms && CLINT_MTIME_LO - t0 >= timeout_ms * TICKS_MS) return 0;
        if (!hal_uart_kbhit()) continue;
        uint8_t c = rx();
        ok = (c == m[ok]) ? ok + 1 : (c == m[0]);
    }
    return 1;
}

/* Um segmento pode ir para [addr, addr + size)? Na RAM do programa ou na DDR2 abaixo do estágio 2. */
static int seg_ok(uint32_t addr, uint32_t size) {
    uint32_t fim = addr + size;
    if (fim < addr || (addr & 3) || (size & 3)) return 0;
    if (addr >= APP_BASE && fim <= SOC_RAM_BASE + SOC_RAM_SIZE) return 1;
    return addr >= SOC_DDR2_BASE && fim <= (uint32_t)(uintptr_t)__boot2_inicio;
}

/* ---------------------------------------------------------------------------------------------------------- */
/* Pela UART (o mesmo protocolo do estágio 1)                                                                  */
/* ---------------------------------------------------------------------------------------------------------- */

static int recebe_imagem(void) {
    g_entrada = rx32();
    g_nseg = rx32();
    if (g_nseg == 0 || g_nseg > IMG_MAX_SEG) return 0;
    for (uint32_t k = 0; k < g_nseg; k++) {
        uint32_t addr = rx32(), size = rx32(), s = rx32();
        if (!seg_ok(addr, size)) { puts_("segmento invalido\r\n"); return 0; }
        volatile uint32_t *p = (volatile uint32_t *)(uintptr_t)addr;
        uint32_t acc = 0;
        for (uint32_t i = 0; i < size / 4; i++) {        /* A soma vai junto: a UART não espera */
            uint32_t w = rx32();
            p[i] = w;
            acc = soma_rot(acc, w);
            if ((i & 0xFF) == 0) hal_uart_putc('.');
        }
        if (acc != s) { puts_("checksum invalido\r\n"); return 0; }
        g_seg[k][0] = addr; g_seg[k][1] = size; g_seg[k][2] = s;
    }
    return 1;
}

static int recebe_binario(uint32_t tam, uint32_t primeira) {
    if (tam > APP_MAX) return 0;
    volatile uint8_t *p = (volatile uint8_t *)APP_BASE;
    *(volatile uint32_t *)p = primeira;
    for (uint32_t i = 4; i < tam; i++) {
        p[i] = rx();
        if ((i & 0x3FF) == 0) hal_uart_putc('.');
    }
    for (uint32_t i = tam; i & 3; i++) p[i] = 0;
    /* Vira uma imagem de um segmento, para ser gravada como /boot/app.img */
    g_entrada = APP_BASE;
    g_nseg = 1;
    g_seg[0][0] = APP_BASE;
    g_seg[0][1] = (tam + 3) & ~3u;
    g_seg[0][2] = soma((const volatile uint32_t *)APP_BASE, g_seg[0][1] / 4);
    return 1;
}

/* Grava o programa carregado como /boot/app.img: escreve app.new e o renomeia por cima (um corte no meio deixa
 * o programa antigo) */
static void grava_app(void) {
    puts_("SD: ");
    if (!fs_pronto() && fs_montar_fat() != FS_OK) { puts_("sem cartao ou sem FAT\r\n"); return; }
    FRESULT r = f_mkdir("/boot");
    if (r != FR_OK && r != FR_EXIST) { puts_("erro\r\n"); return; }
    FIL f;
    UINT n;
    if (f_open(&f, APP_NOVO, FA_WRITE | FA_CREATE_ALWAYS) != FR_OK) { puts_("erro\r\n"); return; }
    uint32_t cab[3] = {IMG_MAGIC, g_entrada, g_nseg};
    int ok = f_write(&f, cab, sizeof cab, &n) == FR_OK && n == sizeof cab;
    for (uint32_t k = 0; k < g_nseg && ok; k++) {
        ok = f_write(&f, g_seg[k], 12, &n) == FR_OK && n == 12 &&
             f_write(&f, (const void *)(uintptr_t)g_seg[k][0], g_seg[k][1], &n) == FR_OK && n == g_seg[k][1];
    }
    ok = (f_close(&f) == FR_OK) && ok;
    if (ok) {
        f_unlink(APP_IMG);
        ok = f_rename(APP_NOVO, APP_IMG) == FR_OK;
    }
    puts_(ok ? "gravado " APP_IMG "\r\n" : "erro\r\n");
}

static void apaga_app(void) {
    puts_("SD: ");
    if (!fs_pronto() && fs_montar_fat() != FS_OK) { puts_("sem cartao ou sem FAT\r\n"); return; }
    FRESULT r = f_unlink(APP_IMG);
    puts_(r == FR_OK ? "apagado " APP_IMG "\r\n" : r == FR_NO_FILE ? "sem " APP_IMG "\r\n" : "erro\r\n");
}

/* Espera programas pela UART até receber um (ignora os pedidos só de apagar) */
static void pela_uart(int ja_tem_magic) {
    for (;;) {
        if (!ja_tem_magic) espera_magic(0);
        ja_tem_magic = 0;
        hal_uart_putc('!');
        uint32_t palavra = rx32();
        uint32_t tam = palavra & ~SAVE_FLAG;
        if (tam == 0) {                                  /* upload.py --erase-sd: apaga /boot/app.img */
            if (palavra & SAVE_FLAG) { puts_("\r\n"); apaga_app(); }
            puts_(">\r\n");
            continue;
        }
        uint32_t primeira = rx32();
        int ok = (primeira == IMG_MAGIC) ? recebe_imagem() : recebe_binario(tam, primeira);
        if (ok && (palavra & SAVE_FLAG)) { puts_("\r\n"); grava_app(); }
        puts_(">\r\n");
        if (ok) return;
    }
}

/* ---------------------------------------------------------------------------------------------------------- */
/* Do cartão                                                                                                   */
/* ---------------------------------------------------------------------------------------------------------- */

static int le_cartao(void) {
    puts_("SD: ");
    int r = fs_montar_fat();
    if (r == FS_SEM_CARTAO) { puts_("sem cartao\r\n"); return 0; }
    if (r != FS_OK) { puts_("sem FAT\r\n"); return 0; }

    FIL f;
    UINT n;
    if (f_open(&f, APP_IMG, FA_READ) != FR_OK) { puts_("sem " APP_IMG "\r\n"); return 0; }
    uint32_t cab[3];
    int ok = f_read(&f, cab, sizeof cab, &n) == FR_OK && n == sizeof cab && cab[0] == IMG_MAGIC &&
             cab[2] > 0 && cab[2] <= IMG_MAX_SEG;
    if (!ok) { f_close(&f); puts_(APP_IMG " invalido\r\n"); return 0; }
    g_entrada = cab[1];
    g_nseg = cab[2];
    for (uint32_t k = 0; k < g_nseg; k++) {
        uint32_t s[3];
        if (f_read(&f, s, sizeof s, &n) != FR_OK || n != sizeof s || !seg_ok(s[0], s[1])) {
            f_close(&f);
            puts_("segmento invalido\r\n");
            return 0;
        }
        /* Direto para o endereço do segmento; a soma é conferida depois, na memória */
        if (f_read(&f, (void *)(uintptr_t)s[0], s[1], &n) != FR_OK || n != s[1] ||
            soma((const volatile uint32_t *)(uintptr_t)s[0], s[1] / 4) != s[2]) {
            f_close(&f);
            puts_("checksum invalido\r\n");
            return 0;
        }
    }
    f_close(&f);
    puts_("carregado " APP_IMG "\r\n");
    return 1;
}

void main(void) {
#ifdef DISCO_RAM
    /* Teste sem cartão (make boot2 APP_DEFS=-DDISCO_RAM, enviado pela UART): a FAT do disco dos exemplos, na DDR2 */
    fs_usar(fs_disco_ram(SOC_DDR2_BASE + (64u << 20), 14u << 11));
#endif
    puts_("\r\n[BOOT2] ");
    if (espera_magic(ESPERA_MS)) pela_uart(1);
    else if (!le_cartao()) pela_uart(0);

    fs_desmontar();
    asm volatile (".word 0x0000100f" ::: "memory");      /* fence.i */
    ((void (*)(void))(uintptr_t)g_entrada)();
    for (;;) { }
}
