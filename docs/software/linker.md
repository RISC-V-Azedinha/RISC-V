# Linker scripts

O *linker* junta os arquivos objeto num executável e decide o endereço de cada função e de cada variável. Num sistema embarcado, essa escolha é o que põe o código na memória certa: a ROM, a RAM ou a DDR2. Esta página descreve os quatro *linker scripts* do SoC (`sw/platform/linker/`), as seções que eles distribuem e como o `make sw-fpga` escolhe entre eles. O funcionamento das memórias está em [Hierarquia de memória](../soc/hierarquia.md).

| *Script* | Programa | Onde fica |
|---|---|---|
| `boot.ld` | *bootloader* (estágio 1) | código na Boot ROM (`0x0000_0000`), dados e pilha nos primeiros 2 KB da RAM |
| `link.ld` | aplicação inteira na RAM | RAM a partir de `0x8000_0800` (254 KB) |
| `link_ddr2.ld` | aplicação dividida | RAM a partir de `0x8000_0800` e DDR2 a partir de `0xC000_0000` (127 MB) |
| `boot2.ld` | estágio 2 do boot | último 1 MB da DDR2 (`0xC7F0_0000`) |

---

## Do código-fonte ao executável

1. **Pré-processamento:** expande macros e `#include` (`.c` → `.i`).
2. **Compilação:** traduz C para *assembly* (`.i` → `.s`).
3. **Montagem:** gera o código de máquina, ainda sem endereços finais (`.s` → `.o`).
4. **Ligação:** o *linker* junta os `.o`, resolve as referências entre eles, escolhe os endereços pelo *linker script* e gera o ELF.
5. **Imagem:** o `tools/mkimage.py` tira do ELF o arquivo que o *bootloader* carrega (`.bin` ou `.img`).

### Seções

O compilador separa o programa em **seções**, cada uma com um tipo de conteúdo:

| Seção | Conteúdo | No arquivo? | Permissão |
|---|---|---|---|
| `.text` | código | sim | leitura e execução |
| `.rodata` | constantes: *strings*, tabelas, pesos de uma rede | sim | leitura |
| `.data` | variáveis globais com valor inicial | sim | leitura e escrita |
| `.bss` | variáveis globais zeradas (sem valor inicial, ou `= 0`) | não: o `start.s` as zera | leitura e escrita |
| `.sdata`, `.sbss`, `.srodata` | as mesmas, para objetos pequenos (até `-msmall-data-limit` bytes) | como as de cima | como as de cima |

Os programas são compilados com `-ffunction-sections` e `-fdata-sections`, e cada função e cada variável ganha uma seção própria, com o nome dela: `.text.main`, `.rodata.tabela`, `.bss.contador`. Isso permite ao `--gc-sections` descartar o que não é usado (no *bootloader*) e ao `link_ddr2.ld` escolher a memória de cada objeto pelo nome.

O *script* agrupa as seções em **segmentos** (`PHDRS`): um de código e constantes, com permissão de leitura e execução, e um de dados, com leitura e escrita. Sem essa separação, o *linker* juntaria tudo num segmento RWX e avisaria. Os segmentos são o que o `mkimage.py` lê do ELF (`PT_LOAD`).

---

## `boot.ld`: o bootloader

```ld
MEMORY {
  rom (rx)  : ORIGIN = 0x00000000, LENGTH = 8K
  ram (rwx) : ORIGIN = 0x80000000, LENGTH = 256K
}
SECTIONS {
    .text : { *(.text*) *(.rodata*) } > rom :text
    .data : { *(.data*) *(.sdata*) } > ram :data
    .bss  : { __bss_start = .; *(.sbss*) *(.bss*) *(COMMON) __bss_end = .; } > ram :data
    __bss2_start = __bss_end;  __bss2_end = __bss_end;   /* sem a .bss da DDR2 */
    _stack_start = ORIGIN(ram) + 0x800;
}
```

- **Código e constantes na ROM.** O núcleo começa a executar em `0x0000_0000`, o valor de reset do PC neste SoC. O RISC-V deixa o endereço de reset a cargo de cada implementação, e aqui ele é o começo da Boot ROM.
- **Dados, `.bss` e pilha nos primeiros 2 KB da RAM** (`0x8000_0000` a `0x8000_0800`). A pilha começa em `0x8000_0800` e cresce para baixo. O `.bss` do *bootloader* (o bloco de 512 bytes do cartão, entre outros) fica no começo dessa faixa. Carregar um programa grande em `0x8000_0800` em diante nunca sobrescreve a pilha do *bootloader* enquanto ele ainda está rodando.
- **Sem `.data` copiada.** O `start.s` não copia dados da ROM para a RAM, então o *bootloader* não usa variáveis globais com valor inicial.
- **Compilado com `-Os -ffunction-sections -fdata-sections -Wl,--gc-sections`** (`BOOT_OPT` no `makefile`): as funções do BSP que ele não usa são descartadas, e ele ocupa 4,6 KB dos 8 KB.

