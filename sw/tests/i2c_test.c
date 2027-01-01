// i2c_test.c - I²C de uso geral com o sensor de temperatura da placa (ADT7420, endereço 0x4B).
//
// Confere a varredura (o ADT7420 tem de aparecer), o registrador de identificação (0xCB) e lê a temperatura por
// alguns segundos (encoste o dedo no sensor, perto do conector Pmod JA, e ela sobe).
//
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Placa: make upload SW=i2c_test.

#include <stdint.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_i2c.h"
#include "hal/hal_timer.h"

#define ADT7420 0x4B

static void put_hex8(uint32_t v) {
    const char *h = "0123456789ABCDEF";
    hal_uart_putc(h[(v >> 4) & 0xF]);
    hal_uart_putc(h[v & 0xF]);
}

static void put_int(int32_t v) {
    char b[12]; int n = 0;
    if (v < 0) { hal_uart_putc('-'); v = -v; }
    do { b[n++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (n) hal_uart_putc(b[--n]);
}

static int falha(const char *m) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(m);
    hal_uart_puts("\r\n");
    while (1);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\ni2c_test: sensor de temperatura ADT7420 pelo I2C\r\n");
    uint32_t f = hal_i2c_init(&hal_i2c0, 100000u);
    hal_uart_puts("  SCL: "); put_int((int32_t)f); hal_uart_puts(" Hz\r\n");

    uint8_t achados[16];
    int n = hal_i2c_scan(&hal_i2c0, achados, 16);
    hal_uart_puts("  varredura:");
    int tem = 0;
    for (int i = 0; i < n && i < 16; i++) {
        hal_uart_puts(" 0x"); put_hex8(achados[i]);
        tem |= achados[i] == ADT7420;
    }
    hal_uart_puts("\r\n");
    if (!tem) falha("o ADT7420 (0x4B) nao respondeu");

    uint8_t reg = 0x0B, id = 0;
    if (hal_i2c_write_read(&hal_i2c0, ADT7420, &reg, 1, &id, 1) != HAL_I2C_OK) falha("leitura do ID");
    hal_uart_puts("  ID: 0x"); put_hex8(id); hal_uart_puts("\r\n");
    if ((id & 0xF8) != 0xC8) falha("ID diferente de 0xCB");

    if (hal_i2c_write(&hal_i2c0, 0x23, &reg, 1) != HAL_I2C_NACK) falha("endereco sem escravo nao deu NACK");

    int32_t min = 100000, max = -100000;
    reg = 0x00;
    for (int k = 0; k < 20; k++) {
        uint8_t t[2];
        if (hal_i2c_write_read(&hal_i2c0, ADT7420, &reg, 1, t, 2) != HAL_I2C_OK) falha("leitura da temperatura");
        int32_t raw = (int16_t)(t[0] << 8 | t[1]) >> 3;      /* 13 bits, 1/16 de grau */
        int32_t mc = raw * 625 / 10;                          /* milésimos de grau */
        if (mc < min) min = mc;
        if (mc > max) max = mc;
        hal_uart_puts("  temperatura: "); put_int(mc / 1000); hal_uart_putc(',');
        int32_t fr = (mc < 0 ? -mc : mc) % 1000 / 10;
        hal_uart_putc((char)('0' + fr / 10)); hal_uart_putc((char)('0' + fr % 10)); hal_uart_puts(" C\r\n");
        hal_timer_delay_ms(250);
    }
    if (min < 5000 || max > 60000) falha("temperatura fora de 5 a 60 graus");
    hal_uart_puts("TESTE PASS\r\n");
    while (1);
}
