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

/* Versão do SoC para a qual o software é compilado (o sysid da placa diz a do bitstream) */
#define SOC_VERSION_MAJOR   3
#define SOC_VERSION_MINOR   1
#define SOC_VERSION_PATCH   0
#define SOC_VERSION         0x030100u

/* Endereços base */
#define SOC_ROM_BASE         0x00000000u
#define SOC_RAM_BASE         0x80000000u
#define SOC_UART_BASE        0x10000000u
#define SOC_GPIO_BASE        0x10002000u
#define SOC_VGA_BASE         0x20000000u
#define SOC_NPU_BASE         0x20020000u
#define SOC_DMA_BASE         0x10004000u
#define SOC_CLINT_BASE       0x10005000u
#define SOC_PLIC_BASE        0x10400000u
#define SOC_SD_BASE          0x10003000u
#define SOC_UART2_BASE       0x10001000u
#define SOC_SYSID_BASE       0x10006000u
#define SOC_DDR2_BASE        0xC0000000u
#define SOC_SPI_BASE         0x10007000u
#define SOC_I2C_BASE         0x10008000u
#define SOC_TIMER_BASE       0x10009000u

/* Tamanhos das memórias (bytes) */
#define SOC_ROM_SIZE         8192u
#define SOC_RAM_SIZE         262144u
#define SOC_VGA_SIZE         131072u
#define SOC_DDR2_SIZE        134217728u

/* Periféricos presentes (1) ou fora da síntese (0). Os de SOC_FEATURES_BOARD dependem também da placa:
 * confira com hal_soc_has() (bit do FEATURES no sysid) antes de usá-los. */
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
#define SOC_HAS_SYSID        1
#define SOC_HAS_DDR2         1
#define SOC_HAS_SPI          1
#define SOC_HAS_I2C          1
#define SOC_HAS_TIMER        1

/* Bits do registrador FEATURES do sysid (um por subordinado) e a máscara desta configuração */
#define SOC_FEATURE_ROM      (1u << 0)
#define SOC_FEATURE_RAM      (1u << 1)
#define SOC_FEATURE_UART     (1u << 2)
#define SOC_FEATURE_GPIO     (1u << 3)
#define SOC_FEATURE_VGA      (1u << 4)
#define SOC_FEATURE_NPU      (1u << 5)
#define SOC_FEATURE_DMA      (1u << 6)
#define SOC_FEATURE_CLINT    (1u << 7)
#define SOC_FEATURE_PLIC     (1u << 8)
#define SOC_FEATURE_SD       (1u << 9)
#define SOC_FEATURE_UART2    (1u << 10)
#define SOC_FEATURE_SYSID    (1u << 11)
#define SOC_FEATURE_DDR2     (1u << 12)
#define SOC_FEATURE_SPI      (1u << 13)
#define SOC_FEATURE_I2C      (1u << 14)
#define SOC_FEATURE_TIMER    (1u << 15)
#define SOC_FEATURES        0x0000FFFFu
#define SOC_FEATURES_BOARD  0x00001000u   /* dependem da placa (ex.: DDR2 só na Nexys A7) */
#define SOC_FEATURE_COUNT   16
#define SOC_FEATURE_NAMES   { "rom", "ram", "uart", "gpio", "vga", "npu", "dma", "clint", "plic", "sd", "uart2", "sysid", "ddr2", "spi", "i2c", "timer" }

/* Fontes de interrupção da PLIC */
#define SOC_UART_IRQ         1
#define SOC_GPIO_IRQ         4
#define SOC_NPU_IRQ          3
#define SOC_DMA_IRQ          2
#define SOC_UART2_IRQ        5
#define SOC_SPI_IRQ          6
#define SOC_I2C_IRQ          7
#define SOC_TIMER_IRQ        8

/* Parâmetros dos periféricos */
#define SOC_UART_BAUD        921600u
#define SOC_UART2_BAUD       115200u

#endif /* SOC_CONFIG_H */
