// sd_formatar.c - Prepara o cartão microSD para o armazenamento (fs.h): FAT na partição 1 e LittleFS na 2.
//
// Mostra o cartão (o tamanho anunciado, o que ele lê de verdade e as partições) e, depois de digitar FORMATAR,
// APAGA tudo a partir do bloco 8192 e cria as duas partições. A área do boot (blocos 1 a 8191, com o programa
// gravado pelo bootloader) é mantida.
//
// Também dá para preparar o cartão no computador: tools/sd_image.py --formatar.
// Placa: make upload SW=sd_formatar (depois, o monitor serial para digitar a confirmação).

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_sd.h"
#include "fs.h"

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

static void mostra_particoes(void) {
    for (int i = 1; i <= 2; i++) {
        uint32_t ini, tam;
        uint8_t tipo;
        hal_uart_puts("  particao ");
        putdec(i);
        if (!fs_particao(i, &ini, &tam, &tipo)) { hal_uart_puts(": nenhuma\r\n"); continue; }
        hal_uart_puts(": tipo ");
        putdec(tipo);
        hal_uart_puts(", bloco ");
        putdec(ini);
        hal_uart_puts(", ");
        putdec(tam >> 11);
        hal_uart_puts(" MB\r\n");
    }
}

static int le_linha(char *s, int max) {
    int n = 0;
    for (;;) {
        char c = hal_uart_getc();
        if (c == '\r' || c == '\n') break;
        if (n < max - 1) { s[n++] = c; hal_uart_putc(c); }
    }
    s[n] = 0;
    hal_uart_puts("\r\n");
    return n;
}

static int igual(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return *a == *b;
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsd_formatar: FAT + LittleFS no cartao microSD\r\n");

    if (hal_sd_init() != HAL_SD_OK) { hal_uart_puts("sem cartao\r\nFIM\r\n"); while (1); }
    uint32_t anunciado = hal_sd_blocos();
    uint32_t real = fs_capacidade_real();
    hal_uart_puts("cartao: ");
    putdec(anunciado >> 11);
    hal_uart_puts(" MB anunciados");
    if (real != anunciado) {
        hal_uart_puts(", mas so le ");
        putdec(real >> 11);
        hal_uart_puts(" MB (cartao falsificado?): so essa parte sera usada");
    }
    hal_uart_puts("\r\n");
    mostra_particoes();

    hal_uart_puts("Isto APAGA o cartao a partir de 4 MB. Digite FORMATAR para continuar: ");
    char linha[16];
    le_linha(linha, sizeof linha);
    if (!igual(linha, "FORMATAR")) { hal_uart_puts("cancelado\r\nFIM\r\n"); while (1); }

    hal_uart_puts("formatando...\r\n");
    int r = fs_formatar(16);
    if (r != FS_OK) {
        hal_uart_puts("erro ");
        putdec((uint32_t)-r);
        hal_uart_puts("\r\nFIM\r\n");
        while (1);
    }
    mostra_particoes();
    hal_uart_puts(fs_fat.fs_type == FS_FAT32 ? "FAT32" : "FAT16");
    hal_uart_puts(" e LittleFS montados\r\nFIM\r\n");
    while (1);
}
