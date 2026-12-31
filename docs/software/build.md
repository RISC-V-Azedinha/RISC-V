# Compilação e build

Os programas do SoC são escritos em C e Assembly e compilados no computador hospedeiro para o RV32IM (**compilação cruzada**). O `makefile` da raiz orquestra a compilação, os testes, a síntese e o envio dos programas à placa.

## Compilação cruzada

O processador alvo não executa no computador de desenvolvimento, então o código é gerado por um compilador que roda em x86-64 e produz instruções RISC-V:

```bash
riscv64-unknown-elf-gcc       # compilador, montador e linker
riscv64-unknown-elf-objcopy   # conversão do executável em binário ou HEX
```

Apesar do "64" no nome, o mesmo *toolchain* gera código de 32 bits quando recebe as *flags* de arquitetura:

```bash
-march=rv32im_zicsr -mabi=ilp32 -nostdlib -nostartfiles --specs=picolibc.specs
```

- `-march=rv32im_zicsr`: as instruções inteiras de 32 bits, as de multiplicação e divisão (extensão M) e as de CSR; o `makefile` detecta se o compilador instalado exige a extensão `_zicsr` explícita.
- `-mabi=ilp32`: inteiros, `long` e ponteiros de 32 bits, sem registradores de ponto flutuante.
- `-nostdlib -nostartfiles`: sem a biblioteca e o código de inicialização padrão; o SoC usa o próprio `start.s` e a sua HAL.
- `--specs=picolibc.specs`: os cabeçalhos da *picolibc*, uma libc pequena para sistemas embarcados.

!!! note "Multiplicação em hardware ou em software"
    Os núcleos pipeline e multiciclo implementam a extensão M, e por padrão o GCC emite `mul`, `div` e `rem` diretamente. A variável `ISA` troca o conjunto de instruções de todo o software da FPGA:

    ```bash
    make upload SW=bench_server              # padrão: ISA=rv32im
    make upload SW=bench_server ISA=rv32i    # só RV32I: multiplicação e divisão por software
    ```

    Com `ISA=rv32i`, o GCC substitui cada multiplicação e divisão por uma chamada a rotinas de software (`__mulsi3`, `__divsi3`), que somam e deslocam bit a bit; é a configuração das medições do artigo do TCC, em que uma MAC custava dezenas de ciclos na CPU (veja [Aritmética em software](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/aritmetica/)).

### Etapas

```mermaid
flowchart LR
  A["C / Assembly"] --> B["pré-processamento"]
  B --> C["compilação (GCC)"]
  C --> D["montagem (.o)"]
  D --> E["ligação (linker script)"]
  E --> F["executável (.elf)"]
  F --> G["objcopy: .bin e .hex"]
```

1. **Pré-processamento:** expande macros (`#define`) e inclui os cabeçalhos (`#include`).
2. **Compilação:** traduz o C para Assembly RISC-V, com as otimizações pedidas.
3. **Montagem:** converte o Assembly em código de máquina, em arquivos objeto (`.o`).
4. **Ligação:** combina os objetos, resolve os símbolos e posiciona cada seção (`.text`, `.rodata`, `.data`, `.bss`) no endereço definido pelo [linker script](linker.md).
5. **Conversão:** o `.elf` traz cabeçalhos, símbolos e informações de depuração; o `objcopy` extrai só os bytes do programa, em binário puro (`.bin`, enviado pela UART) ou em texto hexadecimal (`.hex`, usado para inicializar memórias na simulação e na síntese).

## O `makefile`

O `makefile` é um único arquivo na raiz do repositório, com quatro grupos de alvos.

### Programas da FPGA

