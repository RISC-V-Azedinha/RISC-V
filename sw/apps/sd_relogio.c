// sd_relogio.c - Exemplo: relógio por software, com a hora guardada no LittleFS do cartão.
//
// Recupera a última hora guardada (atrasada pelo tempo em que a placa ficou desligada) e mostra a hora a cada
// segundo, guardando-a a cada minuto. Para acertar, digite "AAAA-MM-DD HH:MM:SS" e Enter.
// O cartão precisa das partições (sd_formatar ou tools/sd_image.py --formatar).
// Placa: make upload SW=sd_relogio (e o monitor serial).

#include <stdint.h>
#include "hal/hal_uart.h"
#include "fs_exemplo.h"
#include "relogio.h"

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsd_relogio: relogio por software\r\n");
    if (!fs_exemplo_montar()) { hal_uart_puts("FIM\r\n"); while (1); }
    hal_uart_puts(relogio_iniciar() ? "hora recuperada do cartao\r\n"
                                    : "relogio nunca acertado: digite AAAA-MM-DD HH:MM:SS\r\n");

    char linha[24], s[20];
    int n = 0;
    uint32_t ultimo = 0, salvo = 0;
    for (;;) {
        if (hal_uart_kbhit()) {
            char c = hal_uart_getc();
            if (c == '\r' || c == '\n') {
                linha[n] = 0;
                relogio_t t;
                if (n && relogio_ler_texto(linha, &t) && relogio_acertar(&t)) {
                    relogio_salvar();
                    hal_uart_puts("\r\nacertado e guardado\r\n");
                } else if (n) {
                    hal_uart_puts("\r\nformato: AAAA-MM-DD HH:MM:SS\r\n");
                }
                n = 0;
            } else if (n < (int)sizeof linha - 1) {
                linha[n++] = c;
            }
        }
        uint32_t e = relogio_epoch();
        if (e && e != ultimo && n == 0) {
            relogio_t t;
            relogio_agora(&t);
            relogio_texto(&t, s);
            hal_uart_puts("\r");
            hal_uart_puts(s);
            ultimo = e;
            if (e - salvo >= 60) { relogio_salvar(); salvo = e; }
        }
    }
}
