/*
 * cpi_bench.c: ciclos por instrução (CPI) do núcleo em núcleos de código típicos
 *
 * Mede, para cada núcleo de teste, as instruções executadas (minstret) e os ciclos (mcycle), e imprime o CPI com
 * duas casas. Os núcleos exercitam o que diferencia as microarquiteturas: dependências entre instruções da ULA,
 * loads seguidos do uso do dado, desvios dependentes de dados, chamadas de função e a extensão M. O valor de
 * conferência ("chk") de cada um não depende do núcleo: a mesma saída no multiciclo e no pipeline mostra que os
 * dois executaram o mesmo trabalho.
 *
 * Referência para a comparação entre o multiciclo e o pipeline (issue #60): docs/processador/pipeline.md.
 */
#include <stdint.h>
#include "hal/hal_uart.h"

#define N_COPIA  256
#define N_ORDENA 48
#define N_MAT    8

static uint32_t g_a[N_COPIA], g_b[N_COPIA];
static int32_t  g_v[N_ORDENA];
static int32_t  g_m1[N_MAT][N_MAT], g_m2[N_MAT][N_MAT], g_m3[N_MAT][N_MAT];

static inline uint32_t le_ciclos(void)     { uint32_t v; asm volatile ("csrr %0, mcycle"   : "=r"(v)); return v; }
static inline uint32_t le_instrucoes(void) { uint32_t v; asm volatile ("csrr %0, minstret" : "=r"(v)); return v; }

static void imprime_dec(uint32_t v, int largura)
{
    char buf[11]; int n = 0;
    do { buf[n++] = (char)('0' + v % 10); v /= 10; } while (v);
    for (int i = n; i < largura; i++) hal_uart_putc(' ');
    while (n) hal_uart_putc(buf[--n]);
}

static void imprime_hex(uint32_t v)
{
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc("0123456789abcdef"[(v >> i) & 0xF]);
}

/* ---------------------------------------------------------------- núcleos de teste */

/* ULA: cadeia de dependências (xorshift), cada instrução usa o resultado da anterior */
static uint32_t k_ula(void)
{
    uint32_t x = 0x12345678u;
    for (int i = 0; i < 2000; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
    }
    return x;
}

/* Memória: cópia e soma de vetores (load seguido do uso do dado, stores) */
static uint32_t k_memoria(void)
{
    uint32_t s = 0;
    for (int r = 0; r < 4; r++) {
        for (int i = 0; i < N_COPIA; i++) g_b[i] = g_a[i] + (uint32_t)r;
        for (int i = 0; i < N_COPIA; i++) s += g_b[i];
    }
    return s;
}

/* Desvios: ordenação por inserção, com desvios que dependem dos dados */
static uint32_t k_desvios(void)
{
    uint32_t x = 1;
    for (int i = 0; i < N_ORDENA; i++) { x = x * 1103515245u + 12345u; g_v[i] = (int32_t)(x >> 8); }
    for (int i = 1; i < N_ORDENA; i++) {
        int32_t c = g_v[i]; int j = i - 1;
        while (j >= 0 && g_v[j] > c) { g_v[j + 1] = g_v[j]; j--; }
        g_v[j + 1] = c;
    }
    uint32_t s = 0;
    for (int i = 0; i < N_ORDENA; i++) s = (s << 1 | s >> 31) ^ (uint32_t)g_v[i];
    return s;
}

/* Chamadas: Fibonacci recursivo (jal, jalr e a pilha) */
static uint32_t __attribute__((noinline)) fib(uint32_t n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
static uint32_t k_chamadas(void) { return fib(15); }

/* Extensão M: produto de matrizes 8x8 */
static uint32_t k_mul(void)
{
    for (int i = 0; i < N_MAT; i++)
        for (int j = 0; j < N_MAT; j++) { g_m1[i][j] = i * 3 - j; g_m2[i][j] = j * 5 - i * 2; }
    uint32_t s = 0;
    for (int i = 0; i < N_MAT; i++)
        for (int j = 0; j < N_MAT; j++) {
            int32_t acc = 0;
            for (int k = 0; k < N_MAT; k++) acc += g_m1[i][k] * g_m2[k][j];
            g_m3[i][j] = acc; s += (uint32_t)acc;
        }
    return s;
}

/* CRC-32 bit a bit: deslocamentos e desvios curtos */
static uint32_t k_crc(void)
{
    uint32_t crc = 0xFFFFFFFFu;
    for (int i = 0; i < 256; i++) {
        crc ^= (uint32_t)i;
        for (int b = 0; b < 8; b++) crc = (crc & 1) ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
    }
    return ~crc;
}

/* ---------------------------------------------------------------- medição */

typedef struct { const char *nome; uint32_t (*f)(void); } nucleo_t;

static const nucleo_t g_nucleos[] = {
    { "ula      ", k_ula },
    { "memoria  ", k_memoria },
    { "desvios  ", k_desvios },
    { "chamadas ", k_chamadas },
    { "mul      ", k_mul },
    { "crc32    ", k_crc },
};

int main(void)
{
    for (int i = 0; i < N_COPIA; i++) g_a[i] = (uint32_t)i * 2654435761u;

    hal_uart_puts("\r\ncpi_bench: ciclos por instrucao\r\n");
    hal_uart_puts("nucleo     instrucoes    ciclos   CPI   chk\r\n");

    uint32_t tot_i = 0, tot_c = 0;
    for (unsigned n = 0; n < sizeof g_nucleos / sizeof g_nucleos[0]; n++) {
        uint32_t i0 = le_instrucoes(), c0 = le_ciclos();
        uint32_t chk = g_nucleos[n].f();
        uint32_t c1 = le_ciclos(), i1 = le_instrucoes();
        uint32_t ni = i1 - i0, nc = c1 - c0;
        uint32_t cpi100 = (uint32_t)(((uint64_t)nc * 100u + ni / 2) / ni);
        tot_i += ni; tot_c += nc;

        hal_uart_puts(g_nucleos[n].nome);
        imprime_dec(ni, 10); imprime_dec(nc, 10);
        hal_uart_puts("  "); imprime_dec(cpi100 / 100, 1); hal_uart_putc('.');
        imprime_dec((cpi100 % 100) / 10, 1); imprime_dec(cpi100 % 10, 1);
        hal_uart_puts("  "); imprime_hex(chk); hal_uart_puts("\r\n");
    }
    uint32_t cpi100 = (uint32_t)(((uint64_t)tot_c * 100u + tot_i / 2) / tot_i);
    hal_uart_puts("total    ");
    imprime_dec(tot_i, 10); imprime_dec(tot_c, 10);
    hal_uart_puts("  "); imprime_dec(cpi100 / 100, 1); hal_uart_putc('.');
    imprime_dec((cpi100 % 100) / 10, 1); imprime_dec(cpi100 % 10, 1);
    hal_uart_puts("\r\nFIM\r\n");
    for (;;) { }
}
