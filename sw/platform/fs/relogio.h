#ifndef RELOGIO_H
#define RELOGIO_H

#include <stdint.h>

/*
 * Relógio por software. A placa não tem relógio com bateria: a data e a hora são acertadas (pela UART, por
 * exemplo) e seguem pelo mtime do CLINT. Com o LittleFS montado (fs_montar), relogio_salvar guarda a hora
 * atual no arquivo /relogio, e relogio_iniciar a recupera depois de um reinício: o relógio continua dali,
 * atrasado pelo tempo em que a placa ficou desligada.
 *
 * O mtime não pode ser zerado por outro código (hal_timer_reset) depois de acertado o relógio.
 */

typedef struct {
    uint16_t ano;       /* 1980 a 2099 */
    uint8_t  mes;       /* 1 a 12 */
    uint8_t  dia;       /* 1 a 31 */
    uint8_t  hora;
    uint8_t  min;
    uint8_t  seg;
} relogio_t;

/* Acerta o relógio. Devolve 0 se a data é inválida. */
int relogio_acertar(const relogio_t *t);

/* Lê a data e a hora atuais. Devolve 0 se o relógio nunca foi acertado nem recuperado. */
int relogio_agora(relogio_t *t);

/* Segundos desde 1970-01-01 00:00:00 (0 se não acertado). */
uint32_t relogio_epoch(void);

/* Converte "AAAA-MM-DD HH:MM:SS" (ou com 'T' no meio). Devolve 0 se o texto não é uma data válida. */
int relogio_ler_texto(const char *s, relogio_t *t);

/* Escreve "AAAA-MM-DD HH:MM:SS" em s (20 bytes, com o terminador). */
void relogio_texto(const relogio_t *t, char *s);

/* Guarda a hora atual no LittleFS (/relogio). Devolve 0 se não há relógio acertado ou o LittleFS falhou. */
int relogio_salvar(void);

/* Recupera a última hora guardada, se o relógio ainda não foi acertado. Devolve 1 se recuperou. */
int relogio_iniciar(void);

#endif /* RELOGIO_H */
