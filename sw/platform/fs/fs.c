/*
 * fs.c - As duas partições do cartão: a tabela no MBR, a FAT pela FatFs e o LittleFS.
 */

#include <string.h>
#include "fs.h"
#include "hal/hal_sd.h"
#include "hal/hal_os.h"
#include "hal/hal_dma.h"

FATFS fs_fat;
lfs_t fs_lfs;

static uint32_t s_lfs_inicio;               /* Primeiro setor da partição 2 */
static int      s_fat_ok, s_lfs_ok;
static int      s_pronto;                   /* O disco respondeu a iniciar() */
static uint8_t  s_setor[HAL_SD_BLOCO] __attribute__((aligned(4)));

/* ------------------------------------------------------------------------------------------------------------ */
/* Discos                                                                                                       */
/* ------------------------------------------------------------------------------------------------------------ */

const fs_disco_t fs_disco_sd = {hal_sd_init, hal_sd_ler, hal_sd_escrever, hal_sd_blocos};

static const fs_disco_t *s_disco = &fs_disco_sd;

void fs_usar(const fs_disco_t *d) { s_disco = d ? d : &fs_disco_sd; }
const fs_disco_t *fs_disco(void) { return s_disco; }

static uint32_t s_ram_base, s_ram_blocos;
static uint32_t s_ram_bounce[HAL_SD_BLOCO / 4];          /* Para buffers fora do alinhamento do DMA */

static int ram_iniciar(void) { return HAL_SD_OK; }
static uint32_t ram_blocos(void) { return s_ram_blocos; }

static int ram_copia(uint32_t bloco, uint8_t *mem, uint32_t n, int escrever) {
    if (bloco >= s_ram_blocos || n > s_ram_blocos - bloco) return HAL_SD_FORA;
    uint32_t disco = s_ram_base + bloco * HAL_SD_BLOCO;
    if (((uintptr_t)mem & 3u) == 0) {
        int r = escrever ? hal_dma_memcpy((uint32_t)(uintptr_t)mem, disco, n * HAL_SD_BLOCO / 4, 0)
                         : hal_dma_memcpy(disco, (uint32_t)(uintptr_t)mem, n * HAL_SD_BLOCO / 4, 0);
        return r == HAL_DMA_OK ? HAL_SD_OK : HAL_SD_ERRO;
    }
    for (uint32_t i = 0; i < n; i++, mem += HAL_SD_BLOCO, disco += HAL_SD_BLOCO) {
        if (escrever) memcpy(s_ram_bounce, mem, HAL_SD_BLOCO);
        int r = escrever ? hal_dma_memcpy((uint32_t)(uintptr_t)s_ram_bounce, disco, HAL_SD_BLOCO / 4, 0)
                         : hal_dma_memcpy(disco, (uint32_t)(uintptr_t)s_ram_bounce, HAL_SD_BLOCO / 4, 0);
        if (r != HAL_DMA_OK) return HAL_SD_ERRO;
        if (!escrever) memcpy(mem, s_ram_bounce, HAL_SD_BLOCO);
    }
    return HAL_SD_OK;
}

static int ram_ler(uint32_t b, void *d, uint32_t n) { return ram_copia(b, (uint8_t *)d, n, 0); }
static int ram_escrever(uint32_t b, const void *s, uint32_t n) { return ram_copia(b, (uint8_t *)(uintptr_t)s, n, 1); }

static const fs_disco_t s_disco_ram = {ram_iniciar, ram_ler, ram_escrever, ram_blocos};

const fs_disco_t *fs_disco_ram(uint32_t base, uint32_t blocos) {
    s_ram_base = base;
    s_ram_blocos = blocos;
    return &s_disco_ram;
}

/* ------------------------------------------------------------------------------------------------------------ */
/* LittleFS sobre os setores da partição 2                                                                      */
/* ------------------------------------------------------------------------------------------------------------ */

static int lfs_le(const struct lfs_config *c, lfs_block_t b, lfs_off_t off, void *buf, lfs_size_t n) {
    (void)c;
    uint32_t setor = s_lfs_inicio + b * (FS_LFS_BLOCO / HAL_SD_BLOCO) + off / HAL_SD_BLOCO;
    return s_disco->ler(setor, buf, n / HAL_SD_BLOCO) == HAL_SD_OK ? 0 : LFS_ERR_IO;
}

static int lfs_grava(const struct lfs_config *c, lfs_block_t b, lfs_off_t off, const void *buf, lfs_size_t n) {
    (void)c;
    uint32_t setor = s_lfs_inicio + b * (FS_LFS_BLOCO / HAL_SD_BLOCO) + off / HAL_SD_BLOCO;
    return s_disco->escrever(setor, buf, n / HAL_SD_BLOCO) == HAL_SD_OK ? 0 : LFS_ERR_IO;
}

