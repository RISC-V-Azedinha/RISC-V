/*
 * rtos_demo.c - Demonstração do FreeRTOS no SoC.
 *
 * Tarefas:
 *   - pisca   (prioridade 2): alterna o LED LD0 a cada 250 ms com xTaskDelayUntil e mede, pelo mtime do
 *                             CLINT, o erro de cada período em relação aos 250 ms esperados.
 *   - carga_a,
 *     carga_b (prioridade 1): laços que nunca bloqueiam; só avançam juntas porque o tick divide o tempo
 *                             entre elas (preempção com time slicing). LD8..LD15 mostram o progresso.
 *   - relatorio (prioridade 2): a cada segundo, manda o estado para a fila do console.
 *   - console (prioridade 3): única tarefa que escreve na UART; recebe da fila os relatórios e os
 *                             caracteres digitados (a ISR da UART, pela PLIC, coloca-os na mesma fila).
 *
 * Saída na UART (115200 8N1), uma linha por segundo:
 *   [t=12s] A=1834221 B=1834198 pisca=48 erro_max=3us heap=87304 pilha_min=180
 * Digitar uma tecla ecoa "tecla: x" (interrupção externa atendida com as tarefas rodando).
 */

#include <stdint.h>

#include "FreeRTOS.h"
#include "queue.h"
#include "task.h"

#include "freertos_port.h"
#include "hal/hal_gpio.h"
#include "hal/hal_irq.h"
#include "hal/hal_plic.h"
#include "hal/hal_timer.h"
#include "hal/hal_uart.h"

#define PERIODO_PISCA_MS  250u
#define CICLOS_POR_US     (configCPU_CLOCK_HZ / 1000000u)

/* Mensagens para a tarefa console */
typedef enum { EV_RELATORIO, EV_TECLA } evento_tipo_t;

typedef struct {
    evento_tipo_t tipo;
    char          tecla;
    uint32_t      segundos, carga_a, carga_b, piscadas, erro_max_us, heap_livre, pilha_min;
} evento_t;

static QueueHandle_t g_fila_console;

/* Estado compartilhado (escrito por uma tarefa, lido pelo relatório) */
static volatile uint32_t g_carga_a, g_carga_b, g_piscadas, g_erro_max_us;
static TaskHandle_t g_tarefas[5];

/* ------------------------------------------------------------------------------------------------------------
 * Impressão sem printf
 * ---------------------------------------------------------------------------------------------------------- */

