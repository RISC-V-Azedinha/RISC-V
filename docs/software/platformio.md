# PlatformIO

Um programa para o SoC não precisa morar neste repositório. Com a plataforma [`PlatformIO-Azedinha`](https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha), um projeto do [PlatformIO](https://platformio.org/) compila, envia e monitora o firmware com a HAL e o FreeRTOS, no VS Code ou no terminal, sem o `makefile` daqui.

| Item | Valor |
|---|---|
| Placas | `azedinha_nexys_a7` e `azedinha_nexys4` |
| *Frameworks* | `azedinha-baremetal` (HAL) e `azedinha-freertos` (HAL e FreeRTOS) |
| Compilador | `platformio/toolchain-riscv`, GCC 13.2 da xPack, com newlib |
| Envio | `upload_protocol = azedinha-uart`, pelo `upload.py`, a 921.600 baud |
| Versão da HAL | A da release do SoC indicada pela plataforma |

O PlatformIO não grava a FPGA: a placa precisa estar com o *bitstream* da [release](https://github.com/RISC-V-Azedinha/RISC-V/releases) correspondente (ou um feito com `make fpga-prog`).

## Projeto novo

```text
meu-projeto/
├── platformio.ini
├── include/          # opcional: soc_config.h e FreeRTOSConfig.h próprios
└── src/
    └── main.c
```

```ini
[env:nexys_a7]
platform  = https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha.git
board     = azedinha_nexys_a7
framework = azedinha-freertos        ; ou azedinha-baremetal
monitor_speed = 921600
; upload_port = /dev/ttyUSB0          ; o PlatformIO procura sozinho se omitido
```

```bash
pio run                       # compila: .pio/build/nexys_a7/program.elf e program.bin
pio run -t upload             # reinicia o SoC, espera o bootloader e envia o programa
pio device monitor            # monitor serial a 921.600 baud (Ctrl+C sai)
pio run -t upload -t monitor  # os dois em sequência
```

No VS Code, os mesmos comandos estão nos botões da barra de status da extensão do PlatformIO.

O envio usa o mesmo caminho do `make upload`: o `upload.py` reinicia o núcleo pelo depurador (linha RTS), espera o `BOOT` do *bootloader* e manda o `.bin`, que passa a executar logo em seguida. As mensagens do programa enviadas antes de o monitor abrir a porta se perdem; para vê-las, aperte o botão de *reset* do processador com o monitor aberto, ou faça o programa esperar uma tecla.

## Os dois *frameworks*

**`azedinha-baremetal`** compila a HAL (`hal/*.h`, a mesma de [HAL](hal.md)), o código de partida e o *linker script*. O `main()` é o programa inteiro, e as interrupções se registram com `hal_irq_register`.

**`azedinha-freertos`** acrescenta o *kernel* do FreeRTOS, o *port* oficial para RISC-V com o *tick* no CLINT e o despacho das interrupções da PLIC, como descrito em [FreeRTOS](freertos.md). A HAL é compilada com `-DHAL_OS_FREERTOS`: o DMA, a NPU e a UART esperam por interrupção bloqueando só a tarefa que chamou, e um mutex por periférico os protege do uso simultâneo.

```c
#include "FreeRTOS.h"
#include "task.h"
#include "freertos_port.h"
#include "hal/hal_gpio.h"
#include "hal/hal_uart.h"

static void pisca(void *arg) {
    (void)arg;
    for (;;) {
        hal_leds_write(hal_leds_read() ^ 1);
        vTaskDelay(pdMS_TO_TICKS(250));
    }
}

int main(void) {
    hal_uart_init();
    freertos_plataforma_init();           /* PLIC e mtvec para o tratador do FreeRTOS */
    xTaskCreate(pisca, "pisca", configMINIMAL_STACK_SIZE, NULL, 1, NULL);
    vTaskStartScheduler();
    for (;;) { }
}
```

Os exemplos da plataforma são os programas deste repositório: `blink` (sem RTOS), `freertos-tarefas` (o `rtos_demo`) e `freertos-hal` (o `rtos_hal`, que confere a UART e o DMA compartilhados entre tarefas).

## Configuração

| Opção no `platformio.ini` | Efeito |
|---|---|
| `board_build.march = rv32i_zicsr` | Gera código sem a extensão M, para o *bitstream* da v1.5 |
| `board_build.mem = auto \| ram \| ddr2` | Onde fica o programa, como o `MEM=` do `make sw-fpga`: `auto` (padrão na Nexys A7) liga na RAM e, se não couber, divide com a DDR2 pelo `link_ddr2.ld`; `ram` (padrão na Nexys 4) só na RAM ([Hierarquia de memória](../soc/hierarquia.md#como-um-programa-e-distribuido-entre-as-memorias)) |
| `board_build.ldscript = <arquivo>` | Outro *linker script* (o padrão carrega o programa em `0x80000800`) |
| `board_upload.save_sd = yes` | Também grava o programa no cartão microSD: a placa passa a iniciar com ele. Com o estágio 2 do boot no cartão, vai para `/boot/app.img` |
| `build_flags`, `build_unflags` | Flags de compilação; o padrão é `-O2 -g` |

Arquivos em `include/` do projeto substituem os do pacote:

- **`FreeRTOSConfig.h`**: outra configuração do *kernel* (tamanho do *heap*, prioridades, *tick*). Parta do [original](https://github.com/RISC-V-Azedinha/RISC-V/blob/main/sw/platform/freertos/FreeRTOSConfig.h): os endereços do CLINT e o relógio precisam continuar iguais.
- **`soc_config.h`**: o mapa de memória de outro *bitstream*, gerado com `make soc-config` a partir do `soc_config.yml` dele.

A ligação usa `-nostdlib` com a newlib-nano e a libgcc: funções de `string.h` e a aritmética de 64 bits funcionam; `printf` e `malloc` da libc não, porque o SoC não tem as chamadas de sistema que elas pedem. Use `hal_uart_puts` e, com o FreeRTOS, `pvPortMalloc`.

O [armazenamento no cartão](armazenamento.md) (`fs.h`, `ff.h`, `lfs.h`, `kv.h`, `relogio.h`) vem nos dois *frameworks*, compilado como biblioteca: só entra no programa o que ele usa.

O *build* gera o `program.bin`, para o envio pela UART, e o `program.img`, sempre a imagem segmentada, para copiar como `/boot/app.img` no cartão. Os dois saem do `mkimage.py` do pacote.

## Como a plataforma é montada

```mermaid
flowchart LR
    subgraph RISC-V["Repositório RISC-V (release)"]
        SW["sw/: HAL, startup, linker scripts,<br/>FreeRTOS, armazenamento,<br/>upload.py e mkimage.py"] -->|scripts/empacota_pio.py| TGZ["framework-azedinha-X.Y.Z.tar.gz<br/>(anexo da release)"]
    end
    subgraph PLAT["PlatformIO-Azedinha"]
        PJ["platform.json<br/>boards/ e builder/"]
    end
    TGZ -->|URL no platform.json| PJ
    TC["platformio/toolchain-riscv"] --> PJ
    PJ --> PROJ["Seu projeto<br/>platformio.ini"]
```

- **Pacote `framework-azedinha`:** gerado de `sw/` por `make pio-pacote` (ou `python3 scripts/empacota_pio.py`) e anexado a cada release. A HAL do PlatformIO é, então, exatamente a do *bitstream* daquela release.
- **Plataforma:** `platform.json` (pacotes e *frameworks*), `boards/*.json` (relógio, ISA, RAM e envio), `builder/main.py` (compilação, `.bin`, `.img` e envio), `builder/liga.py` (a escolha entre o `link.ld` e o `link_ddr2.ld`) e `builder/frameworks/azedinha.py` (o que cada *framework* compila).

Para testar uma mudança na HAL antes da release, gere o pacote e aponte o projeto para ele:

```bash
make pio-pacote                            # build/pio/framework-azedinha-<versão>.tar.gz
```

```ini
platform_packages = framework-azedinha @ file:///caminho/para/RISC-V/build/pio/framework-azedinha-<versão>.tar.gz
```

## Depuração

O `pio debug` e o botão de depuração do VS Code já vêm configurados: a placa declara o [`gdbserver.py`](../soc/depuracao.md#depuracao-com-o-gdb) do pacote como servidor do GDB (`riscv-none-elf-gdb`, que vem no compilador). O PlatformIO compila com `-Og -g`, grava o programa pelo depurador (`load`), reinicia o SoC parado no início dele e para no `main()`. O passo a passo para usuários de firmware está na [documentação da plataforma](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/depuracao/).
