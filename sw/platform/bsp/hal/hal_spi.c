#include "hal_spi.h"
#include "hal_irq.h"
#include "hal_plic.h"
#include "hal_os.h"
#include "hal_dma.h"
#include "soc_config.h"

const hal_spi_t hal_spi0 = { SOC_SPI_BASE, SOC_SPI_IRQ, 0 };

#define REG(s) ((spi_reg_t *)(s)->base)

/* Estado de uma transferência por interrupção */
typedef struct {
    const uint8_t *tx;
    uint8_t *rx;
    uint32_t n, enviados, recebidos;
    hal_os_sem_t fim;
    int registrada;
} spi_estado_t;

static spi_estado_t g_estado[1];

uint32_t hal_spi_init(const hal_spi_t *s, uint32_t hz, int modo, int lsb_first) {
    if (hz == 0) hz = 1;
    uint32_t div = (SOC_CLK_HZ / 2u + hz - 1u) / hz;           /* meio período em ciclos, arredondado para cima */
    if (div < 2u) div = 2u;                                    /* mínimo: DIV = 1 (MISO registrado) */
    spi_reg_t *r = REG(s);
    r->CS   = 0;
    r->DIV  = div - 1u;
    r->CTRL = SPI_CTRL_EN | (modo & 2 ? SPI_CTRL_CPOL : 0) | (modo & 1 ? SPI_CTRL_CPHA : 0) |
              (lsb_first ? SPI_CTRL_LSB : 0) | SPI_CTRL_FLUSH | (r->CTRL & SPI_CTRL_PMOD);
    r->STATUS = SPI_ST_RX_OVF;
    return SOC_CLK_HZ / (2u * div);
}

void hal_spi_pmod(const hal_spi_t *s, int ligado) {
    spi_reg_t *r = REG(s);
    uint32_t c = r->CTRL & ~(SPI_CTRL_PMOD | SPI_CTRL_FLUSH);
    r->CTRL = ligado ? (c | SPI_CTRL_PMOD) : c;
}

static void espera_livre(spi_reg_t *r) {
    while (r->STATUS & SPI_ST_BUSY);
}

void hal_spi_select(const hal_spi_t *s, int cs) {
    spi_reg_t *r = REG(s);
    espera_livre(r);
    r->CS = 1u << (cs & 3);
}

void hal_spi_deselect(const hal_spi_t *s) {
    spi_reg_t *r = REG(s);
    espera_livre(r);
    r->CS = 0;
}

void hal_spi_transfer(const hal_spi_t *s, const uint8_t *tx, uint8_t *rx, uint32_t n) {
    spi_reg_t *r = REG(s);
    uint32_t enviados = 0, recebidos = 0;
    while (recebidos < n) {
        while (enviados < n && enviados - recebidos < SPI_FIFO / 2u) {
            r->DATA = tx ? tx[enviados] : 0xFFu;
            enviados++;
        }
        uint32_t v = r->DATA;                                  /* espera o byte (estado de espera do DATA) */
        if (rx) rx[recebidos] = (uint8_t)v;
        recebidos++;
    }
}

/* ============================================================================================================== */
/* POR INTERRUPÇÃO                                                                                                */
/* ============================================================================================================== */

/* Esvazia a recepção e completa a transmissão até a FIFO; termina quando todos os bytes voltaram */
static void isr_spi0(void) {
    spi_estado_t *e = &g_estado[0];
    spi_reg_t *r = REG(&hal_spi0);
    while (r->STATUS & SPI_ST_RX_VALID) {
        uint32_t v = r->DATA;
        if (e->rx && e->recebidos < e->n) e->rx[e->recebidos] = (uint8_t)v;
        e->recebidos++;
    }
    while (e->enviados < e->n && e->enviados - e->recebidos < SPI_FIFO) {
        r->DATA = e->tx ? e->tx[e->enviados] : 0xFFu;
        e->enviados++;
    }
    if (e->recebidos >= e->n) {
        r->IE = 0;
        hal_os_sem_give_isr(&e->fim);
    } else {
        /* Metade da FIFO de recepção; no fim (menos de meia FIFO a caminho), o DONE */
        r->IE = (e->enviados - e->recebidos >= SPI_FIFO / 2u) ? SPI_IE_RX_HALF : SPI_IE_DONE;
    }
}

void hal_spi_transfer_irq(const hal_spi_t *s, const uint8_t *tx, uint8_t *rx, uint32_t n) {
    spi_estado_t *e = &g_estado[s->idx];
    if (n == 0) return;
    if (!e->registrada) {
        hal_os_sem_init(&e->fim);
        hal_irq_register(s->irq, isr_spi0);
        hal_plic_set_priority(s->irq, 1);
        hal_plic_enable(s->irq);
        e->registrada = 1;
    }
    hal_os_sem_clear(&e->fim);
    e->tx = tx; e->rx = rx; e->n = n; e->enviados = 0; e->recebidos = 0;
    uint32_t mie = hal_os_irq_ligadas();
    hal_irq_global_disable();
    isr_spi0();                                                /* enche a FIFO e programa a interrupção */
    if (mie) hal_irq_global_enable();
    hal_os_sem_take(&e->fim, HAL_OS_FOREVER);
}

/* ============================================================================================================== */
/* POR DMA                                                                                                        */
/* ============================================================================================================== */

int hal_spi_write_dma(const hal_spi_t *s, const uint32_t *palavras, uint32_t n) {
    spi_reg_t *r = REG(s);
    uint32_t c = r->CTRL & ~SPI_CTRL_FLUSH;
    r->CTRL = c | SPI_CTRL_RXOFF;                              /* nada a guardar: a recepção não enche */
    int ok = hal_dma_memcpy((uint32_t)palavras, (uint32_t)&r->DATA, n, 1);
    espera_livre(r);
    r->CTRL = c;
    return ok == HAL_DMA_OK ? HAL_SPI_OK : HAL_SPI_ERRO;
}

int hal_spi_read_dma(const hal_spi_t *s, uint32_t *palavras, uint32_t n) {
    spi_reg_t *r = REG(s);
    espera_livre(r);
    r->CTRL = (r->CTRL & ~(SPI_CTRL_RXOFF | SPI_CTRL_FLUSH)) | SPI_CTRL_FLUSH;
    uint32_t feito = 0;
    while (feito < n) {                                        /* COUNT tem 16 bits */
        uint32_t k = n - feito > 0xFFFFu ? 0xFFFFu : n - feito;
        r->COUNT = k;
        if (hal_dma_drain((uint32_t)&r->DATA, (uint32_t)(palavras + feito), k) != HAL_DMA_OK) return HAL_SPI_ERRO;
        feito += k;
    }
    return HAL_SPI_OK;
}
