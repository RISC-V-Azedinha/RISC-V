#ifndef FS_H
#define FS_H

#include <stdint.h>
#include "ff.h"
#include "lfs.h"
#include "hal/hal_sd.h"

/*
 * Armazenamento no cartão microSD: FAT32 na partição 1 e LittleFS na partição 2.
 *
 *   bloco 0                 MBR (tabela de partições)
 *   blocos 1 a 8191         área do boot, em blocos fixos (o bootloader), sem sistema de arquivos
 *   partição 1 (FAT)        quase todo o cartão: o que o computador lê e escreve (FatFs, volume "0:")
 *   partição 2 (LittleFS)   no fim do cartão, tipo 0xDA: dados que precisam sobreviver a uma queda de energia
 *
 * Arquivos na FAT: a API da FatFs (f_open, f_read, f_write, f_printf...), com caminhos "0:/..." ou "/...".
 * Arquivos no LittleFS: a API do LittleFS sobre fs_lfs, com fs_lfs_abrir no lugar de lfs_file_open (o
 * LittleFS é compilado sem malloc, e cada arquivo aberto precisa do próprio buffer).
 */

#define FS_BLOCOS_BOOT      8192u       /* Blocos antes da partição 1 (4 MB) */
#define FS_TIPO_LFS         0xDA        /* Tipo da partição 2 no MBR ("dados sem sistema de arquivos") */
#define FS_LFS_BLOCO        4096u       /* Bloco lógico do LittleFS (8 setores do cartão) */
#define FS_LFS_CACHE        512u        /* Leitura, escrita e buffer de cada arquivo: um setor */

#define FS_OK               0
#define FS_SEM_CARTAO      (-1)         /* Cartão ausente ou sem resposta */
#define FS_SEM_FORMATO     (-2)         /* Cartão sem as duas partições: precisa de fs_formatar */
#define FS_ERRO_FAT        (-3)         /* A partição 1 não montou (f_mount) */
#define FS_ERRO_LFS        (-4)         /* A partição 2 não montou (lfs_mount) */
#define FS_ERRO            (-5)         /* Erro de leitura ou escrita no disco */
#define FS_PEQUENO         (-6)         /* Disco pequeno demais para as duas partições */

/*
 * O disco onde ficam as partições: o cartão (o padrão) ou um disco na memória, para testes sem o cartão.
 * As funções devolvem os códigos do hal_sd (HAL_SD_OK...). Trocar de disco só com as partições desmontadas.
 */
typedef struct {
    int      (*iniciar)(void);
    int      (*ler)(uint32_t bloco, void *dst, uint32_t n);
    int      (*escrever)(uint32_t bloco, const void *src, uint32_t n);
    uint32_t (*blocos)(void);
} fs_disco_t;

extern const fs_disco_t fs_disco_sd;    /* O cartão microSD (hal_sd) */

/* Disco na memória a partir de 'base' (alinhado em 4 bytes), com 'blocos' setores de 512 bytes. Os dados só
 * passam pelo DMA: na DDR2, as escritas vão direto à memória, sem ficar na cache, e sobrevivem a um reset da
 * CPU (o MIG continua o refresh). */
const fs_disco_t *fs_disco_ram(uint32_t base, uint32_t blocos);

void fs_usar(const fs_disco_t *d);
const fs_disco_t *fs_disco(void);
int fs_pronto(void);                    /* 1 depois de fs_montar ou fs_formatar terem iniciado o disco */

extern FATFS fs_fat;                    /* Volume "0:" (partição 1) */
extern lfs_t fs_lfs;                    /* LittleFS (partição 2) */

/* Inicializa o disco e monta as duas partições. Um LittleFS nunca formatado (os dois primeiros blocos da
 * partição 2 zerados, como o tools/sd_image.py deixa) é formatado aqui. */
int fs_montar(void);

/* Só a FAT (partição 1 de qualquer cartão com MBR), sem o LittleFS: o estágio 2 do boot usa. */
int fs_montar_fat(void);

/* Desmonta as duas partições (antes de tirar o cartão). */
void fs_desmontar(void);

/*
 * APAGA o cartão a partir do bloco 8192 e cria as duas partições: a tabela no MBR, a FAT (FAT32, ou FAT16
 * num cartão pequeno) e o LittleFS com lfs_mb megabytes (0 = 16 MB). A área do boot (blocos 1 a 8191) é
 * mantida. O tamanho usado é o que o cartão lê de verdade (fs_capacidade_real). Depois, monta as duas.
 */
int fs_formatar(uint32_t lfs_mb);

/* Último bloco + 1 que o disco lê sem erro: num cartão falsificado, que anuncia mais do que tem, é menor que
 * hal_sd_blocos. */
uint32_t fs_capacidade_real(void);

/* Partições do MBR: início e tamanho, em blocos (0 se não existe). */
int fs_particao(int n, uint32_t *inicio, uint32_t *tamanho, uint8_t *tipo);

/* Arquivo do LittleFS com o próprio buffer (o LittleFS não usa malloc). */
typedef struct {
    lfs_file_t arq;
    struct lfs_file_config cfg;
    uint8_t buf[FS_LFS_CACHE];
} fs_lfs_arq_t;

/* lfs_file_opencfg com o buffer de 'a'. Fechar com lfs_file_close(&fs_lfs, &a->arq). */
int fs_lfs_abrir(fs_lfs_arq_t *a, const char *caminho, int flags);

#endif /* FS_H */