| Alvo | O que faz |
|---|---|
| `make boot-fpga` | Compila o bootloader (`sw/platform/bootloader/boot.c`) com `boot.ld` e gera `build/fpga/boot/bootloader.hex`, embutido na Boot ROM durante a síntese |
| `make sw-fpga SW=<programa>` | Compila um programa de `sw/apps/`, `tests/`, `server/` ou `rtos/` com `link.ld` (ou, se o programa não couber na RAM, com o `link_ddr2.ld`, que o divide com a DDR2; `MEM=ram` e `MEM=ddr2` forçam um dos dois) e gera `build/fpga/bin/<programa>.{elf,bin,hex}`; os de `rtos/` são ligados ao [FreeRTOS](freertos.md). O `.bin` sai do `tools/mkimage.py`: o binário de sempre ou, com segmentos na DDR2, a [imagem segmentada](boot.md#imagem-segmentada-programas-com-partes-na-ddr2). O `.img` é sempre a imagem segmentada, para o `/boot/app.img` do cartão |
| `make upload SW=<programa>` | Compila e envia o programa pela UART com o `tools/upload.py`; `SAVE=1` também o grava no cartão microSD |
| `make sd-erase` | Apaga o programa gravado no cartão |
| `make upload SW=sd_formatar` | Prepara o cartão para o [armazenamento](armazenamento.md) (FAT e LittleFS) |
| `make boot2`, `make boot2-sd` | Compila o [estágio 2 do boot](boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao) (`build/fpga/boot/boot2.bin`) e o grava no cartão |
| `make list-apps` | Lista os programas disponíveis |

Cada programa é ligado com o código de inicialização (`sw/platform/startup/start.s`) e com todos os arquivos da BSP (`sw/platform/bsp/`), que reúne o mapa de memória, a HAL de cada periférico e o despacho de interrupções. As otimizações diferem:

- **Bootloader:** `-Os` e remoção das funções não usadas (`--gc-sections`), porque a Boot ROM tem só 8 KB.
- **Armazenamento:** um programa que inclui `fs.h`, `fs_exemplo.h`, `kv.h`, `relogio.h`, `ff.h` ou `lfs.h` também é ligado à FatFs, ao LittleFS e a `sw/platform/fs/`, com a libc (picolibc) e a libgcc só para o que as bibliotecas usam ([Armazenamento](armazenamento.md)).
- **Programas:** `-O2`, com `-fno-tree-loop-distribute-patterns`, que impede o GCC de trocar laços por chamadas a `memset`/`memcpy`, inexistentes sem a libc. Também `-ffunction-sections`, `-fdata-sections` e `-msmall-data-limit=64`: uma seção por função e por variável, e as variáveis de até 64 bytes em `.sdata`/`.sbss`. É por essas seções que o `link_ddr2.ld` separa o que fica na RAM ([Linker scripts](linker.md#programa-dividido-entre-a-ram-e-a-ddr2)).

### Simulação

| Alvo | O que faz |
|---|---|
| `make test-unit-<bloco>` | Simula um bloco isolado |
| `make test-int-<bloco>` | Simula vários blocos do núcleo juntos |
| `make test-e2e-<topo>` | Compila um programa e simula o processador ou o SoC executando-o |
| `make test-compliance` | Roda a suíte oficial de conformidade (`EXT=I` ou `EXT=M`) |
| `make test-rtos [RTOS_APP=rtos_hal]` | Simula o SoC rodando o `rtos_teste` (ou outro programa de `rtos/`) com o [FreeRTOS](freertos.md#simulacao) |
| `make test-sw-soc SW=npu_desc_test` | Simula o SoC (bootloader, envio pela UART e o programa) rodando um programa autoverificável de `sw/` sem FreeRTOS; passa quando ele imprime `TESTE PASS` |
| `make test-rtos-all` | Os dois programas do FreeRTOS em sequência (cerca de 30 minutos; não roda na CI) |
| `make list-tests` | Lista os testes |

O núcleo simulado é escolhido por `CORE_ARCH` (`multi_cycle`, o padrão, ou `single_cycle`). As regras montam a lista de fontes VHDL a partir dos pacotes da ISA do núcleo, do RTL do núcleo, dos periféricos, do SoC e da NPU, e chamam o *makefile* do Cocotb com o GHDL em VHDL-2008. A descrição dos testes está em [Verificação](../desenvolvimento/verificacao.md).

### Síntese

| Alvo | O que faz |
|---|---|
| `make fpga-build BOARD=<placa>` | Compila o bootloader e roda o `fpga/scripts/build.tcl`: síntese, implementação, *bitstream* e imagem da flash |
| `make fpga-prog BOARD=<placa>` | Programa a FPGA pelo JTAG (`program.tcl`) |
| `make fpga-flash BOARD=<placa>` | Grava a imagem na flash de configuração (`flash.tcl`) |

`BOARD` aceita `nexys_a7` (padrão) e `nexys4`. O Vivado roda em modo *batch*, sem interface gráfica, e os registros ficam em `build/fpga/<placa>/logs/`. O fluxo está detalhado em [Síntese em FPGA](../desenvolvimento/sintese.md).

### Variáveis

| Variável | Padrão | Uso |
|---|---|---|
| `CORE_ARCH` | `multi_cycle` | Núcleo simulado |
| `APP` | `hello` | Programa dos testes *end-to-end* do processador |
| `SW` | — | Programa compilado e enviado à FPGA |
| `COM` | `/dev/ttyUSB0` | Porta serial da placa |
| `SAVE` | — | `1` grava o programa no cartão microSD |
| `BOARD` | `nexys_a7` | Placa da síntese e da programação |
| `MEM` | `ram` | Onde fica o programa: `ram` (tudo na RAM, nas duas placas) ou `ddr2` (dividido entre a RAM e a DDR2, só na Nexys A7) |
| `DDR2` | `0` | `1` simula o SoC com a DDR2 (`test-sw-soc`, `test-rtos`) |
| `VIVADO_BIN`, `PYTHON_BIN` | `vivado`, `python3` | Executáveis usados |

`make clean` remove o diretório `build/` e os arquivos temporários da simulação.
