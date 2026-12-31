# Projeto: hierarquia de memória e armazenamento

!!! info "Planejamento"
    Esta página é o plano das próximas mudanças na memória do SoC, ainda não implementadas. Cada etapa tem uma issue: a RAM em bancos ([#107](https://github.com/RISC-V-Azedinha/RISC-V/issues/107)) e a DDR2 com *caches* ([#106](https://github.com/RISC-V-Azedinha/RISC-V/issues/106)). Os pontos ainda em aberto estão no fim da página.

## Objetivos

1. **A CPU não esperar os outros gerenciadores.** Hoje os dados da CPU e o DMA dividem a porta B da RAM. Enquanto o DMA copia, os *loads* e *stores* esperam.
2. **Rodar aplicações maiores com o FreeRTOS.** Toda a memória do SoC é BRAM (256 KB de RAM), já com 79,6% de ocupação ([Resultados da síntese](../desenvolvimento/resultados-sintese.md)). A Nexys A7 tem 128 MB de DDR2 sem uso.
3. **Usar o cartão microSD como a *flash* de um microcontrolador:** carregar o programa sem depender do computador, ter um sistema de arquivos e guardar dados entre reinícios.

Fica fora do escopo rodar o Linux. Por isso não há MMU, modos supervisor e usuário nem tabelas de página. O núcleo continua só no modo de máquina, como hoje.

## Arquitetura planejada

<figure class="ax-figura" markdown>
  ![Arquitetura planejada do SoC](../assets/figuras/soc_v3.svg){ width="100%" }
  <figcaption>O SoC planejado. O que ainda não existe está tracejado: os bancos da RAM, com os árbitros na porta B, as <em>caches</em> L1 dentro do roteador da CPU, a porta da DDR2 no <em>crossbar</em>, o árbitro AXI4, o controlador DDR2 e a DDR2.</figcaption>
</figure>

O SoC continua com dois gerenciadores, a CPU e o DMA. A NPU segue como subordinada, alimentada pelo DMA. As mudanças:

- **RAM em BRAM, em 4 bancos.** As ligações continuam as de hoje: a busca da CPU pela porta A, os dados da CPU direto pelo roteador, e o DMA pelo *crossbar* AXI4-Lite. A diferença está na porta B: os dados da CPU e os canais de leitura e de escrita do AXI deixam de passar por um multiplexador único. Um árbitro em cada banco atende os três, e eles só se esperam quando pedem o mesmo banco no mesmo ciclo.
- **DDR2 como segunda região do mapa**, em `0xC000_0000`:
    - a CPU a acessa por *caches* L1, uma de instruções e uma de dados, dentro do roteador dela;
    - o DMA a acessa por uma porta nova do *crossbar*;
    - um árbitro AXI4 junta as três origens na frente do controlador.
- **RAM menor.** Com a DDR2, a RAM em BRAM cai para 128 KB e fica com o que precisa de latência fixa: o núcleo do FreeRTOS, as interrupções, as pilhas e os *buffers* do DMA. A divisão é automática, pelo `link.ld`.
- **Cartão microSD como armazenamento:** boot em dois estágios, uma partição FAT32 para trocar arquivos com o computador e uma partição LittleFS para os dados persistentes.

É a organização dos microcontroladores que rodam FreeRTOS com memória externa, como o STM32H7 e o ESP32: memória interna de latência fixa para o que é crítico e memória externa grande, com *cache*, para o resto.

### O mapa de memória

| Região | Antes | Depois |
|---|---|---|
| `0x0` Boot ROM | 4 KB | 4 KB (8 KB se o estágio 1 do boot crescer) |
| `0x8` RAM (BRAM) | 256 KB | 128 KB, configurável no `soc_config.yml` |
| `0xC` DDR2 | — | 128 MB, executável e cacheável |
| Periféricos | `0x1`–`0x7`, `0x9`–`0xB` | sem mudança |

### Como a DDR2 cabe no espaço de endereçamento

Os endereços têm 32 bits (4 GB). O mapa divide esse espaço em 16 regiões de 256 MB, escolhidas por `addr[31:28]`, e a região `0xC` estava livre. A DDR2 ocupa `0xC000_0000`–`0xC7FF_FFFF`. O controlador recebe só o deslocamento `addr[26:0]`. Os outros 128 MB da região respondem com erro de decodificação.

Não há conflito com o AXI, porque cada acesso tem um destino só, decidido por `addr[31:28]`:

| Quem acessa | Região `0x8` (RAM) | Região `0xC` (DDR2) | Demais regiões |
|---|---|---|---|
| Busca da CPU | porta I da RAM | L1-I | ROM, ou erro se não for executável |
| Dados da CPU | porta D da RAM | L1-D | *crossbar* AXI4-Lite |
| DMA | *crossbar* → porta AXI da RAM | *crossbar* → porta da DDR2 | *crossbar* AXI4-Lite |

O *crossbar* AXI4-Lite continua com as regras de hoje e ganha só um subordinado, a porta da DDR2. Ele não tem rajadas, então as *caches* não passam por ele. As L1 falam AXI4, com rajadas, direto com o árbitro da DDR2. O DMA continua AXI4-Lite até a porta da DDR2, onde um adaptador converte para AXI4.

## Etapa 1: RAM em bancos

Não depende da DDR2 e não muda o firmware: o mesmo endereço, o mesmo tamanho (256 KB nesta etapa) e o mesmo `link.ld`.

### Organização

- **4 bancos entrelaçados por palavra.** O banco é `addr[3:2]`, e a linha dentro do banco é `addr[17:4]`. Palavras seguidas ficam em bancos seguidos, então uma varredura sequencial do DMA passa pelos quatro bancos, e a chance de cruzar com a CPU no mesmo banco é de 1 em 4.
- **Cada banco é uma BRAM de duas portas**, como o `dual_port_ram` de hoje:
    - **porta A:** só a busca de instruções da CPU, como hoje. A busca nunca espera os outros.
    - **porta B:** um árbitro por banco escolhe, a cada ciclo, entre os dados da CPU (D), que chegam pelo roteador dela, e a leitura (AXI-L) e a escrita (AXI-E) que chegam pelo *crossbar*.
- **A interface AXI da RAM separa a leitura da escrita.** Hoje o `axil_to_bus` junta as duas num pedido só, e uma cópia RAM → RAM alterna entre ler e escrever. Com os canais separados, a leitura e a escrita do DMA vão a bancos diferentes no mesmo ciclo.
- **Nenhum nível lógico a mais na leitura.** Uma RAM de 256 KB já é um multiplexador entre várias colunas de BRAM. O entrelaçamento muda só quais bits do endereço escolhem a coluna.

### A entidade `banked_ram`

A RAM continua uma entidade só, que substitui o `dual_port_ram`, o `bus_mux2` e o `axil_to_bus` da RAM no `soc_top`. Por fora, ela tem as mesmas duas ligações de hoje: o roteador da CPU (portas I e D, com o protocolo `vld`/`rdy` do `bus_pkg.vhd`) e uma porta subordinada AXI4-Lite no *crossbar*, com a leitura e a escrita separadas.

| Porta | Uso | Operações | Latência sem disputa |
|---|---|---|---|
| I | busca da CPU | leitura | dado no ciclo seguinte (fixa) |
| D | dados da CPU | leitura e escrita, com máscara de bytes | como hoje: leitura no ciclo seguinte, escrita no mesmo ciclo |
| AXI-L | leitura pelo *crossbar* (AR, R) | leitura | uma por ciclo, com a latência dos *register slices* |
| AXI-E | escrita pelo *crossbar* (AW, W, B) | escrita, com máscara de bytes | uma por ciclo |

***Generics*:**
- `G_SIZE`: o tamanho, vindo do `soc_config.yml`;
- `G_BANKS`: o número de bancos, 4;
- `G_INTERLEAVE`: `WORD` (padrão) ou `BLOCK`, a saída se a temporização não fechar (veja abaixo);
- o arquivo de inicialização, como hoje.

### Arbitragem na porta B de cada banco

O algoritmo é **prioridade fixa com envelhecimento**. A CPU vem primeiro, porque cada ciclo de espera dela para o *pipeline* inteiro. O DMA, que é quem usa a porta AXI, tem FIFO e transações pendentes que absorvem esperas curtas, mas não pode esperar para sempre.

```text
a cada ciclo, em cada banco b:
  pedidos = portas com vld = 1 e banco(endereço) = b      (D, AXI-L, AXI-E)
  se o contador de espera de algum canal AXI chegou a N:
      vence esse canal                                     (envelhecimento)
  senão, se D está nos pedidos:
      vence D                                              (CPU primeiro)
  senão:
      vence AXI-L ou AXI-E, alternando entre os dois       (rodízio)
  para cada canal AXI que pediu e perdeu: contador += 1
  para o canal que venceu: contador = 0
  rdy = 1 só para quem venceu
```

- **Tempo máximo de espera:**
    - a CPU espera no máximo 1 ciclo por acesso, quando um canal envelhecido do DMA vence;
    - um canal AXI espera no máximo N + 1 ciclos;
    - a proposta é N = 4, a ajustar pela medida.
- **Sem disputa, nada muda:** com um gerenciador só, cada acesso é atendido no ciclo em que chega. É o critério de "CPI sem regressão".
- **Colisão de endereço:** a CPU buscando uma instrução (porta A) no mesmo endereço que o DMA escreve (porta B), no mesmo ciclo, é código sendo modificado durante a execução. Já acontece hoje e fica como está: quem carrega código executa `fence.i` antes de saltar para ele.

### O que muda

| Arquivo | Mudança |
|---|---|
| `rtl/soc/banked_ram.vhd` | novo: bancos, árbitros, as portas I e D e a porta AXI4-Lite com leitura e escrita separadas |
| `rtl/soc/soc_top.vhd` | saem o `dual_port_ram`, o `bus_mux2` e o `axil_to_bus` da RAM; entra o `banked_ram`, nas mesmas ligações |
| `sim/soc/` | testes novos do `banked_ram` (abaixo) |

**Verificação:**
- **`banked_ram`:**
    - as quatro portas ao mesmo tempo, em bancos diferentes, atendidas no mesmo ciclo;
    - disputa no mesmo banco, com a espera máxima de cada porta conferida;
    - máscara de bytes;
    - teste aleatório contra um modelo de referência em Python.
- **SoC:** o `npu_desc_test` e os testes do DMA.

**Critérios de aceitação:**
- o `cpi_bench` igual ao de hoje (1,36 no rv32im) sem DMA;
- o `cpi_bench` com uma cópia por DMA em paralelo, comparado com hoje;
- a banda do DMA com a CPU rodando;
- WNS ≥ 0 a 100 MHz.

**Risco:** o árbitro fica no caminho do endereço da porta B, e o endereço vem do registrador EX/MEM. Se esse caminho não fechar, há duas saídas:
- registrar a decisão do árbitro, ao custo de um ciclo só para a porta AXI;
- entrelaçar por bloco (`G_INTERLEAVE = BLOCK`, banco pelos bits altos): menos lógica, e a disputa passa a depender de onde o `link.ld` põe cada coisa.

## Etapa 2: DDR2 e caches L1

### Redução da BRAM

Com a DDR2, a RAM em BRAM guarda só o que precisa de latência fixa:
- o início do programa e os tratadores de *trap*;
- o núcleo do FreeRTOS e as interrupções;
- os dados pequenos;
- o *heap* do FreeRTOS, com as pilhas e os objetos do *kernel*;
- os *buffers* do DMA.

128 KB sobram para isso, e o tamanho continua configurável (64, 128 ou 256 KB).

| Bloco | BRAM36 hoje | BRAM36 depois |
|---|---:|---:|
| RAM principal | 64 | 32 (128 KB) |
| L1-I e L1-D (dados) | — | 2 |
| Tags das L1 | — | 0 (LUTRAM) |
| FIFOs do conversor de relógio da DDR2 | — | ~2 |
| Memória de vídeo, NPU, DMA e Boot ROM | 43,5 | 43,5 |
| **Total (de 135)** | **107,5 (79,6%)** | **~79,5 (~59%)** |

Menos BRAMs na RAM também encurtam os fios de endereço e de dados que vão até elas. Isso tende a ajudar o caminho crítico de hoje, que é a leitura da BRAM até o PC. Dimensionar a memória de vídeo pelas 76.800 posições que realmente usa libera mais blocos, se for preciso.

### Controlador DDR2

O Artix-7 não tem controlador de DDR no silício. O IP MIG (*Memory Interface Generator*) da Xilinx gera o controlador, com uma porta AXI4 subordinada. Na configuração de referência da Digilent para a Nexys A7, os detalhes estão em [Projeto: AXI4-Lite e APB](axi4-lite.md#ddr2):
- o chip de 16 bits roda a 325 MHz;
- o lado do usuário roda a 81,25 MHz, com 128 bits por ciclo;
- o relógio de referência de 200 MHz vem do MMCM.

**Organização:**
- **Árbitro AXI4 em VHDL, simulável.** Ele entrega ao subsistema da DDR2 uma porta AXI4 só, de 32 bits, a 100 MHz.
- **Subsistema da DDR2 (`ddr2_top`), só na placa:** o conversor de relógio e o de largura AXI da Xilinx (100 → 81,25 MHz, 32 → 128 bits) e o MIG.
- **Simulação:** o GHDL não simula o MIG, que é gerado em Verilog. Nos testes, o subsistema vira o modelo `AxiRam` do `cocotbext-axi`, com latência configurável (25 ciclos, por exemplo).
- **Calibração:** na energização, o MIG calibra a interface. Um bit de *status* (calibração concluída) vai para o `sysid`, e o boot espera esse bit antes de usar a DDR2.
- **Alternativa a medir:** com a memória a 400 MHz, o lado do usuário fica em 100 MHz, e o conversor de relógio sai.

### Árbitro AXI4

São três origens: a L1-I, a L1-D e a porta da DDR2 no *crossbar*, que é o DMA.

- **Rodízio (*round-robin*) por transação.** Uma rajada inteira passa antes da próxima, e cada origem espera no máximo as rajadas das outras duas.
- Os canais de leitura (AR/R) e de escrita (AW/W/B) são arbitrados separadamente.
- O ID AXI de cada transação é o número da origem. As respostas voltam para quem pediu pelo ID.
- No começo, cada origem tem no máximo uma transação pendente.

### L1-I (cache de instruções)

| Parâmetro | Valor |
|---|---|
| Tamanho | 4 KB, mapeamento direto |
| Linha | 32 bytes (8 palavras), 128 linhas |
| Divisão do endereço (região `0xC`) | palavra `[4:2]`, índice `[11:5]`, *tag* `[26:12]` (15 bits) |
| Dados | 1 BRAM36 (1024 × 32): porta de leitura para a CPU, porta de escrita para o preenchimento |
| *Tags* | LUTRAM (128 × 15) |
| Bits de válida | 128 *flip-flops*, para o `fence.i` limpar tudo num ciclo |

**Acerto:**
1. O endereço chega com a busca e vai para a BRAM de dados e para a LUTRAM das *tags*.
2. No ciclo seguinte, a *tag* lida é comparada com a do endereço. Se forem iguais e a linha for válida, a cache levanta o `rdy` com a instrução: a mesma latência da RAM.

**Falta** (a máquina de estados):
1. **Pedido:** uma rajada AR `WRAP` de 8 palavras, começando pela palavra pedida (palavra crítica primeiro).
2. **Preenchimento:** cada palavra que chega é escrita na BRAM. Quando chega a palavra pedida, ela já vai para a CPU (*early restart*). As buscas seguintes na mesma linha esperam o fim do preenchimento.
3. **Fim:** grava a *tag*, marca a linha como válida e volta a atender acertos.

**Casos especiais:**
- **Desvio durante o preenchimento:** o preenchimento termina, porque a linha ainda é útil, e a resposta é descartada pela lógica que o núcleo já tem (`s_lost`).
- **`fence.i`:** zera todos os bits de válida. O núcleo passa a avisar a cache por um pulso, porque hoje trata o `fence.i` como NOP, e descarta as instruções já buscadas depois dele.
- **Erro na rajada:** a linha não é validada, e a busca recebe o erro (*instruction access fault*).

**Risco:** o multiplexador entre a instrução da RAM e a da L1-I fica no caminho crítico (BRAM → ID → PC). Se não fechar, a saída da L1-I passa a ser registrada: o acerto custa 2 ciclos, só para o código que roda da DDR2.

### L1-D (cache de dados)

| Parâmetro | Valor |
|---|---|
| Tamanho | 4 KB, mapeamento direto (2 vias com LRU de 1 bit, se a medida justificar) |
| Linha | 32 bytes, 128 linhas, mesma divisão do endereço da L1-I |
| Política | *write-back* com *write-allocate* |
| Dados | 1 BRAM36, com escrita por byte |
| *Tags* | LUTRAM; bits de válida e suja em *flip-flops* |

**Algoritmos:**
- ***Load* com acerto:** o dado sai no ciclo seguinte, como na RAM.
- ***Store* com acerto:** o endereço vem do registrador EX/MEM. A *tag* é lida da LUTRAM e comparada no mesmo ciclo, e o acerto habilita a escrita dos bytes na BRAM. A linha fica marcada como suja.
- **Falta:**
    1. A vítima é a linha no mesmo índice.
    2. Se a vítima for válida e suja, a cache a escreve de volta: uma rajada AW `INCR` de 8 palavras, lidas da BRAM, e a espera da resposta B.
    3. A cache busca a linha nova: uma rajada AR `WRAP` com a palavra pedida primeiro.
    4. A cache grava a *tag*, marca a linha como válida e limpa, e completa o acesso. Um *load* recebe a palavra assim que ela chega; um *store* escreve depois do preenchimento.
- **Melhoria depois:** um *buffer* de 32 bytes para a vítima, que permite buscar a linha nova antes de escrever a velha. A falta passa a custar uma rajada, e não duas.
- **Sem *cache*:** só a região `0xC` passa pela L1-D. Os periféricos nunca passam.
- **Erro na escrita de volta:** chega depois que o *store* já terminou, então não dá para gerar uma exceção precisa. O erro vira uma fonte de interrupção na PLIC.

**Manutenção da *cache* (extensão Zicbom):** o núcleo passa a decodificar três instruções padrão do RISC-V, todas aplicadas à linha que contém o endereço em `rs1`. Fora da região `0xC`, as três são NOP.

| Instrução | Efeito |
|---|---|
| `cbo.clean` | escreve a linha de volta se estiver suja; ela continua válida |
| `cbo.inval` | invalida a linha sem escrever de volta |
| `cbo.flush` | escreve de volta, se estiver suja, e invalida |

Para limpar a *cache* inteira, um CSR próprio percorre os 128 índices.

### Coerência com o DMA (por software)

O DMA não enxerga a L1-D. As regras ficam dentro da HAL, e quem usa o DMA não precisa lembrar delas:

| Situação | O que a HAL faz |
|---|---|
| O DMA vai ler um *buffer* na DDR2 escrito pela CPU | `cbo.clean` na faixa, antes de disparar |
| O DMA vai escrever num *buffer* na DDR2 | `cbo.flush` na faixa antes de disparar, e `cbo.inval` depois de terminar |
| Código carregado na DDR2 (pelo boot ou por um carregador) | `cbo.clean` na faixa e `fence.i` antes de saltar |
| *Buffer* na RAM em BRAM (`0x8`) | nada: a RAM não tem *cache* |

Os *buffers* de DMA na DDR2 precisam ser alinhados e ter tamanho múltiplo de 32 bytes. Assim uma linha nunca mistura um *buffer* com outra variável. A macro `DMA_BUFFER` cuida disso e, por padrão, põe o *buffer* na RAM em BRAM, onde não há nada a fazer.

### O que muda

| Arquivo | Mudança |
|---|---|
| `rtl/soc/l1_icache.vhd`, `rtl/soc/l1_dcache.vhd` | novos |
| `rtl/soc/axi4_arbiter.vhd`, `rtl/soc/axil_to_axi4.vhd` | novos: o árbitro e o adaptador do DMA |
| `rtl/fpga/ddr2_top.vhd` | novo, só na placa: o MIG e os conversores, com os pinos da DDR2 no XDC |
| `rtl/soc/cpu_mem_router.vhd` | a região `0xC` vai para as L1 |
| `rtl/core/pipeline` | Zicbom, o pulso do `fence.i` e o descarte das instruções buscadas depois dele |
| `soc_config.yml` | o subordinado `ddr2` (`0xC000_0000`, 128 MB, `exec` e `cacheable`), desligável |
| `sysid` | o bit de calibração da DDR2 |
| `sim/soc/` | o modelo `AxiRam` no lugar da DDR2 |

**Verificação:**
- **Caches:**
    - acerto e falta;
    - escrita de volta;
    - rajada `WRAP` com a palavra crítica primeiro;
    - Zicbom e `fence.i`;
    - teste aleatório de *loads* e *stores* contra um modelo de memória.
- **Placa:** um teste de memória que escreve e confere os 128 MB.

**Medidas:**
- o CPI do `cpi_bench` rodando da DDR2;
- a taxa de acerto de cada L1;
- a banda de cópia, pela CPU e pelo DMA;
- o tempo da CNN com os pesos na DDR2.

**Nexys 4:** a memória externa dela é outra (Cellular RAM de 16 MB). Ela fica sem DDR2 (`ddr2` desligado no `soc_config.yml`), com tudo na BRAM.

## Como os dados chegam à RAM e à DDR2

A RAM em BRAM **não é uma cópia** da DDR2. São duas memórias com endereços diferentes, e cada variável mora numa delas:

1. **No boot:** o programa é uma imagem com segmentos (veja [O cartão microSD como armazenamento](#o-cartao-microsd-como-armazenamento)). O carregador grava os segmentos da BRAM na BRAM e os da DDR2 na DDR2. Ninguém copia nada depois.
2. **Durante a execução, pela CPU:** um acesso à região `0xC` passa pela L1. Se a linha não está lá, a L1 a busca na DDR2 sozinha, numa rajada, e o programa só percebe uns ciclos a mais. A L1 é a única coisa que copia da DDR2 automaticamente, e só para ela mesma, não para a RAM.
3. **Quando o programa quer dados da DDR2 na BRAM** (os pesos de uma camada, por exemplo, para a NPU ler com latência fixa): ele pede ao DMA. O DMA lê da DDR2 pela porta dela e escreve na RAM pela porta AXI, as duas pelo *crossbar*. A HAL ganha uma função para isso, como o `memcpy`, só que pelo DMA.

## O que é automático e o que é explícito

| O quê | Quem decide | Como |
|---|---|---|
| Onde ficam o código, as constantes e as variáveis globais | o `link.ld` da plataforma | automático (veja a tabela abaixo) |
| Onde ficam as pilhas das tarefas e os objetos do FreeRTOS (filas, semáforos) | o FreeRTOS, pelo `pvPortMalloc` | automático: o *heap* dele fica na BRAM |
| Onde fica um `malloc` do programa | a `newlib` | automático: o *heap* dela fica na DDR2 |
| Os *buffers* de DMA | quem programa | explícito, com a macro `DMA_BUFFER` (fica na BRAM) |
| Mudar a escolha do *linker* | quem programa | explícito e opcional, com `FAST_CODE`, `FAST_DATA` ou `BIG_DATA` |
| Copiar dados da DDR2 para a BRAM | quem programa | explícito, pela função de cópia por DMA da HAL |
| Manter a L1-D coerente com o DMA | a HAL | automático, dentro das funções de DMA |

O FreeRTOS não sabe que existem duas memórias: ele só pede memória ao `pvPortMalloc`, e o *heap* dele está na BRAM. Por isso tudo que o FreeRTOS cria (as pilhas e os objetos do *kernel*) fica com latência fixa, sem que quem programa precise fazer nada. Um programa comum, sem as macros, roda certo: o que é crítico para o sistema já está na BRAM, e o resto vai para a DDR2.

## Divisão automática no `link.ld`

Quem escreve o programa não escolhe onde as coisas ficam: o `link.ld` da plataforma decide. As macros só servem para quem quiser mudar a escolha.

| Vai para a RAM em BRAM (rápida, latência fixa) | Vai para a DDR2 (grande, com *cache*) |
|---|---|
| `_start` e os tratadores de *trap* | o resto do código (`.text`) |
| o núcleo do FreeRTOS (`tasks`, `queue`, `list`, `timers`) e o *port* | as constantes (`.rodata`), como os pesos de uma rede |
| as rotinas de interrupção da HAL (seção `.text.isr`) | os dados inicializados e os não inicializados grandes (`.data`, `.bss`) |
| os dados pequenos (`.sdata`, `.sbss`) | o *heap* da `newlib` (`malloc`) |
| o *heap* do FreeRTOS (pilhas e objetos do *kernel*) e a pilha das interrupções | |
| os *buffers* de DMA (`DMA_BUFFER`) e o que tiver `FAST_CODE` ou `FAST_DATA` | o que tiver `BIG_DATA` |

**Como o *linker* decide:**
- **Por arquivo de objeto:** o núcleo do FreeRTOS é escolhido pelo nome dos arquivos (`*tasks.o(.text*)`).
- **Por seção:** as rotinas de interrupção da HAL e as macros usam seções próprias.
- **Por tamanho:** o GCC já põe em `.sdata`/`.sbss` os objetos até `-msmall-data-limit` bytes (8 por padrão). A plataforma sobe para 64, e as variáveis pequenas vão para a BRAM sozinhas.

Um esboço:

```ld
MEMORY
{
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 128K - 2K
  ddr (rwx) : ORIGIN = 0xC0000000, LENGTH = 127M     /* o último 1 MB é do estágio 2 do boot */
}
REGION_ALIAS("FAST", ram);
REGION_ALIAS("BIG",  ddr);      /* sem DDR2 (Nexys 4): REGION_ALIAS("BIG", ram) */

SECTIONS
{
  .fast_text : {
    KEEP(*(.text.start))
    *(.text.trap*) *(.text.isr*) *(.fast.text*)
    *tasks.o(.text*) *queue.o(.text*) *list.o(.text*) *timers.o(.text*) *port*.o(.text*)
  } > FAST
  .fast_data : { *(.sdata*) *(.fast.data*) } > FAST
  .fast_bss (NOLOAD) : { *(.sbss*) *(.fast.bss*) *(.dma*) } > FAST
  .text   : { *(.text*) }   > BIG
  .rodata : { *(.rodata*) } > BIG
  .data   : { *(.data*) }   > BIG
  .bss (NOLOAD) : { *(.bss*) *(COMMON) } > BIG
  __heap_start = ALIGN(16);                /* malloc da newlib: do fim do .bss ao fim da DDR2 */
  __heap_end   = ORIGIN(BIG) + LENGTH(BIG);
}
```

**Detalhes:**
- **Endereço de carga igual ao de execução:** o boot grava cada segmento direto no endereço final, então o `start.s` não copia nada (veja a imagem segmentada, abaixo). Ele continua só zerando os `.bss`.
- **Sem DDR2, o mesmo código compila:** com o *alias* `BIG` apontando para a RAM, tudo vai para a BRAM, como hoje.
- ***Heap* em dois níveis:**
    - o do FreeRTOS (`pvPortMalloc`) fica na BRAM, com `configAPPLICATION_ALLOCATED_HEAP = 1` e o `ucHeap` em `.fast.bss`, e cai de 96 KB para uns 48 KB;
    - o `malloc` da `newlib` usa a DDR2, para os dados grandes, protegido por `__malloc_lock`/`__malloc_unlock` com o FreeRTOS.
- **Estouro:** o GNU `ld` não transborda uma região para outra sozinho. Se a BRAM encher, ele para com `region 'ram' overflowed by N bytes`. O *build* imprime a ocupação de cada região, e o ajuste é mover algo com `BIG_DATA` ou aumentar a RAM.
- **Macros** (num cabeçalho novo da BSP, `mem_attrs.h`):
    - `FAST_CODE`, `FAST_DATA` e `BIG_DATA` escolhem a região;
    - `DMA_BUFFER` alinha em 32 bytes e põe na BRAM.
- **PlatformIO:** o pacote `framework-azedinha` leva o `link.ld` novo e a *flag* `-msmall-data-limit=64`. O `SOC_HAS_DDR2` do `soc_config.h` escolhe o *alias*.

## O cartão microSD como armazenamento

### Hoje

O *bootloader* da Boot ROM (3,1 KB de 4 KB) espera ~1 s por um programa pela UART. Se não receber, carrega o programa gravado em blocos fixos do cartão, logo depois do MBR, sem sistema de arquivos ([Cartão microSD](../perifericos/sd.md#formato-no-cartao)). O programa é um binário contíguo, a partir de `0x8000_0800`.

### A imagem segmentada

Com duas regiões (`0x8` e `0xC`), um binário contíguo não funciona mais: o espaço de `0x8000_0800` a `0xC000_0000` daria 1 GB de zeros. A imagem passa a ser uma lista de segmentos, gerada do ELF (os cabeçalhos `PT_LOAD`) por uma ferramenta nova, `tools/mkimage.py`:

| Campo | Tamanho | Conteúdo |
|---|---|---|
| `magic` | 4 B | `"RVIM"` |
| `version` | 4 B | versão do formato |
| `entry` | 4 B | endereço de entrada (`_start`) |
| `nseg` | 4 B | número de segmentos |
| segmentos | 12 B cada | `addr`, `size`, `crc32` |
| dados | — | o conteúdo dos segmentos, em sequência |

Os `.bss` não vão na imagem. O mesmo formato serve para a UART e para o cartão.

### Boot em dois estágios

1. **Estágio 1, na Boot ROM.**
    - Continua aceitando o programa pela UART, para o desenvolvimento.
    - Se não receber nada, carrega o estágio 2 dos blocos fixos do cartão, como faz hoje com o programa. Confere o CRC e salta.
    - Com a DDR2, espera o bit de calibração e carrega o estágio 2 no último 1 MB dela, que o `link.ld` das aplicações deixa livre.
    - Se o carregador de segmentos não couber nos 4 KB, a ROM vai para 8 KB (+1 BRAM36).
2. **Estágio 2, no cartão.**
    1. Inicializa o cartão a 25 MHz e monta a partição FAT32.
    2. Lê `/boot/app.img` e grava cada segmento no endereço dele, conferindo o CRC.
    3. Faz `cbo.clean` nos segmentos da DDR2, executa `fence.i` e salta para a entrada.
    4. Sem cartão, sem FAT ou sem programa, espera pela UART. Um programa recebido com `--save` é gravado como `/boot/app.img`.
3. **Sem DDR2 (Nexys 4):** o estágio 1 carrega o programa direto dos blocos fixos, como hoje.

Para trocar o programa, basta copiar o `app.img` para o cartão no computador, como se faz com a *flash* de uma placa de desenvolvimento.

### Organização do cartão

| Faixa | Conteúdo | Visível no computador |
|---|---|---|
| bloco 0 | MBR (tabela de partições) | — |
| blocos 1 a 8191 (até 4 MB) | cabeçalho e estágio 2 do boot, em blocos fixos | não |
| partição 1, FAT32 (quase todo o cartão) | `/boot/app.img`, arquivos do usuário, *logs* em CSV | sim |
| partição 2, LittleFS (16 MB, por exemplo) | configurações e dados persistentes | não |

**Por que dois sistemas de arquivos:**
- **FAT32**, pela biblioteca FatFs: é o que o computador lê e escreve, para trocar programas e arquivos.
- **LittleFS:** resiste a queda de energia. Os metadados são copiados antes de alterados (*copy-on-write*), e uma escrita interrompida não corrompe o sistema de arquivos, o que pode acontecer com o FAT. Os dados que precisam sobreviver ao reinício ficam nele.

O cartão já tem o próprio controlador de desgaste (FTL), então o nivelamento de desgaste do LittleFS é um bônus, não o motivo.

### Pilha de software

| Camada | Componente |
|---|---|
| Aplicação | arquivos (`f_open`/`lfs_file_open`) e um armazenamento chave-valor |
| Sistemas de arquivos | FatFs (licença BSD de 1 cláusula) e LittleFS (BSD de 3 cláusulas), em `sw/lib/` |
| Dispositivo de blocos | `hal_sd`: ler e escrever blocos de 512 bytes, com comandos de múltiplos blocos (CMD18 e CMD25) e endereçamento SDHC |
| *Hardware* | o controlador SPI do cartão (`sd_spi`), que já existe |

- **Concorrência:** um *mutex* do FreeRTOS no `hal_sd`, porque os dois sistemas de arquivos dividem o mesmo SPI. A FatFs usa `FF_FS_REENTRANT` com os ganchos de *mutex*, e o LittleFS usa os ganchos de `lock` e `unlock`.
- **LittleFS no cartão:**
    - blocos lógicos de 4 KB (8 setores), com leitura e escrita de 512 bytes;
    - `block_cycles` de 500;
    - o número de blocos tirado do tamanho da partição.
- **Armazenamento chave-valor:** `kv_set` e `kv_get` guardam cada registro num arquivo do LittleFS. A troca é atômica: a função escreve num arquivo novo e renomeia por cima do antigo. Equivale ao NVS do ESP32.
- **Desempenho:** o SPI vai até 25 MHz (`DIV = 1`), o que dá algo entre 1,5 e 2 MB/s efetivos. Um programa de 1 MB carrega em menos de 1 s. As evoluções possíveis:
    - FIFO e DMA no controlador do cartão, para liberar a CPU durante as transferências;
    - um controlador SD nativo de 4 bits, se o slot da placa tiver as quatro linhas de dados ligadas.

### Relógio

A Nexys A7 não tem relógio de tempo real com bateria. Há duas opções:

1. **Relógio por software:** o `mtime` do CLINT conta o tempo desde o reset. A data e a hora são acertadas pela UART (pela GUI, por exemplo), e a última hora conhecida fica salva no LittleFS. Depois de um reinício, o relógio continua dali, mas atrasado pelo tempo em que a placa ficou desligada.
2. **Relógio de verdade:** um Pmod RTCC (MCP79410, I²C, com bateria). Exige um controlador I²C novo no APB.

### O que muda

| Arquivo | Mudança |
|---|---|
| `sw/lib/fatfs/`, `sw/lib/littlefs/` | bibliotecas externas, com as licenças |
| `sw/platform/bsp/hal/hal_sd.*` | novo: o dispositivo de blocos, a partir do código do *bootloader* |
| `sw/platform/bootloader/` | o estágio 1 com a imagem segmentada; o estágio 2 novo (`boot2/`) |
| `tools/mkimage.py`, `upload.py`, `sd_image.py` | a imagem segmentada e a gravação em `/boot/app.img` |
| `sw/apps/` | exemplos: arquivos na FAT32, chave-valor no LittleFS e o relógio |
| PlatformIO | o pacote gera o `app.img` no *build* |

## Roteiro

| Etapa | Conteúdo | Depende de | Critério de aceitação |
|---|---|---|---|
| 1 | RAM em bancos, com árbitro por banco (#107) | — | CPI sem regressão, banda CPU + DMA medida, WNS ≥ 0 |
| 2a | MIG, porta da DDR2 para o DMA, teste dos 128 MB | — | o teste de memória passa na placa |
| 2b | L1-I, L1-D, Zicbom e `fence.i` (#106) | 2a | CPI e taxa de acerto medidos, WNS ≥ 0 |
| 2c | `link.ld` com a divisão automática, `mkimage.py` e o carregador de segmentos | 2b | o FreeRTOS e a CNN rodando com a divisão |
| 2d | Redução da RAM para 128 KB | 2c | a ocupação de BRAM e o WNS medidos |
| 3a | `hal_sd`, FatFs e LittleFS, com os exemplos | — (só software) | arquivos lidos e escritos dos dois lados; o LittleFS sobrevive a resets no meio de escritas |
| 3b | Boot em dois estágios a partir da FAT32 | 2c e 3a | a placa liga e roda o `app.img` do cartão, sem o computador |

A etapa 3a não depende de *hardware* novo e pode correr em paralelo com a 1.

## Pontos em aberto

- **Entrelaçamento:** por palavra, como planejado, ou por bloco, se o árbitro não fechar a temporização.
- **Envelhecimento:** o limite N do árbitro dos bancos, a ajustar pela medida.
- **Tamanho da RAM em BRAM** depois da DDR2: 64 ou 128 KB.
- **L1-D:** mapeamento direto ou 2 vias.
- **Relógio da DDR2:** o MIG a 400 MHz, sem conversor de relógio, precisa ser validado na placa.
- **Boot ROM:** fica em 4 KB ou cresce para 8 KB com o carregador de segmentos.
- **Relógio:** por software ou com o Pmod RTCC.
