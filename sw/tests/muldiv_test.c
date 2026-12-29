// ==============================================================================================================
// muldiv_test.c - Teste da extensão M (RV32M) na placa
// ==============================================================================================================
//
// 1. Confere as 8 instruções (mul, mulh, mulhsu, mulhu, div, divu, rem, remu), executadas com assembly inline,
//    contra referências em software escritas só com somas, deslocamentos e comparações (não usam a unidade
//    MulDiv): produto cruzado de valores críticos (inclui divisão por zero e estouro) e operandos pseudo-
//    aleatórios.
// 2. Mede, com o contador do CLINT, os ciclos de cada classe de instrução, descontando o custo do laço.
//
// Uso: make upload SW=muldiv_test   (o resultado sai na UART: "MULDIV PASS" ou "MULDIV FAIL")
//
// ==============================================================================================================

#include <stdint.h>
#include "hal/hal_uart.h"
#include "hal/hal_timer.h"

#if !defined(__riscv_mul)
#error "muldiv_test precisa da extensão M: compile com ISA=rv32im (padrão)"
#endif

enum { MUL, MULH, MULHSU, MULHU, DIV, DIVU, REM, REMU };
static const char *const NOMES[] = { "mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu" };

// --------------------------------------------------------------------------------------------------------------
// Instruções da extensão M (assembly inline)
// --------------------------------------------------------------------------------------------------------------

#define OP_M(nome, instr)                                                     \
    static inline uint32_t nome(uint32_t a, uint32_t b) {                     \
        uint32_t r;                                                           \
        __asm__ volatile(instr " %0, %1, %2" : "=r"(r) : "r"(a), "r"(b));     \
        return r;                                                             \
    }

OP_M(hw_mul,    "mul")
OP_M(hw_mulh,   "mulh")
OP_M(hw_mulhsu, "mulhsu")
OP_M(hw_mulhu,  "mulhu")
OP_M(hw_div,    "div")
OP_M(hw_divu,   "divu")
OP_M(hw_rem,    "rem")
OP_M(hw_remu,   "remu")

static uint32_t hw(int op, uint32_t a, uint32_t b) {
    switch (op) {
        case MUL:    return hw_mul(a, b);
        case MULH:   return hw_mulh(a, b);
        case MULHSU: return hw_mulhsu(a, b);
        case MULHU:  return hw_mulhu(a, b);
        case DIV:    return hw_div(a, b);
        case DIVU:   return hw_divu(a, b);
        case REM:    return hw_rem(a, b);
        default:     return hw_remu(a, b);
    }
}

// --------------------------------------------------------------------------------------------------------------
// Referências em software (só somas e deslocamentos)
// --------------------------------------------------------------------------------------------------------------

// Produto sem sinal de 64 bits por somas e deslocamentos
static void ref_mulu64(uint32_t a, uint32_t b, uint32_t *hi, uint32_t *lo) {
    uint32_t p_hi = 0, p_lo = 0, m_hi = 0, m_lo = a;
    for (int i = 0; i < 32; i++) {
        if (b & 1u) {
            uint32_t novo = p_lo + m_lo;
            p_hi += m_hi + (novo < p_lo);
            p_lo = novo;
        }
        m_hi = (m_hi << 1) | (m_lo >> 31);
        m_lo <<= 1;
        b >>= 1;
    }
    *hi = p_hi;
    *lo = p_lo;
}

// Divisão sem sinal restauradora (divisor diferente de zero)
static void ref_divu(uint32_t a, uint32_t b, uint32_t *q, uint32_t *r) {
    uint32_t resto = 0, quoc = 0;
    for (int i = 31; i >= 0; i--) {
        uint32_t topo = resto >> 31;                 // bit que sairia no deslocamento
        resto = (resto << 1) | ((a >> i) & 1u);
        if (topo || resto >= b) { resto -= b; quoc |= (1u << i); }
    }
    *q = quoc;
    *r = resto;
}

static uint32_t ref(int op, uint32_t a, uint32_t b) {
    uint32_t hi, lo, q, r;
    int neg_a = (int32_t)a < 0, neg_b = (int32_t)b < 0;
    switch (op) {
        case MUL:    ref_mulu64(a, b, &hi, &lo); return lo;
        case MULHU:  ref_mulu64(a, b, &hi, &lo); return hi;
        case MULH:   ref_mulu64(a, b, &hi, &lo); return hi - (neg_a ? b : 0) - (neg_b ? a : 0);
        case MULHSU: ref_mulu64(a, b, &hi, &lo); return hi - (neg_a ? b : 0);
        case DIVU:   if (b == 0) return 0xFFFFFFFFu; ref_divu(a, b, &q, &r); return q;
        case REMU:   if (b == 0) return a;           ref_divu(a, b, &q, &r); return r;
        case DIV:
            if (b == 0) return 0xFFFFFFFFu;
            if (a == 0x80000000u && b == 0xFFFFFFFFu) return 0x80000000u;
            ref_divu(neg_a ? -a : a, neg_b ? -b : b, &q, &r);
            return (neg_a != neg_b) ? -q : q;
        default: /* REM */
            if (b == 0) return a;
            if (a == 0x80000000u && b == 0xFFFFFFFFu) return 0;
            ref_divu(neg_a ? -a : a, neg_b ? -b : b, &q, &r);
            return neg_a ? -r : r;
    }
}

