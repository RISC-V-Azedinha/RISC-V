# Interconexão

A interconexão liga os gerenciadores (a CPU e o DMA) aos subordinados (as memórias e os periféricos). A partir da versão 2.0, ela tem três partes:

- **Caminhos diretos da CPU:** as buscas de instrução e os acessos de dados à ROM, à RAM e à DDR2 não passam por barramento compartilhado.
- **Crossbar AXI4-Lite:** quem move dados em volume (o DMA e a CPU fora da memória local) e os subordinados que recebem esses dados (a porta AXI da RAM, a porta do DMA na DDR2, a NPU e a VGA).
- **Barramento APB:** os periféricos de controle (UART, UART2, GPIO, cartão SD, configuração do DMA, CLINT, PLIC e a [identificação do SoC](identificacao.md)), atrás de uma ponte.

!!! note "Nomenclatura"
    O projeto segue os termos que a Arm adotou a partir da AMBA 5: **gerenciador** (*manager*) é quem inicia as transações, e **subordinado** (*subordinate*) é quem as atende. Eles substituem os antigos "mestre" e "escravo", inclusive nos nomes do código (`subordinate_t`, `SUB_RAM`, `ApbManager`). Os prefixos `m_` e `s_` das portas AXI continuam valendo, e os nomes definidos pelas especificações (`PSLVERR`, a resposta `SLVERR`) não mudam. No SPI, segue-se o termo atual da área: **controlador**.

