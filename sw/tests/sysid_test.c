// sysid_test.c - Identificação do SoC (hal_soc_*).
//
// Imprime a identificação e confere:
//   - o ID e os campos do sysid contra a configuração do software (versão, relógio, periféricos);
//   - hal_soc_check() = SOC_CHECK_OK;
//   - que uma escrita no sysid gera exceção de acesso (store access fault) e não muda o registrador;
//   - que a sondagem do ID continua funcionando com o tratador de exceções do programa instalado.
//
// Num bitstream sem o sysid (v2.2 ou anterior), o programa diz isso e termina sem travar.
// Saída: "TESTE PASS" ou "TESTE FAIL <motivo>". Placa: make upload SW=sysid_test; simulação: make test-sw-soc
// SW=sysid_test.

#include <stdint.h>
#include <stdbool.h>
#include "memory_map.h"
#include "hal/hal_uart.h"
#include "hal/hal_soc.h"
#include "hal/hal_irq.h"

void irq_dispatch_handler(void);       /* irq_dispatch.c */

static volatile uint32_t g_mcause;

/* Tratador de exceção do teste: registra a causa e pula a instrução */
uint32_t hal_irq_exception(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    (void)mtval;
    g_mcause = mcause;
    return mepc + 4;
}

static int falha(const char *m) {
    hal_uart_puts("TESTE FAIL ");
    hal_uart_puts(m);
    hal_uart_puts("\r\n");
    while (1);
}

int main(void) {
    hal_uart_init();
    hal_uart_puts("\r\nsysid_test: identificacao do SoC\r\n");

    soc_check_t r = hal_soc_check(true);
    if (r == SOC_CHECK_SEM_SYSID) {
        hal_uart_puts("bitstream sem sysid: a sondagem nao derrubou o programa\r\n");
        falha("sem sysid");
    }

    soc_info_t s;
    if (!hal_soc_info(&s)) falha("hal_soc_info");
    if (SYSID_REG_ID != SYSID_MAGIC) falha("ID");
    if (s.version != SOC_VERSION) falha("VERSION");
    if (s.clk_hz != SOC_CLK_HZ) falha("CLK_HZ");
    // Os blocos que dependem da placa (DDR2) só existem em algumas; os outros têm de bater exatamente
    if ((s.features & ~SOC_FEATURES_BOARD) != (SOC_FEATURES & ~SOC_FEATURES_BOARD)) falha("FEATURES");
    if (s.features & ~SOC_FEATURES) falha("FEATURES a mais");
    hal_uart_puts(hal_soc_has(SOC_FEATURE_DDR2) ? "DDR2: presente\r\n" : "DDR2: placa sem DDR2\r\n");
    if (s.core != SOC_CORE_MULTICICLO && s.core != SOC_CORE_PIPELINE) falha("CORE");   // Núcleos do SoC
    if (r != SOC_CHECK_OK) falha("hal_soc_check");

    // Escrita no sysid: exceção de acesso no store (mcause 7), e o registrador não muda
    hal_irq_set_handler(irq_dispatch_handler);
    g_mcause = 0;
    SYSID_REG_VERSION = 0x12345678;
    if (g_mcause != 7) falha("escrita sem excecao");
    if (SYSID_REG_VERSION != SOC_VERSION) falha("escrita mudou VERSION");

    // A sondagem continua segura depois de o tratador do programa estar instalado
    if (!hal_soc_info(&s)) falha("hal_soc_info depois do tratador");

    hal_uart_puts("TESTE PASS\r\n");
    while (1);
}
