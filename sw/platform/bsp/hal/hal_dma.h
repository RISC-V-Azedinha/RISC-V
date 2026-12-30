#ifndef HAL_DMA_H
#define HAL_DMA_H

#include <stdint.h>
#include "memory_map.h"     // DMA_BASE_ADDR (soc_config.yml)

// =============================================================================
// DEFINIÇÕES DE HARDWARE
// =============================================================================

// Mapeamento dos Registradores
typedef struct {
    volatile uint32_t SRC;   // 0x00: Endereço de Origem
    volatile uint32_t DST;   // 0x04: Endereço de Destino
    volatile uint32_t CNT;   // 0x08: Quantidade de palavras (32-bit)
    volatile uint32_t CTRL;  // 0x0C: Controle e Status
} dma_reg_t;

#define DMA ((dma_reg_t *)DMA_BASE_ADDR)

// Bits do Registrador de Controle (Baseado no dma_controller.vhd)
#define DMA_CTRL_START      (1 << 0) // Escrita: Inicia transferência
#define DMA_CTRL_BUSY       (1 << 0) // Leitura: 1 = Ocupado
#define DMA_CTRL_FIXED_DST  (1 << 1) // 1 = Destino Fixo (Útil para NPU/FIFO)
#define DMA_CTRL_FIXED_SRC  (1 << 2) // 1 = Origem Fixa (ex.: esvaziar a FIFO de saída da NPU)
#define DMA_CTRL_ERROR      (1 << 3) // Leitura: 1 = a última transferência parou num erro de barramento

// Retorno de hal_dma_memcpy e hal_dma_drain
#define HAL_DMA_OK     0
#define HAL_DMA_ERRO  (-1)           // Erro de barramento (endereço sem subordinado ou periférico fora da síntese)

// =============================================================================
// PROTÓTIPOS
// =============================================================================

/**
 * @brief Verifica se o DMA está ocupado.
 * @return 1 se ocupado, 0 se livre.
 */
int hal_dma_is_busy(void);

/**
 * @brief Realiza uma cópia de memória usando o DMA.
 * * @param src Endereço de origem (físico).
 * @param dst Endereço de destino (físico).
 * @param size_words Número de palavras de 32 bits.
 * @param fixed_dst Se 1, não incrementa o endereço de destino (ex: escrita em FIFO).
 * @return HAL_DMA_OK, ou HAL_DMA_ERRO se a transferência parou num erro de barramento (a cópia fica
 *         incompleta).
 */
int hal_dma_memcpy(uint32_t src, uint32_t dst, uint32_t size_words, int fixed_dst);

/**
 * @brief Cópia com origem fixa: lê sempre o mesmo endereço (ex.: a FIFO de saída da NPU,
 *        que segura o barramento até ter dado) e grava em posições consecutivas.
 * * @param src Endereço de origem (fixo).
 * @param dst Endereço de destino (incrementa).
 * @param size_words Número de palavras de 32 bits.
 */
int hal_dma_drain(uint32_t src, uint32_t dst, uint32_t size_words);   /* Retorno como hal_dma_memcpy */

/**
 * @brief Liga a interrupção de fim de transferência (PLIC). A partir daí, quem chama hal_dma_memcpy/drain
 *        espera o fim bloqueado (FreeRTOS) ou dormindo com WFI (bare-metal), em vez de fazer polling.
 *        Requer hal_irq_init() antes (ou freertos_plataforma_init(), com o FreeRTOS).
 *
 * Com o FreeRTOS, as transferências são exclusivas: duas tarefas que usam o DMA ao mesmo tempo esperam a vez
 * (um mutex por periférico), em vez de reprogramar o controlador no meio da transferência da outra.
 */
void hal_dma_irq_enable(void);

/**
 * @brief Reserva o DMA para uma sequência de transferências que não pode ser intercalada com as de outra
 *        tarefa (ex.: carregar a NPU). hal_dma_memcpy/drain já reservam sozinhos; o lock é recursivo.
 */
void hal_dma_lock(void);
void hal_dma_unlock(void);

#endif // HAL_DMA_H