/*
 * freertos_port.c - Integração do FreeRTOS com o SoC: tratadores de interrupção e exceção chamados pelo
 * port RISC-V (portASM.S) e os ganchos de erro do kernel.
 *
 * Fluxo de um trap (portable/GCC/RISC-V/portASM.S):
 *   - interrupção do temporizador (mcause 0x80000007): tratada pelo próprio port (tick e troca de tarefa);
 *   - ECALL (mcause 11): troca de contexto pedida por taskYIELD();
 *   - outra interrupção: freertos_risc_v_application_interrupt_handler(mcause), abaixo;
 *   - outra exceção:     freertos_risc_v_application_exception_handler(mcause), abaixo.
 */

#include <stdint.h>

#include "FreeRTOS.h"
#include "task.h"

#include "freertos_port.h"
#include "hal/hal_irq.h"
#include "hal/hal_uart.h"
#include "memory_map.h"

extern void freertos_risc_v_trap_handler(void);

#define MCAUSE_IRQ_SOFT  0x80000003u
#define MCAUSE_IRQ_EXT   0x8000000Bu

/* ------------------------------------------------------------------------------------------------------------
 * Inicialização
 * ---------------------------------------------------------------------------------------------------------- */

void freertos_plataforma_init(void) {
    hal_irq_init();                                         /* PLIC zerada e mie.MEIP ligado */
    hal_irq_set_handler(freertos_risc_v_trap_handler);      /* alinhado em 256 bytes pelo port (modo direto) */
}

/* ------------------------------------------------------------------------------------------------------------
 * Tratadores chamados pelo port (já na pilha de interrupções, com o contexto da tarefa salvo)
 * ---------------------------------------------------------------------------------------------------------- */

void freertos_risc_v_application_interrupt_handler(uint32_t mcause) {
    if (mcause == MCAUSE_IRQ_EXT) {
        hal_irq_dispatch_external();                        /* claim -> ISR registrada -> complete */
    } else if (mcause == MCAUSE_IRQ_SOFT) {
        CLINT_MSIP = 0;                                     /* não usada pelo port: só limpa */
    } else {
        freertos_erro_fatal("interrupcao inesperada", "mcause", mcause);
    }
}

void freertos_risc_v_application_exception_handler(uint32_t mcause) {
    freertos_erro_fatal("excecao", "mcause", mcause);
}

/* ------------------------------------------------------------------------------------------------------------
 * Ganchos do kernel
 * ---------------------------------------------------------------------------------------------------------- */

void vApplicationStackOverflowHook(TaskHandle_t tarefa, char *nome) {
    (void)tarefa;
    freertos_erro_fatal("estouro de pilha na tarefa", nome, 0);
}

/* Tarefa ociosa: nada a fazer até a próxima interrupção (tick ou periférico). O WFI tira o núcleo do barramento,
 * que fica livre para o DMA, em vez de girar no laço da tarefa ociosa. */
void vApplicationIdleHook(void) {
    asm volatile ("wfi");
}

void vApplicationMallocFailedHook(void) {
    freertos_erro_fatal("heap do FreeRTOS esgotado", "livre", (uint32_t)xPortGetFreeHeapSize());
}

void freertos_assert_falhou(const char *arquivo, int linha) {
    freertos_erro_fatal("configASSERT", arquivo, (uint32_t)linha);
}

/* ------------------------------------------------------------------------------------------------------------
 * Erro fatal
 * ---------------------------------------------------------------------------------------------------------- */

static void imprime_hex(uint32_t v) {
    hal_uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4) {
        uint32_t n = (v >> i) & 0xF;
        hal_uart_putc((char)(n < 10 ? '0' + n : 'A' + n - 10));
    }
}

void freertos_erro_fatal(const char *motivo, const char *detalhe, uint32_t valor) {
    uint32_t mcause, mepc, mtval;
    hal_irq_global_disable();
    asm volatile ("csrr %0, mcause" : "=r"(mcause));
    asm volatile ("csrr %0, mepc"   : "=r"(mepc));
    asm volatile ("csrr %0, mtval"  : "=r"(mtval));

    hal_uart_puts("\r\n*** FreeRTOS: ");
    hal_uart_puts(motivo);
    hal_uart_puts(" (");
    hal_uart_puts(detalhe ? detalhe : "?");
    hal_uart_puts(" ");
    imprime_hex(valor);
    hal_uart_puts(")\r\n    mcause=");
    imprime_hex(mcause);
    hal_uart_puts(" mepc=");
    imprime_hex(mepc);
    hal_uart_puts(" mtval=");
    imprime_hex(mtval);
    hal_uart_puts("\r\n");
    for (;;) { }
}