---

## `link.ld`: a aplicação inteira na RAM

```ld
MEMORY {
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 256K - 2K
}
SECTIONS {
    .text   : { KEEP(*(.text.start)) *(.text*) *(.fast.text*) } > ram :text
    .rodata : { *(.rodata*) *(.srodata*) } > ram :text
    .data   : { *(.data*) *(.big.data*) *(.fast.data*) *(.sdata*) } > ram :data
    .bss    : { __bss_start = .; *(.sbss*) *(.bss*) *(COMMON) __bss_end = .; } > ram :data
    __bss2_start = __bss_end;  __bss2_end = __bss_end;
    _stack_start = ORIGIN(ram) + LENGTH(ram);            /* 0x80040000 */
}
```

- **Tudo na RAM, a partir de `0x8000_0800`.** É o endereço para onde o *bootloader* salta. Os 2 KB abaixo são dele.
- **`_start` primeiro.** O `start.s` fica na seção `.text.start`, e o `KEEP(*(.text.start))` a põe no começo, qualquer que seja a ordem dos arquivos na ligação.
- **A pilha** começa no topo da RAM, `0x8004_0000`, e cresce para baixo, em direção ao `.bss`.
- **As seções das macros de `mem_attrs.h`** (`.fast.text`, `.fast.data`, `.big.data` e as `.bss..*`) também vão para a RAM, então um programa com as macros liga sem mudança.
- **Roda nas duas placas.** O programa não toca a DDR2, e o `.bin` é o binário contíguo de sempre.

---

## Programa dividido entre a RAM e a DDR2

### A escolha do *script*: `MEM=auto`

O `make sw-fpga` tem três modos:

| `MEM=` | O que faz |
|---|---|
| `auto` (padrão) | liga com o `link.ld`. Se o *linker* reclamar que a região `ram` estourou, avisa e liga de novo com o `link_ddr2.ld` |
| `ram` | só o `link.ld`. Um programa grande demais para com `region 'ram' overflowed by N bytes` |
| `ddr2` | só o `link_ddr2.ld`, mesmo para um programa que caberia na RAM |

```text
$ make sw-fpga SW=meu_programa
>>> 🏗️  Compilando meu_programa para FPGA...
>>> ⚠️  meu_programa não cabe na RAM: dividido entre a RAM e a DDR2 (só roda na Nexys A7; MEM=ram força a RAM)
>>> ✅ Binário pronto: build/fpga/bin/meu_programa.bin
```

O GNU `ld` não transborda uma região para outra sozinho: um objeto que não cabe na RAM não vai para a DDR2 por conta própria. Por isso a escolha é feita no `makefile`, pelo programa inteiro, e a divisão dentro do `link_ddr2.ld` segue as regras abaixo. Um programa dividido só roda na Nexys A7. Na Nexys 4, o *bootloader* recusa os segmentos da DDR2 (`segmento invalido`).

### `link_ddr2.ld`

```ld
MEMORY {
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 256K - 2K
  ddr (rwx) : ORIGIN = 0xC0000000, LENGTH = 127M     /* o último 1 MB é do estágio 2 do boot */
}
SECTIONS {
    /* RAM */
    .fast_text : {
        KEEP(*(.text.start))
        *(.text.freertos_risc_v_*) *(.text.irq_* .text.hal_irq_* .text.freertos_*)
        *(.text.isr*) *(.fast.text*)
        *(.text.x* .text.v* .text.pv* .text.ux* .text.ul* .text.prv*)
    } > ram :fast_text
    .fast_data : {
        *(.sdata*) *(.srodata*) *(.fast.data*)
        *(.data.x* .data.px* .data.ux* .data.ul*)
    } > ram :fast_data
    .fast_bss (NOLOAD) : {
        __bss_start = .;
        *(.sbss*) *(.bss..fast*) *(.bss..dma*)
        *(.bss.x* .bss.px* .bss.ux* .bss.ul* .bss.uc*)
        __bss_end = .;
    } > ram
    _stack_start = ORIGIN(ram) + LENGTH(ram);

    /* DDR2 */
    .text   : { *(.text*) }                  > ddr :text
    .rodata : { *(.rodata*) }                > ddr :text
    .data   : { *(.data*) *(.big.data*) }    > ddr :data
    .bss (NOLOAD) : { __bss2_start = .; *(.bss*) *(COMMON) __bss2_end = .; } > ddr
    __ddr_livre_inicio = ALIGN(16);
    __ddr_livre_fim    = ORIGIN(ddr) + LENGTH(ddr);
}
```

