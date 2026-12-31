"""
soc_map.py

ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
"make soc-config".

Mapa de memória e interrupções do SoC para os testes Cocotb.
"""

CLK_HZ = 100000000
VERSION = (3, 1, 0)
VERSION_WORD = 0x030100
FEATURES = 0x0000FFFF
FEATURES_BOARD = 0x00001000

ROM_BASE   = 0x00000000
RAM_BASE   = 0x80000000
UART_BASE  = 0x10000000
GPIO_BASE  = 0x10002000
VGA_BASE   = 0x20000000
NPU_BASE   = 0x20020000
DMA_BASE   = 0x10004000
CLINT_BASE = 0x10005000
PLIC_BASE  = 0x10400000
SD_BASE    = 0x10003000
UART2_BASE = 0x10001000
SYSID_BASE = 0x10006000
DDR2_BASE  = 0xC0000000
SPI_BASE   = 0x10007000
I2C_BASE   = 0x10008000
TIMER_BASE = 0x10009000

UART_IRQ   = 1
GPIO_IRQ   = 4
NPU_IRQ    = 3
DMA_IRQ    = 2
UART2_IRQ  = 5
SPI_IRQ    = 6
I2C_IRQ    = 7
TIMER_IRQ  = 8

WINDOW = {
    'rom': 0x10000000,
    'ram': 0x10000000,
    'uart': 0x1000,
    'gpio': 0x1000,
    'vga': 0x20000,
    'npu': 0x1000,
    'dma': 0x1000,
    'clint': 0x1000,
    'plic': 0x400000,
    'sd': 0x1000,
    'uart2': 0x1000,
    'sysid': 0x1000,
    'ddr2': 0x10000000,
    'spi': 0x1000,
    'i2c': 0x1000,
    'timer': 0x1000,
}

ENABLED = {
    'rom': True,
    'ram': True,
    'uart': True,
    'gpio': True,
    'vga': True,
    'npu': True,
    'dma': True,
    'clint': True,
    'plic': True,
    'sd': True,
    'uart2': True,
    'sysid': True,
    'ddr2': True,
    'spi': True,
    'i2c': True,
    'timer': True,
}

BUS = {
    'rom': 'cpu',
    'ram': 'axi',
    'uart': 'apb',
    'gpio': 'apb',
    'vga': 'axi',
    'npu': 'axi',
    'dma': 'apb',
    'clint': 'apb',
    'plic': 'apb',
    'sd': 'apb',
    'uart2': 'apb',
    'sysid': 'apb',
    'ddr2': 'axi',
    'spi': 'apb',
    'i2c': 'apb',
    'timer': 'apb',
}

PMA = {
    'rom': ('exec', 'cacheable', 'idempotent'),
    'ram': ('exec', 'cacheable', 'idempotent'),
    'uart': (),
    'gpio': (),
    'vga': (),
    'npu': (),
    'dma': (),
    'clint': (),
    'plic': (),
    'sd': (),
    'uart2': (),
    'sysid': (),
    'ddr2': ('exec', 'cacheable', 'idempotent'),
    'spi': (),
    'i2c': (),
    'timer': (),
}
