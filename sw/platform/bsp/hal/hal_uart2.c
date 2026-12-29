#include "hal_uart2.h"
#include "hal_uart.h"

/* Atalhos da UART2: a implementação é a mesma das demais UARTs (hal_uart.c) */

void hal_uart2_init(void)          { hal_uart_dev_enable(&hal_uart2); }
void hal_uart2_disable(void)       { hal_uart_dev_disable(&hal_uart2); }
void hal_uart2_putc(char c)        { hal_uart_dev_putc(&hal_uart2, c); }
void hal_uart2_puts(const char *s) { hal_uart_dev_puts(&hal_uart2, s); }
int  hal_uart2_kbhit(void)         { return hal_uart_dev_kbhit(&hal_uart2); }
char hal_uart2_getc(void)          { return hal_uart_dev_getc(&hal_uart2); }
