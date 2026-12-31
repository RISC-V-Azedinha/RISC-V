# 🧩 Software do SoC

Programas em C para o SoC na placa, compilados pelo makefile da raiz (`make sw-fpga SW=<nome>`, `make sw-all`) e enviados pela UART (`make upload SW=<nome>`). Cada `.c` de `apps/`, `tests/`, `server/` e `rtos/` é um programa.

| Diretório | Conteúdo |
|---|---|
| `apps/` | Demonstrações: `blink`, `fibonacci`, `pong`, `fractal`, … |
| `tests/` | Testes de placa de cada periférico (imprimem `PASS`/`PASSOU` na UART) |
| `server/` | Servidores da NPU: `cnn_server` (inferência pela UART) e `bench_server` (*benchmarks*) |
| `rtos/` | Programas com FreeRTOS: `rtos_demo`, `rtos_teste`, `rtos_hal`, `rtos_sd` |
| `platform/bootloader/` | Bootloader da Boot ROM: recebe o programa pela UART ou o carrega do cartão SD |
| `platform/bsp/` | Mapa de memória, `soc_config.h` (gerado do `soc_config.yml`) e a HAL (`hal/`, `irq/`) |
| `platform/freertos/` | Integração do FreeRTOS: `FreeRTOSConfig.h`, *tick* no CLINT e interrupções da PLIC |
| `platform/fs/` | Armazenamento no cartão: partições (FAT e LittleFS), chave-valor e relógio ([docs](../docs/software/armazenamento.md)) |
| `platform/linker/`, `platform/startup/` | *Linker scripts* (`boot.ld`, `link.ld`, `link_ddr2.ld`, `boot2.ld`) e código de partida; um programa que não cabe na RAM é dividido com a DDR2 sozinho (`MEM=auto`) |
| `third_party/FreeRTOS-Kernel/` | Kernel do FreeRTOS (submódulo) |
| `third_party/fatfs/`, `third_party/littlefs/` | FatFs R0.16 e LittleFS v2.11.3, sem modificações, com as licenças |

A HAL e o FreeRTOS estão documentados em <https://risc-v-azedinha.github.io/RISC-V/latest/hal/>.