/* O cartão não precisa apagar antes de gravar: o controlador dele cuida disso */
static int lfs_apaga(const struct lfs_config *c, lfs_block_t b) { (void)c; (void)b; return 0; }
static int lfs_sincroniza(const struct lfs_config *c) { (void)c; return 0; }

static hal_os_mutex_t s_lfs_mutex;
static int lfs_trava(const struct lfs_config *c)   { (void)c; hal_os_mutex_lock(&s_lfs_mutex); return 0; }
static int lfs_destrava(const struct lfs_config *c) { (void)c; hal_os_mutex_unlock(&s_lfs_mutex); return 0; }

static uint8_t s_lfs_le_buf[FS_LFS_CACHE] __attribute__((aligned(4)));
static uint8_t s_lfs_grava_buf[FS_LFS_CACHE] __attribute__((aligned(4)));
static uint8_t s_lfs_lookahead[512] __attribute__((aligned(4)));

static struct lfs_config s_lfs_cfg = {
    .read  = lfs_le,
    .prog  = lfs_grava,
    .erase = lfs_apaga,
    .sync  = lfs_sincroniza,
    .lock   = lfs_trava,
    .unlock = lfs_destrava,
    .read_size      = HAL_SD_BLOCO,
    .prog_size      = HAL_SD_BLOCO,
    .block_size     = FS_LFS_BLOCO,
    .block_cycles   = 500,
    .cache_size     = FS_LFS_CACHE,
    .lookahead_size = sizeof s_lfs_lookahead,
    .read_buffer      = s_lfs_le_buf,
    .prog_buffer      = s_lfs_grava_buf,
    .lookahead_buffer = s_lfs_lookahead,
};

int fs_lfs_abrir(fs_lfs_arq_t *a, const char *caminho, int flags) {
    memset(&a->cfg, 0, sizeof a->cfg);
    a->cfg.buffer = a->buf;
    return lfs_file_opencfg(&fs_lfs, &a->arq, caminho, flags, &a->cfg);
}

/* ------------------------------------------------------------------------------------------------------------ */
/* MBR                                                                                                          */
/* ------------------------------------------------------------------------------------------------------------ */

static uint32_t le32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }
static void poe32(uint8_t *p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }

int fs_particao(int n, uint32_t *inicio, uint32_t *tamanho, uint8_t *tipo) {
    *inicio = *tamanho = 0;
    *tipo = 0;
    if (n < 1 || n > 4 || s_disco->ler(0, s_setor, 1) != HAL_SD_OK) return 0;
    if (s_setor[510] != 0x55 || s_setor[511] != 0xAA) return 0;
    const uint8_t *e = s_setor + 446 + 16 * (n - 1);
    *tipo = e[4];
    *inicio = le32(e + 8);
    *tamanho = le32(e + 12);
    return *tipo != 0 && *tamanho != 0;
}

uint32_t fs_capacidade_real(void) {
    uint32_t n = s_disco->blocos();
    if (n == 0 || s_disco->ler(n - 1, s_setor, 1) == HAL_SD_OK) return n;
    uint32_t lo = 0, hi = n - 1;                     /* lo lê, hi não */
    while (hi - lo > 1) {
        uint32_t m = lo + (hi - lo) / 2;
        if (s_disco->ler(m, s_setor, 1) == HAL_SD_OK) lo = m; else hi = m;
    }
    return lo + 1;
}

/* ------------------------------------------------------------------------------------------------------------ */
/* Montar e formatar                                                                                            */
/* ------------------------------------------------------------------------------------------------------------ */

/* Os dois blocos do superbloco do LittleFS zerados: a partição nunca foi formatada */
static int lfs_em_branco(uint32_t inicio) {
    for (uint32_t s = 0; s < 2 * FS_LFS_BLOCO / HAL_SD_BLOCO; s++) {
        if (s_disco->ler(inicio + s, s_setor, 1) != HAL_SD_OK) return 0;
        for (uint32_t i = 0; i < HAL_SD_BLOCO; i++) if (s_setor[i]) return 0;
    }
    return 1;
}

int fs_pronto(void) { return s_pronto; }

static int monta_lfs(uint32_t inicio, uint32_t tamanho) {
    s_lfs_inicio = inicio;
    s_lfs_cfg.block_count = tamanho / (FS_LFS_BLOCO / HAL_SD_BLOCO);
    return lfs_mount(&fs_lfs, &s_lfs_cfg) == 0;
}

