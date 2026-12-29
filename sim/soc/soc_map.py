"""
soc_map.py

ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode
"make soc-config".

Mapa de memória e interrupções do SoC para os testes Cocotb.
"""

CLK_HZ = 100000000
VERSION = (2, 4, 0)
VERSION_WORD = 0x020400
FEATURES = 0x00000FFF

ROM_BASE   = 0x00000000
RAM_BASE   = 0x80000000
UART_BASE  = 0x10000000
GPIO_BASE  = 0x20000000
VGA_BASE   = 0x30000000
NPU_BASE   = 0x90000000
DMA_BASE   = 0x40000000
CLINT_BASE = 0x50000000
PLIC_BASE  = 0x60000000
SD_BASE    = 0x70000000
UART2_BASE = 0xA0000000
SYSID_BASE = 0xB0000000

UART_IRQ   = 1
GPIO_IRQ   = 4
NPU_IRQ    = 3
DMA_IRQ    = 2
UART2_IRQ  = 5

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
}

BUS = {
    'rom': 'axi',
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
}
