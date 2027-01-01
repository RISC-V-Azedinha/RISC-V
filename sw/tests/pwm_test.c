// pwm_test.c - As 4 saídas PWM do temporizador, lidas de volta pelos pinos do Pmod JD.
//
// Com HAL_PWM_PMOD, as saídas vão aos pinos 1 a 4 do Pmod JD, e o registrador IN do GPIO continua lendo os pinos.
// O teste programa 1 kHz com 10%, 25%, 50% e 75%, amostra os pinos muitas vezes ao longo de dezenas de períodos e
// confere a fração do tempo em 1 de cada um (±2%). Depois toca 1 s de um tom de 440 Hz na saída de áudio (ouça
// com um fone no conector da placa) e varia o brilho de um LED ligado ao pino 1 do JD, se houver.
//
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Placa: make upload SW=pwm_test.

#include <stdint.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_pwm.h"
#include "hal/hal_timer.h"

#define JD_IN MMIO32(SOC_GPIO_BASE + 3u * 0x40u)            /* porta JD, registrador IN */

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
    hal_uart_puts("\r\npwm_test: 4 saidas PWM no Pmod JD\r\n");
    static const uint32_t duty[4] = { 100, 250, 500, 750 };
    hal_pwm_init(1000);
    for (int ch = 0; ch < 4; ch++) hal_pwm_set_permil(ch, duty[ch]);
    hal_pwm_start(HAL_PWM_PMOD);
    hal_timer_delay_ms(2);

    /* Amostras em instantes sem relação com o período (o laço leva um número de ciclos que não divide 100000) */
    uint32_t alto[4] = { 0 }, n = 200000;
    for (uint32_t i = 0; i < n; i++) {
        uint32_t v = JD_IN;
        for (int ch = 0; ch < 4; ch++) alto[ch] += (v >> ch) & 1u;
    }
    int ok = 1;
    for (int ch = 0; ch < 4; ch++) {
        uint32_t permil = (uint32_t)((uint64_t)alto[ch] * 1000u / n);
        hal_uart_puts("  canal "); put_int(ch); hal_uart_puts(": "); put_int((int32_t)permil);
        hal_uart_puts(" permil (programado "); put_int((int32_t)duty[ch]); hal_uart_puts(")\r\n");
        int32_t d = (int32_t)permil - (int32_t)duty[ch];
        if (d < -20 || d > 20) ok = 0;
    }
    if (!ok) falha("ciclo de trabalho fora de 2%");

    /* Mudança do ciclo de trabalho com o PWM rodando */
    hal_pwm_set_permil(0, 900);
    hal_timer_delay_ms(2);
    uint32_t a = 0;
    for (uint32_t i = 0; i < 50000; i++) a += JD_IN & 1u;
    hal_uart_puts("  canal 0 depois da troca: "); put_int((int32_t)(a * 1000u / 50000u)); hal_uart_puts(" permil\r\n");
    if (a * 1000u / 50000u < 880 || a * 1000u / 50000u > 920) falha("a troca do ciclo de trabalho nao valeu");

    /* Tom de 440 Hz na saída de áudio, por 1 s */
    hal_uart_puts("  tom de 440 Hz na saida de audio (1 s)\r\n");
    hal_pwm_init(440);
    hal_pwm_set_permil(0, 500);
    hal_pwm_start(HAL_PWM_AUDIO | HAL_PWM_PMOD);
    hal_timer_delay_ms(1000);

    /* Brilho variando no pino 1 do JD (um LED nele acende e apaga devagar) */
    hal_pwm_init(1000);
    hal_pwm_start(HAL_PWM_PMOD);
    for (int k = 0; k <= 2000; k += 20) {
        hal_pwm_set_permil(0, (uint32_t)(k <= 1000 ? k : 2000 - k));
        hal_timer_delay_ms(10);
    }
    hal_pwm_stop();
    hal_uart_puts("TESTE PASS\r\n");
    while (1);
}
