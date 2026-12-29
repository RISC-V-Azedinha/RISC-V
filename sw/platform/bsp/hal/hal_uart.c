#include "hal_uart.h"
#include "hal_os.h"
#include "hal_irq.h"
#include "hal_plic.h"
#include "hal_timer.h"
#include "memory_map.h"

/* Instâncias (endereços e IRQs de soc_config.yml) */
const hal_uart_t hal_uart0 = { UART_BASE_ADDR,  SOC_UART_IRQ,  0 };
const hal_uart_t hal_uart2 = { UART2_BASE_ADDR, SOC_UART2_IRQ, 1 };

#define N_UARTS      2
#define RX_MASCARA   (HAL_UART_RX_BUF - 1u)

#define REG_DATA(u)  MMIO32((u)->base + UART_REG_DATA_OFFSET)
#define REG_CTRL(u)  MMIO32((u)->base + UART_REG_CTRL_OFFSET)
#define REG_EN(u)    MMIO32((u)->base + UART_REG_EN_OFFSET)

/* Estado da recepção por interrupção e exclusão mútua, por instância */
typedef struct {
    volatile uint8_t  irq_ligada;
    volatile uint32_t cabeca;               /* escrito só pela ISR */
    volatile uint32_t cauda;                /* escrito só por quem lê (com o mutex de RX) */
    volatile uint32_t perdidos;
    uint8_t           buf[HAL_UART_RX_BUF];
    hal_os_sem_t      chegou;               /* a ISR avisa que entrou dado */
    hal_os_mutex_t    rx, tx;
    uint8_t           mutex_criado;
} uart_estado_t;

static uart_estado_t g_estado[N_UARTS];

static const hal_uart_t *const g_inst[N_UARTS] = { &hal_uart0, &hal_uart2 };

/* Cria os mutexes na primeira vez que a instância é usada (antes do escalonador, numa só linha de execução) */
static uart_estado_t *estado(const hal_uart_t *u) {
    uart_estado_t *e = &g_estado[u->idx];
    if (!e->mutex_criado) {
        hal_os_mutex_init(&e->rx);
        hal_os_mutex_init(&e->tx);
        hal_os_sem_init(&e->chegou);
        e->mutex_criado = 1;
    }
    return e;
}

/* ============================================================================================================== */
/* TRANSMISSÃO E RECEPÇÃO DIRETAS (polling no hardware)                                                           */
/* ============================================================================================================== */

static inline void tx_byte(const hal_uart_t *u, char c) {
    while (REG_CTRL(u) & UART_STATUS_TX_BUSY);      /* espera o transmissor ficar livre */
    REG_DATA(u) = (uint8_t)c;
}

static inline char rx_byte(const hal_uart_t *u) {
    char c = (char)REG_DATA(u);                     /* PEEK: lê a cabeça da FIFO */
    REG_CTRL(u) = UART_CMD_RX_POP;                  /* POP: descarta o byte lido */
    return c;
}

/* ============================================================================================================== */
/* INTERRUPÇÃO DE RECEPÇÃO                                                                                        */
/* ============================================================================================================== */

/* A IRQ da UART fica ativa enquanto a FIFO tem dado: esvazia tudo, senão a PLIC dispara de novo em seguida */
static void isr_rx(uint32_t idx) {
    const hal_uart_t *u = g_inst[idx];
    uart_estado_t *e = &g_estado[idx];
    uint32_t cabeca = e->cabeca;
    int entrou = 0;

    while (REG_CTRL(u) & UART_STATUS_RX_VALID) {
        char c = rx_byte(u);
        if (cabeca - e->cauda < HAL_UART_RX_BUF) {
            e->buf[cabeca & RX_MASCARA] = (uint8_t)c;
            cabeca++;
            entrou = 1;
        } else {
            e->perdidos++;
        }
    }
    e->cabeca = cabeca;
    if (entrou) hal_os_sem_give_isr(&e->chegou);
}

static void isr_uart0(void) { isr_rx(0); }
static void isr_uart2(void) { isr_rx(1); }

void hal_uart_dev_irq_enable(const hal_uart_t *u) {
    uart_estado_t *e = estado(u);
    e->cabeca = e->cauda = 0;
    e->irq_ligada = 1;
    hal_irq_register(u->irq, u->idx == 0 ? isr_uart0 : isr_uart2);
    hal_plic_set_priority(u->irq, 1);
    hal_plic_enable(u->irq);
}

uint32_t hal_uart_dev_rx_perdidos(const hal_uart_t *u) {
    return g_estado[u->idx].perdidos;
}

/* ============================================================================================================== */
/* API POR INSTÂNCIA                                                                                              */
/* ============================================================================================================== */

