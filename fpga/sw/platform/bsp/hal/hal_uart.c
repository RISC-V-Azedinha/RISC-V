#include "hal_uart.h"
#include "memory_map.h"

/* Instâncias (endereços de soc_config.yml) */
const hal_uart_t hal_uart0 = { UART_BASE_ADDR };
const hal_uart_t hal_uart2 = { UART2_BASE_ADDR };

#define REG_DATA(u)  MMIO32((u)->base + UART_REG_DATA_OFFSET)
#define REG_CTRL(u)  MMIO32((u)->base + UART_REG_CTRL_OFFSET)
#define REG_EN(u)    MMIO32((u)->base + UART_REG_EN_OFFSET)

/* ============================================================================================================== */
/* API POR INSTÂNCIA                                                                                              */
/* ============================================================================================================== */

void hal_uart_dev_init(const hal_uart_t *u) {
    /* HARDWARE FLUSH: zera os ponteiros da FIFO, descartando o que chegou antes */
    REG_CTRL(u) = UART_CMD_RX_FLUSH;
}

void hal_uart_dev_enable(const hal_uart_t *u) {
    /* Descarta o que chegou antes e só então toma os pinos */
    REG_CTRL(u) = UART_CMD_RX_FLUSH;
    REG_EN(u)   = UART_EN;
}

void hal_uart_dev_disable(const hal_uart_t *u) {
    /* Espera o último byte sair antes de devolver o pino de TX ao GPIO */
    while (REG_CTRL(u) & UART_STATUS_TX_BUSY);
    REG_EN(u) = 0;
}

void hal_uart_dev_putc(const hal_uart_t *u, char c) {
    /* 1. Polling: espera o bit TX_BUSY baixar */
    while (REG_CTRL(u) & UART_STATUS_TX_BUSY);

    /* 2. Write: escreve o caractere no registrador de dados */
    REG_DATA(u) = c;
}

void hal_uart_dev_puts(const hal_uart_t *u, const char *s) {
    while (*s) {
        hal_uart_dev_putc(u, *s++);
    }
}

int hal_uart_dev_kbhit(const hal_uart_t *u) {
    /* Bit RX_VALID: há dado na cabeça da FIFO */
    return (REG_CTRL(u) & UART_STATUS_RX_VALID) ? 1 : 0;
}

char hal_uart_dev_getc(const hal_uart_t *u) {
    /* 1. Polling: espera chegar dado (RX_VALID = 1) */
    while ((REG_CTRL(u) & UART_STATUS_RX_VALID) == 0);

    /* 2. Read (PEEK): lê o dado que está na cabeça da fila */
    char c = (char)REG_DATA(u);

    /* 3. Command (POP): avisa o hardware para descartar o byte lido */
    REG_CTRL(u) = UART_CMD_RX_POP;

    return c;
}

/* ============================================================================================================== */
/* API DO CONSOLE                                                                                                 */
/* ============================================================================================================== */

void hal_uart_init(void)          { hal_uart_dev_init(&hal_uart0); }
void hal_uart_putc(char c)        { hal_uart_dev_putc(&hal_uart0, c); }
void hal_uart_puts(const char *s) { hal_uart_dev_puts(&hal_uart0, s); }
int  hal_uart_kbhit(void)         { return hal_uart_dev_kbhit(&hal_uart0); }
char hal_uart_getc(void)          { return hal_uart_dev_getc(&hal_uart0); }