static void imprime_u32(uint32_t v) {
    char buf[11];
    int n = 0;
    do { buf[n++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (n) hal_uart_putc(buf[--n]);
}

static void imprime_campo(const char *nome, uint32_t v, const char *unidade) {
    hal_uart_puts(nome);
    imprime_u32(v);
    hal_uart_puts(unidade);
}

/* ------------------------------------------------------------------------------------------------------------
 * Interrupção da UART (PLIC): lê o que chegou e entrega à tarefa console
 * ---------------------------------------------------------------------------------------------------------- */

static void isr_uart(void) {
    BaseType_t acordou_prioritaria = pdFALSE;
    while (hal_uart_kbhit()) {
        evento_t ev = { .tipo = EV_TECLA, .tecla = hal_uart_getc() };
        xQueueSendFromISR(g_fila_console, &ev, &acordou_prioritaria);
    }
    portYIELD_FROM_ISR(acordou_prioritaria);
}

/* ------------------------------------------------------------------------------------------------------------
 * Tarefas
 * ---------------------------------------------------------------------------------------------------------- */

static void tarefa_pisca(void *arg) {
    (void)arg;
    const uint64_t periodo_ciclos = (uint64_t)PERIODO_PISCA_MS * (configCPU_CLOCK_HZ / 1000u);
    TickType_t ultimo = xTaskGetTickCount();
    uint64_t t_anterior = 0;

    for (;;) {
        xTaskDelayUntil(&ultimo, pdMS_TO_TICKS(PERIODO_PISCA_MS));
        uint64_t agora = hal_timer_get_cycles();

        if (t_anterior != 0) {
            /* Erro do período medido pelo mtime (independente do contador de ticks do kernel) */
            uint64_t medido = agora - t_anterior;
            uint64_t erro = medido > periodo_ciclos ? medido - periodo_ciclos : periodo_ciclos - medido;
            uint32_t erro_us = (uint32_t)(erro / CICLOS_POR_US);
            if (erro_us > g_erro_max_us) g_erro_max_us = erro_us;
        }
        t_anterior = agora;

        taskENTER_CRITICAL();                                        /* LEDs compartilhados */
        hal_leds_write((uint16_t)((hal_leds_read() & ~1u) | (g_piscadas & 1u ? 0u : 1u)));
        taskEXIT_CRITICAL();
        g_piscadas++;
    }
}

static void tarefa_carga(void *arg) {
    volatile uint32_t *contador = (volatile uint32_t *)arg;
    const uint32_t bit = (contador == &g_carga_a) ? 8u : 12u;    /* A: LD8..LD11, B: LD12..LD15 */

    for (;;) {
        (*contador)++;
        if ((*contador & 0x3FFFFu) == 0) {                           /* progresso visível nos LEDs */
            uint32_t passo = (*contador >> 18) & 0xFu;
            taskENTER_CRITICAL();                                    /* LEDs compartilhados com outras tarefas */
            hal_leds_write((uint16_t)((hal_leds_read() & ~(0xFu << bit)) | (passo << bit)));
            taskEXIT_CRITICAL();
        }
    }
}

static void tarefa_relatorio(void *arg) {
    (void)arg;
    TickType_t ultimo = xTaskGetTickCount();
    uint32_t segundos = 0;

    for (;;) {
        xTaskDelayUntil(&ultimo, pdMS_TO_TICKS(1000));
        segundos++;

        uint32_t pilha_min = UINT32_MAX;
        for (unsigned i = 0; i < sizeof(g_tarefas) / sizeof(g_tarefas[0]); i++) {
            uint32_t livre = (uint32_t)uxTaskGetStackHighWaterMark(g_tarefas[i]);
            if (livre < pilha_min) pilha_min = livre;
        }

        evento_t ev = {
            .tipo = EV_RELATORIO, .segundos = segundos, .carga_a = g_carga_a, .carga_b = g_carga_b,
            .piscadas = g_piscadas, .erro_max_us = g_erro_max_us,
            .heap_livre = (uint32_t)xPortGetFreeHeapSize(), .pilha_min = pilha_min,
        };
        xQueueSend(g_fila_console, &ev, portMAX_DELAY);
    }
}

static void tarefa_console(void *arg) {
    (void)arg;
    evento_t ev;

    for (;;) {
        xQueueReceive(g_fila_console, &ev, portMAX_DELAY);
        if (ev.tipo == EV_TECLA) {
            hal_uart_puts("tecla: ");
            hal_uart_putc(ev.tecla);
            hal_uart_puts("\r\n");
            continue;
        }
        imprime_campo("[t=", ev.segundos, "s]");
        imprime_campo(" A=", ev.carga_a, "");
        imprime_campo(" B=", ev.carga_b, "");
        imprime_campo(" pisca=", ev.piscadas, "");
        imprime_campo(" erro_max=", ev.erro_max_us, "us");
        imprime_campo(" heap=", ev.heap_livre, "");
        imprime_campo(" pilha_min=", ev.pilha_min, "\r\n");
    }
}

/* ------------------------------------------------------------------------------------------------------------
 * main
 * ---------------------------------------------------------------------------------------------------------- */

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\n=== FreeRTOS " tskKERNEL_VERSION_NUMBER " no SoC RISC-V ===\r\n");

    freertos_plataforma_init();
    g_fila_console = xQueueCreate(16, sizeof(evento_t));
    configASSERT(g_fila_console != NULL);

    /* UART pela PLIC: cada caractere recebido vira um evento para o console */
    hal_irq_register(PLIC_SOURCE_UART, isr_uart);
    hal_plic_set_priority(PLIC_SOURCE_UART, 1);
    hal_plic_enable(PLIC_SOURCE_UART);

    BaseType_t ok = pdPASS;
    ok &= xTaskCreate(tarefa_console,   "console",   configMINIMAL_STACK_SIZE * 2, NULL,       3, &g_tarefas[0]);
    ok &= xTaskCreate(tarefa_pisca,     "pisca",     configMINIMAL_STACK_SIZE,     NULL,       2, &g_tarefas[1]);
    ok &= xTaskCreate(tarefa_relatorio, "relatorio", configMINIMAL_STACK_SIZE,     NULL,       2, &g_tarefas[2]);
    ok &= xTaskCreate(tarefa_carga,     "carga_a",   configMINIMAL_STACK_SIZE,     (void *)&g_carga_a, 1, &g_tarefas[3]);
    ok &= xTaskCreate(tarefa_carga,     "carga_b",   configMINIMAL_STACK_SIZE,     (void *)&g_carga_b, 1, &g_tarefas[4]);
    configASSERT(ok == pdPASS);

    hal_uart_puts("Tarefas criadas; iniciando o escalonador.\r\n");
    vTaskStartScheduler();

    freertos_erro_fatal("vTaskStartScheduler retornou", "heap", (uint32_t)xPortGetFreeHeapSize());
    return 0;
}
