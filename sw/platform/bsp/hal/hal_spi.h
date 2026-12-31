#ifndef HAL_SPI_H
#define HAL_SPI_H

#include <stdint.h>

/*
 * HAL do SPI de uso geral (rtl/perips/spi/spi_controller.vhd).
 *
 * Instância: hal_spi0. Chip selects: 0 = acelerômetro da placa (ADXL362); 1, 2 e 3 = pinos 1, 7 e 8 do Pmod JB,
 * que só valem depois de hal_spi_pmod(&hal_spi0, 1) (o Pmod JB segue o padrão SPI: CS, MOSI, MISO e SCK nos
 * pinos 1 a 4). O chip select é do software: hal_spi_select() antes da transação e hal_spi_deselect() depois.
 *
 * Três formas de transferir:
 *   hal_spi_transfer()      bloqueante, com até 8 bytes a caminho para não deixar o barramento parado;
 *   hal_spi_transfer_irq()  pela interrupção: a CPU (ou a tarefa, com o FreeRTOS) espera dormindo;
 *   hal_spi_write_dma() e hal_spi_read_dma()  pelo DMA, para blocos longos. O DMA move palavras de 32 bits e o
 *                           SPI usa o byte de baixo de cada uma: o bloco fica em uint32_t, um byte por palavra.
 */

typedef struct {
    uint32_t base;      /* endereço base */
    uint32_t irq;       /* fonte na PLIC */
    uint32_t idx;       /* índice do estado interno */
} hal_spi_t;

extern const hal_spi_t hal_spi0;

/* Registradores */
typedef struct {
    volatile uint32_t DATA;     /* 0x00 escrita: byte a enviar; leitura: byte recebido, bit 8 = havia byte */
    volatile uint32_t CTRL;     /* 0x04 */
    volatile uint32_t DIV;      /* 0x08 meio período do SCK em ciclos, menos 1 */
    volatile uint32_t CS;       /* 0x0C bit i = chip select i ativo */
    volatile uint32_t STATUS;   /* 0x10 */
    volatile uint32_t IE;       /* 0x14 */
    volatile uint32_t COUNT;    /* 0x18 bytes de enchimento a enviar, para só receber */
} spi_reg_t;

#define SPI_CTRL_EN       (1u << 0)
#define SPI_CTRL_CPOL     (1u << 1)
#define SPI_CTRL_CPHA     (1u << 2)
#define SPI_CTRL_LSB      (1u << 3)
#define SPI_CTRL_RXOFF    (1u << 4)
#define SPI_CTRL_PMOD     (1u << 5)
#define SPI_CTRL_FLUSH    (1u << 8)
#define SPI_ST_BUSY       (1u << 0)
#define SPI_ST_TX_FULL    (1u << 1)
#define SPI_ST_TX_EMPTY   (1u << 2)
#define SPI_ST_RX_VALID   (1u << 3)
#define SPI_ST_RX_FULL    (1u << 4)
#define SPI_ST_RX_OVF     (1u << 5)
#define SPI_IE_DONE       (1u << 0)
#define SPI_IE_TX_HALF    (1u << 1)
#define SPI_IE_RX_HALF    (1u << 2)
#define SPI_FIFO          16u

#define HAL_SPI_OK        0
#define HAL_SPI_ERRO      (-1)  /* frequência impossível, ou erro de barramento no DMA */

/* Liga o controlador no modo (0 a 3: CPOL = bit 1, CPHA = bit 0) e na frequência mais alta que não passa de hz
 * (no máximo f_clk / 4). lsb_first = 1 manda o bit menos significativo primeiro. Retorna a frequência obtida. */
uint32_t hal_spi_init(const hal_spi_t *s, uint32_t hz, int modo, int lsb_first);

/* Liga (1) ou desliga (0) o barramento também no Pmod JB. */
void hal_spi_pmod(const hal_spi_t *s, int ligado);

/* Ativa o chip select cs (0 a 3) / desativa todos, depois de o último byte sair. */
void hal_spi_select(const hal_spi_t *s, int cs);
void hal_spi_deselect(const hal_spi_t *s);

/* Envia n bytes de tx e guarda os n recebidos em rx. tx NULL envia 0xFF; rx NULL descarta. Bloqueante. */
void hal_spi_transfer(const hal_spi_t *s, const uint8_t *tx, uint8_t *rx, uint32_t n);

/* Como hal_spi_transfer, mas a CPU espera pela interrupção (requer hal_irq_init() ou o FreeRTOS). */
void hal_spi_transfer_irq(const hal_spi_t *s, const uint8_t *tx, uint8_t *rx, uint32_t n);

/* Envia n bytes pelo DMA (byte de baixo de cada palavra), sem guardar o que chega; espera o último sair. */
int hal_spi_write_dma(const hal_spi_t *s, const uint32_t *palavras, uint32_t n);

/* Recebe n bytes pelo DMA (um por palavra), enviando 0xFF. */
int hal_spi_read_dma(const hal_spi_t *s, uint32_t *palavras, uint32_t n);

#endif /* HAL_SPI_H */
