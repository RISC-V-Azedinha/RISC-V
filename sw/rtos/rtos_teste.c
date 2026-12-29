/*
 * rtos_teste.c - Teste autoverificável do port do FreeRTOS no SoC.
 *
 * Roda na placa (make upload SW=rtos_teste) e na simulação do SoC completo (make test-rtos), onde é
 * compilado com um tick mais rápido para caber em poucos milhões de ciclos. Confere:
 *
 *   1. Preempção com time slicing: duas tarefas de mesma prioridade que nunca bloqueiam avançam juntas.
 *   2. Precisão do tick: xTaskDelayUntil periódico, medido pelo mtime do CLINT; erro menor que 1 tick na
 *      placa e que 2 ticks na simulação (ver ERRO_MAX_TICKS).
 *   3. Filas: produtor e consumidor em prioridades diferentes, com bloqueio dos dois lados; soma conferida.
 *   4. Mutex: duas tarefas incrementam um contador protegido com yields no meio da seção crítica.
 *   5. Interrupção externa com tarefas rodando: a ISR da UART (PLIC) entrega os caracteres a uma tarefa
 *      por uma fila. O testbench (ou quem estiver no terminal, em até 30 s) digita "ok" depois de "PRONTO".
 *   6. Contexto preservado: cada tarefa de carga confere, a cada volta, registradores que ela mesma
 *      preencheu (s0-s11), que só sobrevivem se a troca de contexto salvar e restaurar tudo.
 *
 * Saída: "RTOS PASS" ou "RTOS FAIL <n>" na UART.
 */

#include <stdint.h>

#include "FreeRTOS.h"
#include "queue.h"
#include "semphr.h"
#include "task.h"

#include "freertos_port.h"
#include "hal/hal_irq.h"
#include "hal/hal_plic.h"
#include "hal/hal_timer.h"
#include "hal/hal_uart.h"

#define TICKS_LIMITE       2000u                   /* tempo máximo para filas e mutex terminarem */
#define TICKS_CARGA        20u                     /* tempo só das cargas, depois de filas e mutex */
#define PERIODO_TICKS      3u                      /* período da tarefa periódica */
#define N_ITENS_FILA       40u
#define N_MUTEX            20u

/* Erro máximo da tarefa periódica, em ticks. Na simulação o tick é de 10 kHz (RTOS_SIM_TICK_HZ): um tick são
 * ~1.900 instruções no multiciclo, e a latência normal de acordar a tarefa (tick, troca de contexto, ISR da UART
 * e tarefas de prioridade igual ou maior) já chega a metade disso. Uma mudança de compilador desloca o código e
 * muda a ordem das tarefas: com o GCC 14 o pior caso medido foi 12.867 ciclos (1,3 tick), contra 5.262 com o
 * GCC 13. Na placa, com tick de 1 kHz, o limite de 1 tick continua valendo. */
#ifdef RTOS_SIM
#define ERRO_MAX_TICKS     2u
#else
#define ERRO_MAX_TICKS     1u
#endif

static volatile uint32_t g_carga[2], g_carga_erro;
static volatile uint32_t g_periodos, g_erro_max_ciclos;
static volatile TickType_t g_periodica_inicio;
static volatile uint32_t g_soma_recebida, g_itens_recebidos;
static volatile uint32_t g_contador_mutex, g_mutex_violacao;
static volatile char     g_rx[2];

static QueueHandle_t     g_fila, g_fila_rx;
static SemaphoreHandle_t g_mutex;

/* ------------------------------------------------------------------------------------------------------------ */

