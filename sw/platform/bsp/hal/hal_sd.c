#include "hal_sd.h"
#include "hal_os.h"
#include "memory_map.h"
#include "soc_config.h"

/*
 * Driver do cartão microSD no modo SPI. A inicialização e os comandos seguem o bootloader
 * (sw/platform/bootloader/boot.c), com a leitura e a escrita de vários blocos por comando.
 */

#if SOC_HAS_SD

#define TICKS_MS        (SOC_CLK_HZ / 1000u)
#define DIV_INIT        (SOC_CLK_HZ / (2u * 400000u) - 1u)     /* 400 kHz na inicialização */
#define TENTATIVAS      3u                                     /* Leituras de um bloco com o CRC errado */

#define TOKEN_BLOCO     0xFE    /* Início de bloco (leitura, CMD24) */
#define TOKEN_MULTI     0xFC    /* Início de bloco no CMD25 */
#define TOKEN_FIM       0xFD    /* Fim do CMD25 */

static hal_os_mutex_t s_mutex;
static int      s_mutex_ok;
static int      s_pronto;
static uint32_t s_hc;           /* 1 = SDHC/SDXC (endereço em blocos) */
static uint32_t s_blocos;
static uint32_t s_div = 3;      /* 12,5 MHz (o controlador amostra o MISO cedo demais a 25 MHz) */

static void mutex_garante(void) {
    if (!s_mutex_ok) { hal_os_mutex_init(&s_mutex); s_mutex_ok = 1; }
}

void hal_sd_lock(void)   { mutex_garante(); hal_os_mutex_lock(&s_mutex); }
void hal_sd_unlock(void) { hal_os_mutex_unlock(&s_mutex); }

static inline uint8_t spi(uint8_t b) {
    SD_REG_DATA = b;
    while (SD_REG_STATUS & SD_STATUS_BUSY);
    return (uint8_t)SD_REG_DATA;
}

static inline uint32_t agora(void) { return CLINT_MTIME_LO; }

static void espera_ms(uint32_t ms) {
    uint32_t t0 = agora();
    while (agora() - t0 < ms * TICKS_MS);
}

static void desseleciona(void) {
    SD_REG_CTRL = SD_CTRL_PWR;
    spi(0xFF);                          /* O cartão só solta o MISO depois de mais um byte */
}

/* Espera um byte diferente de 'repouso' no MISO; devolve 'repouso' se o tempo acabou. */
static uint8_t espera_byte(uint8_t repouso, uint32_t timeout_ms) {
    uint32_t t0 = agora();
    uint8_t r;
    while ((r = spi(0xFF)) == repouso && agora() - t0 < timeout_ms * TICKS_MS);
    return r;
}

static uint16_t crc16_byte(uint16_t crc, uint8_t b) {
    crc  = (uint16_t)((crc >> 8) | (crc << 8));
    crc ^= b;
    crc ^= (crc & 0xFF) >> 4;
    crc ^= crc << 12;
    crc ^= (crc & 0xFF) << 5;
    return crc;
}

/* Envia um comando, com o CRC7 certo, e devolve a resposta R1 (0xFF = sem resposta). Deixa o cartão
 * selecionado. */
static uint8_t comando(uint8_t cmd, uint32_t arg) {
    uint8_t q[6] = {(uint8_t)(0x40 | cmd), (uint8_t)(arg >> 24), (uint8_t)(arg >> 16), (uint8_t)(arg >> 8),
                    (uint8_t)arg, 0};
    uint8_t crc = 0;
    for (int i = 0; i < 5; i++) {
        uint8_t b = q[i];
        for (int j = 0; j < 8; j++, b <<= 1) {
            crc <<= 1;
            if ((b ^ crc) & 0x80) crc ^= 0x09;
        }
    }
    q[5] = (uint8_t)((crc << 1) | 1);

    SD_REG_CTRL = SD_CTRL_PWR | SD_CTRL_CS;
    if (cmd == 0) spi(0xFF);                             /* O cartão pode estar em qualquer estado */
    else if (espera_byte(0x00, 500) != 0xFF) return 0xFF;    /* O cartão ainda está gravando */
    for (int i = 0; i < 6; i++) spi(q[i]);
    if (cmd == 12) spi(0xFF);                            /* CMD12: um byte de enchimento antes da resposta */

    uint8_t r = 0xFF;
    for (int i = 0; i < 10 && (r & 0x80); i++) r = spi(0xFF);
    return r;
}

