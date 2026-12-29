// npu_desc_test.c - Programas de descritores da HAL da NPU (hal_npu_prog_*, pesos e biases residentes).
//
// Cada caso calcula o mesmo produto de duas formas e compara as saídas:
//   - referência: o caminho básico da HAL, com a CPU escrevendo cada registrador (hal_npu_configure/start/...);
//   - descritores: um programa executado pelo processador de comandos da NPU, sem a CPU no meio.
//
//   1. Programa fixo (array constante com NPU_PROG_WR), pesos residentes, pela CPU.
//   2. Programa montado em tempo de execução (npu_prog_t) com duas camadas fundidas: a saída da primeira volta à
//      RAM de entradas (OUT_CFG LOOP) e alimenta a segunda; pesos em duas regiões, biases em dois bancos.
//   3. O caso 1 com o programa, os pesos e as entradas por DMA.
//   4. Um programa que não cabe no buffer marca overflow.
//
// Saída: "TESTE PASS" ou "TESTE FAIL <caso>". Roda na placa (make upload SW=npu_desc_test) e no SoC simulado
// (make test-sw-soc SW=npu_desc_test).

#include <stdint.h>
#include <stdbool.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_npu.h"

#define K 8                                         // Profundidade: K palavras de pesos e de entradas

static uint32_t pesos_a[K], pesos_b[K], entradas[K];
static const int32_t bias_a[4] = {0, 0, 0, 0};
static const int32_t bias_b[4] = {100, -200, 300, -400};

static void hex32(uint32_t v) {
    static const char d[] = "0123456789ABCDEF";
    for (int i = 7; i >= 0; i--) hal_uart_putc(d[(v >> (4 * i)) & 0xF]);
}

static void mostra(const char *nome, const uint32_t *v) {
    hal_uart_puts(nome);
    for (int i = 0; i < 4; i++) { hal_uart_putc(' '); hex32(v[i]); }
    hal_uart_puts("\r\n");
}

static int iguais(const uint32_t *a, const uint32_t *b) {
    for (int i = 0; i < 4; i++) if (a[i] != b[i]) return 0;
    return 1;
}

// Referência: o caminho básico, com a CPU escrevendo os registradores
static void referencia(const uint32_t *pesos, uint32_t k, const uint32_t *in, const int32_t *bias, uint32_t shift,
                       bool relu, uint32_t *saida) {
    npu_quant_params_t q = { .mult = 1, .shift = shift, .zero_point = 0, .relu = relu };
    hal_npu_init();
    hal_npu_configure(k, &q);
    hal_npu_load_bias((const uint32_t *)bias);
    hal_npu_load_weights(pesos, k);
    hal_npu_load_inputs(in, k);
    hal_npu_start();
    hal_npu_wait_done();
    hal_npu_read_output(saida, 4);
}

#define CMD_RODA (NPU_CMD_START | NPU_CMD_ACC_CLEAR | NPU_CMD_RST_W_RD | NPU_CMD_RST_I_RD)

// Caso 1 (e 3): programa fixo; pesos residentes na região 0, banco de bias 0
static const uint32_t prog_fixo[] = {
    NPU_PROG_WR(NPU_OFF_QUANT_MULT, 1),
    NPU_PROG_WR(NPU_OFF_QUANT_CFG, NPU_QUANT_CFG(2, 0)),
    NPU_PROG_WR(NPU_OFF_FLAGS, 0),
    NPU_PROG_WR(NPU_OFF_W_BASE, 0),
    NPU_PROG_WR(NPU_OFF_I_BASE, 0),
    NPU_PROG_WR(NPU_OFF_CONFIG, K),
    NPU_PROG_WR(NPU_OFF_CMD, CMD_RODA),
    NPU_PROG_WAIT,
    NPU_PROG_END,
};

static int caso_fixo(bool dma) {
    uint32_t ref[4], out[4];
    hal_npu_set_dma_enabled(false);
    referencia(pesos_a, K, entradas, bias_a, 2, false, ref);

    hal_npu_set_dma_enabled(dma);
    hal_npu_init();
    hal_npu_load_bias_bank(0, bias_a);
    hal_npu_load_weights_at(0, pesos_a, K);
    hal_npu_load_inputs(entradas, K);
    hal_npu_prog_run(prog_fixo, sizeof(prog_fixo) / 4);
    hal_npu_read_output(out, 4);                    // A leitura espera o resultado
    hal_npu_prog_wait_done();
    hal_npu_set_dma_enabled(false);

    mostra("  ref ", ref);
    mostra(dma ? "  dma " : "  desc", out);
    return iguais(ref, out);
}

