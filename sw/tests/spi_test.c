// spi_test.c - SPI de uso geral com o acelerômetro da placa (ADXL362, chip select 0).
//
// Confere:
//   - os registradores de identificação do ADXL362 (0xAD, 0x1D e 0xF2), nos três modos da HAL (bloqueante, por
//     interrupção e por DMA);
//   - que um bloco de 1 KB lido pelo DMA confere com o mesmo bloco lido de forma bloqueante (com o sensor parado,
//     os registradores não mudam);
//   - as acelerações: liga a medição e imprime X, Y e Z em mg por alguns segundos (incline a placa: com ela na
//     mesa, Z fica perto de +1000 mg).
//
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Placa: make upload SW=spi_test.

#include <stdint.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_irq.h"
#include "hal/hal_spi.h"
#include "hal/hal_timer.h"

#define ADXL_WRITE  0x0A
#define ADXL_READ   0x0B
#define N_DMA       1024u

static uint8_t  g_bloq[N_DMA + 2];
static uint32_t g_dma[N_DMA + 2];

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

static void adxl_escreve(uint8_t reg, uint8_t v) {
    uint8_t tx[3] = { ADXL_WRITE, reg, v };
    hal_spi_select(&hal_spi0, 0);
    hal_spi_transfer(&hal_spi0, tx, 0, 3);
    hal_spi_deselect(&hal_spi0);
}

static int confere_id(const uint8_t *r, const char *modo) {
    hal_uart_puts("  ");
    hal_uart_puts(modo);
    hal_uart_puts(": ");
    for (int i = 0; i < 4; i++) { put_hex8(r[i]); hal_uart_putc(' '); }
    hal_uart_puts("\r\n");
    return r[0] == 0xAD && r[1] == 0x1D && r[2] == 0xF2;
}

int main(void) {
    hal_uart_init();
    hal_irq_init();
    hal_irq_global_enable();
    hal_uart_puts("\r\nspi_test: acelerometro ADXL362 pelo SPI\r\n");

    uint32_t f = hal_spi_init(&hal_spi0, 5000000u, 0, 0);
    hal_uart_puts("  SCK: "); put_int((int32_t)(f / 1000u)); hal_uart_puts(" kHz\r\n");
    adxl_escreve(0x1F, 0x52);                               /* soft reset: volta ao modo parado */
    hal_timer_delay_ms(10);

    /* 1. Identificação pelos três caminhos */
    uint8_t tx[6] = { ADXL_READ, 0x00, 0, 0, 0, 0 }, rx[6];
    hal_spi_select(&hal_spi0, 0);
    hal_spi_transfer(&hal_spi0, tx, rx, 6);
    hal_spi_deselect(&hal_spi0);
    if (!confere_id(rx + 2, "bloqueante  ")) falha("ID (bloqueante)");

    hal_spi_select(&hal_spi0, 0);
    hal_spi_transfer_irq(&hal_spi0, tx, rx, 6);
    hal_spi_deselect(&hal_spi0);
    if (!confere_id(rx + 2, "interrupcao ")) falha("ID (interrupcao)");

    uint32_t cmd[2] = { ADXL_READ, 0x00 };
    uint32_t id[4];
    hal_spi_select(&hal_spi0, 0);
    if (hal_spi_write_dma(&hal_spi0, cmd, 2) != HAL_SPI_OK) falha("DMA (escrita)");
    if (hal_spi_read_dma(&hal_spi0, id, 4) != HAL_SPI_OK) falha("DMA (leitura)");
    hal_spi_deselect(&hal_spi0);
    uint8_t idb[4] = { (uint8_t)id[0], (uint8_t)id[1], (uint8_t)id[2], (uint8_t)id[3] };
    if (!confere_id(idb, "DMA         ")) falha("ID (DMA)");

    /* 2. Bloco de 1 KB, desde o registrador 0: bloqueante x DMA (o sensor está parado) */
    hal_spi_select(&hal_spi0, 0);
    hal_spi_transfer(&hal_spi0, tx, 0, 2);
    hal_spi_transfer(&hal_spi0, 0, g_bloq, N_DMA);
    hal_spi_deselect(&hal_spi0);
    uint64_t t0 = hal_timer_get_cycles();
    hal_spi_select(&hal_spi0, 0);
    hal_spi_write_dma(&hal_spi0, cmd, 2);
    if (hal_spi_read_dma(&hal_spi0, g_dma, N_DMA) != HAL_SPI_OK) falha("DMA de 1 KB");
    hal_spi_deselect(&hal_spi0);
    uint32_t ciclos = (uint32_t)(hal_timer_get_cycles() - t0);
    uint32_t dif = 0;
    for (uint32_t i = 0; i < N_DMA; i++) dif += (uint8_t)g_dma[i] != g_bloq[i];
    hal_uart_puts("  1 KB pelo DMA: "); put_int((int32_t)dif); hal_uart_puts(" bytes diferentes, ");
    put_int((int32_t)(ciclos / 1000u)); hal_uart_puts(" mil ciclos\r\n");
    if (dif) falha("o bloco do DMA difere do bloqueante");

    /* 3. Medição: faixa de +-2 g (1 mg por LSB nos registradores de 12 bits) */
    adxl_escreve(0x2D, 0x02);
    hal_timer_delay_ms(50);
    int32_t z_soma = 0;
    for (int k = 0; k < 10; k++) {
        uint8_t t[8] = { ADXL_READ, 0x0E }, r[8];
        hal_spi_select(&hal_spi0, 0);
        hal_spi_transfer(&hal_spi0, t, r, 8);
        hal_spi_deselect(&hal_spi0);
        int16_t x = (int16_t)(r[2] | r[3] << 8), y = (int16_t)(r[4] | r[5] << 8), z = (int16_t)(r[6] | r[7] << 8);
        hal_uart_puts("  X "); put_int(x); hal_uart_puts(" mg  Y "); put_int(y); hal_uart_puts(" mg  Z ");
        put_int(z); hal_uart_puts(" mg\r\n");
        z_soma += (x < 0 ? -x : x) + (y < 0 ? -y : y) + (z < 0 ? -z : z);
        hal_timer_delay_ms(300);
    }
    if (z_soma / 10 < 700 || z_soma / 10 > 2000) falha("aceleracao incoerente (a soma dos modulos deveria ser perto de 1 g)");
    adxl_escreve(0x2D, 0x00);
    hal_uart_puts("TESTE PASS\r\n");
    while (1);
}
