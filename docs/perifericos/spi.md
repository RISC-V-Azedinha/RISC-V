# SPI

## Visão geral

O SoC tem um controlador SPI mestre de uso geral (`rtl/perips/spi/spi_controller.vhd`), no barramento APB, em `0x1000_7000`. Ele serve para sensores, telas (como o Pmod OLED), memórias e módulos de rádio. O único SPI de antes era o do [cartão microSD](sd.md), dedicado a ele.

| Recurso | Valor |
|---|---|
| Modos | 0 a 3 (CPOL e CPHA) |
| Ordem dos bits | mais significativo primeiro (padrão) ou menos significativo primeiro |
| Frequência do SCK | `f_clk / (2 (DIV + 1))`, de 25 MHz a 763 Hz a 100 MHz |
| *Chip selects* | 4, controlados pelo software |
| FIFOs | 16 bytes de transmissão e 16 de recepção |
| DMA | registrador `DATA` com estados de espera: o DMA envia e recebe blocos sem a CPU |
| Interrupção | fonte 6 da PLIC: fim da transmissão, transmissão até a metade, recepção da metade para cima |

## Pinos

| Sinal | Acelerômetro da placa (CS 0) | Pmod JB (com o bit `PMOD`) |
|---|---|---|
| CS | `ACL_CSN` | CS 1 no pino 1, CS 2 no pino 7, CS 3 no pino 8 |
| MOSI | `ACL_MOSI` | pino 2 |
| MISO | `ACL_MISO` | pino 3 |
| SCK | `ACL_SCLK` | pino 4 |

O SCK e o MOSI vão aos dois lugares ao mesmo tempo, e o MISO vem de quem está selecionado: do acelerômetro com o CS 0, do Pmod com os outros. Os pinos 1 a 4 do Pmod JB seguem a interface SPI do padrão Pmod (Tipo 2), e qualquer módulo SPI da Digilent encaixa direto. Sem o bit `PMOD`, o Pmod JB inteiro continua com o [GPIO](gpio.md).

O acelerômetro é o ADXL362 da Nexys A7 (e da Nexys 4, em outros pinos, escolhidos pelo XDC da placa).

## Registradores (`0x1000_7000`)

| Offset | Nome | Acesso | Descrição |
|---|---|---|---|
| `0x00` | `DATA` | RW | Escrita: põe o byte (bits 7:0) na FIFO de transmissão. Leitura: tira um byte da FIFO de recepção; o bit 8 diz se havia byte |
| `0x04` | `CTRL` | RW | bit 0 `EN`, bit 1 `CPOL`, bit 2 `CPHA`, bit 3 `LSB`, bit 4 `RXOFF` (não guarda o que chega), bit 5 `PMOD`, bit 8 `FLUSH` (escrita: esvazia as FIFOs e zera `COUNT`) |
| `0x08` | `DIV` | RW | Meio período do SCK em ciclos, menos 1 (mínimo 1). Após o reset: 49, ou seja, 1 MHz |
| `0x0C` | `CS` | RW | Bit *i* = 1: *chip select* *i* ativo (pino em 0) |
| `0x10` | `STATUS` | RW | bit 0 `BUSY`, bit 1 `TX_FULL`, bit 2 `TX_EMPTY`, bit 3 `RX_VALID`, bit 4 `RX_FULL`, bit 5 `RX_OVF` (byte perdido; escrever 1 limpa), bits 12:8 e 20:16 a ocupação das FIFOs |
| `0x14` | `IE` | RW | bit 0 `DONE` (nada a transmitir), bit 1 `TX_HALF`, bit 2 `RX_HALF` |
| `0x18` | `COUNT` | RW | Bytes de enchimento (`0xFF`) a enviar quando a FIFO de transmissão esvazia, para só receber |

### Estados de espera no `DATA`