static void imprime_u32(uint32_t v) {
    char b[11];
    int n = 0;
    do { b[n++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (n) hal_uart_putc(b[--n]);
}

static void campo(const char *nome, uint32_t v) {
    hal_uart_puts(nome);
    imprime_u32(v);
    hal_uart_puts("\r\n");
}

/* 1 e 6: carga com os registradores salvos pelo chamado (s0-s11) preenchidos e conferidos a cada volta */
static void tarefa_carga(void *arg) {
    const uint32_t id = (uint32_t)arg;
    for (;;) {
        uint32_t erro;
        asm volatile (
            "mv   t0, %1            \n"
            "addi s1,  t0, 1        \n" "addi s2,  t0, 2        \n" "addi s3,  t0, 3        \n"
            "addi s4,  t0, 4        \n" "addi s5,  t0, 5        \n" "addi s6,  t0, 6        \n"
            "addi s7,  t0, 7        \n" "addi s8,  t0, 8        \n" "addi s9,  t0, 9        \n"
            "addi s10, t0, 10       \n" "addi s11, t0, 11       \n"
            "li   t1, 2000          \n"
            "1: addi t1, t1, -1     \n"
            "bnez t1, 1b            \n"                     /* tempo para o tick interromper aqui */
            "li   %0, 0             \n"
            "addi t1, t0, 1   \n bne s1,  t1, 2f \n" "addi t1, t0, 2   \n bne s2,  t1, 2f \n"
            "addi t1, t0, 3   \n bne s3,  t1, 2f \n" "addi t1, t0, 4   \n bne s4,  t1, 2f \n"
            "addi t1, t0, 5   \n bne s5,  t1, 2f \n" "addi t1, t0, 6   \n bne s6,  t1, 2f \n"
            "addi t1, t0, 7   \n bne s7,  t1, 2f \n" "addi t1, t0, 8   \n bne s8,  t1, 2f \n"
            "addi t1, t0, 9   \n bne s9,  t1, 2f \n" "addi t1, t0, 10  \n bne s10, t1, 2f \n"
            "addi t1, t0, 11  \n bne s11, t1, 2f \n"
            "j 3f                   \n"
            "2: li %0, 1            \n"
            "3:                     \n"
            : "=&r"(erro)
            : "r"(id << 16)
            : "t0", "t1", "s1", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11", "memory");
        if (erro) g_carga_erro = 1;
        g_carga[id]++;
    }
}

/* 2: tarefa periódica, medida pelo mtime */
static void tarefa_periodica(void *arg) {
    (void)arg;
    const uint32_t ciclos_por_tick = configCPU_CLOCK_HZ / configTICK_RATE_HZ;
    const uint64_t periodo = (uint64_t)PERIODO_TICKS * ciclos_por_tick;
    TickType_t ultimo = xTaskGetTickCount();
    uint64_t anterior = 0;
    for (;;) {
        xTaskDelayUntil(&ultimo, PERIODO_TICKS);
        if (!anterior) g_periodica_inicio = xTaskGetTickCount();
        uint64_t agora = hal_timer_get_cycles();
        if (anterior) {
            uint64_t d = agora - anterior;
            uint32_t erro = (uint32_t)(d > periodo ? d - periodo : periodo - d);
            if (erro > g_erro_max_ciclos) g_erro_max_ciclos = erro;
            g_periodos++;
        }
        anterior = agora;
    }
}

/* 3: produtor (prioridade baixa) e consumidor (alta); a fila curta força bloqueio dos dois lados */
static void tarefa_produtor(void *arg) {
    (void)arg;
    for (uint32_t i = 1; i <= N_ITENS_FILA; i++) xQueueSend(g_fila, &i, portMAX_DELAY);
    vTaskDelete(NULL);
}

static void tarefa_consumidor(void *arg) {
    (void)arg;
    uint32_t v;
    for (;;) {
        xQueueReceive(g_fila, &v, portMAX_DELAY);
        g_soma_recebida += v;
        g_itens_recebidos++;
    }
}

/* 4: mutex; o taskYIELD no meio da seção crítica (ECALL) dá a vez à outra tarefa, que tem de esperar */
static volatile uint32_t g_dentro;

static void tarefa_mutex(void *arg) {
    (void)arg;
    for (uint32_t i = 0; i < N_MUTEX; i++) {
        xSemaphoreTake(g_mutex, portMAX_DELAY);
        if (g_dentro) g_mutex_violacao = 1;
        g_dentro = 1;
        uint32_t c = g_contador_mutex;
        taskYIELD();
        g_contador_mutex = c + 1;
        g_dentro = 0;
        xSemaphoreGive(g_mutex);
        taskYIELD();
    }
    vTaskDelete(NULL);
}

/* 5: ISR da UART -> fila -> tarefa */
static void isr_uart(void) {
    BaseType_t acordou = pdFALSE;
    while (hal_uart_kbhit()) {
        char c = hal_uart_getc();
        xQueueSendFromISR(g_fila_rx, &c, &acordou);
    }
    portYIELD_FROM_ISR(acordou);
}

static void tarefa_uart(void *arg) {
    (void)arg;
    for (int i = 0; i < 2; i++) {
        char c;
        xQueueReceive(g_fila_rx, &c, portMAX_DELAY);
        g_rx[i] = c;
    }
    vTaskSuspend(NULL);
}

/* Verificador: prioridade máxima; espera o fim e confere tudo */
static void tarefa_verificador(void *arg) {
    (void)arg;

    /* Filas e mutex (prioridades 2 e 3) terminam primeiro; depois as cargas (prioridade 1) ficam com a CPU */
    TickType_t t0 = xTaskGetTickCount();
    while ((g_itens_recebidos < N_ITENS_FILA || g_contador_mutex < 2 * N_MUTEX) &&
           xTaskGetTickCount() - t0 < TICKS_LIMITE)
        vTaskDelay(1);
    vTaskDelay(TICKS_CARGA);

    /* Pede os caracteres (interrupção externa com as tarefas de carga rodando) e espera até 30 s */
    hal_uart_puts("PRONTO\r\n");
    for (TickType_t t = 0; t < pdMS_TO_TICKS(30000) && g_rx[1] == 0; t++) vTaskDelay(1);

    uint32_t a = g_carga[0], b = g_carga[1];
    uint32_t esperados = (uint32_t)(xTaskGetTickCount() - g_periodica_inicio) / PERIODO_TICKS;
    uint32_t falha = 0;
    if (a == 0 || b == 0)                                             falha = 1;   /* sem time slicing */
    else if (g_carga_erro)                                            falha = 2;   /* contexto corrompido */
    else if (g_periodos + 2 < esperados)                              falha = 3;   /* períodos perdidos */
    else if (g_erro_max_ciclos >= ERRO_MAX_TICKS * (configCPU_CLOCK_HZ / configTICK_RATE_HZ))
                                                                      falha = 4;   /* erro demais */
    else if (g_itens_recebidos != N_ITENS_FILA ||
             g_soma_recebida != N_ITENS_FILA * (N_ITENS_FILA + 1) / 2) falha = 5;   /* fila */
    else if (g_mutex_violacao || g_contador_mutex != 2 * N_MUTEX)     falha = 6;   /* mutex */
    else if (g_rx[0] != 'o' || g_rx[1] != 'k')                        falha = 7;   /* IRQ da UART */

    campo("carga_a=", a);
    campo("carga_b=", b);
    campo("periodos=", g_periodos);
    campo("periodos_esperados=", esperados);
    campo("erro_max_ciclos=", g_erro_max_ciclos);
    campo("itens=", g_itens_recebidos);
    campo("mutex=", g_contador_mutex);
    campo("heap_livre=", (uint32_t)xPortGetFreeHeapSize());
    if (falha) {
        hal_uart_puts("RTOS FAIL ");
        imprime_u32(falha);
        hal_uart_puts("\r\n");
    } else {
        hal_uart_puts("RTOS PASS\r\n");
    }
    vTaskSuspendAll();
    for (;;) { }
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nrtos_teste: FreeRTOS " tskKERNEL_VERSION_NUMBER "\r\n");
    freertos_plataforma_init();

    g_fila  = xQueueCreate(4, sizeof(uint32_t));
    g_fila_rx = xQueueCreate(8, sizeof(char));
    g_mutex = xSemaphoreCreateMutex();
    configASSERT(g_fila && g_fila_rx && g_mutex);

    hal_irq_register(PLIC_SOURCE_UART, isr_uart);
    hal_plic_set_priority(PLIC_SOURCE_UART, 1);
    hal_plic_enable(PLIC_SOURCE_UART);

    const uint32_t pilha = configMINIMAL_STACK_SIZE;
    BaseType_t ok = pdPASS;
    ok &= xTaskCreate(tarefa_verificador, "verif",  pilha * 2, NULL,      4, NULL);
    /* Prioridades: verificador 4 > UART, periódica, consumidor 3 > produtor, mutex 2 > cargas 1 */
    ok &= xTaskCreate(tarefa_uart,        "uart",   pilha,     NULL,      3, NULL);
    ok &= xTaskCreate(tarefa_periodica,   "period", pilha,     NULL,      3, NULL);
    ok &= xTaskCreate(tarefa_consumidor,  "consum", pilha,     NULL,      3, NULL);
    ok &= xTaskCreate(tarefa_produtor,    "produt", pilha,     NULL,      2, NULL);
    ok &= xTaskCreate(tarefa_mutex,       "mutex1", pilha,     NULL,      2, NULL);
    ok &= xTaskCreate(tarefa_mutex,       "mutex2", pilha,     NULL,      2, NULL);
    ok &= xTaskCreate(tarefa_carga,       "carga0", pilha,     (void *)0, 1, NULL);
    ok &= xTaskCreate(tarefa_carga,       "carga1", pilha,     (void *)1, 1, NULL);
    configASSERT(ok == pdPASS);

    vTaskStartScheduler();
    freertos_erro_fatal("vTaskStartScheduler retornou", "heap", (uint32_t)xPortGetFreeHeapSize());
    return 0;
}
