"""
soc_map.py

ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
"make soc-config".

Mapa de memória e interrupções do SoC para os testes Cocotb.
"""

CLK_HZ = 100000000
VERSION = (3, 0, 0)
VERSION_WORD = 0x030000
FEATURES = 0x00001FFF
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

UART_IRQ   = 1
GPIO_IRQ   = 4
NPU_IRQ    = 3
DMA_IRQ    = 2
UART2_IRQ  = 5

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
}