int fs_montar(void) {
    static int mutex_ok;
    if (!mutex_ok) { hal_os_mutex_init(&s_lfs_mutex); mutex_ok = 1; }
    fs_desmontar();
    if (s_disco->iniciar() != HAL_SD_OK) return FS_SEM_CARTAO;
    s_pronto = 1;

    uint32_t i1, n1, i2, n2;
    uint8_t t1, t2;
    if (!fs_particao(1, &i1, &n1, &t1) || !fs_particao(2, &i2, &n2, &t2) || t2 != FS_TIPO_LFS)
        return FS_SEM_FORMATO;
    if (f_mount(&fs_fat, "0:", 1) != FR_OK) return FS_ERRO_FAT;
    s_fat_ok = 1;
    if (!monta_lfs(i2, n2)) {
        if (!lfs_em_branco(i2)) return FS_ERRO_LFS;
        if (lfs_format(&fs_lfs, &s_lfs_cfg) != 0 || !monta_lfs(i2, n2)) return FS_ERRO_LFS;
    }
    s_lfs_ok = 1;
    return FS_OK;
}

int fs_montar_fat(void) {
    fs_desmontar();
    if (s_disco->iniciar() != HAL_SD_OK) return FS_SEM_CARTAO;
    s_pronto = 1;
    if (f_mount(&fs_fat, "0:", 1) != FR_OK) return FS_ERRO_FAT;
    s_fat_ok = 1;
    return FS_OK;
}

void fs_desmontar(void) {
    if (s_lfs_ok) lfs_unmount(&fs_lfs);
    if (s_fat_ok) f_unmount("0:");
    s_lfs_ok = s_fat_ok = 0;
}

int fs_formatar(uint32_t lfs_mb) {
    static int mutex_ok;
    if (!mutex_ok) { hal_os_mutex_init(&s_lfs_mutex); mutex_ok = 1; }
    fs_desmontar();
    if (s_disco->iniciar() != HAL_SD_OK) return FS_SEM_CARTAO;
    s_pronto = 1;

    uint32_t total = fs_capacidade_real();
    uint32_t n_lfs = (lfs_mb ? lfs_mb : 16u) << 11;                 /* MB -> setores */
    if (total < FS_BLOCOS_BOOT + n_lfs + (4u << 11)) return FS_PEQUENO;     /* FAT de pelo menos 4 MB */
    uint32_t i2 = (total - n_lfs) & ~(FS_BLOCOS_BOOT - 1);          /* Partição 2 alinhada em 4 MB */
    n_lfs = total - i2;
    uint32_t n_fat = i2 - FS_BLOCOS_BOOT;

    /* MBR novo: mantém o código de boot (bytes 0 a 445) e troca a tabela */
    if (s_disco->ler(0, s_setor, 1) != HAL_SD_OK) return FS_ERRO;
    memset(s_setor + 446, 0, 64);
    uint8_t *e = s_setor + 446;
    e[4] = 0x0C;                                                    /* FAT32 com LBA (FAT16: corrigido abaixo) */
    poe32(e + 8, FS_BLOCOS_BOOT);
    poe32(e + 12, n_fat);
    e += 16;
    e[4] = FS_TIPO_LFS;
    poe32(e + 8, i2);
    poe32(e + 12, n_lfs);
    for (int k = 0; k < 2; k++) {                                   /* CHS inválido: só o LBA vale */
        uint8_t *q = s_setor + 446 + 16 * k;
        q[1] = q[5] = 0xFE; q[2] = q[6] = 0xFF; q[3] = q[7] = 0xFF;
    }
    s_setor[510] = 0x55;
    s_setor[511] = 0xAA;
    if (s_disco->escrever(0, s_setor, 1) != HAL_SD_OK) return FS_ERRO;

    /* FAT na partição 1 (f_mkfs acerta o tipo da partição no MBR se escolher FAT16) */
    static uint8_t trabalho[4096] __attribute__((aligned(4)));
    MKFS_PARM p = {.fmt = FM_FAT | FM_FAT32, .n_fat = 2, .align = 0, .n_root = 0, .au_size = 0};
    if (f_mkfs("0:", &p, trabalho, sizeof trabalho) != FR_OK) return FS_ERRO_FAT;

    /* LittleFS na partição 2 */
    s_lfs_inicio = i2;
    s_lfs_cfg.block_count = n_lfs / (FS_LFS_BLOCO / HAL_SD_BLOCO);
    if (lfs_format(&fs_lfs, &s_lfs_cfg) != 0) return FS_ERRO_LFS;

    return fs_montar();
}
