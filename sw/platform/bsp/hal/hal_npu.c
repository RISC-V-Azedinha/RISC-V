/**
 * @file hal_npu.c
 * @brief Camada de Abstração de Hardware (HAL) para a NPU.
 * 
 * Implementa a lógica de controle, configuração e transferência de dados
 * para o Acelerador Sistólico. Suporta dois modos de transferência:
 * 1. PIO (Programmed I/O): a CPU copia dados word-por-word.
 * 2. DMA (Direct Memory Access): o controlador DMA assume a cópia, liberando a CPU.
 *
 * @author André Maiolini
 * @date 23/01/2026
 */

#include "hal_npu.h"
#include "hal_dma.h"
#include "memory_map.h"
#include "hal_os.h"
#include "hal_irq.h"
#include "hal_plic.h"

// ============================================================================
// DEFINIÇÕES PRIVADAS E ENDEREÇAMENTO
// ============================================================================

/* Endereços Físicos dos Portais de Escrita (FIFOs).
 * Necessários para o DMA, pois o DMA precisa saber para onde "despejar" os dados.
 * Estes offsets (+0x10, +0x14) devem coincidir com o mapa de registradores da FPGA.
 */

#define NPU_ADDR_FIFO_WEIGHTS   (NPU_BASE_ADDR + 0x10) // Porta de entrada de Pesos
#define NPU_ADDR_FIFO_INPUTS    (NPU_BASE_ADDR + 0x14) // Porta de entrada de Ativações

// Flag de controle do modo de operação (Default: PIO/Manual)
static bool s_use_dma = false;

// ============================================================================
// CONTROLE E ESTADO
// ============================================================================

/**
 * @brief Habilita ou desabilita o uso do DMA para transferências de dados.
 * @param enable true para usar DMA, false para usar CPU (PIO).
 */
void hal_npu_set_dma_enabled(bool enable) {
    s_use_dma = enable;
}

/**
 * @brief Inicializa a NPU, resetando ponteiros internos e FIFOs.
 */
void hal_npu_init(void) {
    // Envia comando de reset para os ponteiros de escrita dos buffers internos
    NPU_REG_CMD = NPU_CMD_RST_PTRS;
}

/**
 * @brief Verifica se a NPU está ocupada processando.
 * @return 1 se ocupada, 0 se ociosa (DONE).
 * Útil para evitar bloquear a CPU se quisermos fazer outras coisas.
 */
int hal_npu_is_busy(void) {
    // Se o bit DONE (bit 0) for 1, ela NÃO está ocupada.
    // Se DONE for 0, ela ESTÁ ocupada.
    return !(NPU_REG_STATUS & NPU_STATUS_DONE);
}

/**
 * @brief Bloqueia a execução (Polling) até que a NPU termine o processamento.
 * @note Em um sistema com OS, isso deveria ser substituído por uma interrupção.
 */
static hal_os_mutex_t   s_mutex;
static hal_os_sem_t     s_fim;              // a ISR avisa o fim do processamento
static uint8_t          s_criado;
static volatile uint8_t s_irq_ligada;

static void cria(void) {
    if (!s_criado) {
        hal_os_mutex_init(&s_mutex);
        hal_os_sem_init(&s_fim);
        s_criado = 1;
    }
}

static void isr_npu(void) {
    hal_os_sem_give_isr(&s_fim);
}

void hal_npu_irq_enable(void) {
    cria();
    s_irq_ligada = 1;
    hal_irq_register(PLIC_SOURCE_NPU, isr_npu);
    hal_plic_set_priority(PLIC_SOURCE_NPU, 1);
    hal_plic_enable(PLIC_SOURCE_NPU);
}

void hal_npu_lock(void)   { cria(); hal_os_mutex_lock(&s_mutex); }
void hal_npu_unlock(void) { hal_os_mutex_unlock(&s_mutex); }

void hal_npu_wait_done(void) {
    if (s_irq_ligada && hal_os_irq_ligadas()) {
        // O aviso antigo foi descartado no start; um aviso que chegue antes do take não se perde
        while (!(NPU_REG_STATUS & NPU_STATUS_DONE)) hal_os_sem_take(&s_fim, HAL_OS_FOREVER);
        return;
    }
    // Bit 0 do STATUS indica DONE
    while (!(NPU_REG_STATUS & NPU_STATUS_DONE));
}