/* Lê um bloco de dados (depois de um comando de leitura) e confere o CRC16. */
static int le_dados(uint8_t *dst, uint32_t n) {
    if (espera_byte(0xFF, 200) != TOKEN_BLOCO) return 0;
    uint16_t crc = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint8_t b = spi(0xFF);
        dst[i] = b;
        crc = crc16_byte(crc, b);
    }
    uint16_t recebido = (uint16_t)(spi(0xFF) << 8);
    recebido |= spi(0xFF);
    return recebido == crc;
}

static uint32_t endereco(uint32_t bloco) { return s_hc ? bloco : bloco * HAL_SD_BLOCO; }

/* CMD13 (estado do cartão): 0 se não há erro pendente. Também limpa os erros guardados, como o "fora da faixa"
 * que um cartão com menos memória que o anunciado dá ao ler além do que tem (e que faria o comando seguinte ser
 * recusado com R1 0x40). */
static uint32_t estado(void) {
    uint8_t r1 = comando(13, 0);
    uint8_t r2 = spi(0xFF);
    desseleciona();
    return (r1 == 0xFF) ? 0xFFFFu : ((uint32_t)(r1 & 0xFE) << 8) | r2;
}

/* Capacidade do registrador CSD (versão 1 ou 2), em blocos de 512 bytes. */
static uint32_t le_capacidade(void) {
    uint8_t csd[16];
    int ok = comando(9, 0) == 0x00 && le_dados(csd, 16);
    desseleciona();
    if (!ok) return 0;
    if ((csd[0] >> 6) == 1) {           /* CSD 2.0: (C_SIZE + 1) * 512 KB */
        uint32_t c_size = ((uint32_t)(csd[7] & 0x3F) << 16) | ((uint32_t)csd[8] << 8) | csd[9];
        return (c_size + 1) << 10;
    }
    /* CSD 1.0: (C_SIZE + 1) * 2^(C_SIZE_MULT + 2) * 2^READ_BL_LEN bytes */
    uint32_t read_bl_len = csd[5] & 0x0F;
    uint32_t c_size = ((uint32_t)(csd[6] & 0x03) << 10) | ((uint32_t)csd[7] << 2) | (csd[8] >> 6);
    uint32_t mult = ((csd[9] & 0x03) << 1) | (csd[10] >> 7);
    return (c_size + 1) << (mult + 2 + read_bl_len - 9);
}

int hal_sd_presente(void) {
    return (SD_REG_STATUS & SD_STATUS_CD) != 0;
}

int hal_sd_pronto(void)    { return s_pronto; }
uint32_t hal_sd_blocos(void) { return s_blocos; }

void hal_sd_set_div(uint32_t div) {
    s_div = div ? div : 1;
    if (s_pronto) SD_REG_DIV = s_div;
}

int hal_sd_init(void) {
    hal_sd_lock();
    s_pronto = 0;
    s_blocos = 0;
    int res = HAL_SD_SEM_CARTAO;

    SD_REG_CTRL = 0;                    /* Desliga o cartão e espera ele descarregar */
    SD_REG_DIV  = DIV_INIT;
    espera_ms(20);
    SD_REG_CTRL = SD_CTRL_PWR;          /* Liga, espera estabilizar e manda 80 clocks sem CS */
    espera_ms(20);
    for (int i = 0; i < 10; i++) spi(0xFF);

    uint8_t r = 0xFF;
    for (int i = 0; i < 10 && r != 0x01; i++) r = comando(0, 0);         /* CMD0: modo SPI */
    if (r != 0x01) goto fim;

    uint32_t v2 = 0;
    if ((comando(8, 0x1AA) & 0xFE) == 0) {     /* CMD8: sem "comando ilegal" = SD v2 */
        uint8_t ocr[4];
        for (int i = 0; i < 4; i++) ocr[i] = spi(0xFF);
        if (ocr[2] != 0x01 || ocr[3] != 0xAA) goto fim;
        v2 = 1;
    }

    uint32_t t0 = agora();                     /* ACMD41: espera o cartão sair do estado ocioso (até 1 s) */
    do {
        comando(55, 0);
        r = comando(41, v2 ? 0x40000000u : 0);
    } while (r == 0x01 && agora() - t0 < 1000u * TICKS_MS);
    if (r != 0x00) goto fim;

    s_hc = 0;
    if (v2 && comando(58, 0) == 0x00) {        /* CMD58: o bit CCS diz se o endereço é em blocos */
        s_hc = (spi(0xFF) & 0x40) != 0;
        spi(0xFF); spi(0xFF); spi(0xFF);
    }
    if (!s_hc) comando(16, HAL_SD_BLOCO);      /* CMD16: blocos de 512 bytes nos cartões antigos */
    desseleciona();

    SD_REG_DIV = s_div;
    s_blocos = le_capacidade();
    if (s_blocos == 0) goto fim;
    s_pronto = 1;
    res = HAL_SD_OK;

fim:
    desseleciona();
    hal_sd_unlock();
    return res;
}

