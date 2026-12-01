#ifndef HAL_UART_H
#define HAL_UART_H

#include <stdint.h>

/*
 * HAL das UARTs.
 *
 * Todas as UARTs do SoC usam o mesmo controlador, então as funções hal_uart_dev_* recebem a instância.
 * As instâncias disponíveis são:
 *
 *   hal_uart0  UART do console (USB), usada pelo bootloader e pelo printf
 *   hal_uart2  UART2 nos pinos 2 (TX) e 3 (RX) do Pmod JA; enquanto desabilitada, esses pinos são GPIO
 *
 * As funções hal_uart_* sem instância (hal_uart_putc, hal_uart_puts, ...) operam no console e são a API
 * que os programas já usam; hal_uart2.h tem os atalhos equivalentes da UART2.
 */

/* Instância de uma UART: só o endereço base, por enquanto */
typedef struct {
    uint32_t base;
} hal_uart_t;

extern const hal_uart_t hal_uart0;
extern const hal_uart_t hal_uart2;

/* ============================================================================================================== */
/* API POR INSTÂNCIA                                                                                              */
/* ============================================================================================================== */

/* Descarta o que estiver na FIFO de recepção (lixo recebido durante o boot, por exemplo). */
void hal_uart_dev_init(const hal_uart_t *u);

/* Descarta a FIFO de recepção e liga a saída da UART nos pinos (bit EN). Só a UART2 tem pinos compartilhados. */
void hal_uart_dev_enable(const hal_uart_t *u);

/* Espera o último byte sair e desliga a saída da UART (os pinos voltam ao GPIO). */
void hal_uart_dev_disable(const hal_uart_t *u);

/* Envia um caractere (bloqueante: espera o transmissor ficar livre). */
void hal_uart_dev_putc(const hal_uart_t *u, char c);

/* Envia uma string terminada em nulo (bloqueante). */
void hal_uart_dev_puts(const hal_uart_t *u, const char *s);

/* Retorna 1 se houver dados na FIFO de recepção, 0 se estiver vazia. */
int hal_uart_dev_kbhit(const hal_uart_t *u);

/* Recebe um caractere (bloqueante): espera um dado, lê e avança a FIFO. */
char hal_uart_dev_getc(const hal_uart_t *u);

/* ============================================================================================================== */
/* API DO CONSOLE (hal_uart0)                                                                                     */
/* ============================================================================================================== */

/* Inicializa a UART do console (descarta a FIFO de recepção). */
void hal_uart_init(void);

/* Envia um único caractere (Blocking). */
void hal_uart_putc(char c);

/* Envia uma string terminada em nulo (Blocking). */
void hal_uart_puts(const char *s);

/* Retorna 1 se houver dados na FIFO, 0 se estiver vazia. */
int hal_uart_kbhit(void);

/* Recebe um único caractere (Blocking). */
char hal_uart_getc(void);

#endif /* HAL_UART_H */
