/*
 * freertos_port.h - Integração do FreeRTOS com o SoC.
 *
 * Uso numa aplicação (fpga/sw/rtos/):
 *
 *     hal_uart_init();
 *     freertos_plataforma_init();          // PLIC + mtvec apontando para o tratador do FreeRTOS
 *     hal_irq_register(PLIC_SOURCE_UART, minha_isr);   // ISRs da PLIC, como no bare-metal
 *     xTaskCreate(...);
 *     vTaskStartScheduler();               // liga o tick do CLINT e as interrupções
 *
 * Os callbacks registrados com hal_irq_register() rodam na pilha de interrupções do FreeRTOS e podem
 * usar as funções "FromISR" da API, terminando com portYIELD_FROM_ISR(xHigherPriorityTaskWoken).
 */

#ifndef FREERTOS_PORT_H
#define FREERTOS_PORT_H

#include <stdint.h>

/**
 * @brief Prepara o SoC para o FreeRTOS: inicializa a PLIC (prioridades e habilitações zeradas), habilita a
 * interrupção externa no mie e aponta o mtvec para freertos_risc_v_trap_handler. Chamar antes de criar as
 * tarefas; as interrupções só são ligadas globalmente quando o escalonador começa.
 */
void freertos_plataforma_init(void);

/**
 * @brief Imprime uma mensagem de erro fatal na UART (com mcause, mepc e mtval) e trava a CPU com as
 * interrupções desligadas. Usada pelos ganchos de estouro de pilha, falta de memória, configASSERT e
 * exceções inesperadas.
 */
void freertos_erro_fatal(const char *motivo, const char *detalhe, uint32_t valor);

#endif /* FREERTOS_PORT_H */
