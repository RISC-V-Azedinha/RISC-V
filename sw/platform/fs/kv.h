#ifndef KV_H
#define KV_H

#include <stdint.h>

/*
 * Armazenamento chave-valor no LittleFS (como o NVS do ESP32): cada chave é um arquivo em /kv/.
 *
 * kv_set grava o valor num arquivo novo e o renomeia por cima do antigo: uma queda de energia no meio deixa o
 * valor antigo ou o novo, nunca um pela metade. Precisa do LittleFS montado (fs_montar).
 *
 * Chaves: até KV_CHAVE_MAX caracteres, sem '/'.
 */

#define KV_CHAVE_MAX    32
#define KV_OK           0
#define KV_NAO_EXISTE  (-1)
#define KV_ERRO        (-2)

/* Grava n bytes. */
int kv_set(const char *chave, const void *valor, uint32_t n);

/* Lê até max bytes. Devolve o tamanho do valor guardado (pode ser maior que max), ou KV_NAO_EXISTE / KV_ERRO. */
int kv_get(const char *chave, void *valor, uint32_t max);

/* Apaga a chave. */
int kv_del(const char *chave);

/* Atalhos para números de 32 bits. kv_get_u32 devolve 'padrao' se a chave não existe. */
int kv_set_u32(const char *chave, uint32_t v);
uint32_t kv_get_u32(const char *chave, uint32_t padrao);

#endif /* KV_H */