O *linker* põe cada seção de entrada na **primeira** regra que a aceita, na ordem do *script*. As regras da RAM vêm antes. As da DDR2, com `*(.text*)` e `*(.bss*)`, pegam tudo o que sobrou.

| Na RAM | Por quê | Regra |
|---|---|---|
| `_start` | é a entrada; o *bootloader* salta para ela | `.text.start` |
| o tratador de *trap* do FreeRTOS e as rotinas de interrupção | latência fixa no atendimento | `.text.freertos_*`, `.text.irq_*`, `.text.hal_irq_*`, `.text.isr*` |
| as funções do núcleo do FreeRTOS | a troca de contexto e as filas não podem esperar a DDR2 | `.text.x*`, `.text.v*`, `.text.pv*`, `.text.ux*`, `.text.ul*`, `.text.prv*` |
| os dados do *kernel*, o `ucHeap` (pilhas e objetos das tarefas) e o `xISRStack` | idem | `.data.x*`..., `.bss.x*`, `.bss.px*`, `.bss.ux*`, `.bss.ul*`, `.bss.uc*` |
| os objetos de até 64 bytes | variáveis pequenas e muito usadas | `.sdata*`, `.sbss*`, `.srodata*` (`-msmall-data-limit=64`) |
| o que tem as macros `FAST_*` ou `DMA_BUFFER` | escolha de quem programa | `.fast.text*`, `.fast.data*`, `.bss..fast*`, `.bss..dma*` |
| a pilha do `main` | latência fixa | `_stack_start` no topo da RAM |

O resto vai para a DDR2: o código (`.text`), as constantes (`.rodata`), os dados com valor inicial (`.data`), as variáveis zeradas maiores que 64 bytes (`.bss`) e o que tem `BIG_DATA`.

O núcleo do FreeRTOS é reconhecido pela **convenção de nomes do *kernel***: as funções e variáveis dele começam com o tipo (`x` para `BaseType_t`, `v` para `void`, `pv` para ponteiro, `ux`, `ul`, `uc`) ou com `prv` (privadas). Uma função do programa com um desses prefixos (`vTarefa`, `xFila`) também vai para a RAM, o que não faz mal: só ocupa um pouco mais dela.

As duas seções `.bss` são `NOLOAD`: não ocupam espaço no arquivo e não vão na imagem. O `start.s` zera as duas.

### As macros de `mem_attrs.h`

| Macro | Atributo | Efeito no `link_ddr2.ld` |
|---|---|---|
| `FAST_CODE` | `section(".fast.text"), noinline` | função na RAM |
| `FAST_DATA` | `section(".bss..fast")` | variável zerada na RAM |
| `FAST_DATA_INIT` | `section(".fast.data")` | variável com valor inicial na RAM |
| `BIG_DATA` | `section(".bss..big")` | variável zerada na DDR2, mesmo pequena |
| `BIG_DATA_INIT` | `section(".big.data")` | variável com valor inicial na DDR2 |
| `DMA_BUFFER` | `section(".bss..dma"), aligned(16)` | *buffer* na RAM, alinhado a 16 bytes |

No `link.ld`, todas vão para a RAM, e as macros não mudam nada.

```c
#include "mem_attrs.h"

DMA_BUFFER static uint32_t pesos[2048];            /* o DMA leva à NPU */
FAST_DATA  static int32_t  historico[256];         /* percorrido num laço quente */
FAST_DATA_INIT static int  limiar = 42;            /* com valor inicial, na RAM */
BIG_DATA   static uint8_t  quadro[320 * 240];      /* grande: na DDR2 */

FAST_CODE void isr_sensor(void) { /* ... */ }      /* com prazo: na RAM */
```

**Os nomes das seções zeradas.** O GCC só trata uma seção com nome próprio como `.bss`, sem conteúdo no arquivo, se o nome começar com `.bss.`. Com outro nome, a variável vira dado de verdade: o *linker* avisa `section '.bss' type changed to PROGBITS`, e o binário passa a levar os zeros (no `bench_server`, eram 105 KB a mais para mandar pela UART). Por isso as macros usam `.bss..fast`, `.bss..big` e `.bss..dma`. O segundo ponto evita colisões com as seções do `-fdata-sections`, que se chamam `.bss.<nome da variável>`, porque um nome de variável não tem ponto.

As variáveis com valor inicial (`FAST_DATA_INIT`, `BIG_DATA_INIT`) precisam ir para seções de dados, porque os valores viajam na imagem.

