#include "../hal/hal_irq.h"
#include "../hal/hal_plic.h"
#include "../hal/hal_uart.h"
#include <stddef.h>

// Tabela de Vetores de Interrupção (RAM)
static irq_handler_t g_isr_table[PLIC_MAX_SOURCES] = { NULL };

// ----------------------------------------------------------------------------
// CENTRAL TRAP HANDLER 
// ----------------------------------------------------------------------------
// Esta função é chamada automaticamente pelo Hardware quando ocorre IRQ

void __attribute__((interrupt("machine"))) irq_dispatch_handler(void) {
    uint32_t mcause;
    asm volatile ("csrr %0, mcause" : "=r"(mcause));

    // Verifica se é Interrupção Externa de Máquina (PLIC) -> Código 11 (0xB)
    // O bit mais significativo é 1 (interrupt), então MCAUSE = 0x8000000B
    if (mcause == 0x8000000B) {
        hal_irq_dispatch_external();
    } else if ((mcause & 0x80000000u) == 0) {
        // Exceção síncrona: o tratador decide onde continuar
        uint32_t mepc, mtval;
        asm volatile ("csrr %0, mepc" : "=r"(mepc));
        asm volatile ("csrr %0, mtval" : "=r"(mtval));
        mepc = hal_irq_exception(mcause, mepc, mtval);
        asm volatile ("csrw mepc, %0" :: "r"(mepc));
    }
    // Aqui poderíamos tratar Timer (0x80000007) ou Software (0x80000003) no futuro
}

// ----------------------------------------------------------------------------
// EXCEÇÃO PADRÃO: informa na UART e para
// ----------------------------------------------------------------------------

static void puthex(uint32_t v) {
    static const char dig[] = "0123456789ABCDEF";
    hal_uart_puts("0x");
    for (int i = 28; i >= 0; i -= 4) hal_uart_putc(dig[(v >> i) & 0xF]);
}

__attribute__((weak)) uint32_t hal_irq_exception(uint32_t mcause, uint32_t mepc, uint32_t mtval) {
    static const char *const nomes[] = {
        [1] = "erro de acesso na busca", [2] = "instrucao ilegal", [3] = "breakpoint",
        [5] = "erro de acesso no load", [7] = "erro de acesso no store", [11] = "ecall",
    };
    const char *nome = (mcause < sizeof(nomes) / sizeof(nomes[0]) && nomes[mcause]) ? nomes[mcause] : "excecao";
    hal_uart_puts("\r\n*** EXCECAO: ");
    hal_uart_puts(nome);
    hal_uart_puts(" (mcause ");
    puthex(mcause);
    hal_uart_puts(") em mepc ");
    puthex(mepc);
    hal_uart_puts(", mtval ");
    puthex(mtval);
    hal_uart_puts(". Nucleo parado.\r\n");
    for (;;) {
        asm volatile ("wfi");
    }
    return mepc;
}

// ----------------------------------------------------------------------------
// ATENDIMENTO DA PLIC (usado também pelo FreeRTOS)
// ----------------------------------------------------------------------------
// Claim -> callback registrado -> complete. Chamada com a interrupção externa já identificada.

void hal_irq_dispatch_external(void) {

    // 1. CLAIM: Pergunta ao PLIC quem chamou
    uint32_t source = hal_plic_claim();

    // 2. DISPATCH: Chama a função registrada para esse ID
    if (source > 0 && source < PLIC_MAX_SOURCES) {
        if (g_isr_table[source] != NULL) {
            g_isr_table[source](); // Executa o Callback da Aplicação
        }
    }

    // 3. COMPLETE: Avisa o PLIC que terminamos
    hal_plic_complete(source);
}

// ----------------------------------------------------------------------------
// IMPLEMENTAÇÃO DA API 
// ----------------------------------------------------------------------------

void hal_irq_init(void) {

    // 1. Inicializa o controlador PLIC (zera prioridades e enables)
    hal_plic_init();

    // 2. Aponta o mtvec da CPU para o nosso Dispatcher Central
    hal_irq_set_handler(irq_dispatch_handler);

    // 3. Habilita Interrupções Externas (Bit 11 do mie)
    // Isso permite que sinais vindos do PLIC cheguem ao núcleo
    hal_irq_mask_enable(IRQ_M_EXT);

}

void hal_irq_register(uint32_t source_id, irq_handler_t handler) {

    if (source_id < PLIC_MAX_SOURCES) {
        g_isr_table[source_id] = handler;
    }
    
}