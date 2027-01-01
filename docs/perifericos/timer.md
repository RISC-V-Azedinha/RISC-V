# Temporizador e PWM

## Visão geral

O temporizador de uso geral (`rtl/perips/timer/timer_pwm.vhd`) fica no barramento APB, em `0x1000_9000`, e gera **4 saídas PWM**, para LEDs, servos, motores e áudio. O CLINT continua com o temporizador do sistema (o *tick* do FreeRTOS); este é das aplicações.

Um contador de 32 bits, com pré-escala, conta de 0 a `PERIOD` e recomeça. Cada canal compara o contador com o seu `DUTY`, e a saída fica em 1 enquanto `COUNT < DUTY`:

- `f_PWM = f_clk / ((PRESC + 1) (PERIOD + 1))`
- ciclo de trabalho = `DUTY / (PERIOD + 1)`, com resolução de 1 passo; `DUTY = 0` deixa a saída sempre em 0, e `DUTY > PERIOD`, sempre em 1.

| Recurso | Valor |
|---|---|
| Canais | 4, com a mesma frequência e ciclos de trabalho independentes |
| Resolução | 1 ciclo do relógio (sem pré-escala) |
| Faixa | de 1 Hz (sem pré-escala) a 50 MHz |
| Modos | periódico e único (para no fim do período) |
| Interrupção | fonte 8 da PLIC: fim do período e comparação de cada canal |

## Pinos

| Saída | Pmod JD (bit `PMOD`) | Áudio (bit `AUDIO`) |
|---|---|---|
| Canal 0 | pino 1 | `AUD_PWM`, com o amplificador ligado (`AUD_SD` = 1) |
| Canal 1 | pino 2 | — |
| Canal 2 | pino 3 | — |
| Canal 3 | pino 4 | — |

A saída de áudio da placa é um filtro passa-baixas seguido de um amplificador mono, no conector de fone. O pino `AUD_PWM` é de dreno aberto: o canal 0 em 0 puxa o pino, e em 1 o solta. Sem o bit `AUDIO`, o amplificador fica desligado. O registrador `IN` do [GPIO](gpio.md) continua lendo os pinos do Pmod JD, o que o teste de placa usa para medir as saídas.

## Registradores (`0x1000_9000`)

| Offset | Nome | Acesso | Descrição |
|---|---|---|---|
| `0x00` | `CTRL` | RW | bit 0 `EN`, bit 1 `PMOD`, bit 2 `AUDIO`, bit 3 `ONESHOT` (para no fim do período) |
| `0x04` | `PRESC` | RW | O contador avança a cada `PRESC + 1` ciclos (16 bits) |
| `0x08` | `PERIOD` | RW | Último valor do contador |
| `0x0C` | `COUNT` | RW | Valor do contador |
| `0x10` | `STATUS` | RW | bit 0 `WRAP` (fim do período), bit 4 + *i* `CMP` do canal *i* (o contador chegou ao `DUTY`); escrever 1 limpa |
| `0x14` | `IE` | RW | Os mesmos bits de `STATUS` |
| `0x18` | `POL` | RW | Bit *i* = 1: inverte a saída do canal *i* |
| `0x20` + 4*i* | `DUTY`*i* | RW | Ciclo de trabalho do canal *i*, em passos |

### Decisões de projeto

- **`PERIOD` e `DUTY` com cópia.** A escrita vai para uma cópia, que passa a valer no fim do período (ou na hora, com o contador parado). Trocar o ciclo de trabalho no meio de um período nunca gera um pulso de largura intermediária, o que importa para servos e motores.
- **Saídas registradas**, sem lógica entre o registrador e o pino.
- **Uma frequência para os 4 canais**, como nos temporizadores dos microcontroladores: um servo, um LED RGB ou uma ponte H usam canais da mesma frequência.

## O driver (`hal_pwm`)

```c
#include "hal/hal_pwm.h"

hal_pwm_init(50);                  // servo: 50 Hz
hal_pwm_set_pulse_us(0, 1500);     // posição central
hal_pwm_start(HAL_PWM_PMOD);       // pino 1 do Pmod JD
```

| Função | Para quê |
|---|---|
| `hal_pwm_init(freq_hz)` | Programa a frequência; devolve os passos do período |
| `hal_pwm_set_permil(ch, permil)` | Ciclo de trabalho em milésimos |
| `hal_pwm_set_pulse_us(ch, us)` | Largura do pulso em µs |
| `hal_pwm_set_raw(ch, passos)` | Largura em passos |
| `hal_pwm_polaridade(mascara)` | Inverte canais |
| `hal_pwm_start(saidas)`, `hal_pwm_stop()` | Liga o contador e as saídas (`HAL_PWM_PMOD`, `HAL_PWM_AUDIO`) / desliga tudo |

## Verificação

- **Teste unitário** (`sim/perips/unit/test_timer_pwm.py`): mede, ciclo a ciclo, o período e o tempo em 1 de cada saída com pré-escala; os extremos (0 e 100%) e a polaridade; a troca do ciclo de trabalho sem pulso cortado; o modo único e as interrupções.
- **Na placa** (`make upload SW=pwm_test`): programa 1 kHz com 10%, 25%, 50% e 75%, mede cada saída pelo registrador `IN` do GPIO (±2%), confere a troca do ciclo de trabalho, toca 1 s de um tom de 440 Hz no fone e varia o brilho de um LED no pino 1 do JD.

A captura de entrada e o *watchdog* da issue do temporizador ficam para uma próxima etapa.
