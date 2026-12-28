# UART e UART2

O SoC tem duas UARTs: a do **USB**, a 921.600 bit/s, usada pelo bootloader, pelo depurador e pelos programas para falar com o computador; e a **UART2**, a 115.200 bit/s, nos pinos 2 (TX) e 3 (RX) do Pmod JA, para ligar módulos externos, como uma ponte Bluetooth. As duas têm a mesma interface: o envio espera o transmissor ficar livre, e a recepção lê de uma FIFO de 64 bytes. O hardware está descrito em [UART](../perifericos/uart.md).

## Referência

| Função | Uso |
|---|---|
| `hal_uart_init()` | Prepara a UART do USB |
| `hal_uart_putc(c)` | Envia um caractere; espera o transmissor ficar livre |
| `hal_uart_puts(s)` | Envia uma *string* terminada em zero |
| `hal_uart_kbhit()` | Retorna 1 se há um caractere na FIFO de recepção, sem bloquear |
| `hal_uart_getc()` | Espera um caractere, retira-o da FIFO e o devolve |
| `hal_uart2_init()` | Habilita a UART2, descarta a FIFO e toma os pinos 2 e 3 do JA (antes, eles são GPIO) |
| `hal_uart2_disable()` | Desabilita a UART2 e devolve os pinos ao GPIO |
| `hal_uart2_putc`, `hal_uart2_puts`, `hal_uart2_kbhit`, `hal_uart2_getc` | O mesmo que as funções da UART do USB |

### API por instância

As duas UARTs usam o mesmo controlador, e a HAL tem uma única implementação, com a instância como parâmetro. As funções acima são atalhos para ela.

| Função | Uso |
|---|---|
| `hal_uart_dev_init(u)` | Descarta a FIFO de recepção |
| `hal_uart_dev_enable(u)`, `hal_uart_dev_disable(u)` | Liga/desliga a saída nos pinos (bit `EN`; só a UART2 compartilha pinos com o GPIO) |
| `hal_uart_dev_putc(u, c)`, `hal_uart_dev_puts(u, s)` | Envia um caractere ou uma *string* |
| `hal_uart_dev_kbhit(u)`, `hal_uart_dev_getc(u)` | Recepção, como acima |
| `hal_uart_dev_irq_enable(u)` | Liga a recepção por interrupção (ver abaixo) |
| `hal_uart_dev_read(u, buf, n, timeout_ms)` | Lê até `n` bytes: espera o primeiro por até `timeout_ms` (`HAL_OS_FOREVER`: sem limite) e devolve o que já houver; retorna quantos leu (0 no *timeout*) |
| `hal_uart_dev_write(u, buf, n)` | Envia `n` bytes de uma vez |
| `hal_uart_dev_rx_perdidos(u)` | Bytes descartados porque o *buffer* de recepção encheu |

As instâncias são `&hal_uart0` (USB) e `&hal_uart2` (Pmod JA), com os endereços de `soc_config.yml`. Uma UART nova no SoC ganha só uma instância, sem código novo na HAL:

```c
hal_uart_dev_puts(&hal_uart2, "ola pelo Pmod JA\r\n");
```

### Recepção por interrupção

Depois de `hal_irq_init()` (ou `freertos_plataforma_init()`, com o FreeRTOS), `hal_uart_dev_irq_enable(u)` liga a interrupção da UART na PLIC. A ISR esvazia a FIFO do hardware num *buffer* circular de 256 bytes (`HAL_UART_RX_BUF`). A partir daí:

- `getc`, `kbhit` e `hal_uart_dev_read` leem do *buffer*, e o código que já usava `getc` continua funcionando;
- quem espera dados **não gira num laço**: sob o FreeRTOS, a tarefa fica bloqueada até a ISR avisar; em *bare-metal*, o núcleo dorme com `wfi`;
- rajadas maiores que a FIFO de 64 bytes do hardware não se perdem enquanto o programa está ocupado.

Com o FreeRTOS, a transmissão de cada UART é exclusiva: uma *string* inteira sai antes da de outra tarefa. Os detalhes estão em [Sincronização e RTOS](sincronizacao.md).

!!! tip "Leitura sem bloquear"
    `hal_uart_getc()` só retorna quando chega um caractere. Para um programa que faz outras coisas enquanto espera (um jogo, por exemplo), teste antes com `hal_uart_kbhit()`, ou use a [interrupção da UART](interrupcoes.md#exemplo-recepcao-por-interrupcao).

## Exemplo: eco em maiúsculas

```c
#include "hal/hal_uart.h"

// Eco em maiúsculas: devolve cada letra recebida convertida para maiúscula.
int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nDigite algo (Enter quebra a linha):\r\n");

    while (1) {
        char c = hal_uart_getc();                 // espera um caractere
        if (c >= 'a' && c <= 'z') c -= 'a' - 'A';
        if (c == '\r') hal_uart_puts("\r\n");
        else           hal_uart_putc(c);
    }
}
```

## Exemplo: ponte entre as duas UARTs

Repassa cada byte de uma UART para a outra; com um módulo Bluetooth no Pmod JA, o computador conversa com o módulo pelo cabo USB da placa.

```c
#include "hal/hal_uart.h"
#include "hal/hal_uart2.h"

// Ponte entre a UART do USB e a UART2 do Pmod JA (por exemplo, para um módulo Bluetooth).
int main(void) {
    hal_uart_init();
    hal_uart2_init();                             // toma os pinos 2 e 3 do JA
    hal_uart_puts("\r\nPonte USB <-> Pmod JA ativa\r\n");

    while (1) {
        if (hal_uart_kbhit())  hal_uart2_putc(hal_uart_getc());
        if (hal_uart2_kbhit()) hal_uart_putc(hal_uart2_getc());
    }
}
```

Para executar, salve o programa em `fpga/sw/apps/demo_uart.c` e envie-o com `make upload SW=demo_uart`.
