#ifndef HAL_NPU_H
#define HAL_NPU_H

#include <stdint.h>
#include <stdbool.h>
#include "memory_map.h"     /* NPU_CMD_*, NPU_OUT_*, NPU_TILES_*, NPU_FLAG_* e NPU_DESC_* dos programas */

// Estrutura para facilitar a configuração de Quantização
typedef struct {
    uint32_t mult;          // Multiplicador (Ponto Fixo)
    uint32_t shift;         // Shift à direita (0-31)
    uint32_t zero_point;    // Ponto Zero (Offset)
    bool     relu;          // true = Ativar ReLU, false = Desativar
} npu_quant_params_t;

// ============================================================================
// DMA
// ============================================================================

/*
 * Habilita ou desabilita o uso de DMA para transferências.
 * enable: true => tenta usar DMA se possível.
 *         false => força uso da CPU (loop de escrita).
 */
void hal_npu_set_dma_enabled(bool enable);

// ============================================================================
// CONTROLE E STATUS
// ============================================================================

/* 
 * Inicializa a NPU (reseta ponteiros globais e limpa estado).
 * Deve ser chamada antes de qualquer operação.
 */
void hal_npu_init(void);

/*
 * Verifica se a NPU está ocupada.
 * Retorna: 1 se 'busy', 0 se 'idle'.
 */
int hal_npu_is_busy(void);

/*
 * Aguarda a conclusão do processamento atual (Blocking).
 * Com hal_npu_irq_enable(), espera pela interrupção de fim (bloqueado no FreeRTOS, com WFI em bare-metal);
 * senão, faz polling no bit DONE.
 */
void hal_npu_wait_done(void);

/*
 * Liga a interrupção de fim de processamento (PLIC). Requer hal_irq_init() (ou freertos_plataforma_init()).
 */
void hal_npu_irq_enable(void);

/*
 * Reserva a NPU para um job inteiro (configurar, carregar, iniciar, esperar e ler), que não pode ser intercalado
 * com o de outra tarefa. Com o FreeRTOS, outra tarefa que chamar hal_npu_lock() espera a vez; sem RTOS, não
 * faz nada. Recursivo.
 */
void hal_npu_lock(void);
void hal_npu_unlock(void);

// ============================================================================
// CONFIGURAÇÃO
// ============================================================================

/*
 * Configura os parâmetros de execução.
 * k_dim: Profundidade da acumulação (número de iterações/ciclos).
 * quant: Ponteiro para struct com parâmetros de quantização.
 */
void hal_npu_configure(uint32_t k_dim, npu_quant_params_t *quant);

/*
 * Carrega o vetor de BIAS.
 * bias_buffer: Array de 4 valores (32-bit cada).
 */
void hal_npu_load_bias(const uint32_t *bias_buffer);

// ============================================================================
// TRANSFERÊNCIA DE DADOS
// ============================================================================

/*
 * Carrega Pesos (Weights) na FIFO interna.
 * data: Buffer de dados (já empacotados em 32-bit: int8x4).
 * num_words: Quantidade de palavras de 32 bits a escrever.
 */
void hal_npu_load_weights(const uint32_t *data, uint32_t num_words);

/*
 * Carrega Entradas (Inputs/Activations) na FIFO interna.
 * data: Buffer de dados (já empacotados em 32-bit: int8x4).
 * num_words: Quantidade de palavras de 32 bits a escrever.
 */
void hal_npu_load_inputs(const uint32_t *data, uint32_t num_words);

/*
 * Lê os resultados da FIFO de saída.
 * buffer: Onde os dados serão salvos.
 * num_words: Quantidade de palavras de 32 bits a ler.
 */
void hal_npu_read_output(uint32_t *buffer, uint32_t num_words);

// ============================================================================
// EXECUÇÃO
// ============================================================================

/*
 * Dispara a execução da NPU (Non-blocking).
 * Automaticamente aplica as flags de reset de leitura (RST_RD) e clear (ACC_CLEAR)
 * para garantir uma execução limpa padrão.
 */
void hal_npu_start(void);

/*
 * Dispara a execução SEM limpar os acumuladores.
 * Útil para operações de Tiling (quebrar matrizes grandes em pedaços).
 */
void hal_npu_start_accumulate(void);

// ============================================================================
// MEMÓRIA RESIDENTE (pesos e biases carregados uma vez, reusados a cada execução)
// ============================================================================

/*
 * Grava num_words palavras na RAM de pesos da NPU a partir do endereço local `base` (em palavras): ajusta W_BASE,
 * leva o ponteiro de escrita para lá (RST_WR_W) e copia (por DMA, se habilitado). Um programa de descritores
 * escolhe depois que região usar escrevendo NPU_OFF_W_BASE.
 */
void hal_npu_load_weights_at(uint32_t base, const uint32_t *data, uint32_t num_words);

/*
 * Grava os biases das 4 colunas no banco `bank` (0 a 7). Com NPU_TILES_BIAS, o tile t usa o banco
 * (banco inicial + t); NPU_TILES_BIAS_BASE(b) escolhe o banco inicial.
 */
void hal_npu_load_bias_bank(int bank, const int32_t bias[4]);

