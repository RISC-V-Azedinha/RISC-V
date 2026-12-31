// sd_arquivos.c - Exemplo: arquivos na FAT do cartão, que o computador lê e escreve.
//
// Acrescenta 10 linhas (uma por segundo) a /log.csv, com o número da linha e o tempo desde o início, lista a
// raiz do cartão e mostra /LEIAME.TXT, se existir (crie-o no computador para ver a placa lendo).
// O cartão precisa das partições (sd_formatar ou tools/sd_image.py --formatar).
// Placa: make upload SW=sd_arquivos.

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_timer.h"
#include "fs_exemplo.h"
#include "ff.h"

static void espera_ms(uint32_t ms) {
    uint64_t fim = hal_timer_get_cycles() + (uint64_t)ms * (SOC_CLK_HZ / 1000u);
    while (hal_timer_get_cycles() < fim);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsd_arquivos: FAT no cartao\r\n");
    if (!fs_exemplo_montar()) { hal_uart_puts("FIM\r\n"); while (1); }

    FIL f;
    if (f_open(&f, "/log.csv", FA_WRITE | FA_OPEN_APPEND) != FR_OK) { hal_uart_puts("erro em /log.csv\r\n"); while (1); }
    if (f_size(&f) == 0) f_printf(&f, "linha,ms\n");
    uint32_t t0 = (uint32_t)(hal_timer_get_cycles() / (SOC_CLK_HZ / 1000u));
    for (int i = 0; i < 10; i++) {
        uint32_t ms = (uint32_t)(hal_timer_get_cycles() / (SOC_CLK_HZ / 1000u)) - t0;
        f_printf(&f, "%d,%u\n", i, ms);
        f_sync(&f);                                    /* Cada linha já fica no cartão */
        hal_uart_puts(".");
        espera_ms(1000);
    }
    f_close(&f);
    hal_uart_puts(" 10 linhas em /log.csv\r\n");

    DIR d;
    FILINFO fi;
    hal_uart_puts("raiz do cartao:\r\n");
    if (f_opendir(&d, "/") == FR_OK) {
        while (f_readdir(&d, &fi) == FR_OK && fi.fname[0]) {
            hal_uart_puts(fi.fattrib & AM_DIR ? "  [dir] " : "  ");
            hal_uart_puts(fi.fname);
            hal_uart_puts("\r\n");
        }
        f_closedir(&d);
    }

    if (f_open(&f, "/LEIAME.TXT", FA_READ) == FR_OK) {
        char linha[80];
        hal_uart_puts("LEIAME.TXT:\r\n");
        while (f_gets(linha, sizeof linha, &f)) { hal_uart_puts("  "); hal_uart_puts(linha); hal_uart_puts("\r"); }
        f_close(&f);
    }
    fs_desmontar();
    hal_uart_puts("FIM\r\n");
    while (1);
}
