/*
 * rtos_hal.c - Teste autoverificável da HAL sob o FreeRTOS: UART e DMA compartilhados por várias tarefas.
 *
 * Três tarefas trabalhadoras de mesma prioridade (com time slicing) usam o DMA e a UART ao mesmo tempo:
 *   - cada uma copia um buffer próprio com hal_dma_memcpy, espera o fim pela interrupção do DMA (bloqueada,
 *     liberando a CPU) e confere a cópia palavra por palavra;
 *   - a cada lote de cópias, escreve uma linha longa na UART com uma única chamada (hal_uart_puts).
 * Uma quarta tarefa lê a UART pela interrupção de recepção (hal_uart_dev_read, buffer circular) e ecoa o que
 * chega enquanto as outras inundam a transmissão.
 *
 * O programa confere as cópias e a recepção; quem está do outro lado da UART (o testbench test_freertos.py ou
 * o terminal) confere que nenhuma linha saiu misturada com outra. O protocolo é o mesmo do rtos_teste: depois
 * de "PRONTO", digitar "ok" em até 30 s. Saída: "RTOS PASS" ou "RTOS FAIL <n>".
 *
 *   FAIL 1: cópia do DMA errada    FAIL 2: trabalhadoras não terminaram    FAIL 3: "ok" não chegou pela IRQ
 *   FAIL 4: bytes perdidos na recepção
 */

#include <stdint.h>

#include "FreeRTOS.h"
#include "task.h"

#include "freertos_port.h"
#include "hal/hal_dma.h"
#include "hal/hal_os.h"
#include "hal/hal_uart.h"

#ifdef RTOS_SIM                         /* simulação do SoC: poucos milhões de ciclos */
#define N_LOTES        3u
#define COPIAS_LOTE    2u
#else
#define N_LOTES        50u
#define COPIAS_LOTE    40u
#endif
#define N_TRAB         3u
#define PALAVRAS       256u

static uint32_t g_origem[N_TRAB][PALAVRAS];
static uint32_t g_destino[N_TRAB][PALAVRAS];

static volatile uint32_t g_copias[N_TRAB], g_erros, g_terminaram;
static volatile char     g_rx[2];
static volatile uint32_t g_n_rx;

/* ------------------------------------------------------------------------------------------------------------ */

/* Escreve v com 'digitos' casas decimais em b; retorna o ponteiro depois do último dígito */
static char *dec(char *b, uint32_t v, int digitos) {
    for (int i = digitos - 1; i >= 0; i--) { b[i] = (char)('0' + v % 10); v /= 10; }
    return b + digitos;
}

static char *copia(char *b, const char *s) {
    while (*s) *b++ = *s++;
    return b;
}

static void campo(const char *nome, uint32_t v) {
    char linha[40], *p = copia(linha, nome);
    p = dec(p, v, 10);
    p = copia(p, "\r\n");
    *p = 0;
    hal_uart_puts(linha);
}

/* ------------------------------------------------------------------------------------------------------------ */

static void tarefa_trabalhadora(void *arg) {
    const uint32_t id = (uint32_t)arg;
    uint32_t *orig = g_origem[id], *dest = g_destino[id];
    uint32_t semente = 0x9E3779B9u * (id + 1);

    for (uint32_t lote = 1; lote <= N_LOTES; lote++) {
        for (uint32_t c = 0; c < COPIAS_LOTE; c++) {
            /* Padrão novo a cada cópia (xorshift), com o id da tarefa: uma cópia trocada entre tarefas aparece */
            for (uint32_t i = 0; i < PALAVRAS; i++) {
                semente ^= semente << 13; semente ^= semente >> 17; semente ^= semente << 5;
                orig[i] = (semente & 0xFFFFFF00u) | id;
                dest[i] = 0;
            }
            hal_dma_memcpy((uint32_t)orig, (uint32_t)dest, PALAVRAS, 0);
            for (uint32_t i = 0; i < PALAVRAS; i++) {
                if (dest[i] != orig[i]) { taskENTER_CRITICAL(); g_erros++; taskEXIT_CRITICAL(); break; }
            }
            g_copias[id]++;
        }

        /* Uma linha longa por lote, numa única chamada: com o mutex de TX ela sai inteira */
        char linha[96], *p = copia(linha, "trab ");
        *p++ = (char)('A' + id);
        *p++ = ' ';
        p = dec(p, lote, 4);
        p = copia(p, " dma ok abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ\r\n");
        *p = 0;
        hal_uart_puts(linha);
    }

    taskENTER_CRITICAL();
    g_terminaram++;
    taskEXIT_CRITICAL();
    vTaskSuspend(NULL);
}

