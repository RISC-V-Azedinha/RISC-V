#ifndef FS_EXEMPLO_H
#define FS_EXEMPLO_H

/*
 * Montagem usada pelos exemplos de armazenamento (sw/apps/sd_*.c, sw/rtos/rtos_sd.c).
 *
 * Normalmente, monta o cartão e, se ele não tem as partições, explica como prepará-lo. Compilado com
 * APP_DEFS=-DDISCO_RAM, usa um disco de 14 MB na DDR2 (formatado na primeira vez), para rodar os exemplos sem
 * cartão (só na Nexys A7).
 */

#include "fs.h"
#include "hal/hal_uart.h"
#include "soc_config.h"

static inline int fs_exemplo_montar(void) {
#ifdef DISCO_RAM
    fs_usar(fs_disco_ram(SOC_DDR2_BASE + (64u << 20), 14u << 11));
    int r = fs_montar();
    if (r == FS_SEM_FORMATO) r = fs_formatar(2);
#else
    int r = fs_montar();
#endif
    if (r == FS_SEM_CARTAO) hal_uart_puts("sem cartao no slot\r\n");
    if (r == FS_SEM_FORMATO)
        hal_uart_puts("cartao sem as particoes: prepare com make upload SW=sd_formatar ou, no computador, "
                      "tools/sd_image.py --formatar\r\n");
    if (r == FS_ERRO_FAT || r == FS_ERRO_LFS || r == FS_ERRO) hal_uart_puts("erro ao montar o cartao\r\n");
    return r == FS_OK;
}

#endif /* FS_EXEMPLO_H */
