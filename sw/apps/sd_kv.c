// sd_kv.c - Exemplo: chave-valor no LittleFS do cartão (como o NVS do ESP32).
//
// Conta os inícios da placa ("inicios") e guarda um nome ("nome"), que pode ser trocado pela UART. Os valores
// sobrevivem a resets e a quedas de energia: cada kv_set é atômico.
// O cartão precisa das partições (sd_formatar ou tools/sd_image.py --formatar).
// Placa: make upload SW=sd_kv (e o monitor serial para trocar o nome).

#include <stdint.h>
#include "hal/hal_uart.h"
#include "fs_exemplo.h"
#include "kv.h"

static void putdec(uint32_t v) {
    char b[11], *p = b + 10;
    *p = 0;
    do { *--p = '0' + v % 10; v /= 10; } while (v);
    hal_uart_puts(p);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsd_kv: chave-valor no LittleFS\r\n");
    if (!fs_exemplo_montar()) { hal_uart_puts("FIM\r\n"); while (1); }

    uint32_t n = kv_get_u32("inicios", 0) + 1;
    kv_set_u32("inicios", n);
    hal_uart_puts("inicio numero ");
    putdec(n);
    hal_uart_puts("\r\n");

    char nome[KV_CHAVE_MAX + 1];
    int t = kv_get("nome", nome, sizeof nome - 1);
    if (t < 0) t = 0;
    nome[t] = 0;
    hal_uart_puts("nome guardado: ");
    hal_uart_puts(t ? nome : "(nenhum)");
    hal_uart_puts("\r\nnovo nome (Enter mantem): ");

    int i = 0;
    for (;;) {
        char c = hal_uart_getc();
        if (c == '\r' || c == '\n') break;
        if (i < KV_CHAVE_MAX) { nome[i++] = c; hal_uart_putc(c); }
    }
    hal_uart_puts("\r\n");
    if (i) {
        kv_set("nome", nome, (uint32_t)i);
        hal_uart_puts("guardado\r\n");
    }
    hal_uart_puts("FIM\r\n");
    while (1);
}
