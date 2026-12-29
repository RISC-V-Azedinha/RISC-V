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
 *
 * Recepção por interrupção (opcional): hal_uart_dev_irq_enable() liga a IRQ da UART na PLIC; a ISR esvazia a
 * FIFO do hardware num buffer circular de HAL_UART_RX_BUF bytes. A partir daí getc/kbhit/read leem do buffer
 * e uma tarefa que espera dados fica bloqueada (com o FreeRTOS) ou dorme com WFI (bare-metal), em vez de girar.
 * Requer hal_irq_init() antes (ou freertos_plataforma_init(), com o FreeRTOS).
 *
 * Com o FreeRTOS, a transmissão (putc, puts, write) é exclusiva: uma string inteira sai sem se misturar com a de
 * outra tarefa. O hardware não tem interrupção de transmissão, então o envio continua por polling do TX_BUSY.
 */

#define HAL_UART_RX_BUF  256u   /* bytes do buffer de recepção por instância (potência de 2) */

/* Instância de uma UART */
typedef struct {
    uint32_t base;      /* endereço base */
    uint32_t irq;       /* fonte na PLIC */
    uint32_t idx;       /* índice do estado interno (buffer, mutex) */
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

/* Liga a recepção por interrupção (buffer circular). Chamar uma vez, antes de usar a UART em tarefas. */
void hal_uart_dev_irq_enable(const hal_uart_t *u);

/* Lê até n bytes: espera até timeout_ms (HAL_OS_FOREVER: sem limite) pelo primeiro e devolve o que já houver.
 * Retorna quantos bytes leu (0 no timeout). Funciona também sem a recepção por interrupção, por polling. */
int hal_uart_dev_read(const hal_uart_t *u, char *buf, int n, uint32_t timeout_ms);

/* Envia n bytes de uma vez, sem se misturar com o envio de outra tarefa. */
void hal_uart_dev_write(const hal_uart_t *u, const char *buf, int n);

/* Bytes perdidos porque o buffer de recepção encheu (a tarefa não leu a tempo). */
uint32_t hal_uart_dev_rx_perdidos(const hal_uart_t *u);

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
