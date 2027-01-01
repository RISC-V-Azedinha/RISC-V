#include "hal_os.h"
#include "hal_timer.h"

#define interrupcoes_ligadas hal_os_irq_ligadas

#ifdef HAL_OS_FREERTOS
/* ============================================================================================================== */
/* FreeRTOS                                                                                                       */
/* ============================================================================================================== */
#include "task.h"

int hal_os_pode_bloquear(void) {
    return xTaskGetSchedulerState() == taskSCHEDULER_RUNNING && interrupcoes_ligadas();
}

void hal_os_mutex_init(hal_os_mutex_t *m) {
    m->h = xSemaphoreCreateRecursiveMutexStatic(&m->mem);
}

void hal_os_mutex_lock(hal_os_mutex_t *m) {
    if (hal_os_pode_bloquear()) xSemaphoreTakeRecursive(m->h, portMAX_DELAY);
}

void hal_os_mutex_unlock(hal_os_mutex_t *m) {
    /* Só devolve se esta tarefa o tem: um lock feito antes do escalonador (ignorado) não tem par aqui */
    if (hal_os_pode_bloquear() && xSemaphoreGetMutexHolder(m->h) == xTaskGetCurrentTaskHandle())
        xSemaphoreGiveRecursive(m->h);
}

void hal_os_sem_init(hal_os_sem_t *s) {
    s->h = xSemaphoreCreateBinaryStatic(&s->mem);
}

int hal_os_sem_take(hal_os_sem_t *s, uint32_t timeout_ms) {
    if (hal_os_pode_bloquear()) {
        /* ms -> ticks em 32 bits (pdMS_TO_TICKS divide em 64 bits, o que exigiria a libgcc) */
        TickType_t t = (timeout_ms == HAL_OS_FOREVER) ? portMAX_DELAY
                     : (timeout_ms / 1000u) * configTICK_RATE_HZ + (timeout_ms % 1000u) * configTICK_RATE_HZ / 1000u;
        return xSemaphoreTake(s->h, t) == pdTRUE;
    }
    /* Sem poder bloquear (antes do escalonador ou num trap): espera girando, com o mesmo timeout */
    uint64_t limite = hal_timer_get_cycles() + (uint64_t)timeout_ms * (SOC_CLK_HZ / 1000u);
    while (xSemaphoreTake(s->h, 0) != pdTRUE) {
        if (timeout_ms != HAL_OS_FOREVER && hal_timer_get_cycles() >= limite) return 0;
    }
    return 1;
}

void hal_os_sem_clear(hal_os_sem_t *s) {
    (void)xSemaphoreTake(s->h, 0);
}

void hal_os_sem_give_isr(hal_os_sem_t *s) {
    BaseType_t acordou = pdFALSE;
    xSemaphoreGiveFromISR(s->h, &acordou);
    portYIELD_FROM_ISR(acordou);
}

#else
/* ============================================================================================================== */
/* Bare-metal                                                                                                     */
/* ============================================================================================================== */

int hal_os_pode_bloquear(void) { return 0; }

void hal_os_mutex_init(hal_os_mutex_t *m)   { (void)m; }
void hal_os_mutex_lock(hal_os_mutex_t *m)   { (void)m; }
void hal_os_mutex_unlock(hal_os_mutex_t *m) { (void)m; }

void hal_os_sem_init(hal_os_sem_t *s)  { s->dado = 0; }
void hal_os_sem_clear(hal_os_sem_t *s) { s->dado = 0; }

void hal_os_sem_give_isr(hal_os_sem_t *s) { s->dado = 1; }

int hal_os_sem_take(hal_os_sem_t *s, uint32_t timeout_ms) {
    int ligadas = interrupcoes_ligadas();
    /* O prazo só existe com timeout: sem ele, ler o mtime (64 bits, pela ponte APB) é custo à toa */
    uint64_t limite = 0;
    if (timeout_ms != HAL_OS_FOREVER)
        limite = hal_timer_get_cycles() + (uint64_t)timeout_ms * (SOC_CLK_HZ / 1000u);

    for (;;) {
        /* Confere com as interrupções desligadas e só então dorme: o WFI acorda com a interrupção pendente
         * mesmo com mstatus.MIE = 0, então o aviso não se perde entre o teste e o WFI. */
        asm volatile ("csrc mstatus, %0" :: "r"(1u << 3));
        if (s->dado) {
            s->dado = 0;
            if (ligadas) asm volatile ("csrs mstatus, %0" :: "r"(1u << 3));
            return 1;
        }
        if (timeout_ms != HAL_OS_FOREVER && hal_timer_get_cycles() >= limite) {
            if (ligadas) asm volatile ("csrs mstatus, %0" :: "r"(1u << 3));
            return 0;
        }
        /* Com timeout, não dorme: nenhuma interrupção garante acordar no prazo (o timer pode estar livre) */
        if (timeout_ms == HAL_OS_FOREVER && ligadas) asm volatile ("wfi");
        /* Religa: a interrupção pendente é atendida aqui e libera o semáforo. O núcleo pipeline não toma
         * interrupção nos dois ciclos depois do commit de um CSR; sem os NOPs, o csrc do início do laço chega
         * antes e a interrupção nunca entra. */
        if (ligadas) asm volatile ("csrs mstatus, %0\n nop\n nop\n nop\n nop" :: "r"(1u << 3));
    }
}
#endif