// --------------------------------------------------------------------------------------------------------------
// Impressão
// --------------------------------------------------------------------------------------------------------------

static void print_dec(uint32_t n) {
    char buf[12];
    int i = 0;
    do { buf[i++] = '0' + (n % 10); n /= 10; } while (n);
    while (i) hal_uart_putc(buf[--i]);
}

static void print_hex(uint32_t v) {
    static const char hex[] = "0123456789ABCDEF";
    hal_uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc(hex[(v >> i) & 0xF]);
}

// --------------------------------------------------------------------------------------------------------------
// Testes
// --------------------------------------------------------------------------------------------------------------

static const uint32_t CRITICOS[] = {
    0x00000000, 0x00000001, 0x00000002, 0x00000007, 0xFFFFFFFF, 0xFFFFFFFE, 0xFFFFFFF9,
    0x80000000, 0x80000001, 0x7FFFFFFF, 0x0000FFFF, 0xFFFF0000, 0x55555555, 0xAAAAAAAA,
};
#define N_CRIT (sizeof(CRITICOS) / sizeof(CRITICOS[0]))
#define N_ALEAT 20000

static uint32_t erros = 0;

static void confere(int op, uint32_t a, uint32_t b) {
    uint32_t h = hw(op, a, b), e = ref(op, a, b);
    if (h != e) {
        if (erros < 10) {
            hal_uart_puts("  ERRO "); hal_uart_puts(NOMES[op]);
            hal_uart_puts("("); print_hex(a); hal_uart_puts(", "); print_hex(b);
            hal_uart_puts("): hw="); print_hex(h); hal_uart_puts(" ref="); print_hex(e); hal_uart_puts("\n\r");
        }
        erros++;
    }
}

static uint32_t xorshift(uint32_t *s) {
    uint32_t x = *s;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    return *s = x;
}

// Ciclos por instrução: 64 instruções dependentes em sequência, menos o mesmo laço com "add"
#define REPETE8(x) x x x x x x x x
#define BLOCO(instr) REPETE8(REPETE8(instr " %0, %0, %1\n\t"))

static uint32_t mede(int op) {
    uint32_t acc = 0x12345, b = 3;
    uint64_t t0 = hal_timer_get_cycles();
    switch (op) {
        case MUL:  __asm__ volatile(BLOCO("mul")  : "+r"(acc) : "r"(b)); break;
        case DIV:  __asm__ volatile(BLOCO("div")  : "+r"(acc) : "r"(b)); break;
        case DIVU: __asm__ volatile(BLOCO("divu") : "+r"(acc) : "r"(0)); break;   // divisão por zero
        default:   __asm__ volatile(BLOCO("add")  : "+r"(acc) : "r"(b)); break;
    }
    uint64_t t1 = hal_timer_get_cycles();
    return (uint32_t)(t1 - t0);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\n\r=== EXTENSAO M (RV32M) ===\n\r");

    // 1. Valores críticos
    hal_uart_puts("[1] Valores criticos: ");
    for (int op = 0; op < 8; op++)
        for (uint32_t i = 0; i < N_CRIT; i++)
            for (uint32_t j = 0; j < N_CRIT; j++)
                confere(op, CRITICOS[i], CRITICOS[j]);
    print_dec(8 * N_CRIT * N_CRIT); hal_uart_puts(" casos\n\r");

    // 2. Pseudo-aleatórios (metade com divisor pequeno, para quocientes grandes)
    hal_uart_puts("[2] Aleatorios: ");
    uint32_t s = 0xC0FFEE;
    for (uint32_t i = 0; i < N_ALEAT; i++) {
        uint32_t a = xorshift(&s), b = xorshift(&s);
        if (i & 1) b &= 0xFF;
        confere(i & 7, a, b);
    }
    print_dec(N_ALEAT); hal_uart_puts(" casos\n\r");

    // 3. Ciclos por instrução (64 instruções, descontando o add, que leva os ciclos de uma ALU comum)
    uint32_t c_add = mede(-1), c_mul = mede(MUL), c_div = mede(DIV), c_div0 = mede(DIVU);
    hal_uart_puts("[3] Ciclos por instrucao (64 seguidas): add="); print_dec(c_add / 64);
    hal_uart_puts(" mul="); print_dec(c_mul / 64);
    hal_uart_puts(" div="); print_dec(c_div / 64);
    hal_uart_puts(" div/0="); print_dec(c_div0 / 64); hal_uart_puts("\n\r");
    hal_uart_puts("    extra sobre o add: mul=+"); print_dec((c_mul - c_add) / 64);
    hal_uart_puts(" div=+"); print_dec((c_div - c_add) / 64);
    hal_uart_puts(" div/0=+"); print_dec((c_div0 - c_add) / 64); hal_uart_puts("\n\r");

    if (erros == 0) hal_uart_puts("MULDIV PASS\n\r");
    else { hal_uart_puts("MULDIV FAIL: "); print_dec(erros); hal_uart_puts(" erros\n\r"); }

    for (;;) ;
    return 0;
}
