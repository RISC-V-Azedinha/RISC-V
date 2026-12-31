/*
 * diskio.c - Ligação da FatFs ao cartão (hal_sd) e ganchos do sistema (mutex e data dos arquivos).
 *
 * Um só dispositivo físico (pdrv 0, o disco inteiro: o cartão ou o disco na memória, de fs_usar). Com FF_MULTI_PARTITION, o volume "0:" é a partição 1
 * da tabela do MBR (VolToPart); a FatFs soma o início da partição aos setores.
 */

#include "ff.h"
#include "diskio.h"
#include "hal/hal_sd.h"
#include "fs.h"
#include "hal/hal_os.h"
#include "relogio.h"

PARTITION VolToPart[FF_VOLUMES] = {{0, 1}};     /* Volume 0 = cartão, partição 1 */

/* O disco é o que fs_usar escolheu (o cartão, por padrão); fs_montar e fs_formatar o inicializam antes */
DSTATUS disk_status(BYTE pdrv) {
    return (pdrv == 0 && fs_pronto()) ? 0 : STA_NOINIT;
}

DSTATUS disk_initialize(BYTE pdrv) {
    return disk_status(pdrv);
}

static DRESULT resultado(int r) {
    return r == HAL_SD_OK ? RES_OK : (r == HAL_SD_FORA ? RES_PARERR : RES_ERROR);
}

DRESULT disk_read(BYTE pdrv, BYTE *buff, LBA_t sector, UINT count) {
    if (pdrv != 0 || !fs_pronto()) return RES_NOTRDY;
    return resultado(fs_disco()->ler(sector, buff, count));
}

DRESULT disk_write(BYTE pdrv, const BYTE *buff, LBA_t sector, UINT count) {
    if (pdrv != 0 || !fs_pronto()) return RES_NOTRDY;
    return resultado(fs_disco()->escrever(sector, buff, count));
}

DRESULT disk_ioctl(BYTE pdrv, BYTE cmd, void *buff) {
    if (pdrv != 0 || !fs_pronto()) return RES_NOTRDY;
    switch (cmd) {
    case CTRL_SYNC:         return RES_OK;                  /* As escritas terminam antes de voltar */
    case GET_SECTOR_COUNT:  *(LBA_t *)buff = fs_disco()->blocos(); return RES_OK;
    case GET_SECTOR_SIZE:   *(WORD *)buff = HAL_SD_BLOCO; return RES_OK;
    case GET_BLOCK_SIZE:    *(DWORD *)buff = 1024;  return RES_OK;    /* Alinhamento da área de dados: 512 KB */
    default:                return RES_PARERR;
    }
}

/* Data e hora dos arquivos, do relógio por software (FF_NORTC_* enquanto ele não foi acertado) */
DWORD get_fattime(void) {
    relogio_t t;
    if (!relogio_agora(&t)) {
        return ((DWORD)(FF_NORTC_YEAR - 1980) << 25) | ((DWORD)FF_NORTC_MON << 21) | ((DWORD)FF_NORTC_MDAY << 16);
    }
    return ((DWORD)(t.ano - 1980) << 25) | ((DWORD)t.mes << 21) | ((DWORD)t.dia << 16) |
           ((DWORD)t.hora << 11) | ((DWORD)t.min << 5) | ((DWORD)t.seg >> 1);
}

#if FF_FS_REENTRANT
/* Um mutex da HAL por volume (FF_VOLUMES) e um para o sistema (índice FF_VOLUMES) */
static hal_os_mutex_t s_mutex[FF_VOLUMES + 1];

int ff_mutex_create(int vol) { hal_os_mutex_init(&s_mutex[vol]); return 1; }
void ff_mutex_delete(int vol) { (void)vol; }
int ff_mutex_take(int vol) { hal_os_mutex_lock(&s_mutex[vol]); return 1; }
void ff_mutex_give(int vol) { hal_os_mutex_unlock(&s_mutex[vol]); }
#endif
