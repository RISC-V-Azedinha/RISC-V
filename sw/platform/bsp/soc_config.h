/*
 * soc_config.h
 *
 * ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
 * "make soc-config".
 *
 * Mapa de memória, fontes de interrupção da PLIC e periféricos presentes no bitstream.
 * SOC_HAS_<X> = 0 indica um periférico fora da síntese: o endereço continua reservado, e um acesso a ele
 * gera exceção de acesso (load/store access fault).
 */

#ifndef SOC_CONFIG_H
#define SOC_CONFIG_H

#define SOC_CLK_HZ          100000000u

/* Endereços base */
#define SOC_ROM_BASE         0x00000000u
#define SOC_RAM_BASE         0x80000000u
#define SOC_UART_BASE        0x10000000u
#define SOC_GPIO_BASE        0x20000000u
#define SOC_VGA_BASE         0x30000000u
#define SOC_NPU_BASE         0x90000000u
#define SOC_DMA_BASE         0x40000000u
#define SOC_CLINT_BASE       0x50000000u
#define SOC_PLIC_BASE        0x60000000u
#define SOC_SD_BASE          0x70000000u
#define SOC_UART2_BASE       0xA0000000u

/* Tamanhos das memórias (bytes) */
#define SOC_ROM_SIZE         4096u
#define SOC_RAM_SIZE         262144u

/* Periféricos presentes (1) ou fora da síntese (0) */
#define SOC_HAS_ROM          1
#define SOC_HAS_RAM          1
#define SOC_HAS_UART         1
#define SOC_HAS_GPIO         1
#define SOC_HAS_VGA          1
#define SOC_HAS_NPU          1
#define SOC_HAS_DMA          1
#define SOC_HAS_CLINT        1
#define SOC_HAS_PLIC         1
#define SOC_HAS_SD           1
#define SOC_HAS_UART2        1

/* Fontes de interrupção da PLIC */
#define SOC_UART_IRQ         1
#define SOC_GPIO_IRQ         4
#define SOC_NPU_IRQ          3
#define SOC_DMA_IRQ          2
#define SOC_UART2_IRQ        5

/* Parâmetros dos periféricos */
#define SOC_UART_BAUD        921600u
#define SOC_UART2_BAUD       115200u

#endif /* SOC_CONFIG_H */
