#include "hal_soc.h"
#include "hal_uart.h"

// ============================================================================
// SONDAGEM SEGURA
// ============================================================================
// Num bitstream sem o sysid, ler a região dele responde com erro de decodificação e a CPU recebe uma exceção
// de acesso (load access fault). Para hal_soc_info() poder dizer "não há sysid" em vez de derrubar o programa,
// a leitura usa um tratador próprio: com as interrupções desligadas, o mtvec aponta por alguns ciclos para
// sonda_trap, que pula o lw que falhou e zera a1 (o indicador de sucesso).

__asm__(
    "    .section .text\n"
    "    .align 2\n"                        // mtvec no modo direto: endereço múltiplo de 4
    "sonda_trap:\n"
    "    csrr t0, mepc\n"
    "    addi t0, t0, 4\n"                  // pula o lw (sem a extensão C, toda instrução tem 4 bytes)
    "    csrw mepc, t0\n"
    "    li   a1, 0\n"                      // falhou
    "    mret\n"
);

/* Lê a palavra em addr; retorna false se o acesso gerou exceção */
static bool le_sondando(uint32_t addr, uint32_t *valor) {
    extern char sonda_trap[];
    register uint32_t a0 __asm__("a0") = addr;
    register uint32_t a1 __asm__("a1");
    uint32_t mtvec_antigo, mstatus_antigo;

    __asm__ volatile ("csrrci %0, mstatus, 8" : "=r"(mstatus_antigo));      // desliga MIE
    __asm__ volatile ("csrrw %0, mtvec, %1" : "=r"(mtvec_antigo) : "r"(sonda_trap));
    __asm__ volatile (
        "li  a1, 1\n"
        "lw  a0, 0(a0)\n"
        : "+r"(a0), "=&r"(a1) : : "t0", "memory");
    __asm__ volatile ("csrw mtvec, %0" :: "r"(mtvec_antigo));
    __asm__ volatile ("csrw mstatus, %0" :: "r"(mstatus_antigo));          // devolve o MIE como estava

    if (!a1) return false;
    *valor = a0;
    return true;
}

// ============================================================================
// API
// ============================================================================

bool hal_soc_info(soc_info_t *info) {
    uint32_t id;
    if (!le_sondando(SYSID_BASE_ADDR, &id) || id != SYSID_MAGIC) return false;
    info->version  = SYSID_REG_VERSION;
    info->clk_hz   = SYSID_REG_CLK_HZ;
    info->features = SYSID_REG_FEATURES;
    info->core     = SYSID_REG_CORE;
    info->build    = SYSID_REG_BUILD;
    return true;
}

const char *hal_soc_core_name(uint32_t core) {
    switch (core) {
        case SOC_CORE_MONOCICLO:  return "monociclo";
        case SOC_CORE_MULTICICLO: return "multiciclo";
        case SOC_CORE_PIPELINE:   return "pipeline";
        default:                  return "desconhecido";
    }
}

static void dec(uint32_t v) {
    char b[11];
    int i = 10;
    b[i] = 0;
    do { b[--i] = (char)('0' + v % 10); v /= 10; } while (v);
    hal_uart_puts(&b[i]);
}

static void versao(uint32_t v) {
    dec(v >> 16); hal_uart_putc('.'); dec((v >> 8) & 0xFF); hal_uart_putc('.'); dec(v & 0xFF);
}

static void hex8(uint32_t v) {
    static const char d[] = "0123456789abcdef";
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc(d[(v >> i) & 0xF]);
}

soc_check_t hal_soc_check(bool verbose) {
    static const char *const nomes[] = SOC_FEATURE_NAMES;
    soc_info_t s;

    if (!hal_soc_info(&s)) {
        if (verbose) {
            hal_uart_puts("[soc] bitstream sem identificacao (anterior a v2.3?); software compilado para a v");
            versao(SOC_VERSION);
            hal_uart_puts("\r\n");
        }
        return SOC_CHECK_SEM_SYSID;
    }

    if (verbose) {
        hal_uart_puts("[soc] SoC v");
        versao(s.version);
        hal_uart_puts(", nucleo ");
        hal_uart_puts(hal_soc_core_name(s.core));
        hal_uart_puts(", ");
        dec(s.clk_hz / 1000000u);
        hal_uart_puts(" MHz, build ");
        hex8(s.build);
        hal_uart_puts("\r\n");
    }

    soc_check_t r = SOC_CHECK_OK;
    if ((s.version >> 8) != (SOC_VERSION >> 8)) {
        r = SOC_CHECK_VERSAO;
        if (verbose) {
            hal_uart_puts("[soc] AVISO: software compilado para a v");
            versao(SOC_VERSION);
            hal_uart_puts("\r\n");
        }
    }

    // Os blocos que dependem da placa (SOC_FEATURES_BOARD) podem faltar: o software confere com hal_soc_has()
    uint32_t faltam = (SOC_FEATURES & ~SOC_FEATURES_BOARD) & ~s.features;
    if (faltam) {
        if (r == SOC_CHECK_OK) r = SOC_CHECK_FALTA_PERIFERICO;
        if (verbose) {
            hal_uart_puts("[soc] AVISO: fora do bitstream:");
            for (int i = 0; i < SOC_FEATURE_COUNT; i++) {
                if (faltam & (1u << i)) { hal_uart_putc(' '); hal_uart_puts(nomes[i]); }
            }
            hal_uart_puts("\r\n");
        }
    }
    return r;
}

bool hal_soc_has(uint32_t feature) {
    soc_info_t s;
    if (!hal_soc_info(&s)) return (SOC_FEATURES & ~SOC_FEATURES_BOARD & feature) != 0;
    return (s.features & feature) != 0;
}

bool hal_soc_ddr2_ready(uint32_t timeout_ms) {
    if (!hal_soc_has(SOC_FEATURE_DDR2)) return false;
    uint32_t inicio;
    asm volatile ("csrr %0, mcycle" : "=r"(inicio));
    const uint32_t limite = timeout_ms * (SOC_CLK_HZ / 1000u);
    for (;;) {
        if (SYSID_REG_STATUS & SYSID_STATUS_DDR2_OK) return true;
        uint32_t agora;
        asm volatile ("csrr %0, mcycle" : "=r"(agora));
        if (agora - inicio > limite) return false;
    }
}