/*
 * Envia a imagem crua para o im2col em hardware (porta IMG, 4 pixels int8 por palavra), por DMA se habilitado.
 * Com NPU_MODE_STREAM_I, pode ser chamada depois de o programa iniciar: a NPU espera cada janela chegar.
 */
void hal_npu_send_image(const uint32_t *data, uint32_t num_words);

// ============================================================================
// PROGRAMAS DE DESCRITORES (processador de comandos da NPU)
// ============================================================================
/*
 * Uma rede inteira vira um programa: a sequência de escritas de registradores, STARTs e esperas que a CPU faria
 * camada a camada. A CPU envia o programa de uma vez (por DMA) e o processador de comandos da NPU o executa
 * sozinho, sem a CPU no meio. Ver a documentação da HAL e sw/server/cnn_server.c.
 *
 * Programa fixo, montado em tempo de compilação:
 *
 *     static const uint32_t prog[] = {
 *         NPU_PROG_WR(NPU_OFF_CONFIG, 9),
 *         NPU_PROG_WR(NPU_OFF_CMD, NPU_CMD_START | NPU_CMD_ACC_CLEAR | NPU_CMD_RST_W_RD | NPU_CMD_RST_I_RD),
 *         NPU_PROG_WAIT,
 *         NPU_PROG_END,
 *     };
 *     hal_npu_prog_run(prog, sizeof(prog) / 4);
 *
 * Ou montado em tempo de execução com npu_prog_t (hal_npu_prog_init/write/wait/end).
 */

/* Registradores que um programa escreve (deslocamento a partir da base da NPU) */
#define NPU_OFF_CMD          0x04
#define NPU_OFF_CONFIG       0x08
#define NPU_OFF_W_BASE       0x20
#define NPU_OFF_I_BASE       0x24
#define NPU_OFF_IM2COL_EN    0x28
#define NPU_OFF_IM2COL_GEOM  0x2C
#define NPU_OFF_IM2COL_NWIN  0x30
#define NPU_OFF_TILES        0x34
#define NPU_OFF_OUT_CFG      0x38
#define NPU_OFF_MODE         0x3C
#define NPU_OFF_QUANT_CFG    0x40
#define NPU_OFF_QUANT_MULT   0x44
#define NPU_OFF_FLAGS        0x48
#define NPU_OFF_BIAS(bank, col) (0x80 + 16 * (bank) + 4 * (col))

/* Geometria do im2col (NPU_OFF_IM2COL_GEOM): largura da imagem, largura da saída, passo e lado do filtro */
#define NPU_IM2COL_GEOM(in_w, out_w, stride, kw) \
    (((uint32_t)(kw) << 20) | ((uint32_t)(stride) << 16) | ((uint32_t)(out_w) << 8) | (uint32_t)(in_w))

/* Quantização (NPU_OFF_QUANT_CFG): shift e ponto zero */
#define NPU_QUANT_CFG(shift, zero_point) (((uint32_t)(shift) & 0x1F) | (((uint32_t)(zero_point) & 0xFF) << 8))

/* Comandos de um programa, para arrays constantes */
#define NPU_PROG_WR(off, val)  NPU_DESC_WRITE(off), (uint32_t)(val)
#define NPU_PROG_WAIT          NPU_DESC_WAIT
#define NPU_PROG_END           NPU_DESC_END

/* Programa montado em tempo de execução, num buffer do chamador */
typedef struct {
    uint32_t *buf;
    uint32_t  cap;          // Tamanho do buffer, em palavras
    uint32_t  n;            // Palavras usadas
    bool      overflow;     // true se alguma instrução não coube
} npu_prog_t;

void hal_npu_prog_init(npu_prog_t *p, uint32_t *buf, uint32_t cap_words);
void hal_npu_prog_write(npu_prog_t *p, uint32_t off, uint32_t value);  /* Escreve um registrador */
void hal_npu_prog_wait(npu_prog_t *p);                                  /* Espera a execução corrente */
void hal_npu_prog_end(npu_prog_t *p);                                   /* Fim do programa */

/* Tamanho da fila de comandos da NPU, em palavras (npu_cmd_proc.vhd) */
#define NPU_PROG_MAX_WORDS 128

/*
 * Envia o programa à NPU (por DMA, se habilitado) e retorna: o processador de comandos o executa sozinho.
 * Precisa terminar com NPU_PROG_END. A leitura da saída (hal_npu_read_output) espera os resultados ficarem
 * prontos, então dá para ler logo depois.
 *
 * Um programa de até NPU_PROG_MAX_WORDS palavras cabe inteiro na fila e a função retorna na hora. Um maior faz
 * a função esperar a NPU consumir o começo; se ele usar NPU_MODE_STREAM_I, a NPU espera a imagem, que só seria
 * enviada depois (hal_npu_send_image), e as duas travam. Divida o programa ou envie a imagem antes.
 */
void hal_npu_prog_run(const uint32_t *prog, uint32_t num_words);

/* 1 se o último programa terminou (executou o END e a fila de comandos está vazia). */
int  hal_npu_prog_is_done(void);

/* Espera o fim do programa (polling no STATUS). */
void hal_npu_prog_wait_done(void);

#endif /* HAL_NPU_H */