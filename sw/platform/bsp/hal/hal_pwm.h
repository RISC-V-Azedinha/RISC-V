#ifndef HAL_PWM_H
#define HAL_PWM_H

#include <stdint.h>
#include <soc_config.h>

/*
 * HAL das 4 saídas PWM do temporizador (rtl/perips/timer/timer_pwm.vhd).
 *
 * As quatro saídas compartilham a frequência e têm ciclos de trabalho independentes. Elas chegam aos pinos 1 a 4
 * do Pmod JD com HAL_PWM_PMOD e, a saída 0, também à saída de áudio da placa (filtro e amplificador mono,
 * conector de fone) com HAL_PWM_AUDIO. A troca do ciclo de trabalho vale no começo do próximo período, sem pulso
 * cortado.
 *
 * Exemplos: hal_pwm_init(1000) e hal_pwm_set_permil(0, 250) dão 1 kHz com 25%; um servo usa hal_pwm_init(50) e
 * hal_pwm_set_pulse_us(ch, 1000 a 2000); um tom de 440 Hz no fone, hal_pwm_init(440), hal_pwm_set_permil(0, 500)
 * e hal_pwm_start(HAL_PWM_AUDIO).
 */

typedef struct {
    volatile uint32_t CTRL;     /* 0x00 */
    volatile uint32_t PRESC;    /* 0x04 */
    volatile uint32_t PERIOD;   /* 0x08 */
    volatile uint32_t COUNT;    /* 0x0C */
    volatile uint32_t STATUS;   /* 0x10 */
    volatile uint32_t IE;       /* 0x14 */
    volatile uint32_t POL;      /* 0x18 */
    uint32_t          res;      /* 0x1C */
    volatile uint32_t DUTY[4];  /* 0x20 */
} pwm_reg_t;

#define PWM ((pwm_reg_t *)SOC_TIMER_BASE)

#define PWM_CTRL_EN       (1u << 0)
#define PWM_CTRL_PMOD     (1u << 1)
#define PWM_CTRL_AUDIO    (1u << 2)
#define PWM_CTRL_ONESHOT  (1u << 3)
#define PWM_ST_WRAP       (1u << 0)
#define PWM_ST_CMP(ch)    (1u << (4 + (ch)))

/* Saídas de hal_pwm_start */
#define HAL_PWM_PMOD      PWM_CTRL_PMOD
#define HAL_PWM_AUDIO     PWM_CTRL_AUDIO

#define HAL_PWM_CANAIS    4

/* Programa a frequência (todas as saídas em 0 até um set_*). Retorna os passos do período (a resolução). */
uint32_t hal_pwm_init(uint32_t freq_hz);

/* Ciclo de trabalho do canal em milésimos (0 a 1000). */
void hal_pwm_set_permil(int ch, uint32_t permil);

/* Largura do pulso em microssegundos (servos). */
void hal_pwm_set_pulse_us(int ch, uint32_t us);

/* Largura do pulso em passos do período (0 = sempre 0; acima do período = sempre 1). */
void hal_pwm_set_raw(int ch, uint32_t passos);

/* Inverte as saídas cujo bit está em 1. */
void hal_pwm_polaridade(uint32_t mascara);

/* Liga o contador e as saídas escolhidas (HAL_PWM_PMOD, HAL_PWM_AUDIO ou as duas); stop desliga tudo. */
void hal_pwm_start(uint32_t saidas);
void hal_pwm_stop(void);

#endif /* HAL_PWM_H */