// Caso 2: duas camadas fundidas num programa montado em tempo de execução. A camada A (K palavras) devolve a saída
// à RAM de entradas (OUT_CFG LOOP, a partir de I_BASE) e a camada B (4 palavras) a consome, sem passar pela CPU.
// Só o resultado da última camada sai pela porta de leitura.
static int caso_duas_camadas(void) {
    uint32_t ref_a[4], ref_b[4], out[4];
    referencia(pesos_a, K, entradas, bias_a, 1, false, ref_a);
    referencia(pesos_b, 4, ref_a, bias_b, 1, true, ref_b);   // A entrada de B é a saída de A

    hal_npu_init();
    hal_npu_load_bias_bank(2, bias_a);
    hal_npu_load_bias_bank(5, bias_b);
    hal_npu_load_weights_at(0, pesos_a, K);         // Região A: palavras 0..K-1
    hal_npu_load_weights_at(K, pesos_b, 4);         // Região B: palavras K..K+3
    hal_npu_load_inputs(entradas, K);

    uint32_t buf[48];
    npu_prog_t p;
    hal_npu_prog_init(&p, buf, 48);
    hal_npu_prog_write(&p, NPU_OFF_QUANT_MULT, 1);
    hal_npu_prog_write(&p, NPU_OFF_QUANT_CFG, NPU_QUANT_CFG(1, 0));
    hal_npu_prog_write(&p, NPU_OFF_I_BASE, 0);
    // Camada A: banco de bias 2, sem ReLU, saída de volta à RAM de entradas
    hal_npu_prog_write(&p, NPU_OFF_FLAGS, 0);
    hal_npu_prog_write(&p, NPU_OFF_W_BASE, 0);
    hal_npu_prog_write(&p, NPU_OFF_CONFIG, K);
    hal_npu_prog_write(&p, NPU_OFF_TILES, 1 | NPU_TILES_BIAS_BASE(2));
    hal_npu_prog_write(&p, NPU_OFF_OUT_CFG, NPU_OUT_LOOP);
    hal_npu_prog_write(&p, NPU_OFF_CMD, CMD_RODA);
    hal_npu_prog_wait(&p);
    // Camada B: pesos da região B, banco 5, ReLU, saída pela porta de leitura
    hal_npu_prog_write(&p, NPU_OFF_FLAGS, NPU_FLAG_RELU);
    hal_npu_prog_write(&p, NPU_OFF_W_BASE, K);
    hal_npu_prog_write(&p, NPU_OFF_CONFIG, 4);
    hal_npu_prog_write(&p, NPU_OFF_TILES, 1 | NPU_TILES_BIAS_BASE(5));
    hal_npu_prog_write(&p, NPU_OFF_OUT_CFG, 0);
    hal_npu_prog_write(&p, NPU_OFF_CMD, CMD_RODA);
    hal_npu_prog_wait(&p);
    hal_npu_prog_write(&p, NPU_OFF_TILES, 0);
    hal_npu_prog_end(&p);
    if (p.overflow) return 0;

    hal_npu_prog_run(p.buf, p.n);
    hal_npu_read_output(out, 4);
    hal_npu_prog_wait_done();

    mostra("  refA", ref_a);
    mostra("  refB", ref_b);
    mostra("  desc", out);
    return iguais(ref_b, out);
}

// Caso 4: overflow
static int caso_overflow(void) {
    uint32_t buf[5];
    npu_prog_t p;
    hal_npu_prog_init(&p, buf, 5);
    hal_npu_prog_write(&p, NPU_OFF_CONFIG, K);      // 2 palavras
    hal_npu_prog_write(&p, NPU_OFF_FLAGS, 0);       // 4
    hal_npu_prog_write(&p, NPU_OFF_W_BASE, 0);      // não cabe (6)
    return p.overflow && p.n == 4;
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nnpu_desc_test: programas de descritores da NPU\r\n");

    // Dados com sinal e valores variados: as 4 linhas e as 4 colunas diferentes entre si
    for (int k = 0; k < K; k++) {
        entradas[k] = (uint32_t)(((k + 1) & 0xFF) | ((uint8_t)(-k - 2) << 8) | ((3 * k + 1) << 16) | ((uint8_t)(5 - k) << 24));
        pesos_a[k]  = (uint32_t)(((2 * k + 1) & 0xFF) | ((uint8_t)(k - 4) << 8) | (7u << 16) | ((uint8_t)(-3) << 24));
        pesos_b[k]  = (uint32_t)(((uint8_t)(-k)) | ((k + 3) << 8) | ((uint8_t)(2 - 2 * k) << 16) | (9u << 24));
    }

    int caso = 0;
    hal_uart_puts("[1] programa fixo\r\n");
    if (!caso_fixo(false)) caso = 1;
    hal_uart_puts("[2] duas camadas, programa montado\r\n");
    if (!caso && !caso_duas_camadas()) caso = 2;
    hal_uart_puts("[3] programa fixo por DMA\r\n");
    if (!caso && !caso_fixo(true)) caso = 3;
    hal_uart_puts("[4] overflow\r\n");
    if (!caso && !caso_overflow()) caso = 4;

    if (caso == 0) {
        hal_uart_puts("TESTE PASS\r\n");
    } else {
        hal_uart_puts("TESTE FAIL ");
        hal_uart_putc('0' + caso);
        hal_uart_puts("\r\n");
    }
    while (1);
}