Os motivos da divisão e as decisões de projeto estão em [Barramentos AXI4-Lite e APB](axi4-lite.md); esta página descreve o que foi implementado.

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.5](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC na versão 2.5 (<code>soc_top.vhd</code>). O roteador leva as buscas e os dados da ROM, da RAM e da DDR2 por caminhos diretos; o resto passa pelo <em>crossbar</em> AXI4-Lite, com <em>register slices</em> nos gerenciadores, e os periféricos de controle ficam no APB, atrás da ponte. O DMA chega à RAM e à DDR2 pelo <em>crossbar</em>.</figcaption>
</figure>

## O caminho de cada acesso

| Acesso | Caminho | Ciclos no estado de memória (medido) |
|---|---|:-:|
| Busca de instrução | Roteador → porta A da ROM ou da RAM | 1 |
| *Load* na RAM | Roteador → porta D da RAM, direto | 2 (1 numa leitura sequencial) |
| *Store* na RAM | Roteador → porta D da RAM, direto | 1 |
| *Load* na ROM (dados, ex.: constantes do *bootloader*) | Roteador → porta B da ROM, direto | 2 |
| Busca, *load* ou *store* na DDR2, acerto na *cache* | Roteador → porta da CPU (ou de busca) na *cache*, direto | como na RAM |
| Busca, *load* ou *store* na DDR2, falta na *cache* | idem, mais a rajada entre a *cache* e o MIG | ~40 |
| *Store* num periférico APB (ex.: UART) | Gerenciador AXI da CPU → *crossbar* → ponte → APB | 8 |
| DMA | Gerenciadores AXI do DMA → *crossbar* → subordinado | Até 1 palavra por ciclo |

Os ciclos foram medidos na simulação do `soc_top` (do `vld` ao `rdy` da porta de dados do núcleo, que fica parado nesse estado), sem disputa. Com o DMA na RAM ao mesmo tempo, um acesso da CPU espera no máximo 2 ciclos a mais, e só quando os dois pedem o mesmo banco. Os acessos a periféricos são mais lentos que os da memória local, o que é o preço da divisão: eles são poucos e espaçados.

## Roteador das portas do núcleo

O núcleo tem duas portas de memória independentes, uma de instruções e uma de dados, com a mesma interface: o pedido (`vld`, endereço, dado e máscara de bytes) fica estável até `rdy = 1`, e `err = 1` junto com o `rdy` marca um erro. O `cpu_mem_router.vhd` decide o caminho:

- **Instruções:** vão à porta A da Boot ROM ou da RAM ou, na região `0xC`, à porta de busca da *cache* da DDR2. Na DDR2, um acerto responde no ciclo seguinte, como na BRAM, e uma falta fica sem resposta até a linha chegar (o núcleo refaz o pedido). Uma busca fora de região executável (atributo `exec` do `soc_config.yml`) termina na hora com erro: *instruction access fault*.
- **Dados na RAM** (região `0x8`): vão à porta D da RAM, direto. É a organização de memória local de latência fixa (TCM) dos Cortex-M7 e de muitos núcleos RISC-V de microcontrolador.
- **Dados na ROM** (região `0x0`): vão à porta B da ROM, direto. Só a CPU usa essa porta, para as constantes do *bootloader*, então a ROM fica fora do *crossbar* (`bus: cpu` no `soc_config.yml`). Uma escrita termina sem efeito.
- **Dados na DDR2** (região `0xC`, na placa que tem DDR2): vão à porta da CPU na *cache* do controlador, direto, com a latência da RAM nos acertos (a escrita termina no ciclo do pedido, e a leitura no seguinte). Numa falta, o pedido espera a linha chegar.
- **Demais dados:** viram transações AXI4-Lite no gerenciador da CPU, um acesso por vez. A resposta de erro (`DECERR` ou `SLVERR`) volta como `err`.

## RAM em bancos

A RAM (`banked_ram.vhd`) tem 4 bancos entrelaçados por palavra: o banco é `addr[3:2]`, e palavras seguidas ficam em bancos seguidos. Cada banco é uma BRAM de duas portas:

- **porta A:** só a busca de instruções. Todos os bancos leem a mesma linha, e a resposta sai do banco da palavra pedida. A busca nunca espera ninguém;
- **porta B:** um árbitro por banco escolhe, a cada ciclo, entre os dados da CPU (porta D), a leitura (AR/R) e a escrita (AW/W/B) que chegam pelo *crossbar*. Quem pede bancos diferentes é atendido no mesmo ciclo: o DMA pode ler um banco, escrever outro e a CPU acessar um terceiro.

**Rodízio.** O árbitro de cada banco atende na ordem circular CPU → leitura AXI → escrita AXI, a partir do último atendido. Nenhum gerenciador tem prioridade fixa, e cada porta espera no máximo 2 ciclos. Numa cópia sequencial, o DMA passa por um banco a cada 4 palavras, então a disputa com a CPU é rara. Antes, um multiplexador único (`bus_mux2`) dava a porta B inteira ao DMA durante uma cópia, e a CPU esperava.

**Latência da porta D**, igual à do `dual_port_ram` que ela substituiu: a escrita termina no ciclo em que o banco atende, e a leitura no seguinte. No ciclo da resposta, a porta já lê a palavra seguinte no banco seguinte, se ele estiver livre (pré-busca); uma leitura sequencial logo em seguida responde na hora.

**Porta AXI:** leitura e escrita independentes, uma transação de cada por ciclo, com a resposta no ciclo seguinte. Ela substitui o adaptador `axil_to_bus`, que juntava as duas num acesso só.

**Medidas na placa** (Nexys A7, núcleo *pipeline*, 100 MHz, programa `sw/tests/ram_concorrencia_test.c`). A CPU roda um laço de loads e stores num vetor da RAM, e o DMA copia 16 K palavras de RAM para RAM. As medidas são feitas com cada um sozinho e com os dois ao mesmo tempo:

| Medida | v2.4.1 (porta B única) | RAM em bancos |
|---|---|---|
| Laço da CPU sozinha | 8.700 ciclos (CPI 1,21) | 8.700 ciclos (CPI 1,21) |
| Laço da CPU com o DMA copiando | 47.997 ciclos (CPI 6,69, 5,5× mais lento) | 8.957 ciclos (CPI 1,24, +3%) |
| Cópia do DMA sozinho | 39.364 ciclos (0,41 palavra/ciclo) | 18.496 ciclos (0,88 palavra/ciclo) |
| Cópia do DMA com a CPU rodando | 48.063 ciclos | 18.815 ciclos (+2%) |
| CPI do `cpi_bench` (rv32im) | 1,36 | 1,33 |

- **Antes**, o DMA ficava com a porta B durante a cópia toda, e a CPU só andava nas folgas dele: o laço levou 5,5 vezes mais tempo.
- **Com os bancos**, cada um perde só uns 2 a 3%, nos ciclos em que os dois pedem o mesmo banco.
- **A cópia do DMA ficou 2,1 vezes mais rápida mesmo sozinho:** a leitura e a escrita dele vão a bancos diferentes no mesmo ciclo, e o `axil_to_bus` fazia uma de cada vez.
- **O `cpi_bench` melhorou um pouco** (chamadas de 1,50 para 1,43 e `mul` de 1,95 para 1,84). As leituras da pilha, em sequência, acertam mais a pré-busca.

**Custo:** a ocupação de BRAM é a mesma (64 blocos para os 256 KB). O SoC inteiro tem o mesmo número de LUTs da v2.4.1 (12.214), porque os árbitros e o dado de leitura de cada banco ocupam mais ou menos o que o `bus_mux2` e o `axil_to_bus` ocupavam, e 159 *flip-flops* a mais (10.852), em boa parte réplicas que a implementação cria para ganhar folga. A temporização fechou com WNS de +0,341 ns na Nexys A7 e +0,380 ns na Nexys 4.

## Crossbar AXI4-Lite

O `axil_crossbar.vhd` liga três gerenciadores aos quatro subordinados do AXI4-Lite:

| Índice | Gerenciador | Canais |
|:-:|---|---|
| 0 | DMA, motor de leitura | AR, R |
| 1 | DMA, motor de escrita | AW, W, B |
| 2 | CPU (dados fora da RAM) | AR, R, AW, W, B |

| Subordinado | Endereços | Interface |
|---|---|---|
| RAM (porta AXI, para o DMA) | `0x8` | AXI4-Lite nativa (`banked_ram`) |
| VGA | `0x2000_0000`, 128 KB | AXI4-Lite nativa (`vga_peripheral`) |
| NPU | `0x2002_0000`, 4 KB | AXI4-Lite nativa (`npu_axil`, no submódulo) |
| DDR2 | `0xC` | a porta do DMA na `ddr2_cache`, que vai ao MIG por AXI4 de 128 bits (a CPU usa a outra porta, direto do roteador); numa placa sem DDR2, `axil_decerr` |
| Ponte APB | a região `0x1` inteira | — |

**Decodificação.** A função `decodifica_axi`, gerada a partir do `soc_config.yml`, escolhe o subordinado pelos 4 bits mais altos do endereço e, na região `0x2`, que a VGA e a NPU dividem, pelos bits acima da janela de cada uma. A região `0x1`, dos periféricos de controle, vai inteira à ponte, que escolhe a janela. Um endereço sem subordinado, ou de um subordinado AXI desabilitado, é respondida pelo próprio *crossbar* com `DECERR`: a leitura devolve zero, e a escrita não tem efeito. A região da ROM (`0x0`) também: o DMA não a alcança.

**Arbitragem.** Cada subordinado tem um árbitro de leitura e um de escrita, independentes. Gerenciadores que miram subordinados diferentes andam em paralelo (a CPU escrevendo na UART enquanto o DMA copia da RAM para a NPU), e a leitura e a escrita do mesmo subordinado também. Quando dois gerenciadores disputam o mesmo subordinado, o árbitro faz rodízio (`G_ROUND_ROBIN`, ligado no `soc_top`): nenhum tem prioridade fixa.

**Transações pendentes e ordem das respostas.** Um gerenciador pode emitir até 8 transações (`G_MAX_PEND`) sem esperar as respostas. São 8 porque a ida e volta de uma leitura do DMA (*slices* do gerenciador e do subordinado, adaptador e RAM) leva cerca de 7 ciclos: com 4, o DMA esgotava o limite e esperava, e a vazão caía para 4/7 ≈ 0,57 palavra por ciclo. Como o AXI4-Lite não tem IDs, as respostas precisam voltar na ordem dos pedidos, e o *crossbar* garante isso com duas regras:

1. cada gerenciador guarda o subordinado atual e quantas transações tem pendentes nele, e só troca de subordinado com o contador em zero;
2. o subordinado fica preso ao gerenciador enquanto houver transação dele pendente.

Assim, cada subordinado atende um gerenciador por vez, e cada gerenciador recebe as respostas na ordem em que pediu. O DMA nunca troca de subordinado no meio de uma transferência, então a regra não lhe custa nada.

**Troca de dono.** A segunda regra, sozinha, deixaria um gerenciador em fluxo contínuo prender o subordinado: o DMA copiando para a NPU mantém sempre algumas transações pendentes, e a CPU esperaria a cópia inteira para ler o status da NPU. Por isso, com o rodízio, quando outro gerenciador espera pelo subordinado, o dono atual para de emitir transações novas nele. As pendentes terminam, e o subordinado passa ao próximo. A espera fica limitada às transações pendentes do dono, uns 8 ciclos.

**Escrita.** O AW e o W de uma escrita vão ao mesmo subordinado e podem ser aceitos em ciclos diferentes. A escrita fica comprometida com o subordinado no primeiro dos dois aceites; a outra metade segue para ele, e a próxima escrita do gerenciador espera.

**Register slices.** O `axil_slice.vhd` é um registrador com *skid buffer*: corta o caminho combinacional nos dois sentidos e mantém uma transferência por ciclo. O *crossbar* os coloca nos pedidos de cada gerenciador (AR, AW e W, `G_SLICE_REQ`) e nas respostas (R e B, `G_SLICE_RSP`); `G_SLICE_SUB` acrescenta os cinco canais de cada subordinado. O `soc_top` liga os três: sem os *slices* dos subordinados, a arbitragem do *crossbar* chegava em lógica combinacional ao multiplexador da porta B da RAM e dali ao `rdy` da CPU, um caminho de 16 níveis de lógica que deixava a folga de *setup* em -1,989 ns. Cada *slice* custa um ciclo de latência, que as transações pendentes cobrem no DMA; na CPU, só os acessos fora da memória local ficam dois ciclos mais lentos.

## Ponte AXI4-Lite → APB

A `axil_to_apb_bridge.vhd` é um subordinado do *crossbar* e o único gerenciador do APB. Ela atende uma transação por vez, com a leitura primeiro quando as duas chegam juntas:

1. captura o AR (ou o AW e o W, em qualquer ordem) e decodifica o periférico (`decodifica_apb`);
2. **preparação:** liga o `PSEL` do periférico, com endereço, dado, `PWRITE` e `PSTRB` = `WSTRB`;
3. **acesso:** liga o `PENABLE` e espera o `PREADY` do periférico;
4. responde em R ou B, com `SLVERR` se o periférico respondeu `PSLVERR`.

Um endereço sem periférico no APB (um periférico desabilitado no `soc_config.yml`) é respondido com `DECERR`, sem passar pelo APB.

## Interfaces dos subordinados

Primeiro a interconexão mudou sem alterar nenhum periférico: os que falavam o protocolo `vld`/`rdy` entraram por adaptadores. Depois cada periférico ganhou a sua interface definitiva. Os últimos adaptadores, os da ROM e da RAM, saíram com a RAM em bancos.

**Periféricos de controle: subordinados APB nativos.** UART, UART2, GPIO, cartão SD, a configuração do DMA, CLINT, PLIC e o `sysid` têm as portas planas do APB (`psel_i`, `penable_i`, `pwrite_i`, `paddr_i`, `pwdata_i`, `prdata_o`, `pready_o`, `pslverr_o`), ligadas direto às saídas da ponte. Todos seguem o mesmo padrão:

- **sem estados de espera:** `PREADY` fica em 1, e a transação leva os dois ciclos mínimos do APB;
- **leitura registrada na fase SETUP** e apresentada na ACCESS, para que a escolha do registrador não fique no caminho até a ponte. Uma leitura com efeito colateral age na fase ACCESS sobre o valor registrado: o *claim* da PLIC marca como atendido o mesmo ID que devolve, mesmo que a arbitragem mude entre as fases;
- **escrita na fase ACCESS**, uma vez por transação, com efeito visível já na fase SETUP seguinte, mesmo que ela venha colada. Na UART, por isso, o `POP` e o `FLUSH` da FIFO agem no próprio ciclo do ACCESS, e o bit de ocupado já conta o byte recém-escrito.

Antes, o adaptador `apb_to_bus` ligava o `vld` do periférico ao `PSEL and PENABLE`, e o `rdy` registrado do periférico acrescentava um estado de espera. Sem ele, um acesso da CPU a um periférico de controle ficou um ciclo mais curto (de 9 para 8).

**VGA e NPU: subordinados AXI4-Lite nativos.** A VGA aceita o AW e o W juntos, uma escrita por ciclo, e responde em B e R pelos próprios registradores; a única leitura é o VSYNC. A NPU tem um topo AXI4-Lite próprio no submódulo, o `npu_axil`, com leitura e escrita em canais independentes: o DMA pode carregar uma porta da NPU enquanto outro gerenciador esvazia a `O_DATA`, no mesmo ciclo. Veja [NPU](../perifericos/npu.md).

**RAM: subordinado AXI4-Lite nativo.** A porta AXI do `banked_ram` atende a leitura e a escrita em canais independentes, cada uma com o árbitro do banco que pede (veja [RAM em bancos](#ram-em-bancos)). A ROM não tem mais porta no *crossbar*.

## Erros e exceções

| Situação | Quem responde | Na CPU | No DMA |
|---|---|---|---|
| Endereço sem subordinado | *Crossbar* (`DECERR`) | Exceção de acesso | Para e sinaliza erro |
| Periférico desabilitado no `soc_config.yml` | *Crossbar* ou ponte (`DECERR`) | Exceção de acesso | Para e sinaliza erro |
| Erro do próprio periférico | Ponte (`PSLVERR` → `SLVERR`) | Exceção de acesso | Para e sinaliza erro |
| Busca fora de região executável | Roteador | *Instruction access fault* | — |

Na CPU, o erro vira as exceções do RISC-V: *instruction access fault* (`mcause` = 1), *load access fault* (5) e *store access fault* (7). O `mtval` recebe o endereço; na falha de busca, o `mepc` também. Um *load* com erro não escreve no registrador de destino, e nenhum dos dois conta no `minstret`. Antes da versão 2.0, esses acessos eram respondidos com zero, em silêncio.

No *software*, o despachante de traps da HAL chama `hal_irq_exception()` numa exceção síncrona. A versão padrão escreve a causa, o `mepc` e o `mtval` na UART e para o núcleo; um programa pode definir a sua para tratar o erro e continuar (veja `sw/tests/acesso_test.c`).

No DMA, um erro para a transferência: nenhum endereço novo é emitido, as transações pendentes terminam e o bit 3 do registrador de controle (`DMA_CTRL_ERROR`) acende, com a interrupção de fim. `hal_dma_memcpy` e `hal_dma_drain` devolvem `HAL_DMA_ERRO` nesse caso.

## Adicionar um periférico

1. Acrescente o periférico ao `soc_config.yml`, com `bus: apb` para registradores de controle ou `bus: axi` para quem recebe dados em volume, e rode `make soc-config`. O gerador cria o valor no tipo `apb_subordinate_t` (ou `axi_subordinate_t`) e a linha na decodificação.
2. No `soc_top.vhd`, ligue as portas APB do periférico às posições `s_apb_req(APS_X)` e `s_apb_rsp(APS_X)` (ou às `s_axs_req(AXS_X)` e `s_axs_rsp(AXS_X)`, num subordinado AXI4-Lite).

O [tutorial do guia de contribuição](../desenvolvimento/contribuindo.md#tutorial-criando-um-periferico-do-zero) mostra um periférico APB completo, do RTL ao programa de teste.

A arbitragem, a ponte e as respostas de erro valem automaticamente para ele.

## Verificação

Como o Cocotb não acessa *records* pela VPI do GHDL, cada bloco tem um *wrapper* de simulação com portas planas no padrão de nomes do [`cocotbext-axi`](https://github.com/alexforencich/cocotbext-axi) (`sim/soc/wrappers/`). Os testes usam o `AxiLiteMaster` e o `AxiLiteRam` da biblioteca:

| Teste | O que confere |
|---|---|
| `test_axil_crossbar.py` | Decodificação de todas as regiões, `DECERR` (inclusive na região da ROM), transações pendentes em ordem (inclusive trocando de subordinado), concorrência dos três gerenciadores, tráfego aleatório com máscara de bytes contra um modelo e a troca de dono: um gerenciador lendo sem parar não prende a RAM |
| `test_banked_ram.py` | A porta AXI, a porta D (latências e pré-busca), a busca em *pipeline*, D e AXI em bancos diferentes no mesmo ciclo, o rodízio no mesmo banco e tráfego aleatório nas três portas contra um modelo, com a espera máxima da porta D |
| `test_ddr2_cache.py` | A *cache* da DDR2 com o `AxiRam` no lugar do MIG: latência dos acertos da CPU e máscara de bytes, escrita de volta das linhas sujas, DMA com acerto, falta pelo *buffer* de linha e `DECERR`, acerto durante uma falta nas duas direções, busca de instruções como a do núcleo *pipeline* (com os dados no meio e código escrito pela CPU) e tráfego aleatório nas duas portas, com pausas, contra um modelo |
| `ddr2_test.c` (SoC simulado) | `make test-sw-soc SW=ddr2_test DDR2=1 APP_DEFS=-DDDR2_SIM`: o SoC com `G_DDR2 = true` e o `AxiRam` na porta da DDR2 (linhas de endereço, bytes, varredura e DMA); sem `DDR2=1`, a exceção de acesso na região `0xC` |
| `test_axil_to_apb_bridge.py` | Leitura e escrita em cada periférico, fases do APB, `PSTRB` byte a byte, estados de espera, `PSLVERR` → `SLVERR`, `DECERR` sem acesso ao APB e pedidos concorrentes |
| Testes dos periféricos APB (`test_uart_controller.py`, `test_gpio_controller.py`, `test_sd_spi.py`, `test_clint.py`, `test_plic.py`) | Cada periférico pelo gerenciador APB de `sim/soc/apb.py` (`ApbManager`), que conduz as fases SETUP e ACCESS como a ponte; a UART confere as transações de 2 ciclos e uma transmissão por escrita |
| `test_vga_peripheral.py` | A VGA pelo AXI4-Lite: VSYNC, pixel na saída e uma escrita por ciclo, com e sem contrapressão no B |
| `test_dma_controller.py` | Configuração pelo APB, cópias, destino e origem fixos, vazão (0,996 palavra por ciclo em 1024 palavras), no máximo 8 pendentes, erro na leitura e na escrita, CPU congelada |
| `test_acesso.c` (E2E do núcleo) | As três exceções de acesso, com `mcause`, `mtval` e `mepc`, e o `minstret` |
| `test_soc_top.py` | O SoC inteiro: *boot* pela ROM, cópia do programa para a RAM e execução |

Na placa (`sw/tests/`), o `acesso_test.c` confere as exceções de acesso, o `dma_test.c` inclui uma cópia para um endereço sem subordinado, e o `dma_vazao_test.c` mede a vazão do DMA da RAM para a NPU.

## Custo e desempenho

Medidos na Nexys A7 (Vivado 2025.2), com os mesmos programas nas três versões:

| | Barramento antigo | Versão 2.0 | Versão 2.0, NPU AXI4-Lite nativa |
|---|--:|--:|--:|
| LUTs | 12.633 | 12.665 | 12.647 |
| *Flip-flops* | 7.984 | 9.674 | 9.662 |
| Folga de *setup* (WNS) a 100 MHz | +0,006 ns | +0,082 ns | +0,140 ns |
| Vazão do DMA, RAM → NPU, 1024 palavras (`dma_vazao_test`) | 0,991 palavra/ciclo | 0,996 palavra/ciclo | 0,996 palavra/ciclo |
| CPU: *load*/*store* na RAM | 2/1 ciclos | 2/1 ciclos | 2/1 ciclos |
| CPU: referência do `bench_v2` (código na RAM) | 647.787 ciclos | 647.794 ciclos | — |
| `benchmark.c`, NPU alimentada pela CPU (PIO) | 5.904.163 ciclos | 7.215.224 ciclos (+22%) | 7.215.288 ciclos |
| `benchmark.c`, NPU alimentada pelo DMA | 408.675 ciclos | 410.520 ciclos (+0,5%) | 410.584 ciclos |
| `bench_v2` E1 + E5, soma das 52 configurações | 557.233 ciclos | 587.019 ciclos (+5,3%) | 584.062 ciclos (+4,8%) |
| `bench_v2` E5, CNN completa com descritores | 1.657 ciclos | 1.774 ciclos (+7,1%) | 1.773 ciclos |

A CPU rodando da RAM e a vazão do DMA não mudam. O que ficou mais caro é **a CPU acessar periféricos**: um acesso atravessa o roteador do núcleo, os *register slices* do gerenciador e do subordinado e, nos periféricos de controle, as duas fases do APB, e leva de 7 a 9 ciclos (no barramento antigo, a decodificação e a resposta eram combinacionais). Por isso pioram as configurações em que a CPU comanda a NPU registrador por registrador ou lê o resultado palavra por palavra (de 13% a 24% no E1). Com descritores, `outdma` e DMA, a CPU toca na NPU uns 15 vezes por inferência, e sobra um custo fixo de pouco mais de 100 ciclos (os disparos do DMA pela ponte APB, de 37 para 51 ciclos cada). Esse custo é o preço da folga de temporização: sem os *slices* do lado dos subordinados, a síntese não fechava a 100 MHz (WNS de −1,989 ns).

**Esperando por interrupção.** Com `tools/bench_v2.py --irq`, o fim da NPU e do DMA chega por interrupção, com a CPU em `wfi`, sem consultar registradores. Com o mesmo binário nas duas versões:

| `bench_v2` E1 + E5, soma | Barramento antigo | Versão 2.0, NPU nativa |
|---|--:|--:|
| Consultando o registrador | 563.009 ciclos | 587.753 ciclos (+4,4%) |
| Só com interrupção | 675.410 ciclos | 700.404 ciclos (+3,7%) |

Com a correção do `hal_os_sem_take`, que deixou de ler o relógio em esperas sem prazo, a versão 2.0 com interrupção cai para 697.583 ciclos.

Nas duas versões, esperar por interrupção custa uns 19% a mais. Cada interrupção atendida leva cerca de 300 ciclos: o tratador em C (`irq_dispatch_handler`) executa umas 67 instruções, metade delas para salvar e restaurar 16 registradores, e o núcleo multiciclo gasta de 5 a 6 ciclos por instrução. O barramento entra com uns 20 desses ciclos, no *claim* e no *complete* do PLIC. Em camadas curtas, consultar o registrador é mais rápido; a interrupção vale quando a CPU tem outro trabalho a fazer durante o cálculo.

Medido na placa com uma cópia de 1 palavra pelo DMA: consultando o registrador, a CPU vê o fim em 99 ciclos; por interrupção, chega à primeira instrução do *callback* em 248 ciclos e volta ao programa em 487. Com o *claim* e o *complete* `inline` no despachante, o tratador ficou 20 ciclos mais curto. Um tratador em *assembly* não ganharia muito mais: o código que o GCC gera já salva só os 16 registradores que um *callback* em C pode alterar, o mínimo exigido pela convenção de chamada. O que pesa é o número de ciclos por instrução do núcleo multiciclo; o [núcleo *pipeline*](../processador/pipeline.md) é o que reduz esse custo.

A interface nativa da NPU melhora pouco o desempenho (−0,5%): o adaptador `axil_to_bus` já passava o pedido sem registrá-lo, e a resposta registrada existe nas duas versões. O ganho dela é de organização (um adaptador a menos, a NPU reutilizável com AXI padrão) e de concorrência, com leitura e escrita no mesmo ciclo.

**Periféricos com interface nativa.** Sem os adaptadores, cada acesso a um periférico de controle ficou um ciclo mais curto, e o SoC ficou um pouco menor. Com o mesmo binário (já com a correção do `hal_os_sem_take`):

| | Versão 2.0, NPU nativa | Versão 2.0, todos os periféricos nativos |
|---|--:|--:|
| `bench_v2` E1 + E5, consultando o registrador | 587.753 ciclos | 587.311 ciclos (−0,1%) |
| `bench_v2` E1 + E5, só com interrupção | 697.583 ciclos | 696.095 ciclos (−0,2%) |
| `bench_v2` E5, CNN completa com descritores | 1.771 ciclos | 1.757 ciclos (−0,8%) |
| Vazão do DMA, RAM → NPU, 1024 palavras | 0,996 palavra/ciclo | 0,993 palavra/ciclo |
| LUTs / *flip-flops* | 12.647 / 9.662 | 12.577 / 9.648 |
| Folga de *setup* (WNS) a 100 MHz | +0,140 ns | +0,164 ns |

O ganho é pequeno porque a NPU, o periférico mais acessado, já era nativa; sobram os disparos do DMA, o *claim* e o *complete* da PLIC e a UART. A vazão do DMA oscila na terceira casa entre medições (1.028 a 1.031 ciclos para 1024 palavras), sem relação com os periféricos de controle.

Os *flip-flops* a mais são os *register slices* e os contadores de transações pendentes; em troca, a folga de *setup* aumentou.

## A hierarquia de memória

Na v2.5, a RAM foi dividida em 4 bancos, com um árbitro por banco no lugar do antigo multiplexador da porta B; a porta B da Boot ROM saiu do *crossbar* e foi direto ao roteador; o *crossbar* passou a fazer rodízio entre os gerenciadores; e a DDR2 entrou na região `0xC`, com a *cache* dentro do controlador, uma porta para a CPU (direto do roteador) e outra para o DMA (no *crossbar*). Como essas peças funcionam juntas, e como os programas são divididos entre a RAM e a DDR2, está em [Hierarquia de memória](hierarquia.md). As decisões e as medidas de cada etapa estão em [Hierarquia de memória e armazenamento](hierarquia-memoria.md).
