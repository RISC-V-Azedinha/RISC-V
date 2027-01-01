# I²C

## Visão geral

O controlador I²C mestre (`rtl/perips/i2c/i2c_controller.vhd`) fica no barramento APB, em `0x1000_8000`, e atende sensores, EEPROMs e módulos. Na placa, ele está ligado ao sensor de temperatura ADT7420 (endereço `0x4B`).

| Recurso | Valor |
|---|---|
| Velocidade | 100 kHz ou 400 kHz (qualquer outra pelo `DIV`) |
| Condições | *start*, *start* repetido e *stop* |
| Reconhecimento | ACK e NACK, nos dois sentidos |
| *Clock stretching* | o escravo pode segurar o SCL em 0, e o controlador espera |
| Erros | NACK e perda de arbitragem |
| Interrupção | fonte 7 da PLIC: fim de comando e erro |

## Pinos

As linhas são de **dreno aberto**: o controlador só puxa para 0 ou solta, e o *pull-up* leva a linha a 1. No XDC, os pinos do sensor e os do Pmod têm o *pull-up* interno da FPGA ligado.

| Linha | Sensor da placa | Pmod JC (com o bit `PMOD`) |
|---|---|---|
| SCL | `TMP_SCL` | pino 3 |
| SDA | `TMP_SDA` | pino 4 |

Com o bit `PMOD`, as duas linhas físicas formam um barramento só: o controlador puxa as duas, e o nível lido é o E delas. Os pinos 3 e 4 do Pmod JC são os da interface I²C do padrão Pmod (Tipo 6).

**Resistores externos.** O *pull-up* interno da FPGA é fraco (da ordem de dezenas de kΩ). Ele basta para um módulo perto da placa, a 100 kHz. A 400 kHz, com fios longos ou com vários módulos, ligue resistores de 2,2 a 4,7 kΩ ao 3,3 V; muitos módulos já os trazem. O barramento do sensor da placa tem os seus.

## Registradores (`0x1000_8000`)

| Offset | Nome | Acesso | Descrição |
|---|---|---|---|
| `0x00` | `DATA` | RW | Escrita: byte do próximo `WRITE`. Leitura: byte do último `READ` |
| `0x04` | `CTRL` | RW | bit 0 `EN`, bit 1 `PMOD` |
| `0x08` | `DIV` | RW | `f_SCL = f_clk / (4 (DIV + 1) + 4)`. Após o reset: 249 (99,6 kHz) |
| `0x0C` | `CMD` | W | bit 0 `START`, bit 1 `STOP`, bit 2 `WRITE`, bit 3 `READ`, bit 4 `NACK`; ignorado com `BUSY` |
| `0x10` | `STATUS` | RW | bit 0 `BUSY`, bit 1 `NACK`, bit 2 `ARB`, bit 3 `BUS`, bit 4 `DONE`, bits 5 e 6 o nível do SCL e do SDA; escrever 1 limpa `ARB` e `DONE` |
| `0x14` | `IE` | RW | bit 0 `DONE`, bit 1 `ERRO` (NACK ou arbitragem perdida) |

### Comandos

Um comando faz, nesta ordem, o que os seus bits pedem: `START` (ou *start* repetido, se o barramento já for do controlador), um byte (`WRITE`, ou `READ` com ACK, ou com NACK se o bit `NACK` estiver ligado) e `STOP`. Uma leitura de registrador do sensor fica assim:

| Comando | Barramento |
|---|---|
| `DATA = 0x96`, `CMD = START \| WRITE` | *start*, endereço `0x4B` com escrita, ACK do sensor |
| `DATA = 0x00`, `CMD = WRITE` | número do registrador, ACK |
| `DATA = 0x97`, `CMD = START \| WRITE` | *start* repetido, endereço com leitura, ACK |
| `CMD = READ` | primeiro byte, ACK do mestre |
| `CMD = READ \| NACK \| STOP` | último byte, NACK, *stop* |

### Decisões de projeto

- **Comandos de um byte**, no modelo dos controladores I²C mais usados. O software monta qualquer transação (escrita, leitura, escrita seguida de leitura, varredura) sem que o *hardware* conheça cada uma, e um byte por comando é rápido o bastante a 400 kHz (22 µs por byte).
- **Sincronizadores de dois *flip-flops*** no SCL e no SDA: as linhas mudam por conta do escravo, sem relação com o relógio do SoC. O mesmo tempo de sincronização entra no período do SCL (os 4 ciclos a mais da fórmula), porque o controlador só conta o tempo em 1 depois de ver o SCL subir; é assim que ele percebe o *clock stretching*.
- **Arbitragem.** Se o controlador solta o SDA (bit 1) e lê 0, outro mestre está transmitindo: ele solta as duas linhas, aborta o comando e liga `ARB`.

## O driver (`hal_i2c`)

```c
#include "hal/hal_i2c.h"

hal_i2c_init(&hal_i2c0, 100000);
uint8_t reg = 0x00, t[2];
hal_i2c_write_read(&hal_i2c0, 0x4B, &reg, 1, t, 2);     // temperatura: 13 bits, 1/16 de grau
int16_t c16 = (int16_t)(t[0] << 8 | t[1]) >> 3;
```

| Função | Para quê |
|---|---|
| `hal_i2c_init(i, hz)` | Liga o controlador; devolve a frequência obtida |
| `hal_i2c_pmod(i, ligado)` | Leva o barramento também ao Pmod JC |
| `hal_i2c_write(i, end, dados, n)` | *start*, endereço, `n` bytes, *stop* |
| `hal_i2c_read(i, end, dados, n)` | *start*, endereço, `n` bytes (o último com NACK), *stop* |
| `hal_i2c_write_read(i, end, w, nw, r, nr)` | Escrita e leitura com *start* repetido |
| `hal_i2c_scan(i, achados, max)` | Endereços de `0x08` a `0x77` que respondem |

Os retornos são `HAL_I2C_OK`, `HAL_I2C_NACK`, `HAL_I2C_ARB` e `HAL_I2C_TIMEOUT` (um escravo segurou o SCL por mais de 50 ms).

## Verificação

- **Teste unitário** (`sim/perips/unit/test_i2c_controller.py`): uma EEPROM em Python, com as linhas em dreno aberto, confere a varredura, a escrita, a leitura com *start* repetido e NACK no último byte, o *clock stretching*, o período do SCL, a perda de arbitragem e a interrupção.
- **Na placa** (`make upload SW=i2c_test`): a varredura encontra o ADT7420 (`0x4B`), o registrador de identificação vale `0xCB`, e a temperatura é impressa por alguns segundos (encostar o dedo no sensor a faz subir).
