#ifndef HAL_I2C_H
#define HAL_I2C_H

#include <stdint.h>

/*
 * HAL do I²C de uso geral (rtl/perips/i2c/i2c_controller.vhd).
 *
 * Instância: hal_i2c0, no barramento do sensor de temperatura da placa (ADT7420, endereço 0x4B). Com
 * hal_i2c_pmod(&hal_i2c0, 1), o mesmo barramento chega aos pinos 3 (SCL) e 4 (SDA) do Pmod JC.
 *
 * Endereços de 7 bits. As funções esperam o fim de cada byte por polling, com limite de tempo: um escravo que
 * segura o SCL por mais de HAL_I2C_TIMEOUT_MS faz a função voltar com HAL_I2C_TIMEOUT.
 */

typedef struct {
    uint32_t base;      /* endereço base */
    uint32_t irq;       /* fonte na PLIC */
} hal_i2c_t;

extern const hal_i2c_t hal_i2c0;

/* Registradores */
typedef struct {
    volatile uint32_t DATA;     /* 0x00 escrita: byte do próximo WRITE; leitura: byte do último READ */
    volatile uint32_t CTRL;     /* 0x04 */
    volatile uint32_t DIV;      /* 0x08 */
    volatile uint32_t CMD;      /* 0x0C */
    volatile uint32_t STATUS;   /* 0x10 */
    volatile uint32_t IE;       /* 0x14 */
} i2c_reg_t;

#define I2C_CTRL_EN       (1u << 0)
#define I2C_CTRL_PMOD     (1u << 1)
#define I2C_CMD_START     (1u << 0)
#define I2C_CMD_STOP      (1u << 1)
#define I2C_CMD_WRITE     (1u << 2)
#define I2C_CMD_READ      (1u << 3)
#define I2C_CMD_NACK      (1u << 4)
#define I2C_ST_BUSY       (1u << 0)
#define I2C_ST_NACK       (1u << 1)
#define I2C_ST_ARB        (1u << 2)
#define I2C_ST_BUS        (1u << 3)
#define I2C_ST_DONE       (1u << 4)

#define HAL_I2C_OK        0
#define HAL_I2C_NACK      (-1)  /* o escravo não reconheceu o endereço ou um byte */
#define HAL_I2C_ARB       (-2)  /* outro mestre ganhou o barramento */
#define HAL_I2C_TIMEOUT   (-3)  /* o escravo segurou o SCL tempo demais */

#define HAL_I2C_TIMEOUT_MS 50u

/* Liga o controlador na frequência mais alta que não passa de hz (100000 ou 400000). Retorna a obtida. */
uint32_t hal_i2c_init(const hal_i2c_t *i, uint32_t hz);

/* Liga (1) ou desliga (0) o barramento também no Pmod JC. */
void hal_i2c_pmod(const hal_i2c_t *i, int ligado);

/* START, endereço + escrita, n bytes, STOP. */
int hal_i2c_write(const hal_i2c_t *i, uint8_t end, const uint8_t *dados, uint32_t n);

/* START, endereço + leitura, n bytes (o último com NACK), STOP. */
int hal_i2c_read(const hal_i2c_t *i, uint8_t end, uint8_t *dados, uint32_t n);

/* Escreve nw bytes (ex.: o número do registrador) e, com START repetido, lê nr bytes. */
int hal_i2c_write_read(const hal_i2c_t *i, uint8_t end, const uint8_t *w, uint32_t nw, uint8_t *r, uint32_t nr);

/* Procura escravos de 0x08 a 0x77: guarda até max endereços em achados e retorna quantos responderam. */
int hal_i2c_scan(const hal_i2c_t *i, uint8_t *achados, int max);

#endif /* HAL_I2C_H */
