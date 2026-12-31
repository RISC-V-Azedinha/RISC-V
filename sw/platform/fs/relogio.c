/*
 * relogio.c - Relógio por software sobre o mtime do CLINT, com a última hora guardada no LittleFS.
 */

#include "relogio.h"
#include "kv.h"
#include "hal/hal_timer.h"

static uint32_t s_epoch_base;       /* Segundos desde 1970 no momento do acerto */
static uint64_t s_mtime_base;       /* mtime no momento do acerto */
static int      s_acertado;

/* Dias desde 1970-01-01 (algoritmo de H. Hinnant, para o calendário gregoriano) */
static int32_t dias_de_data(int32_t a, uint32_t m, uint32_t d) {
    a -= m <= 2;
    int32_t era = a / 400;
    uint32_t aoe = (uint32_t)(a - era * 400);
    uint32_t doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    uint32_t doe = aoe * 365 + aoe / 4 - aoe / 100 + doy;
    return era * 146097 + (int32_t)doe - 719468;
}

static void data_de_dias(int32_t z, relogio_t *t) {
    z += 719468;
    int32_t era = z / 146097;
    uint32_t doe = (uint32_t)(z - era * 146097);
    uint32_t aoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int32_t a = (int32_t)aoe + era * 400;
    uint32_t doy = doe - (365 * aoe + aoe / 4 - aoe / 100);
    uint32_t mp = (5 * doy + 2) / 153;
    t->dia = (uint8_t)(doy - (153 * mp + 2) / 5 + 1);
    t->mes = (uint8_t)(mp < 10 ? mp + 3 : mp - 9);
    t->ano = (uint16_t)(a + (t->mes <= 2));
}

static int dias_no_mes(uint32_t a, uint32_t m) {
    static const uint8_t d[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (m == 2 && ((a % 4 == 0 && a % 100 != 0) || a % 400 == 0)) return 29;
    return d[m - 1];
}

static int valida(const relogio_t *t) {
    return t->ano >= 1980 && t->ano <= 2099 && t->mes >= 1 && t->mes <= 12 && t->dia >= 1 &&
           t->dia <= dias_no_mes(t->ano, t->mes) && t->hora < 24 && t->min < 60 && t->seg < 60;
}

static void acerta_epoch(uint32_t epoch) {
    s_epoch_base = epoch;
    s_mtime_base = hal_timer_get_cycles();
    s_acertado = 1;
}

int relogio_acertar(const relogio_t *t) {
    if (!valida(t)) return 0;
    uint32_t e = (uint32_t)dias_de_data(t->ano, t->mes, t->dia) * 86400u + t->hora * 3600u + t->min * 60u + t->seg;
    acerta_epoch(e);
    return 1;
}

uint32_t relogio_epoch(void) {
    if (!s_acertado) return 0;
    return s_epoch_base + (uint32_t)((hal_timer_get_cycles() - s_mtime_base) / SOC_CLK_HZ);
}

int relogio_agora(relogio_t *t) {
    if (!s_acertado) return 0;
    uint32_t e = relogio_epoch();
    data_de_dias((int32_t)(e / 86400u), t);
    uint32_t s = e % 86400u;
    t->hora = (uint8_t)(s / 3600u);
    t->min  = (uint8_t)(s / 60u % 60u);
    t->seg  = (uint8_t)(s % 60u);
    return 1;
}

static int numero(const char **p, int digitos, uint32_t *v) {
    *v = 0;
    for (int i = 0; i < digitos; i++, (*p)++) {
        if (**p < '0' || **p > '9') return 0;
        *v = *v * 10 + (uint32_t)(**p - '0');
    }
    return 1;
}

int relogio_ler_texto(const char *s, relogio_t *t) {
    uint32_t a, m, d, h, mi, se;
    if (!numero(&s, 4, &a) || *s++ != '-' || !numero(&s, 2, &m) || *s++ != '-' || !numero(&s, 2, &d)) return 0;
    if (*s != ' ' && *s != 'T') return 0;
    s++;
    if (!numero(&s, 2, &h) || *s++ != ':' || !numero(&s, 2, &mi) || *s++ != ':' || !numero(&s, 2, &se)) return 0;
    t->ano = (uint16_t)a; t->mes = (uint8_t)m; t->dia = (uint8_t)d;
    t->hora = (uint8_t)h; t->min = (uint8_t)mi; t->seg = (uint8_t)se;
    return valida(t);
}

static char *dois(char *p, uint32_t v) { *p++ = (char)('0' + v / 10); *p++ = (char)('0' + v % 10); return p; }

void relogio_texto(const relogio_t *t, char *s) {
    s = dois(s, t->ano / 100);
    s = dois(s, t->ano % 100);
    *s++ = '-'; s = dois(s, t->mes);
    *s++ = '-'; s = dois(s, t->dia);
    *s++ = ' '; s = dois(s, t->hora);
    *s++ = ':'; s = dois(s, t->min);
    *s++ = ':'; s = dois(s, t->seg);
    *s = 0;
}

int relogio_salvar(void) {
    if (!s_acertado) return 0;
    uint32_t e = relogio_epoch();
    return kv_set("relogio", &e, sizeof e) == KV_OK;
}

int relogio_iniciar(void) {
    if (s_acertado) return 0;
    uint32_t e;
    if (kv_get("relogio", &e, sizeof e) != (int)sizeof e) return 0;
    acerta_epoch(e);
    return 1;
}
