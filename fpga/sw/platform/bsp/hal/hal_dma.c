#include "hal_dma.h"
#include "hal_os.h"
#include "hal_irq.h"
#include "hal_plic.h"

static hal_os_mutex_t g_mutex;
static hal_os_sem_t   g_fim;            /* a ISR avisa o fim da transferência */
static uint8_t        g_criado;
static volatile uint8_t g_irq_ligada;

static void cria(void) {
    if (!g_criado) {
        hal_os_mutex_init(&g_mutex);
        hal_os_sem_init(&g_fim);
        g_criado = 1;
    }
}

int hal_dma_is_busy(void) {
    // O bit 0 indica status na leitura
    return (DMA->CTRL & DMA_CTRL_BUSY);
}

static void isr_dma(void) {
    hal_os_sem_give_isr(&g_fim);
}

void hal_dma_irq_enable(void) {
    cria();
    g_irq_ligada = 1;
    hal_irq_register(PLIC_SOURCE_DMA, isr_dma);
    hal_plic_set_priority(PLIC_SOURCE_DMA, 1);
    hal_plic_enable(PLIC_SOURCE_DMA);
}

/* O mutex é recursivo: a tarefa que fez hal_dma_lock() pode chamar hal_dma_memcpy() sem travar em si mesma */
void hal_dma_lock(void)   { cria(); hal_os_mutex_lock(&g_mutex); }
void hal_dma_unlock(void) { hal_os_mutex_unlock(&g_mutex); }

/* Programa e dispara uma transferência e espera o fim (pela IRQ, quando possível) */
static int transfere(uint32_t src, uint32_t dst, uint32_t size_words, uint32_t modo) {
    hal_dma_lock();

    // 1. Segurança: aguarda o DMA estar livre
    while (hal_dma_is_busy());

    // 2. Configura os registradores
    DMA->SRC = src;
    DMA->DST = dst;
    DMA->CNT = size_words;

    int por_irq = g_irq_ligada && hal_os_irq_ligadas();
    if (por_irq) hal_os_sem_clear(&g_fim);         /* descarta um aviso antigo */

    // 3. Dispara
    DMA->CTRL = DMA_CTRL_START | modo;

    // 4. Espera o fim: bloqueado no semáforo (a CPU fica com as outras tarefas) ou por polling
    if (por_irq) {
        while (hal_dma_is_busy()) hal_os_sem_take(&g_fim, HAL_OS_FOREVER);
    } else {
        // NOPs para não disputar o barramento com o DMA a cada ciclo
        while (hal_dma_is_busy()) {
            __asm__ volatile ("nop");
            __asm__ volatile ("nop");
            __asm__ volatile ("nop");
        }
    }

    // 5. Erro de barramento: o DMA parou antes do fim (o bit se apaga no próximo início)
    int r = (DMA->CTRL & DMA_CTRL_ERROR) ? HAL_DMA_ERRO : HAL_DMA_OK;

    hal_dma_unlock();
    return r;
}

int hal_dma_memcpy(uint32_t src, uint32_t dst, uint32_t size_words, int fixed_dst) {
    return transfere(src, dst, size_words, fixed_dst ? DMA_CTRL_FIXED_DST : 0);
}

int hal_dma_drain(uint32_t src, uint32_t dst, uint32_t size_words) {
    return transfere(src, dst, size_words, DMA_CTRL_FIXED_SRC);
}