/* Lê n blocos com um CMD18 (CMD17 para um só); devolve quantos chegaram com o CRC certo, ou 0 se o cartão
 * acusou erro depois (CMD13). O último bloco do cartão vai sempre num CMD17: o CMD18 lê adiante. */
static uint32_t le_varios(uint32_t bloco, uint8_t *dst, uint32_t n) {
    uint32_t ok = 0;
    if (n > 1 && bloco + n == s_blocos) n--;
    if (comando(n == 1 ? 17 : 18, endereco(bloco)) == 0x00) {
        while (ok < n && le_dados(dst + ok * HAL_SD_BLOCO, HAL_SD_BLOCO)) ok++;
        if (n > 1) comando(12, 0);             /* CMD12: para a leitura */
        espera_byte(0x00, 500);
    }
    desseleciona();
    if (estado() != 0) ok = 0;
    return ok;
}

int hal_sd_ler(uint32_t bloco, void *dst, uint32_t n) {
    if (!s_pronto) return HAL_SD_SEM_CARTAO;
    if (bloco >= s_blocos || n > s_blocos - bloco) return HAL_SD_FORA;
    uint8_t *p = (uint8_t *)dst;
    int res = HAL_SD_OK;

    hal_sd_lock();
    uint32_t tentativas = 0;
    while (n) {
        uint32_t ok = le_varios(bloco, p, n);
        if (ok == 0 && ++tentativas >= TENTATIVAS) { res = HAL_SD_ERRO; break; }
        if (ok) tentativas = 0;
        bloco += ok;
        p += ok * HAL_SD_BLOCO;
        n -= ok;
    }
    hal_sd_unlock();
    return res;
}

/* Envia um bloco de dados com o token dado e espera o cartão gravar. */
static int escreve_dados(uint8_t token, const uint8_t *src) {
    uint16_t crc = 0;
    spi(0xFF);
    spi(token);
    for (uint32_t i = 0; i < HAL_SD_BLOCO; i++) {
        spi(src[i]);
        crc = crc16_byte(crc, src[i]);
    }
    spi((uint8_t)(crc >> 8));
    spi((uint8_t)crc);
    if ((spi(0xFF) & 0x1F) != 0x05) return 0;               /* Bloco recusado */
    return espera_byte(0x00, 500) != 0x00;                  /* O cartão segura o MISO em 0 enquanto grava */
}

int hal_sd_escrever(uint32_t bloco, const void *src, uint32_t n) {
    if (!s_pronto) return HAL_SD_SEM_CARTAO;
    if (bloco >= s_blocos || n > s_blocos - bloco) return HAL_SD_FORA;
    if (n == 0) return HAL_SD_OK;
    const uint8_t *p = (const uint8_t *)src;
    int ok = 0;

    hal_sd_lock();
    if (n == 1) {
        ok = comando(24, endereco(bloco)) == 0x00 && escreve_dados(TOKEN_BLOCO, p);
    } else {
        comando(55, 0);                                     /* ACMD23: avisa quantos blocos virão */
        comando(23, n);
        if (comando(25, endereco(bloco)) == 0x00) {
            ok = 1;
            for (uint32_t i = 0; i < n && ok; i++) ok = escreve_dados(TOKEN_MULTI, p + i * HAL_SD_BLOCO);
            spi(TOKEN_FIM);                                 /* Fim da escrita, mesmo depois de um erro */
            spi(0xFF);
            if (espera_byte(0x00, 500) == 0x00) ok = 0;
        }
    }
    desseleciona();
    if (estado() != 0) ok = 0;                              /* Erro de gravação ou endereço fora da faixa */
    hal_sd_unlock();
    return ok ? HAL_SD_OK : HAL_SD_ERRO;
}

#else /* Sem o controlador do cartão na síntese */

int hal_sd_init(void)                                   { return HAL_SD_SEM_CARTAO; }
int hal_sd_presente(void)                               { return 0; }
int hal_sd_pronto(void)                                 { return 0; }
uint32_t hal_sd_blocos(void)                            { return 0; }
int hal_sd_ler(uint32_t b, void *d, uint32_t n)         { (void)b; (void)d; (void)n; return HAL_SD_SEM_CARTAO; }
int hal_sd_escrever(uint32_t b, const void *s, uint32_t n) { (void)b; (void)s; (void)n; return HAL_SD_SEM_CARTAO; }
void hal_sd_lock(void)                                  { }
void hal_sd_unlock(void)                                { }
void hal_sd_set_div(uint32_t div)                       { (void)div; }

#endif