### O que fica para o software

- **O FreeRTOS** usa o `heap_4`, com o `ucHeap` de 96 KB na RAM (`configTOTAL_HEAP_SIZE`). Tudo o que ele cria (pilhas, filas, semáforos) fica com latência fixa.
- **Não há `malloc`.** Os programas são ligados sem a libc, menos os que usam o armazenamento, que precisam de algumas funções dela e não usam `malloc`. Quem precisar de memória dinâmica na DDR2 tem a faixa de `__ddr_livre_inicio` a `__ddr_livre_fim`.
- **Copiar da DDR2 para a RAM** é explícito, com o DMA (`hal_dma_memcpy`).

---

## `boot2.ld`: o estágio 2 do boot

```ld
MEMORY {
  ddr (rwx) : ORIGIN = 0xC7F00000, LENGTH = 1M
}
SECTIONS {
    __boot2_inicio = ORIGIN(ddr);
    .text   : { KEEP(*(.text.start)) *(.text*) } > ddr :text
    .rodata : { *(.rodata*) *(.srodata*) }       > ddr :text
    .data   : { *(.data*) *(.sdata*) }           > ddr :data
    .bss    : { __bss_start = .; *(.sbss*) *(.bss*) *(COMMON) __bss_end = .; } > ddr :data
    _stack_start = ORIGIN(ddr) + LENGTH(ddr);
}
```

O estágio 2 roda inteiro no último 1 MB da DDR2, com o código, os dados, o `.bss` e a pilha. Assim, a RAM fica toda para o programa que ele carrega, e o `link_ddr2.ld` das aplicações (127 MB) não alcança essa faixa. O estágio 2 usa o símbolo `__boot2_inicio` para recusar segmentos que o sobrescreveriam. Ele é compilado com o FatFs, por `make boot2`, e ocupa ~23 KB ([Boot em dois estágios](boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao)).

---

## Símbolos usados pelo `start.s`

| Símbolo | `boot.ld` | `link.ld` | `link_ddr2.ld` | `boot2.ld` |
|---|---|---|---|---|
| `_stack_start` (topo da pilha) | `0x8000_0800` | `0x8004_0000` | `0x8004_0000` | `0xC800_0000` |
| `__bss_start`..`__bss_end` | `.bss` na RAM | `.bss` na RAM | `.fast_bss` na RAM | `.bss` na DDR2 |
| `__bss2_start`..`__bss2_end` | vazia | vazia | `.bss` na DDR2 | vazia |

```asm
_start:
    la sp, _stack_start          # pilha
    # zera __bss_start..__bss_end, depois __bss2_start..__bss2_end
    call main
```

Os dados com valor inicial não são copiados: o carregador grava cada segmento direto no endereço em que ele roda, na RAM ou na DDR2.

---

## Por que esses endereços

- **ROM em `0x0000_0000`:** é o valor de reset do PC neste SoC. O RISC-V deixa o endereço de reset para a implementação, e começar em zero é o mais simples.
- **RAM em `0x8000_0000`:** é a convenção dos SoCs RISC-V (Rocket, QEMU `virt`, SiFive), que põem a memória principal no começo da metade de cima do espaço de endereços. A metade de baixo fica para a ROM e os periféricos.
- **DDR2 em `0xC000_0000`:** era uma região livre do mapa, que divide o espaço em 16 regiões de 256 MB por `addr[31:28]`. Os 128 MB da DDR2 cabem nela.
- **Aplicação em `0x8000_0800`:** os 2 KB abaixo guardam a pilha e o `.bss` do *bootloader* enquanto ele grava o programa.
- **Estágio 2 em `0xC7F0_0000`:** o fim da DDR2, longe dos programas, que começam em `0xC000_0000`.

---

## Resumo

| Aspecto | `boot.ld` | `link.ld` | `link_ddr2.ld` | `boot2.ld` |
|---|---|---|---|---|
| Programa | *bootloader* | aplicação (padrão) | aplicação grande ou `MEM=ddr2` | estágio 2 |
| Código e constantes | ROM | RAM | RAM (crítico) e DDR2 (resto) | DDR2 |
| Dados e `.bss` | RAM (2 KB) | RAM | RAM (pequenos, *kernel*, macros) e DDR2 (resto) | DDR2 |
| Pilha | `0x8000_0800` | `0x8004_0000` | `0x8004_0000` | `0xC800_0000` |
| Arquivo gerado | `bootloader.hex` (síntese) | `.bin` contíguo e `.img` | `.bin` e `.img` segmentados | `boot2.bin` segmentado |
| Placas | as duas | as duas | Nexys A7 | Nexys A7 |