/* Eco pela recepção por interrupção: bloqueia em hal_uart_dev_read até chegar algo */
static void tarefa_eco(void *arg) {
    (void)arg;
    char buf[8];
    for (;;) {
        int n = hal_uart_dev_read(&hal_uart0, buf, (int)sizeof(buf), HAL_OS_FOREVER);
        for (int i = 0; i < n; i++) {
            if (g_n_rx < 2) g_rx[g_n_rx] = buf[i];
            g_n_rx++;
            char linha[] = "eco ?\r\n";
            linha[4] = (buf[i] >= ' ' && buf[i] <= '~') ? buf[i] : '.';
            hal_uart_puts(linha);
        }
    }
}

static void tarefa_verificador(void *arg) {
    (void)arg;
    hal_uart_puts("PRONTO\r\n");

    /* Espera as trabalhadoras e o "ok" (que chega com a UART inundada) por até 30 s */
    TickType_t t0 = xTaskGetTickCount();
    while ((g_terminaram < N_TRAB || g_n_rx < 2) && xTaskGetTickCount() - t0 < pdMS_TO_TICKS(30000))
        vTaskDelay(pdMS_TO_TICKS(10));

    uint32_t falha = 0;
    if (g_erros)                                         falha = 1;
    else if (g_terminaram < N_TRAB)                      falha = 2;
    else if (g_n_rx < 2 || g_rx[0] != 'o' || g_rx[1] != 'k') falha = 3;
    else if (hal_uart_dev_rx_perdidos(&hal_uart0))       falha = 4;

    vTaskDelay(pdMS_TO_TICKS(5));                        /* deixa o eco do "ok" sair antes do relatório */
    campo("copias_a=", g_copias[0]);
    campo("copias_b=", g_copias[1]);
    campo("copias_c=", g_copias[2]);
    campo("erros_dma=", g_erros);
    campo("rx_perdidos=", hal_uart_dev_rx_perdidos(&hal_uart0));
    campo("heap_livre=", (uint32_t)xPortGetFreeHeapSize());
    if (falha) {
        char linha[20], *p = copia(linha, "RTOS FAIL ");
        p = dec(p, falha, 1);
        p = copia(p, "\r\n");
        *p = 0;
        hal_uart_puts(linha);
    } else {
        hal_uart_puts("RTOS PASS\r\n");
    }
    vTaskSuspendAll();
    for (;;) { }
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nrtos_hal: FreeRTOS " tskKERNEL_VERSION_NUMBER "\r\n");
    freertos_plataforma_init();

    /* Recepção da UART e fim do DMA por interrupção */
    hal_uart_dev_irq_enable(&hal_uart0);
    hal_dma_irq_enable();

    const uint32_t pilha = configMINIMAL_STACK_SIZE * 2;
    BaseType_t ok = pdPASS;
    ok &= xTaskCreate(tarefa_verificador,  "verif", pilha, NULL,      4, NULL);
    ok &= xTaskCreate(tarefa_eco,          "eco",   pilha, NULL,      3, NULL);
    ok &= xTaskCreate(tarefa_trabalhadora, "trabA", pilha, (void *)0, 2, NULL);
    ok &= xTaskCreate(tarefa_trabalhadora, "trabB", pilha, (void *)1, 2, NULL);
    ok &= xTaskCreate(tarefa_trabalhadora, "trabC", pilha, (void *)2, 2, NULL);
    configASSERT(ok == pdPASS);

    vTaskStartScheduler();
    freertos_erro_fatal("vTaskStartScheduler retornou", "heap", (uint32_t)xPortGetFreeHeapSize());
    return 0;
}
