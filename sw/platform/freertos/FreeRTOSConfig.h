/*
 * FreeRTOSConfig.h - Configuração do FreeRTOS para o SoC (núcleo multiciclo RV32IM_Zicsr, 100 MHz).
 *
 * Port: portable/GCC/RISC-V do FreeRTOS-Kernel, com o cabeçalho de extensões RISCV_MTIME_CLINT_no_extensions.
 * O tick vem do temporizador do CLINT (mtime/mtimecmp), que conta no mesmo clock do núcleo. O leiaute do
 * CLINT do SoC é compacto (mtimecmp em +0x08 e mtime em +0x10), mas o port recebe os dois endereços
 * separados, então funciona sem adaptação.
 *
 * Referência: https://www.freertos.org/a00110.html
 */

#ifndef FREERTOS_CONFIG_H
#define FREERTOS_CONFIG_H

#include "soc_config.h"

/* ------------------------------------------------------------------------------------------------------------
 * Relógio e tick
 * ---------------------------------------------------------------------------------------------------------- */
#define configCPU_CLOCK_HZ                      ( SOC_CLK_HZ )
#ifndef configTICK_RATE_HZ                                           /* a simulação usa um tick mais rápido */
#define configTICK_RATE_HZ                      ( 1000 )             /* tick de 1 ms */
#endif
#define configMTIME_BASE_ADDRESS                ( SOC_CLINT_BASE + 0x10UL )
#define configMTIMECMP_BASE_ADDRESS             ( SOC_CLINT_BASE + 0x08UL )
#define configTICK_TYPE_WIDTH_IN_BITS           TICK_TYPE_WIDTH_32_BITS

/* ------------------------------------------------------------------------------------------------------------
 * Escalonador
 * ---------------------------------------------------------------------------------------------------------- */
#define configUSE_PREEMPTION                    1
#define configUSE_TIME_SLICING                  1
#define configUSE_PORT_OPTIMISED_TASK_SELECTION 0
#define configUSE_TICKLESS_IDLE                 0
#define configMAX_PRIORITIES                    ( 5 )
#define configMINIMAL_STACK_SIZE                ( 256 )              /* em palavras de 32 bits (1 KB) */
#define configMAX_TASK_NAME_LEN                 ( 12 )
#define configIDLE_SHOULD_YIELD                 1
#define configUSE_TASK_NOTIFICATIONS            1
#define configTASK_NOTIFICATION_ARRAY_ENTRIES   1

/* ------------------------------------------------------------------------------------------------------------
 * Memória (heap_4: alocação e liberação com junção de blocos livres)
 * ---------------------------------------------------------------------------------------------------------- */
#define configSUPPORT_DYNAMIC_ALLOCATION        1
#define configSUPPORT_STATIC_ALLOCATION         1        /* objetos da HAL (hal_os.h) sem usar o heap */
#define configKERNEL_PROVIDED_STATIC_MEMORY     1        /* pilhas das tarefas ociosa e de timers: o kernel aloca */
#define configTOTAL_HEAP_SIZE                   ( 96 * 1024 )        /* de 254 KB de RAM do programa */
#define configAPPLICATION_ALLOCATED_HEAP        0

/* Pilha das interrupções: vetor estático do port (xISRStack), separado das pilhas das tarefas. A pilha do
 * main() deixa de ser usada quando o escalonador começa. */
#define configISR_STACK_SIZE_WORDS              ( 512 )

/* ------------------------------------------------------------------------------------------------------------
 * Sincronização e serviços
 * ---------------------------------------------------------------------------------------------------------- */
#define configUSE_MUTEXES                       1
#define configUSE_RECURSIVE_MUTEXES             1
#define configUSE_COUNTING_SEMAPHORES           1
#define configQUEUE_REGISTRY_SIZE               0
#define configUSE_QUEUE_SETS                    0
#define configUSE_TIMERS                        1
#define configTIMER_TASK_PRIORITY               ( configMAX_PRIORITIES - 1 )
#define configTIMER_QUEUE_LENGTH                8
#define configTIMER_TASK_STACK_DEPTH            ( configMINIMAL_STACK_SIZE * 2 )

/* ------------------------------------------------------------------------------------------------------------
 * Ganchos e verificações (implementados em freertos_port.c)
 * ---------------------------------------------------------------------------------------------------------- */
#define configUSE_IDLE_HOOK                     1        /* a tarefa ociosa dorme com WFI até a próxima IRQ */
#define configUSE_TICK_HOOK                     0
#define configUSE_MALLOC_FAILED_HOOK            1
#define configCHECK_FOR_STACK_OVERFLOW          2
#define configUSE_TRACE_FACILITY                1
#define configGENERATE_RUN_TIME_STATS           0
#define configUSE_STATS_FORMATTING_FUNCTIONS    0

#ifndef __ASSEMBLER__
void freertos_assert_falhou(const char *arquivo, int linha);
#endif
#define configASSERT( x )    do { if( ( x ) == 0 ) freertos_assert_falhou( __FILE__, __LINE__ ); } while( 0 )

/* Sem FPU nem extensão vetorial no núcleo */
#define configENABLE_FPU                        0
#define configENABLE_VPU                        0

/* ------------------------------------------------------------------------------------------------------------
 * Funções da API incluídas
 * ---------------------------------------------------------------------------------------------------------- */
#define INCLUDE_vTaskPrioritySet                1
#define INCLUDE_uxTaskPriorityGet               1
#define INCLUDE_vTaskDelete                     1
#define INCLUDE_vTaskSuspend                    1
#define INCLUDE_xTaskDelayUntil                 1
#define INCLUDE_vTaskDelay                      1
#define INCLUDE_xTaskGetSchedulerState          1
#define INCLUDE_xTaskGetCurrentTaskHandle       1
#define INCLUDE_xSemaphoreGetMutexHolder        1        /* hal_os_mutex_unlock confere o dono */
#define INCLUDE_uxTaskGetStackHighWaterMark     1
#define INCLUDE_xTaskGetIdleTaskHandle          1
#define INCLUDE_eTaskGetState                   1
#define INCLUDE_xTimerPendFunctionCall          1

#endif /* FREERTOS_CONFIG_H */
