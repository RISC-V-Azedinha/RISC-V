#include "hal_pwm.h"
#include "soc_config.h"

static uint32_t g_passos = 1;      /* PERIOD + 1 */
static uint32_t g_presc  = 1;      /* PRESC + 1 */

uint32_t hal_pwm_init(uint32_t freq_hz) {
    if (freq_hz == 0) freq_hz = 1;
    /* Sem pré-escala o período cabe nos 32 bits mesmo a 1 Hz; a pré-escala só fica para quem a programar à mão */
    g_presc  = 1;
    g_passos = SOC_CLK_HZ / freq_hz;
    if (g_passos < 2) g_passos = 2;
    PWM->CTRL   = PWM->CTRL & ~PWM_CTRL_EN;
    PWM->PRESC  = 0;
    PWM->PERIOD = g_passos - 1u;
    PWM->COUNT  = 0;
    for (int ch = 0; ch < HAL_PWM_CANAIS; ch++) PWM->DUTY[ch] = 0;
    return g_passos;
}

void hal_pwm_set_raw(int ch, uint32_t passos) {
    if (ch >= 0 && ch < HAL_PWM_CANAIS) PWM->DUTY[ch] = passos;
}

void hal_pwm_set_permil(int ch, uint32_t permil) {
    if (permil >= 1000u) { hal_pwm_set_raw(ch, g_passos); return; }
    hal_pwm_set_raw(ch, (uint32_t)(((uint64_t)g_passos * permil) / 1000u));
}

void hal_pwm_set_pulse_us(int ch, uint32_t us) {
    hal_pwm_set_raw(ch, (uint32_t)(((uint64_t)us * (SOC_CLK_HZ / 1000000u)) / g_presc));
}

void hal_pwm_polaridade(uint32_t mascara) {
    PWM->POL = mascara & 0xFu;
}

void hal_pwm_start(uint32_t saidas) {
    PWM->CTRL = PWM_CTRL_EN | (saidas & (PWM_CTRL_PMOD | PWM_CTRL_AUDIO));
}

void hal_pwm_stop(void) {
    PWM->CTRL = 0;
}
