# HAL

A **HAL** (*Hardware Abstraction Layer*) é a camada de software que esconde os registradores dos periféricos atrás de funções em C. Em vez de escrever num endereço como `0x1000_2104`, o programa chama `hal_leds_write(0x00FF)`. Ela fica em `sw/platform/bsp/` e é ligada a todo programa compilado para a FPGA, pelo `makefile` deste repositório ou pelo [PlatformIO](platformio.md).

!!! info "A referência da HAL fica na documentação da plataforma"
    As páginas de cada periférico, com as funções e programas de exemplo, estão na **[documentação da plataforma PlatformIO-Azedinha](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/)**, junto da instalação, do FreeRTOS e da depuração com o GDB: é lá que está tudo o que é preciso para escrever firmware para o SoC. Esta documentação trata do *hardware* e de como ele é construído e verificado.

## Organização

| Arquivo | Conteúdo |
|---|---|
| `memory_map.h` | Endereços base de cada periférico, deslocamentos e bits dos registradores, e as macros `MMIO32` e `MMIO8` |
| `hal/hal_uart.h`, `hal/hal_uart2.h` | [UART do USB e UART2 do Pmod JA](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/uart/) |
| `hal/hal_gpio.h` | [GPIO](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/gpio/): portas, *displays* de 7 segmentos e LEDs RGB |
| `hal/hal_timer.h` | [Temporizador](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/temporizador/) (CLINT): contagem de ciclos, atrasos e interrupção periódica |
| `hal/hal_irq.h`, `hal/hal_plic.h`, `irq/irq_dispatch.c` | [Interrupções](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/interrupcoes/): CSRs, PLIC e o tratador central |
| `hal/hal_dma.h` | [DMA](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/dma/): cópias de memória e transferências para portas FIFO |
| `hal/hal_vga.h` | [VGA](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/vga/): *framebuffer* de 320×240 |
| `hal/hal_npu.h` | [NPU](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/npu/): uso básico e programas de descritores |
| `hal/hal_soc.h` | [Identificação do SoC](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/soc/): versão, núcleo e periféricos do bitstream, conferidos contra a configuração do software |
| `hal/hal_sd.h` | Cartão microSD como dispositivo de blocos de 512 bytes ([Armazenamento](armazenamento.md)) |
| `hal/hal_os.h` | [Sincronização e RTOS](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/sincronizacao/): mutex e semáforo, com e sem o FreeRTOS |
| `math_ops.h` | [Aritmética em software](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/aritmetica/): multiplicação e divisão sem a extensão M |

## Acesso aos registradores

Todos os periféricos são mapeados em memória, e a HAL os acessa por ponteiros `volatile`:

```c
#define MMIO32(addr) (*(volatile uint32_t *)(addr))
#define MMIO8(addr)  (*(volatile uint8_t  *)(addr))
```

O `volatile` obriga o compilador a fazer cada leitura e escrita de fato, na ordem do código. Sem ele, o GCC poderia, por exemplo, ler o registrador de estado da UART uma única vez e ficar num laço infinito com o valor guardado num registrador da CPU. A maior parte das funções é `static inline` no próprio cabeçalho, porque se reduz a um ou dois acessos; as que têm laços (UART, VGA, NPU, DMA) ficam nos arquivos `.c` correspondentes.

## Programas deste repositório

1. Inclua o cabeçalho do periférico (`#include "hal/hal_uart.h"`); o diretório da BSP já está no caminho de busca do compilador.
2. Escreva o programa em `sw/apps/`, `sw/tests/` ou `sw/server/`.
3. Compile e envie com `make upload SW=<programa>`. O `makefile` liga todos os arquivos da BSP (ver [Compilação e build](build.md)).

Num projeto próprio, fora deste repositório, use a [plataforma do PlatformIO](platformio.md).