// ============================================================================
// CONFIGURAÇÃO
// ============================================================================

/**
 * @brief Configura os parâmetros da camada (Dimensão e Quantização).
 * * @param k_dim Profundidade do cálculo (quantas iterações de soma/produto).
 * @param quant Ponteiro para struct de quantização. Se NULL, usa bypass (1:1).
 */
void hal_npu_configure(uint32_t k_dim, npu_quant_params_t *quant) {
    // 1. Define a profundidade do loop sistólico
    NPU_REG_CONFIG = k_dim;

    // 2. Configura a aritmética de pós-processamento (Quantização)
    // Fórmula: Output = (Accumulator * mult) >> shift
    if (quant) {
        NPU_REG_QUANT_MULT = quant->mult;
        
        // Empacota Shift (5 bits) e Zero Point (8 bits) em um registrador
        NPU_REG_QUANT_CFG = (quant->shift & 0x1F) | 
                           ((quant->zero_point & 0xFF) << 8);
        
        // Configura Flags de ativação (Ex: ReLU)
        NPU_REG_FLAGS = quant->relu ? NPU_FLAG_RELU : 0;
    } else {
        // Configuração Padrão (Sem quantização, sem ReLU)
        NPU_REG_QUANT_MULT = 1;
        NPU_REG_QUANT_CFG  = 0;
        NPU_REG_FLAGS      = 0;
    }
}

/**
 * @brief Carrega o vetor de bias das 4 colunas (banco 0, em 0x80..0x8C).
 */
void hal_npu_load_bias(const uint32_t *bias_buffer) {
    volatile uint32_t *bias = &NPU_REG_BIAS_BASE;
    for (int c = 0; c < 4; c++) {
        bias[c] = bias_buffer[c];
    }
}

// ============================================================================
// TRANSFERÊNCIA DE DADOS (DATA PATH)
// ============================================================================

/**
 * @brief Carrega os Pesos (Weights) para a memória interna da NPU.
 * Usa DMA ou CPU dependendo da flag 's_use_dma'.
 */
void hal_npu_load_weights(const uint32_t *data, uint32_t num_words) {
    if (num_words == 0) return;

    if (s_use_dma) {

        /* MODO DMA (Burst Transfer)
         * Src: Endereço do buffer na RAM.
         * Dst: Endereço da FIFO de Pesos (NPU).
         * Flag '1' no final indica "Fixed Destination Address":
         * O DMA não incrementa o endereço de destino, escrevendo sempre na mesma porta.
         */

        hal_dma_memcpy((uint32_t)data, NPU_ADDR_FIFO_WEIGHTS, num_words, 1);

    } else {

        /* MODO PIO (CPU Copy)
         * A CPU lê da RAM e escreve no registrador mapeado em memória.
         * Mais lento devido ao overhead de busca de instrução (Loop unrolling ajudaria).
         */

        volatile uint32_t *npu_port = (volatile uint32_t *)&NPU_REG_WRITE_W;
        for (uint32_t i = 0; i < num_words; i++) {
            *npu_port = data[i];
        }

    }

}

/**
 * @brief Carrega os Dados de Entrada (Inputs/Activations) para a NPU.
 */
void hal_npu_load_inputs(const uint32_t *data, uint32_t num_words) {
    if (num_words == 0) return;

    if (s_use_dma) {

        // MODO DMA: RAM -> NPU FIFO A
        hal_dma_memcpy((uint32_t)data, NPU_ADDR_FIFO_INPUTS, num_words, 1);

    } else {

        // MODO PIO: RAM -> NPU Reg A
        volatile uint32_t *npu_port = (volatile uint32_t *)&NPU_REG_WRITE_A;
        for (uint32_t i = 0; i < num_words; i++) {
            *npu_port = data[i];
        }

    }

}

/**
 * @brief Lê o resultado do processamento (Output Buffer).
 * @note Atualmente suporta apenas leitura via CPU (PIO).
 */
