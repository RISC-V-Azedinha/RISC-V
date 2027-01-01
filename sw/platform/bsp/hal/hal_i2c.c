#include "hal_i2c.h"
#include "hal_timer.h"
#include "soc_config.h"

const hal_i2c_t hal_i2c0 = { SOC_I2C_BASE, SOC_I2C_IRQ };

#define REG(i) ((i2c_reg_t *)(i)->base)

uint32_t hal_i2c_init(const hal_i2c_t *i, uint32_t hz) {
    if (hz == 0) hz = 100000u;
    /* f_SCL = f_clk / (4 (DIV + 1) + 4): o menor DIV que não passa de hz */
    uint32_t ciclos = (SOC_CLK_HZ + hz - 1u) / hz;
    uint32_t div = ciclos > 8u ? (ciclos - 4u + 3u) / 4u - 1u : 1u;
    i2c_reg_t *r = REG(i);
    r->DIV = div;
    r->CTRL = I2C_CTRL_EN | (r->CTRL & I2C_CTRL_PMOD);
    r->STATUS = I2C_ST_ARB | I2C_ST_DONE;
    return SOC_CLK_HZ / (4u * (div + 1u) + 4u);
}

void hal_i2c_pmod(const hal_i2c_t *i, int ligado) {
    i2c_reg_t *r = REG(i);
    r->CTRL = ligado ? (r->CTRL | I2C_CTRL_PMOD) : (r->CTRL & ~I2C_CTRL_PMOD);
}

/* Executa um comando e espera o fim. Retorna o STATUS, ou HAL_I2C_ARB / HAL_I2C_TIMEOUT. */
static int comando(i2c_reg_t *r, uint32_t cmd) {
    r->CMD = cmd;
    uint64_t limite = hal_timer_get_cycles() + (uint64_t)HAL_I2C_TIMEOUT_MS * (SOC_CLK_HZ / 1000u);
    uint32_t st;
    while ((st = r->STATUS) & I2C_ST_BUSY) {
        if (hal_timer_get_cycles() > limite) return HAL_I2C_TIMEOUT;
    }
    if (st & I2C_ST_ARB) {
        r->STATUS = I2C_ST_ARB;
        return HAL_I2C_ARB;
    }
    return (int)st;
}

/* Envia um byte; com erro, encerra a transação com STOP (se o barramento ainda for nosso) */
static int envia(i2c_reg_t *r, uint32_t cmd, uint8_t b) {
    r->DATA = b;
    int st = comando(r, cmd | I2C_CMD_WRITE);
    if (st < 0) return st;
    if (st & I2C_ST_NACK) {
        if (!(cmd & I2C_CMD_STOP)) comando(r, I2C_CMD_STOP);
        return HAL_I2C_NACK;
    }
    return HAL_I2C_OK;
}

static int escreve(i2c_reg_t *r, uint8_t end, const uint8_t *d, uint32_t n, int stop) {
    int e = envia(r, I2C_CMD_START | (n == 0 && stop ? I2C_CMD_STOP : 0), (uint8_t)(end << 1));
    for (uint32_t k = 0; e == HAL_I2C_OK && k < n; k++)
        e = envia(r, (k == n - 1 && stop) ? I2C_CMD_STOP : 0, d[k]);
    return e;
}

static int le(i2c_reg_t *r, uint8_t end, uint8_t *d, uint32_t n) {
    int e = envia(r, I2C_CMD_START | (n == 0 ? I2C_CMD_STOP : 0), (uint8_t)(end << 1 | 1));
    for (uint32_t k = 0; e == HAL_I2C_OK && k < n; k++) {
        int st = comando(r, I2C_CMD_READ | (k == n - 1 ? (I2C_CMD_NACK | I2C_CMD_STOP) : 0));
        if (st < 0) return st;
        d[k] = (uint8_t)r->DATA;
    }
    return e;
}

int hal_i2c_write(const hal_i2c_t *i, uint8_t end, const uint8_t *dados, uint32_t n) {
    return escreve(REG(i), end, dados, n, 1);
}

int hal_i2c_read(const hal_i2c_t *i, uint8_t end, uint8_t *dados, uint32_t n) {
    return le(REG(i), end, dados, n);
}

int hal_i2c_write_read(const hal_i2c_t *i, uint8_t end, const uint8_t *w, uint32_t nw, uint8_t *rd, uint32_t nr) {
    int e = escreve(REG(i), end, w, nw, 0);
    return e == HAL_I2C_OK ? le(REG(i), end, rd, nr) : e;
}

int hal_i2c_scan(const hal_i2c_t *i, uint8_t *achados, int max) {
    int n = 0;
    for (uint8_t end = 0x08; end <= 0x77; end++) {
        if (escreve(REG(i), end, 0, 0, 1) == HAL_I2C_OK) {
            if (n < max) achados[n] = end;
            n++;
        }
    }
    return n;
}
