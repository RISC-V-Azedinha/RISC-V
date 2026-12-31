# Hierarquia de memória

Esta página descreve como a memória do SoC funciona na versão 2.5: as memórias e seus caminhos, a *cache* da DDR2, como o *linker* distribui um programa entre elas e como o boot o carrega. Os motivos de cada decisão, com as alternativas descartadas, a verificação e os custos, estão em [Hierarquia de memória e armazenamento](hierarquia-memoria.md).

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.5](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC na versão 2.5. A CPU chega à Boot ROM, à RAM e à DDR2 por caminhos diretos do roteador. O DMA chega à RAM e à DDR2 pelo <em>crossbar</em>. A RAM tem um árbitro por banco entre os dados da CPU e o DMA. A <em>cache</em> de 8 KB fica dentro do controlador DDR2, com uma porta para a CPU e outra para o DMA.</figcaption>
</figure>

## Visão geral

O SoC tem três memórias, cada uma numa região do mapa (`addr[31:28]`):

| Memória | Região | Tamanho | Tecnologia | Latência (acesso da CPU) | Placas |
|---|---|---|---|---|---|
| Boot ROM | `0x0000_0000` | 8 KB | BRAM, iniciada na síntese | 1 ciclo | as duas |
| RAM | `0x8000_0000` | 256 KB | BRAM, 4 bancos | 1 ciclo, fixa | as duas |
| DDR2 | `0xC000_0000` | 128 MB | DRAM externa, com *cache* de 8 KB | 1 ciclo no acerto, ~40 na falta | só a Nexys A7 |

É a organização dos microcontroladores que rodam FreeRTOS com memória externa, como o STM32H7 e o ESP32. A memória interna tem latência fixa e guarda o que é crítico: interrupções, o núcleo do sistema operacional e os *buffers* do DMA. A memória externa é grande, tem *cache* e guarda o resto.

A RAM **não é uma cópia** da DDR2. São duas memórias com endereços diferentes, e cada variável mora numa delas. A única cópia automática é a da *cache*, dentro do controlador DDR2, e ela é invisível para o software.

A DDR2 depende da placa. O `soc_top` tem o *generic* `G_DDR2`, que o `build.tcl` liga na Nexys A7 e desliga na Nexys 4, que não tem DDR2. O software descobre se ela existe pelo bit `DDR2` do registrador `FEATURES` do [`sysid`](identificacao.md) e sabe se a calibração terminou pelo bit 0 do `STATUS`. A constante `SOC_HAS_DDR2` do `soc_config.h` também diz se a DDR2 pode existir no SoC. Sem DDR2, a região `0xC` responde com erro de decodificação.

## O caminho de cada acesso

Cada acesso tem um destino só, decidido por `addr[31:28]`:

| Quem acessa | `0x0` Boot ROM | `0x8` RAM | `0xC` DDR2 | Demais regiões |
|---|---|---|---|---|
| Busca da CPU | porta A da ROM | porta A da RAM (todos os bancos) | porta de busca da *cache* | erro: *instruction access fault* |
| Dados da CPU | porta B da ROM | porta B do banco, pelo árbitro | porta da CPU na *cache* | *crossbar* AXI4-Lite |
| DMA | — (erro) | *crossbar* → porta B do banco, pelo árbitro | *crossbar* → porta do DMA na *cache* | *crossbar* AXI4-Lite |

O roteador da CPU (`cpu_mem_router.vhd`) separa os acessos:

- **Busca de instruções:** vai direto à porta A da ROM, à porta A da RAM ou à porta de busca da *cache* da DDR2. Uma busca fora de uma região executável (atributo `exec` do `soc_config.yml`: ROM, RAM e DDR2) termina na hora com erro. No núcleo *pipeline*, a busca faz um pedido por ciclo, e a resposta vem no ciclo seguinte.
- **Dados:** a ROM, a RAM e a DDR2 são acessadas direto, sem passar pelo barramento, com a latência de uma memória local (como uma TCM). O resto vira uma transação AXI4-Lite no gerenciador da CPU, um acesso por vez. Um erro do barramento vira *load* ou *store access fault*.
- **Depurador:** acessa a memória pela porta de dados, por um multiplexador antes do roteador, e alcança as três memórias como a CPU.

O DMA é o segundo gerenciador do *crossbar*. Ele chega à RAM pela porta AXI dela e à DDR2 pela porta do DMA na *cache*. O *crossbar* (`axil_crossbar.vhd`) faz rodízio entre os gerenciadores em cada subordinado: ninguém tem prioridade fixa. A Boot ROM não está no *crossbar*, porque o DMA nunca precisa dela.

## Boot ROM

A Boot ROM (`boot_rom.vhd`) tem 8 KB e é iniciada na síntese com o `bootloader.hex`. A porta A atende a busca de instruções, e a porta B atende os *loads* do *bootloader* (mensagens e tabelas). As duas portas são só da CPU. Uma escrita na ROM termina sem efeito.

O *bootloader* tem 4,6 KB. A ROM passou de 4 para 8 KB, com mais um BRAM36, quando o *bootloader* ganhou o carregador de imagens segmentadas.

## RAM em bancos

A RAM (`banked_ram.vhd`) tem 256 KB em BRAM, em 4 bancos **entrelaçados por palavra**. O banco é `addr[3:2]`, e a linha dentro dele é `addr[17:4]`, então palavras seguidas ficam em bancos seguidos. Cada banco é uma BRAM de duas portas:

- **Porta A (busca de instruções):** nunca espera ninguém. Todos os bancos leem a mesma linha, e a resposta sai do banco da palavra pedida. Com o núcleo *pipeline*, ela aceita um pedido por ciclo.
- **Porta B (dados):** um árbitro por banco escolhe, a cada ciclo, entre três clientes:
    - os dados da CPU (porta D);
    - a leitura do *crossbar* (canais AR/R);
    - a escrita do *crossbar* (canais AW/W/B).

O árbitro faz rodízio na ordem D → leitura AXI → escrita AXI, a partir do último atendido naquele banco. Clientes que pedem bancos diferentes são atendidos no mesmo ciclo, e cada um espera no máximo 2 ciclos quando pedem o mesmo banco. Na prática, a CPU e uma cópia do DMA para a RAM quase não se atrapalham: no `ram_concorrencia_test`, a CPU fica só 2% mais lenta com o DMA copiando ao mesmo tempo.

**Latência da porta D:**

| Acesso | Resposta |
|---|---|
| Escrita | no mesmo ciclo em que o banco atende |
| Leitura | no ciclo seguinte ao atendimento |
| Leitura sequencial (A, depois A+4) | na hora: no ciclo da resposta de A, o banco seguinte já lê A+4 (pré-busca), se estiver livre |

A pré-busca tem prioridade mais baixa que os três clientes e fica fora do rodízio. Com ela, leituras sequenciais da CPU custam um ciclo cada.

As escritas têm uma máscara de 4 bits, um por byte, para os `sb` e `sh` ([Memória e DMA](memoria-dma.md#portas-e-escrita-por-byte)).

## DDR2 e a cache do controlador

A DDR2 de 128 MB da Nexys A7 é controlada pelo MIG da Xilinx. A memória roda a 325 MHz, e o lado do usuário a 81,25 MHz, com uma interface AXI4 de 128 bits. Um conversor de relógio AXI, com FIFOs assíncronas, liga o MIG aos 100 MHz do SoC. A DDR2 ocupa `0xC000_0000` a `0xC7FF_FFFF`, e o controlador recebe só `addr[26:0]`. Os outros 128 MB da região respondem com erro.

Entre o SoC e o MIG fica a *cache* (`ddr2_cache.vhd`), **dentro do controlador**. Quem acessa a DDR2 sempre passa por ela.

### Organização

| Parâmetro | Valor |
|---|---|
| Tamanho | 8 KB de dados (4 BRAM36), mais as *tags* e os bits de validade e sujeira |
| Associatividade | mapeamento direto |
| Linhas | 256, de 32 bytes (8 palavras, duas batidas de 128 bits do MIG) |
| Escrita | *write-back*: a linha suja só volta para a DDR2 quando é substituída |
| Endereço (27 bits) | *tag* `[26:13]`, linha `[12:5]`, batida `[4]`, palavra `[3:2]`, byte `[1:0]` |

### As três portas

- **Dados da CPU** (direto do roteador, protocolo `vld/rdy` do `bus_pkg`):
    - um acerto, leitura ou escrita, responde no ciclo seguinte, com a mesma latência da RAM;
    - numa falta, a linha antiga volta para a DDR2 se estiver suja (uma rajada de 2 batidas), a nova vem numa rajada de 2 batidas, e o pedido, que continua na porta, acerta. A falta custa cerca de 40 ciclos (39 na simulação).
- **Busca de instruções** (direto do roteador, só leitura): usa a mesma máquina de falta dos dados da CPU, com prioridade menor que eles. Um acerto responde no ciclo seguinte, um pedido por ciclo. Uma busca não atendida (por falta, ou porque os dados da CPU usaram a BRAM naquele ciclo) fica sem resposta, e o núcleo *pipeline* a refaz. O multiciclo segura o pedido até a resposta.
- **DMA** (subordinado AXI4-Lite no *crossbar*), que **não aloca linhas**. Assim, uma cópia grande não expulsa o que a CPU está usando:
    - leitura que acerta: sai da *cache*;
    - leitura que falta: a linha vem para um ***buffer* de linha** numa rajada, e as leituras seguintes da mesma linha saem dele;
    - escrita que acerta: vai para a *cache*, e a linha fica suja;
    - escrita que falta: vai direto para a DDR2, uma batida com máscara de bytes.

Cada porta tem a sua máquina de falta. Uma falta numa porta não para os acertos da outra (*hit-under-miss*): a CPU continua acertando enquanto o DMA espera a DDR2, e vice-versa. Os canais AR e AW/W do AXI4 até o MIG são divididos em rodízio entre as duas máquinas, com o ID 0 para a CPU e o ID 1 para o DMA, e as respostas voltam pelo ID.

As rajadas AXI4 existem só entre a *cache* e o MIG, onde fazem diferença: ler uma palavra avulsa da DDR2 custa quase o mesmo que ler uma linha inteira. O *crossbar* continua AXI4-Lite, com acessos de uma palavra e várias transações pendentes ([Hierarquia de memória e armazenamento: por que o crossbar continua AXI4-Lite](hierarquia-memoria.md#por-que-o-crossbar-continua-axi4-lite)).

### Coerência

As portas da CPU e do DMA passam pela mesma *cache*, e o software não precisa limpar nem invalidar nada. O controlador garante a ordem:

- o DMA só escreve direto na DDR2 com a máquina da CPU parada, e a CPU só começa uma falta com o DMA fora de uma escrita. O preenchimento de uma linha nunca lê a DDR2 antes de uma escrita do DMA que veio antes;
- enquanto uma linha antiga volta para a DDR2, o DMA não escreve nela; durante o preenchimento, a linha fica inválida, e uma escrita do DMA espera;
- o *buffer* de linha do DMA é descartado quando alguém escreve na linha dele;
- as duas portas nunca usam o mesmo endereço da BRAM no mesmo ciclo: a CPU espera um ciclo.

A única regra para o software vale para qualquer RISC-V: **código escrito na memória como dado precisa de um `fence.i` antes de rodar.** Os carregadores (o *bootloader* e o estágio 2) já fazem isso antes de saltar.

### Reset e calibração

O MIG só é reiniciado quando o MMCM da placa perde o *lock*, isto é, quando a placa liga ou o FPGA é programado. Um reset da CPU (botão, `upload.py` ou depurador) não apaga a DDR2: o conteúdo sobrevive, como numa placa com memória externa de verdade. O teste de queda do LittleFS usa isso: o disco na DDR2 continua lá depois de cada reset.

Depois de ligar, o MIG leva alguns milissegundos para calibrar. O *bootloader* espera o bit 0 do `STATUS` do `sysid` antes de gravar um segmento na DDR2.

## Como um programa é distribuído entre as memórias

### Os três modos do `make sw-fpga`

| `MEM=` | *Linker script* | Quando usar |
|---|---|---|
| `auto` (padrão) | `link.ld`; se o programa não couber na RAM, `link_ddr2.ld`, com um aviso | sempre, a menos que haja um motivo para forçar |
| `ram` | `link.ld` | para garantir que o programa roda nas duas placas; um programa grande demais dá erro |
| `ddr2` | `link_ddr2.ld` | para testar a divisão com um programa pequeno, ou para liberar a RAM |

No modo `auto`, o `makefile` liga o programa com o `link.ld`. Se o *linker* reclamar que a região `ram` estourou (`region 'ram' overflowed`), ele imprime

```text
>>> ⚠️  <programa> não cabe na RAM: dividido entre a RAM e a DDR2 (só roda na Nexys A7; MEM=ram força a RAM)
```

e liga de novo com o `link_ddr2.ld`. Qualquer outro erro aparece como sempre, e a compilação para.

Um programa dividido só roda na Nexys A7. Na Nexys 4, o *bootloader* recusa os segmentos da DDR2 com `segmento invalido` e volta a esperar um programa, em vez de travar.

### O que vai para cada memória

Com o `link.ld`, tudo vai para a RAM. Com o `link_ddr2.ld`, a divisão é automática, e o programa não muda:

| Na RAM (latência fixa) | Na DDR2 (grande, com *cache*) |
|---|---|
| `_start`, os tratadores de *trap* e as rotinas de interrupção (`.text.freertos_*`, `.text.irq_*`, `.text.hal_irq_*`, `.text.isr*`) | o resto do código (`.text`) |
| o núcleo do FreeRTOS: funções com os nomes do *kernel* (`x*`, `v*`, `pv*`, `ux*`, `ul*`, `prv*`) | as constantes (`.rodata`), como os pesos de uma rede ou as tabelas de texto |
| os dados do *kernel* (`.data.x*`, `.bss.x*`, `.bss.uc*`...), o que inclui o `ucHeap` (96 KB, onde ficam as pilhas das tarefas e os objetos do FreeRTOS) e a pilha das interrupções (`xISRStack`) | os dados inicializados (`.data`) e as variáveis não inicializadas (`.bss`) maiores que 64 bytes |
| os dados pequenos, até 64 bytes (`.sdata`, `.sbss`, `.srodata`) | |
| a pilha do `main`, no topo da RAM (`_stack_start`) | |
| o que tiver `FAST_CODE`, `FAST_DATA`, `FAST_DATA_INIT` ou `DMA_BUFFER` | o que tiver `BIG_DATA` ou `BIG_DATA_INIT` |

**Como o *linker* reconhece cada coisa.** O `makefile` compila os programas com `-ffunction-sections` e `-fdata-sections`. Assim, cada função e cada variável ganha uma seção própria, com o nome dela: `.text.xTaskCreate`, `.bss.ucHeap`, `.bss.buffer_weights`. O `link_ddr2.ld` escolhe pelo começo do nome. É por isso que o núcleo do FreeRTOS é reconhecido pela convenção de nomes do *kernel*. Uma função do programa com um desses prefixos (`vTarefa`, `xFila`) também vai para a RAM, o que não faz mal.

**Os dados pequenos** são separados pelo próprio GCC. Com `-msmall-data-limit=64`, toda variável de até 64 bytes vai para `.sdata`/`.sbss`, e o `link_ddr2.ld` põe essas seções na RAM. Contadores, *flags* e estruturas pequenas ficam com latência fixa sem que ninguém precise pensar nisso.

O FreeRTOS não sabe que existem duas memórias. Ele pede memória ao `pvPortMalloc`, que usa o `ucHeap` na RAM, e por isso tudo o que ele cria (pilhas, filas, semáforos) fica com latência fixa. Os programas são ligados sem `malloc`. O que sobra da DDR2 fica marcado pelos símbolos `__ddr_livre_inicio` e `__ddr_livre_fim`, para um alocador próprio, se for preciso.

### As macros de `mem_attrs.h`

As macros só servem para mudar a escolha do *linker* caso a caso. Com o `link.ld`, elas não mudam nada, e o mesmo código liga dos dois jeitos.

| Macro | Efeito no `link_ddr2.ld` | Seção |
|---|---|---|
| `FAST_CODE` | função na RAM (um laço quente, uma rotina de interrupção) | `.fast.text` |
| `FAST_DATA` | variável zerada na RAM | `.bss..fast` |
| `FAST_DATA_INIT` | variável com valor inicial na RAM | `.fast.data` |
| `BIG_DATA` | variável zerada na DDR2, mesmo pequena | `.bss..big` |
| `BIG_DATA_INIT` | variável com valor inicial na DDR2 | `.big.data` |
| `DMA_BUFFER` | *buffer* na RAM, alinhado a 16 bytes, para o DMA e a NPU | `.bss..dma` |

```c
#include "mem_attrs.h"

DMA_BUFFER static uint32_t entradas[2048];   /* o DMA leva à NPU: na RAM */
FAST_DATA  static int32_t  acumulado[64];    /* lido no laço quente: na RAM */
BIG_DATA   static uint8_t  quadro[320 * 240];/* grande e pouco usado: na DDR2 */

FAST_CODE void filtro(void) { /* ... */ }     /* laço quente: na RAM */
```

**Por que `.bss..fast`, com dois pontos.** O GCC só trata uma seção com nome próprio como `.bss` (sem conteúdo no arquivo) se o nome começar com `.bss.`. Com outro nome, como `.fast.bss`, a variável vira dado de verdade: o *linker* avisa `section '.bss' type changed to PROGBITS`, e o binário passa a levar os zeros. No `bench_server`, eram 105 KB a mais para enviar pela UART. O segundo ponto evita colidir com as seções do `-fdata-sections`, que são `.bss.<nome da variável>`, e um nome de variável não tem ponto.

### Inicialização: as duas `.bss` e a pilha

O `start.s` faz o mesmo nos dois *linker scripts*:

1. põe a pilha no topo da RAM (`_stack_start`, `0x8004_0000`);
2. zera a `.bss` da RAM (`__bss_start` a `__bss_end`);
3. zera a `.bss` da DDR2 (`__bss2_start` a `__bss2_end`), que no `link.ld` é vazia;
4. chama o `main`.

Os dados inicializados não são copiados: o carregador grava cada segmento direto no endereço em que ele roda.

### O mapa da DDR2

| Faixa | Uso |
|---|---|
| `0xC000_0000` – `0xC7EF_FFFF` (127 MB) | programas ligados com o `link_ddr2.ld` (código, constantes, dados) e, depois deles, a área livre (`__ddr_livre_inicio`) |
| `0xC7F0_0000` – `0xC7FF_FFFF` (1 MB) | o estágio 2 do boot (`boot2.ld`): código, dados e pilha. O programa que ele carrega não pode escrever aqui antes de começar a rodar |

Os exemplos de armazenamento com `-DDISCO_RAM` usam 14 MB a partir de `0xC400_0000` como disco, e o `lfs_queda_test` usa a faixa a partir de `0xC600_0000`.

## Como um programa chega às memórias

O `make sw-fpga` gera três arquivos com o `tools/mkimage.py`, a partir dos segmentos do ELF (`PT_LOAD`):

| Arquivo | Conteúdo | Uso |
|---|---|---|
| `<programa>.bin` | programa só na RAM: o binário contíguo de `0x8000_0800`. Programa dividido: a **imagem segmentada** | `make upload`, GUI-TCC, cartão (blocos fixos) |
| `<programa>.img` | sempre a imagem segmentada | `/boot/app.img` na FAT do cartão |
| `<programa>.elf` | o ELF, com os símbolos | depurador, `nm`, `objdump` |

A imagem segmentada começa com a palavra `"RVIM"`, a entrada e o número de segmentos. Cada segmento traz o endereço, o tamanho, uma soma e os dados ([formato](../software/boot.md#imagem-segmentada-programas-com-partes-na-ddr2)). Um binário contíguo de um programa dividido teria 1 GB de zeros entre `0x8000_0800` e `0xC000_0000`.

O carregador grava cada segmento direto no endereço dele e confere a soma. Na RAM, ele só aceita endereços a partir de `0x8000_0800`; na DDR2, só se ela existir e estiver calibrada. Depois, ele executa `fence.i` e salta para a entrada. Os segmentos podem vir de três lugares:

1. **pela UART**, para a Boot ROM (`make upload`);
2. **dos blocos fixos do cartão**, pela Boot ROM;
3. **de `/boot/app.img` na FAT do cartão**, pelo estágio 2 ([Boot em dois estágios](../software/boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao)).

Copiar dados da DDR2 para a RAM durante a execução é explícito: o programa pede ao DMA (`hal_dma_memcpy`), que lê da DDR2 pela *cache* (pelo *buffer* de linha) e escreve na RAM, as duas coisas pelo *crossbar*.

## Desempenho medido

Na Nexys A7, com o núcleo *pipeline* a 100 MHz:

| Medida | Resultado |
|---|---|
| Laço de 3 instruções, 1.000 voltas, rodando da RAM e da DDR2 (`ddr2_test`) | 4.011 e 4.012 ciclos |
| Acerto na *cache*, leitura ou escrita da CPU | resposta no ciclo seguinte, como na RAM |
| Falta na *cache* (linha limpa), na simulação | 39 ciclos |
| DMA lendo da DDR2 e escrevendo na RAM, 4.096 palavras | 42.432 ciclos (~10 ciclos por palavra) |
| CPU com o DMA copiando para a RAM ao mesmo tempo (`ram_concorrencia_test`) | 2% mais lenta |
| `cpi_bench`, programa só na RAM / dividido com `MEM=ddr2` | CPI 1,33 / 1,43 |

**A CNN do MNIST com e sem as macros.** O `bench_v2` (experimento E5, a CNN inteira: convolução 28×28/3×3/2 e densa 676→12 encadeadas na NPU) foi rodado com o mesmo `bench_server` ligado de três jeitos. Na terceira coluna, os *buffers* que o DMA leva à NPU estão marcados com `DMA_BUFFER` e os da referência na CPU com `FAST_DATA`. Na segunda, compilado com `-DBENCH_SEM_FAST`, o *linker* decide sozinho, e esses *buffers*, grandes, vão para a DDR2:

| Configuração da NPU no E5 | Só na RAM | `MEM=ddr2`, sem as macros | `MEM=ddr2`, com as macros |
|---|---:|---:|---:|
| base | 5.630 | 9.111 | 5.634 |
| com fusão das camadas | 1.751 | 2.383 | 1.753 |
| melhor configuração (fusão, *bias* residente, descritores) | **1.293** | 2.424 (a melhor sem as macros: 2.009, sem descritores) | **1.297** |
| divergências da NPU contra a CPU (E1 e E5) | 0 | 0 | 0 |

Sem as macros, a CNN fica 55% mais lenta: o DMA lê as entradas e os pesos da DDR2 pelo *buffer* de linha, numa rajada a cada 8 palavras, e escreve as saídas direto na DDR2. Com as duas macros, o programa dividido fica a 4 ciclos (0,3%) do programa inteiro na RAM, e o código, que continua na DDR2, não pesa nada, porque cabe na *cache*.

## Orientações

- **Comece sem macros.** Um programa que cabe na RAM fica todo nela. Um que não cabe é dividido sozinho, e o que é crítico para o sistema (interrupções, FreeRTOS, dados pequenos) já fica na RAM.
- **Marque com `DMA_BUFFER` o que o DMA e a NPU leem ou escrevem.** É a diferença mais visível nas medidas: a NPU recebe os dados com latência fixa.
- **Use `FAST_DATA` para vetores grandes que a CPU percorre num laço quente**, e `FAST_CODE` para rotinas com prazo, como interrupções escritas fora da HAL.
- **Use `BIG_DATA` para liberar a RAM:** quadros de vídeo, tabelas grandes, arquivos lidos do cartão.
- **O código pode ficar na DDR2.** Um laço que cabe na *cache* roda tão rápido quanto da RAM. O que custa é a primeira passada, de ~40 ciclos por linha de 8 instruções.
- **`MEM=ram` garante que o programa roda nas duas placas;** sem ele, um programa grande demais só roda na Nexys A7.
- **Para ver onde cada coisa ficou**, use `riscv64-unknown-elf-nm -S build/fpga/bin/<programa>.elf` (endereços `8...` na RAM, `c...` na DDR2) ou `python3 tools/mkimage.py <programa>.elf /dev/null` (os segmentos).
