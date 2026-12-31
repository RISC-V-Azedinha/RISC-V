/*
 * kv.c - Chave-valor sobre o LittleFS, com a troca atômica por renomeação.
 */

#include <string.h>
#include "kv.h"
#include "fs.h"

static fs_lfs_arq_t s_arq;          /* Um arquivo por vez, sob o lock do LittleFS */

/* "/kv/<chave>" ou "/kv/<chave>.novo" */
static int caminho(char *dst, const char *chave, int novo) {
    size_t n = strlen(chave);
    if (n == 0 || n > KV_CHAVE_MAX || strchr(chave, '/')) return 0;
    memcpy(dst, "/kv/", 4);
    memcpy(dst + 4, chave, n);
    if (novo) { memcpy(dst + 4 + n, ".novo", 6); } else { dst[4 + n] = 0; }
    return 1;
}

int kv_set(const char *chave, const void *valor, uint32_t n) {
    char final[KV_CHAVE_MAX + 12], novo[KV_CHAVE_MAX + 12];
    if (!caminho(final, chave, 0) || !caminho(novo, chave, 1)) return KV_ERRO;

    int e = lfs_mkdir(&fs_lfs, "/kv");
    if (e != 0 && e != LFS_ERR_EXIST) return KV_ERRO;
    if (fs_lfs_abrir(&s_arq, novo, LFS_O_WRONLY | LFS_O_CREAT | LFS_O_TRUNC) != 0) return KV_ERRO;
    lfs_ssize_t w = lfs_file_write(&fs_lfs, &s_arq.arq, valor, n);
    if (lfs_file_close(&fs_lfs, &s_arq.arq) != 0 || w != (lfs_ssize_t)n) {
        lfs_remove(&fs_lfs, novo);
        return KV_ERRO;
    }
    return lfs_rename(&fs_lfs, novo, final) == 0 ? KV_OK : KV_ERRO;
}

int kv_get(const char *chave, void *valor, uint32_t max) {
    char final[KV_CHAVE_MAX + 12];
    if (!caminho(final, chave, 0)) return KV_ERRO;
    int e = fs_lfs_abrir(&s_arq, final, LFS_O_RDONLY);
    if (e == LFS_ERR_NOENT) return KV_NAO_EXISTE;
    if (e != 0) return KV_ERRO;
    lfs_soff_t tam = lfs_file_size(&fs_lfs, &s_arq.arq);
    lfs_ssize_t r = lfs_file_read(&fs_lfs, &s_arq.arq, valor, tam < (lfs_soff_t)max ? (lfs_size_t)tam : max);
    lfs_file_close(&fs_lfs, &s_arq.arq);
    return (r < 0 || tam < 0) ? KV_ERRO : (int)tam;
}

int kv_del(const char *chave) {
    char final[KV_CHAVE_MAX + 12];
    if (!caminho(final, chave, 0)) return KV_ERRO;
    int e = lfs_remove(&fs_lfs, final);
    return e == 0 ? KV_OK : (e == LFS_ERR_NOENT ? KV_NAO_EXISTE : KV_ERRO);
}

int kv_set_u32(const char *chave, uint32_t v) { return kv_set(chave, &v, sizeof v); }

uint32_t kv_get_u32(const char *chave, uint32_t padrao) {
    uint32_t v;
    return kv_get(chave, &v, sizeof v) == (int)sizeof v ? v : padrao;
}
