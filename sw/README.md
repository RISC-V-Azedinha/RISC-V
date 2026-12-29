# 🧩 Software do SoC

Programas em C para o SoC na placa, compilados pelo makefile da raiz (`make sw-fpga SW=<nome>`, `make sw-all`) e enviados pela UART (`make upload SW=<nome>`). Cada `.c` de `apps/`, `tests/`, `server/` e `rtos/` é um programa.

| Diretório | Conteúdo |
|---|---|
| `apps/` | Demonstrações: `blink`, `fibonacci`, `pong`, `fractal`, … |
| `tests/` | Testes de placa de cada periférico (imprimem `PASS`/`PASSOU` na UART) |
| `server/` | Servidores da NPU: `cnn_server` (inferência pela UART) e `bench_server` (*benchmarks*) |
| `rtos/` | Programas com FreeRTOS: `rtos_demo`, `rtos_teste`, `rtos_hal` |
| `platform/bootloader/` | Bootloader da Boot ROM: recebe o programa pela UART ou o carrega do cartão SD |
| `platform/bsp/` | Mapa de memória, `soc_config.h` (gerado do `soc_config.yml`) e a HAL (`hal/`, `irq/`) |
| `platform/freertos/` | Integração do FreeRTOS: `FreeRTOSConfig.h`, *tick* no CLINT e interrupções da PLIC |
| `platform/linker/`, `platform/startup/` | *Linker scripts* e código de partida |
| `third_party/FreeRTOS-Kernel/` | Kernel do FreeRTOS (submódulo) |

A HAL e o FreeRTOS estão documentados em <https://risc-v-azedinha.github.io/RISC-V/latest/hal/>.