void hal_uart_dev_init(const hal_uart_t *u) {
    /* HARDWARE FLUSH: zera os ponteiros da FIFO, descartando o que chegou antes */
    REG_CTRL(u) = UART_CMD_RX_FLUSH;
}

void hal_uart_dev_enable(const hal_uart_t *u) {
    /* Descarta o que chegou antes e só então toma os pinos */
    REG_CTRL(u) = UART_CMD_RX_FLUSH;
    REG_EN(u)   = UART_EN;
}

void hal_uart_dev_disable(const hal_uart_t *u) {
    /* Espera o último byte sair antes de devolver o pino de TX ao GPIO */
    while (REG_CTRL(u) & UART_STATUS_TX_BUSY);
    REG_EN(u) = 0;
}

void hal_uart_dev_write(const hal_uart_t *u, const char *buf, int n) {
    uart_estado_t *e = estado(u);
    hal_os_mutex_lock(&e->tx);
    for (int i = 0; i < n; i++) tx_byte(u, buf[i]);
    hal_os_mutex_unlock(&e->tx);
}

void hal_uart_dev_putc(const hal_uart_t *u, char c) {
    hal_uart_dev_write(u, &c, 1);
}

void hal_uart_dev_puts(const hal_uart_t *u, const char *s) {
    uart_estado_t *e = estado(u);
    hal_os_mutex_lock(&e->tx);
    while (*s) tx_byte(u, *s++);
    hal_os_mutex_unlock(&e->tx);
}

int hal_uart_dev_kbhit(const hal_uart_t *u) {
    uart_estado_t *e = &g_estado[u->idx];
    if (e->irq_ligada) return e->cabeca != e->cauda;
    /* Bit RX_VALID: há dado na cabeça da FIFO */
    return (REG_CTRL(u) & UART_STATUS_RX_VALID) ? 1 : 0;
}

int hal_uart_dev_read(const hal_uart_t *u, char *buf, int n, uint32_t timeout_ms) {
    uart_estado_t *e = estado(u);
    int lidos = 0;
    if (n <= 0) return 0;

    hal_os_mutex_lock(&e->rx);

    if (e->irq_ligada && hal_os_irq_ligadas()) {
        /* Espera o primeiro byte no semáforo que a ISR libera; avisos antigos só fazem o laço conferir de novo */
        while (e->cabeca == e->cauda) {
            if (!hal_os_sem_take(&e->chegou, timeout_ms)) break;
        }
        while (lidos < n && e->cauda != e->cabeca) {
            buf[lidos++] = (char)e->buf[e->cauda & RX_MASCARA];
            e->cauda++;
        }
    } else {
        /* Sem interrupção (ou num trap): polling da FIFO do hardware, com o mesmo timeout. O prazo só é
         * calculado com timeout: sem ele, ler o mtime (pela ponte APB) e multiplicar em 64 bits (__muldi3 em
         * rv32i) a cada byte deixava a recepção mais lenta que a UART a 921.600 baud, e a FIFO transbordava. */
        uint64_t limite = 0;
        if (timeout_ms != HAL_OS_FOREVER)
            limite = hal_timer_get_cycles() + (uint64_t)timeout_ms * (SOC_CLK_HZ / 1000u);
        while (lidos < n) {
            if (e->irq_ligada && e->cauda != e->cabeca) {           /* o que a ISR já tinha guardado */
                buf[lidos++] = (char)e->buf[e->cauda & RX_MASCARA];
                e->cauda++;
            } else if (REG_CTRL(u) & UART_STATUS_RX_VALID) {
                buf[lidos++] = rx_byte(u);
            } else if (lidos > 0 ||
                       (timeout_ms != HAL_OS_FOREVER && hal_timer_get_cycles() >= limite)) {
                break;
            }
        }
    }

    hal_os_mutex_unlock(&e->rx);
    return lidos;
}

char hal_uart_dev_getc(const hal_uart_t *u) {
    char c;
    while (hal_uart_dev_read(u, &c, 1, HAL_OS_FOREVER) == 0);
    return c;
}

/* ============================================================================================================== */
/* API DO CONSOLE                                                                                                 */
/* ============================================================================================================== */

void hal_uart_init(void)          { hal_uart_dev_init(&hal_uart0); }
void hal_uart_putc(char c)        { hal_uart_dev_putc(&hal_uart0, c); }
void hal_uart_puts(const char *s) { hal_uart_dev_puts(&hal_uart0, s); }
int  hal_uart_kbhit(void)         { return hal_uart_dev_kbhit(&hal_uart0); }
char hal_uart_getc(void)          { return hal_uart_dev_getc(&hal_uart0); }
