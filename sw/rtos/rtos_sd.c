/*
 * rtos_sd.c - Exemplo e teste: FAT e LittleFS usados ao mesmo tempo por tarefas do FreeRTOS.
 *
 * Duas tarefas dividem o cartão (o mesmo SPI) sem se coordenar: uma acrescenta linhas a /rtos.csv na FAT, a
 * outra grava um contador no chave-valor do LittleFS. Os mutexes da FatFs (FF_FS_REENTRANT), do LittleFS
 * (LFS_THREADSAFE) e do hal_sd, todos da hal_os, serializam os acessos. No fim, a tarefa principal confere o
 * CSV linha a linha e o contador.
 *
 * O cartão precisa das partições (sd_formatar ou tools/sd_image.py --formatar). Com APP_DEFS=-DDISCO_RAM, usa
 * um disco na DDR2 (Nexys A7), sem cartão.
 * Saída: "RTOS PASS" ou "RTOS FAIL <motivo>". Placa: make upload SW=rtos_sd.
 */

#include <stdint.h>
#include <string.h>

#include "FreeRTOS.h"
#include "semphr.h"
#include "task.h"

#include "freertos_port.h"
#include "hal/hal_uart.h"
#include "fs_exemplo.h"
#include "kv.h"
#include "ff.h"

#define N_VOLTAS    40

static SemaphoreHandle_t g_fim;
static volatile uint32_t g_fat_voltas, g_lfs_voltas, g_intercaladas;

static void falha(const char *m) {
    hal_uart_puts("RTOS FAIL ");
    hal_uart_puts(m);
    hal_uart_puts("\r\n");
    vTaskSuspendAll();
    for (;;) { }
}

static void tarefa_fat(void *p) {
    (void)p;
    FIL f;
    for (int i = 0; i < N_VOLTAS; i++) {
        if (f_open(&f, "/rtos.csv", FA_WRITE | FA_OPEN_APPEND) != FR_OK) falha("f_open");
        f_printf(&f, "%d,%u\n", i, (unsigned)xTaskGetTickCount());
        if (f_close(&f) != FR_OK) falha("f_close");
        if (g_lfs_voltas > 0 && g_lfs_voltas < N_VOLTAS) g_intercaladas++;
        g_fat_voltas++;
        vTaskDelay(1);
    }
    xSemaphoreGive(g_fim);
    vTaskDelete(NULL);
}

static void tarefa_lfs(void *p) {
    (void)p;
    for (uint32_t i = 1; i <= N_VOLTAS; i++) {
        if (kv_set_u32("rtos", i) != KV_OK) falha("kv_set");
        if (g_fat_voltas > 0 && g_fat_voltas < N_VOLTAS) g_intercaladas++;
        g_lfs_voltas++;
        vTaskDelay(1);
    }
    xSemaphoreGive(g_fim);
    vTaskDelete(NULL);
}

static void tarefa_principal(void *p) {
    (void)p;
    if (!fs_exemplo_montar()) falha("montar");
    f_unlink("/rtos.csv");
    kv_del("rtos");

    TickType_t t0 = xTaskGetTickCount();
    const uint32_t pilha = configMINIMAL_STACK_SIZE * 4;      /* FIL (com o setor) e o nome longo na pilha */
    if (xTaskCreate(tarefa_fat, "fat", pilha, NULL, 2, NULL) != pdPASS ||
        xTaskCreate(tarefa_lfs, "lfs", pilha, NULL, 2, NULL) != pdPASS) falha("xTaskCreate");
    for (int i = 0; i < 2; i++)
        if (xSemaphoreTake(g_fim, pdMS_TO_TICKS(60000)) != pdTRUE) falha("tempo esgotado");
    TickType_t dt = xTaskGetTickCount() - t0;

    FIL f;
    char linha[32];
    if (f_open(&f, "/rtos.csv", FA_READ) != FR_OK) falha("abrir csv");
    int n = 0;
    while (f_gets(linha, sizeof linha, &f)) {
        int v = 0;
        for (char *c = linha; *c >= '0' && *c <= '9'; c++) v = v * 10 + (*c - '0');
        if (v != n) falha("linha fora de ordem");
        n++;
    }
    f_close(&f);
    if (n != N_VOLTAS) falha("linhas no csv");
    if (kv_get_u32("rtos", 0) != N_VOLTAS) falha("contador");
    if (g_intercaladas == 0) falha("as tarefas nao se intercalaram");

    hal_uart_puts("FAT e LittleFS em duas tarefas: ");
    hal_uart_puts("40 linhas e 40 gravacoes conferidas, intercaladas; ticks ");
    char b[11], *q = b + 10;
    *q = 0;
    do { *--q = '0' + dt % 10; dt /= 10; } while (dt);
    hal_uart_puts(q);
    hal_uart_puts("\r\nRTOS PASS\r\n");
    vTaskDelete(NULL);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nrtos_sd: FAT e LittleFS com FreeRTOS\r\n");
    freertos_plataforma_init();
    g_fim = xSemaphoreCreateCounting(2, 0);
    configASSERT(g_fim);
    BaseType_t ok = xTaskCreate(tarefa_principal, "principal", configMINIMAL_STACK_SIZE * 4, NULL, 3, NULL);
    configASSERT(ok == pdPASS);
    vTaskStartScheduler();
    freertos_erro_fatal("vTaskStartScheduler retornou", "heap", (uint32_t)xPortGetFreeHeapSize());
    return 0;
}