void hal_npu_read_output(uint32_t *buffer, uint32_t num_words) {

    // A leitura de output geralmente é pequena (ex: 1x4 pixels), 
    // então o overhead de configurar o DMA muitas vezes não compensa.
    for (uint32_t i = 0; i < num_words; i++) {
        buffer[i] = NPU_REG_READ_OUT;
    }

}

// ============================================================================
// EXECUÇÃO
// ============================================================================

/**
 * @brief Dispara o processamento sistólico.
 * Reseta ponteiros de leitura (para reusar dados se necessário) e limpa acumuladores.
 */
void hal_npu_start(void) {

    if (s_irq_ligada) hal_os_sem_clear(&s_fim);     // descarta o aviso do job anterior

    // CMD_START: Inicia a máquina de estados
    // RST_W/I_RD: Reinicia a leitura dos buffers internos do início (Reuso)
    // ACC_CLEAR: Zera os acumuladores antes de começar a somar
    NPU_REG_CMD = NPU_CMD_START | NPU_CMD_RST_W_RD | NPU_CMD_RST_I_RD | NPU_CMD_ACC_CLEAR;
    
}

// ============================================================================
// MEMÓRIA RESIDENTE
// ============================================================================

#define NPU_ADDR_IMG   (NPU_BASE_ADDR + 0x1C)  // Imagem crua do im2col
#define NPU_ADDR_DESC  (NPU_BASE_ADDR + 0x0C)  // Programa de descritores

/* Copia para uma porta fixa da NPU, por DMA ou pela CPU */
static void para_porta(uint32_t porta, const uint32_t *data, uint32_t num_words) {
    if (num_words == 0) return;
    if (s_use_dma) {
        hal_dma_memcpy((uint32_t)data, porta, num_words, 1);
    } else {
        volatile uint32_t *p = (volatile uint32_t *)porta;
        for (uint32_t i = 0; i < num_words; i++) *p = data[i];
    }
}

void hal_npu_load_weights_at(uint32_t base, const uint32_t *data, uint32_t num_words) {
    NPU_REG_W_BASE = base;
    NPU_REG_CMD    = NPU_CMD_RST_WR_W;         // O ponteiro de escrita volta para W_BASE
    para_porta(NPU_ADDR_FIFO_WEIGHTS, data, num_words);
}

void hal_npu_load_bias_bank(int bank, const int32_t bias[4]) {
    for (int c = 0; c < 4; c++) {
        MMIO32(NPU_BASE_ADDR + NPU_OFF_BIAS(bank, c)) = (uint32_t)bias[c];
    }
}

void hal_npu_send_image(const uint32_t *data, uint32_t num_words) {
    para_porta(NPU_ADDR_IMG, data, num_words);
}

// ============================================================================
// PROGRAMAS DE DESCRITORES
// ============================================================================

void hal_npu_prog_init(npu_prog_t *p, uint32_t *buf, uint32_t cap_words) {
    p->buf = buf;
    p->cap = cap_words;
    p->n = 0;
    p->overflow = false;
}

static void poe(npu_prog_t *p, uint32_t palavra) {
    if (p->n < p->cap) p->buf[p->n++] = palavra;
    else p->overflow = true;
}

void hal_npu_prog_write(npu_prog_t *p, uint32_t off, uint32_t value) {
    if (p->n + 2 > p->cap) { p->overflow = true; return; }
    poe(p, NPU_DESC_WRITE(off));
    poe(p, value);
}

void hal_npu_prog_wait(npu_prog_t *p) { poe(p, NPU_DESC_WAIT); }
void hal_npu_prog_end(npu_prog_t *p)  { poe(p, NPU_DESC_END); }

void hal_npu_prog_run(const uint32_t *prog, uint32_t num_words) {
    if (s_irq_ligada) hal_os_sem_clear(&s_fim);     // Os STARTs do programa podem avisar o fim pela IRQ
    para_porta(NPU_ADDR_DESC, prog, num_words);
}

int hal_npu_prog_is_done(void) {
    return (NPU_REG_STATUS & NPU_STATUS_PROG_END) != 0;
}

void hal_npu_prog_wait_done(void) {
    while (!hal_npu_prog_is_done());
}
