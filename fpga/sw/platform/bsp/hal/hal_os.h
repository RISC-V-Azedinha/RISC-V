#ifndef HAL_OS_H
#define HAL_OS_H

#include <stdint.h>

/*
 * Camada de sincronização da HAL: mutex e semáforo binário que funcionam com e sem RTOS.
 *
 *   Com o FreeRTOS (programas em fpga/sw/rtos/, compilados com -DHAL_OS_FREERTOS), são objetos do kernel:
 *   uma tarefa que espera é bloqueada e libera a CPU para as outras.
 *
 *   Sem RTOS (bare-metal), o mutex não faz nada (só há um fluxo de execução) e a espera no semáforo dorme
 *   com WFI até a interrupção que o libera, em vez de girar num laço de polling.
 *
 * Bloquear só é permitido dentro de uma tarefa, com as interrupções ligadas. Num tratador de interrupção ou
 * de exceção, numa seção crítica ou antes de o escalonador começar, hal_os_mutex_lock/unlock não fazem nada
 * e hal_os_sem_take apenas espera, sem bloquear: assim uma mensagem de erro fatal escrita de dentro de um
 * trap não trava num mutex.
 */

#define HAL_OS_FOREVER  0xFFFFFFFFu     /* timeout infinito (ms) */

#ifdef HAL_OS_FREERTOS
#include "FreeRTOS.h"
#include "semphr.h"
typedef struct { SemaphoreHandle_t h; StaticSemaphore_t mem; } hal_os_mutex_t;
typedef struct { SemaphoreHandle_t h; StaticSemaphore_t mem; } hal_os_sem_t;
#else
typedef struct { uint8_t nada; } hal_os_mutex_t;
typedef struct { volatile uint32_t dado; } hal_os_sem_t;
#endif

/* mstatus.MIE: com as interrupções desligadas estamos num trap ou numa seção crítica, e nenhuma ISR roda. Os
 * drivers só esperam um semáforo liberado por interrupção quando isto vale 1; senão, fazem polling. */
static inline int hal_os_irq_ligadas(void) {
    uint32_t mstatus;
    asm volatile ("csrr %0, mstatus" : "=r"(mstatus));
    return (mstatus >> 3) & 1u;
}

/* 1 se o chamador pode bloquear: escalonador rodando e mstatus.MIE = 1 (tarefa fora de seção crítica). */
int hal_os_pode_bloquear(void);

/* Mutex recursivo: exclusão mútua entre tarefas, com herança de prioridade no FreeRTOS. A mesma tarefa pode
 * travá-lo de novo (ex.: hal_dma_lock() seguido de hal_dma_memcpy()); cada lock pede um unlock. */
void hal_os_mutex_init(hal_os_mutex_t *m);
void hal_os_mutex_lock(hal_os_mutex_t *m);
void hal_os_mutex_unlock(hal_os_mutex_t *m);

/* Semáforo binário: uma interrupção avisa uma tarefa (ou o laço principal) que algo terminou. */
void hal_os_sem_init(hal_os_sem_t *s);
/* Espera o semáforo por até timeout_ms (HAL_OS_FOREVER: sem limite). Retorna 1 se pegou, 0 no timeout. */
int  hal_os_sem_take(hal_os_sem_t *s, uint32_t timeout_ms);
/* Descarta um aviso antigo, sem esperar. */
void hal_os_sem_clear(hal_os_sem_t *s);
/* Libera o semáforo de dentro de uma interrupção (pede troca de tarefa se acordou uma mais prioritária). */
void hal_os_sem_give_isr(hal_os_sem_t *s);

#endif /* HAL_OS_H */