Uma escrita no `DATA` com a FIFO de transmissão cheia espera, com `PREADY` em 0, até abrir espaço. Uma leitura com a FIFO de recepção vazia espera o próximo byte, se ainda houver algum a caminho (`BUSY` = 1 e `RXOFF` = 0); sem nada a caminho, ela volta na hora com o bit 8 em 0. Com o controlador desligado (`EN` = 0), nada espera, para que o barramento nunca trave.

É isso que permite o DMA:

- **Enviar um bloco:** o DMA copia da memória para o `DATA` com o destino fixo. Com `RXOFF`, a recepção não enche.
- **Receber um bloco:** o software escreve o tamanho em `COUNT`, e o DMA copia do `DATA` para a memória com a origem fixa. Cada leitura espera o seu byte.

O DMA move palavras de 32 bits, e o SPI usa o byte de baixo de cada uma: o bloco fica na memória com um byte por palavra.

Enquanto uma leitura ou uma escrita espera, o APB fica ocupado, e um acesso a outro periférico de controle espera junto. Um byte a 12,5 MHz leva 64 ciclos.

### Decisões de projeto

- **O *chip select* é do software.** Cada dispositivo tem a sua forma de transação (comando, endereço, rajada), e o software sabe quando ela começa e termina. Um CS automático por byte serviria só aos dispositivos mais simples.
- **O MISO passa por um registrador** antes de ser amostrado, porque vem de fora da FPGA. O dado do escravo é síncrono ao SCK que o próprio controlador gera, então um registrador (no IOB) basta, sem sincronizador. Por isso o `DIV` mínimo é 1 (SCK de até 25 MHz).
- **Um byte por palavra no DMA.** O DMA do SoC só move palavras. Empacotar 4 bytes por palavra pouparia memória, mas pediria FIFOs que entram e saem 4 bytes por vez.

## O driver (`hal_spi`)

```c
#include "hal/hal_spi.h"

hal_spi_init(&hal_spi0, 5000000, 0, 0);        // 5 MHz, modo 0, MSB primeiro
uint8_t tx[6] = { 0x0B, 0x00 }, rx[6];         // ADXL362: leitura a partir do registrador 0
hal_spi_select(&hal_spi0, 0);
hal_spi_transfer(&hal_spi0, tx, rx, 6);        // rx[2..4] = 0xAD, 0x1D, 0xF2
hal_spi_deselect(&hal_spi0);
```

| Função | Para quê |
|---|---|
| `hal_spi_init(s, hz, modo, lsb_first)` | Liga o controlador; devolve a frequência obtida (a mais alta que não passa de `hz`) |
| `hal_spi_pmod(s, ligado)` | Leva o barramento também ao Pmod JB |
| `hal_spi_select(s, cs)`, `hal_spi_deselect(s)` | Ativa um CS / desativa todos, depois de o último byte sair |
| `hal_spi_transfer(s, tx, rx, n)` | Bloqueante, com até 8 bytes a caminho; `tx` nulo envia `0xFF`, `rx` nulo descarta |
| `hal_spi_transfer_irq(s, tx, rx, n)` | Pela interrupção: a CPU (ou a tarefa do FreeRTOS) dorme até o fim |
| `hal_spi_write_dma(s, palavras, n)`, `hal_spi_read_dma(s, palavras, n)` | Pelo DMA, um byte por palavra |

## Verificação

- **Teste unitário** (`sim/perips/unit/test_spi_controller.py`): um escravo SPI em Python, nos quatro modos e nas duas ordens de bits, confere cada bit e o período do SCK; as FIFOs e os estados de espera (40 bytes seguidos, sem perda); o `COUNT` com 50 leituras seguidas, como o DMA; o estouro e o `FLUSH`; os CS e a interrupção.
- **Na placa** (`make upload SW=spi_test`): lê a identificação do ADXL362 (`0xAD`, `0x1D`, `0xF2`) pelos três caminhos da HAL, confere 1 KB lido pelo DMA com o mesmo bloco lido de forma bloqueante, e imprime as acelerações.
