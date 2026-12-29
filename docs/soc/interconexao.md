# Interconexão

A interconexão liga os mestres (a CPU e o DMA) aos escravos (as memórias e os periféricos). A partir da versão 2.0, ela tem três partes:

- **Caminhos diretos da CPU:** as buscas de instrução e os acessos de dados à RAM não passam por barramento compartilhado.
- **Crossbar AXI4-Lite:** quem move dados em volume (o DMA e a CPU fora da RAM) e os escravos que recebem esses dados (as portas B da ROM e da RAM, a NPU e a VGA).
- **Barramento APB:** os periféricos de controle (UART, UART2, GPIO, cartão SD, configuração do DMA, CLINT e PLIC), atrás de uma ponte.

Os motivos da divisão e as decisões de projeto estão em [Projeto: AXI4-Lite e APB](axi4-lite.md); esta página descreve o que foi implementado.

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.0](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC na versão 2.0 (<code>soc_top.vhd</code>). O roteador leva as buscas e os dados da RAM por caminhos diretos; o resto passa pelo <em>crossbar</em> AXI4-Lite, com <em>register slices</em> nos mestres, e os periféricos de controle ficam no APB, atrás da ponte.</figcaption>
</figure>

## O caminho de cada acesso

| Acesso | Caminho | Ciclos no estado de memória (medido) |
|---|---|:-:|
| Busca de instrução | Roteador → porta A da ROM ou da RAM | 1 |
| *Load* na RAM | Roteador → porta B da RAM, direto | 2 |
| *Store* na RAM | Roteador → porta B da RAM, direto | 1 |
| *Load* na ROM (dados, ex.: constantes do *bootloader*) | Mestre AXI da CPU → *crossbar* → adaptador da porta B da ROM | 7 |
| *Store* num periférico APB (ex.: UART) | Mestre AXI da CPU → *crossbar* → ponte → APB | 9 |
| DMA | Mestres AXI do DMA → *crossbar* → escravo | Até 1 palavra por ciclo |

Os ciclos foram medidos na simulação do `soc_top` (do `vld` ao `rdy` da porta de dados do núcleo, que fica parado nesse estado). A CPU acessa a RAM com a mesma latência de antes; os acessos a periféricos ficam mais lentos, o que é o preço da divisão: eles são poucos e espaçados.

## Roteador das portas do núcleo

O núcleo tem duas portas de memória independentes, uma de instruções e uma de dados, com a mesma interface: o pedido (`vld`, endereço, dado e máscara de bytes) fica estável até `rdy = 1`, e `err = 1` junto com o `rdy` marca um erro. O `cpu_mem_router.vhd` decide o caminho:

- **Instruções:** vão à porta A da Boot ROM ou da RAM. Uma busca fora de região executável (atributo `exec` do `soc_config.yml`) termina na hora com erro: *instruction access fault*.
- **Dados na RAM** (região `0x8`): vão à porta B da RAM, direto. É a organização de memória local de latência fixa (TCM) dos Cortex-M7 e de muitos núcleos RISC-V de microcontrolador.
- **Demais dados:** viram transações AXI4-Lite no mestre da CPU, um acesso por vez. A resposta de erro (`DECERR` ou `SLVERR`) volta como `err`.

A porta B da RAM tem dois usuários: a CPU, direto, e o adaptador AXI da RAM, pelo qual o DMA lê e escreve. O `bus_mux2.vhd` arbitra os dois com a prioridade de antes da migração (DMA primeiro) e posse travada até o fim do acesso.

## Crossbar AXI4-Lite

O `axil_crossbar.vhd` liga três mestres aos cinco escravos do AXI4-Lite. O índice do mestre é a sua prioridade:

| Índice | Mestre | Canais |
|:-:|---|---|
| 0 | DMA, motor de leitura | AR, R |
| 1 | DMA, motor de escrita | AW, W, B |
| 2 | CPU (dados fora da RAM) | AR, R, AW, W, B |

| Escravo | Regiões | Adaptador (até a #51) |
|---|---|---|
| Boot ROM (porta B) | `0x0` | `axil_to_bus` |
| RAM (porta B, para o DMA) | `0x8` | `axil_to_bus` sem pausa, para a pré-busca |
| VGA | `0x3` | `axil_to_bus` |
| NPU | `0x9` | nenhum: AXI4-Lite nativa (`npu_axil`) |
| Ponte APB | `0x1`, `0x2`, `0x4` a `0x7`, `0xA` | — |

**Decodificação.** A função `decodifica_axi`, gerada a partir do `soc_config.yml`, escolhe o escravo pelos 4 bits mais altos do endereço. As regiões dos periféricos de controle vão todas à ponte. Uma região sem escravo, ou de um escravo AXI desabilitado, é respondida pelo próprio *crossbar* com `DECERR`: a leitura devolve zero, e a escrita não tem efeito.

**Arbitragem.** Cada escravo tem um árbitro de leitura e um de escrita, independentes. Mestres que miram escravos diferentes andam em paralelo (a CPU lendo a ROM enquanto o DMA copia da RAM para a NPU), e a leitura e a escrita do mesmo escravo também. Quando dois mestres disputam o mesmo escravo, ganha o de menor índice; o *generic* `G_ROUND_ROBIN` troca a prioridade fixa por rotativa.

**Transações pendentes e ordem das respostas.** Um mestre pode emitir até 8 transações (`G_MAX_PEND`) sem esperar as respostas. São 8 porque a ida e volta de uma leitura do DMA (*slices* do mestre e do escravo, adaptador e RAM) leva cerca de 7 ciclos: com 4, o DMA esgotava o limite e esperava, e a vazão caía para 4/7 ≈ 0,57 palavra por ciclo. Como o AXI4-Lite não tem IDs, as respostas precisam voltar na ordem dos pedidos, e o *crossbar* garante isso com duas regras:

1. cada mestre guarda o escravo atual e quantas transações tem pendentes nele, e só troca de escravo com o contador em zero;
2. o escravo fica preso ao mestre enquanto houver transação dele pendente.

Assim, cada escravo atende um mestre por vez, e cada mestre recebe as respostas na ordem em que pediu. O DMA nunca troca de escravo no meio de uma transferência, então a regra não lhe custa nada.

**Escrita.** O AW e o W de uma escrita vão ao mesmo escravo e podem ser aceitos em ciclos diferentes. A escrita fica comprometida com o escravo no primeiro dos dois aceites; a outra metade segue para ele, e a próxima escrita do mestre espera.

**Register slices.** O `axil_slice.vhd` é um registrador com *skid buffer*: corta o caminho combinacional nos dois sentidos e mantém uma transferência por ciclo. O *crossbar* os coloca nos pedidos de cada mestre (AR, AW e W, `G_SLICE_REQ`) e nas respostas (R e B, `G_SLICE_RSP`); `G_SLICE_SLV` acrescenta os cinco canais de cada escravo. O `soc_top` liga os três: sem os *slices* dos escravos, a arbitragem do *crossbar* chegava em lógica combinacional ao multiplexador da porta B da RAM e dali ao `rdy` da CPU, um caminho de 16 níveis de lógica que deixava a folga de *setup* em -1,989 ns. Cada *slice* custa um ciclo de latência, que as transações pendentes cobrem no DMA; na CPU, só os acessos fora da RAM ficam dois ciclos mais lentos.

## Ponte AXI4-Lite → APB

A `axil_to_apb_bridge.vhd` é um escravo do *crossbar* e o único mestre do APB. Ela atende uma transação por vez, com a leitura primeiro quando as duas chegam juntas:

1. captura o AR (ou o AW e o W, em qualquer ordem) e decodifica o periférico (`decodifica_apb`);
2. **preparação:** liga o `PSEL` do periférico, com endereço, dado, `PWRITE` e `PSTRB` = `WSTRB`;
3. **acesso:** liga o `PENABLE` e espera o `PREADY` do periférico;
4. responde em R ou B, com `SLVERR` se o periférico respondeu `PSLVERR`.

Um endereço sem periférico no APB (um periférico desabilitado no `soc_config.yml`) é respondido com `DECERR`, sem passar pelo APB.

## Migração: adaptadores para o barramento legado

Na #49 a interconexão mudou sem alterar nenhum periférico. Os que ainda falam o protocolo `vld`/`rdy` (descrito em `bus_pkg.vhd`) entram por adaptadores, que a #51 vai removendo à medida que cada periférico ganha a sua interface nativa:

- **`apb_to_bus.vhd`**, combinacional, um por periférico de controle: `vld = PSEL and PENABLE`, `PREADY = rdy` e `PSLVERR = 0`. O `vld` só existe na fase de acesso, então cai entre dois acessos seguidos, como os periféricos esperam.
- **`axil_to_bus.vhd`**, para a ROM, a RAM e a VGA: o pedido vai direto dos canais AR (ou AW e W) para o escravo, e o READY do canal é o `rdy` dele. Um escravo que responde no mesmo ciclo (a escrita e a pré-busca da RAM) atende uma transação por ciclo. Depois de um acesso que esperou o `rdy`, o adaptador baixa o `vld` por um ciclo (`G_BUBBLE`), porque alguns escravos legados só distinguem dois pedidos seguidos assim; a RAM, que trabalha com `vld` contínuo, usa o adaptador sem essa pausa. O adaptador atende um acesso por vez: leitura e escrita nunca no mesmo ciclo.

A **NPU** dispensa adaptador: o submódulo tem um topo AXI4-Lite próprio, o `npu_axil`, com leitura e escrita em canais independentes. Assim o DMA pode carregar uma porta da NPU enquanto outro mestre esvazia a `O_DATA`, no mesmo ciclo. Veja [NPU](../perifericos/npu.md).

## Erros e exceções

| Situação | Quem responde | Na CPU | No DMA |
|---|---|---|---|
| Endereço sem escravo | *Crossbar* (`DECERR`) | Exceção de acesso | Para e sinaliza erro |
| Periférico desabilitado no `soc_config.yml` | *Crossbar* ou ponte (`DECERR`) | Exceção de acesso | Para e sinaliza erro |
| Erro do próprio periférico | Ponte (`PSLVERR` → `SLVERR`) | Exceção de acesso | Para e sinaliza erro |
| Busca fora de região executável | Roteador | *Instruction access fault* | — |

Na CPU, o erro vira as exceções do RISC-V: *instruction access fault* (`mcause` = 1), *load access fault* (5) e *store access fault* (7). O `mtval` recebe o endereço; na falha de busca, o `mepc` também. Um *load* com erro não escreve no registrador de destino, e nenhum dos dois conta no `minstret`. Antes da versão 2.0, esses acessos eram respondidos com zero, em silêncio.

No *software*, o despachante de traps da HAL chama `hal_irq_exception()` numa exceção síncrona. A versão padrão escreve a causa, o `mepc` e o `mtval` na UART e para o núcleo; um programa pode definir a sua para tratar o erro e continuar (veja `fpga/sw/tests/acesso_test.c`).

No DMA, um erro para a transferência: nenhum endereço novo é emitido, as transações pendentes terminam e o bit 3 do registrador de controle (`DMA_CTRL_ERROR`) acende, com a interrupção de fim. `hal_dma_memcpy` e `hal_dma_drain` devolvem `HAL_DMA_ERRO` nesse caso.

## Adicionar um periférico

1. Acrescente o periférico ao `soc_config.yml`, com `bus: apb` para registradores de controle ou `bus: axi` para quem recebe dados em volume, e rode `make soc-config`. O gerador cria o valor no tipo `apb_slave_t` (ou `axi_slave_t`) e a linha na decodificação.
2. No `soc_top.vhd`, ligue o periférico às posições `s_apb_req(APS_X)` e `s_apb_rsp(APS_X)`. Um periférico ainda no protocolo `vld`/`rdy` entra por um `apb_to_bus`, como os atuais.

A arbitragem, a ponte e as respostas de erro valem automaticamente para ele.

## Verificação

Como o Cocotb não acessa *records* pela VPI do GHDL, cada bloco tem um *wrapper* de simulação com portas planas no padrão de nomes do [`cocotbext-axi`](https://github.com/alexforencich/cocotbext-axi) (`sim/soc/wrappers/`). Os testes usam o `AxiLiteMaster` e o `AxiLiteRam` da biblioteca:

| Teste | O que confere |
|---|---|
| `test_axil_crossbar.py` | Decodificação de todas as regiões, `DECERR`, transações pendentes em ordem (inclusive trocando de escravo), concorrência dos três mestres e tráfego aleatório com máscara de bytes contra um modelo |
| `test_axil_to_apb_bridge.py` | Leitura e escrita em cada periférico, fases do APB, `PSTRB` byte a byte, estados de espera, `PSLVERR` → `SLVERR`, `DECERR` sem acesso ao APB e pedidos concorrentes |
| `test_axil_to_bus.py` | Escravo rápido (uma transação por ciclo) e escravo lento (pausa entre pedidos), um acesso por transação |
| `test_dma_controller.py` | Cópias, destino e origem fixos, vazão (0,996 palavra por ciclo em 1024 palavras), no máximo 8 pendentes, erro na leitura e na escrita, CPU congelada |
| `test_acesso.c` (E2E do núcleo) | As três exceções de acesso, com `mcause`, `mtval` e `mepc`, e o `minstret` |
| `test_soc_top.py` | O SoC inteiro: *boot* pela ROM, cópia do programa para a RAM e execução |

Na placa (`fpga/sw/tests/`), o `acesso_test.c` confere as exceções de acesso, o `dma_test.c` inclui uma cópia para um endereço sem escravo, e o `dma_vazao_test.c` mede a vazão do DMA da RAM para a NPU.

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

A CPU rodando da RAM e a vazão do DMA não mudam. O que ficou mais caro é **a CPU acessar periféricos**: um acesso atravessa o roteador do núcleo, os *register slices* do mestre e do escravo e, nos periféricos de controle, as duas fases do APB, e leva de 7 a 9 ciclos (no barramento antigo, a decodificação e a resposta eram combinacionais). Por isso pioram as configurações em que a CPU comanda a NPU registrador por registrador ou lê o resultado palavra por palavra (de 13% a 24% no E1). Com descritores, `outdma` e DMA, a CPU toca na NPU uns 15 vezes por inferência, e sobra um custo fixo de pouco mais de 100 ciclos (os disparos do DMA pela ponte APB, de 37 para 51 ciclos cada). Esse custo é o preço da folga de temporização: sem os *slices* do lado dos escravos, a síntese não fechava a 100 MHz (WNS de −1,989 ns).

**Esperando por interrupção.** Com `tools/bench_v2.py --irq`, o fim da NPU e do DMA chega por interrupção, com a CPU em `wfi`, sem consultar registradores. Com o mesmo binário nas duas versões:

| `bench_v2` E1 + E5, soma | Barramento antigo | Versão 2.0, NPU nativa |
|---|--:|--:|
| Consultando o registrador | 563.009 ciclos | 587.753 ciclos (+4,4%) |
| Só com interrupção | 675.410 ciclos | 700.404 ciclos (+3,7%) |

Com a correção do `hal_os_sem_take`, que deixou de ler o relógio em esperas sem prazo, a versão 2.0 com interrupção cai para 697.583 ciclos.

Nas duas versões, esperar por interrupção custa uns 19% a mais. Cada interrupção atendida leva cerca de 300 ciclos: o tratador em C (`irq_dispatch_handler`) executa umas 67 instruções, metade delas para salvar e restaurar 16 registradores, e o núcleo multiciclo gasta de 5 a 6 ciclos por instrução. O barramento entra com uns 20 desses ciclos, no *claim* e no *complete* do PLIC. Em camadas curtas, consultar o registrador é mais rápido; a interrupção vale quando a CPU tem outro trabalho a fazer durante o cálculo.

A interface nativa da NPU melhora pouco o desempenho (−0,5%): o adaptador `axil_to_bus` já passava o pedido sem registrá-lo, e a resposta registrada existe nas duas versões. O ganho dela é de organização (um adaptador a menos, a NPU reutilizável com AXI padrão) e de concorrência, com leitura e escrita no mesmo ciclo.

Os *flip-flops* a mais são os *register slices* e os contadores de transações pendentes; em troca, a folga de *setup* aumentou.
