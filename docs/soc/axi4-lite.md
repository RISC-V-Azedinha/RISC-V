# Barramentos AXI4-Lite e APB

!!! abstract "Situação"
    Documento de projeto da versão 2.0, escrito **antes** do RTL. As decisões abaixo orientaram a implementação em quatro etapas: a interconexão e a ponte, os caminhos de alto desempenho, os periféricos e a medição. A interconexão, as transações pendentes do DMA e as interfaces nativas dos periféricos estão implementadas: veja [Interconexão](interconexao.md).

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.5](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC na versão 2.5, que mantém a divisão decidida aqui. O roteador leva as buscas de instrução (IMem) e os acessos de dados (DMem) à RAM por caminhos diretos, cada destino numa saída própria; o resto passa pelo <em>crossbar</em> AXI4-Lite, com registradores (<em>register slices</em>) na saída dos gerenciadores. Os periféricos de controle ficam num barramento APB, atrás de uma ponte. A RAM em bancos e a DDR2 com <em>cache</em>, que vieram depois, seguem a <a href="#5-preparacao-para-a-hierarquia-de-memoria">decisão 5</a>.</figcaption>
</figure>

## Por que mudar

O barramento atual (`vld`/`rdy`, um pedido e uma resposta por subordinado) é simples e rápido: uma leitura na RAM leva 2 ciclos, uma escrita leva 1. O custo é que **tudo é combinacional entre o registrador de um gerenciador e o registrador de um subordinado, e de volta**: endereço do gerenciador → decodificação → arbitragem → subordinado → seleção da resposta → gerenciador, num único ciclo. Esse é o caminho crítico do SoC desde a primeira síntese:

| Síntese | WNS | Pior caminho |
|---|---:|---|
| 01/12/2026, RV32I | +0,018 ns | `U_DMA/r_src_addr` → *crossbar* → `U_DMA/r_fifo_count` |
| 28/12/2026, extensão M | 0,000 ns | `r_PC` → *crossbar* → `U_DMA/r_fifo_count` |
| 28/12/2026, WFI (diretivas padrão) | −0,304 ns | DMA e PLIC → *crossbar* → CPU |
| 28/12/2026, WFI + `r_fifo_room` e `Irq_Req_o` registrados | **+0,006 ns** | (vários, todos pelo *crossbar*) |

Cada bloco novo perto da interconexão tem custado uma rodada de correções pontuais. Uma síntese de teste a 8 ns (125 MHz) termina com WNS de −1,2 ns, concentrado no *crossbar*, na NPU e no estágio EX.

A migração tem três objetivos:

- **Separar pedido e resposta em ciclos diferentes** nos caminhos em que isso não custa desempenho.
- **Adotar as interfaces padrão da Arm** (AMBA AXI4-Lite e APB), para que periféricos e verificação usem ferramentas prontas.
- **Deixar o lugar pronto** para o núcleo com *pipeline*, as *caches*, a MMU e a memória externa.

## Requisitos

1. **Não perder desempenho onde ele importa:** o CPI do núcleo (busca de instruções e *loads*/*stores* na RAM) e a vazão do DMA (hoje 0,916 palavra por ciclo da RAM para a NPU, medida na placa).
2. **Preservar a concorrência:** CPU e DMA acessando subordinados diferentes no mesmo ciclo, como no *crossbar* atual.
3. **Migrar aos poucos:** cada PR deixa o SoC funcionando, com a E2E, a conformidade e os testes de placa passando.
4. **Folga de *setup* maior** que a de antes da migração (+0,006 ns) a 100 MHz, e um caminho para 125 MHz.
5. **Não modificar o submódulo da NPU** sem combinar com o repositório dela: a adaptação fica do lado do SoC.
6. **Servir aos dois núcleos:** o multiciclo e o [*pipeline*](../processador/pipeline.md), que busca instruções e acessa dados ao mesmo tempo.
7. **Não fechar a porta para a hierarquia de memória:** *caches*, MMU e DDR2 entram depois sem refazer a interconexão.

## Por que dividir os barramentos

Um SoC tem dois tipos de tráfego muito diferentes:

- **Dados:** a CPU e o DMA movendo blocos entre a RAM, a NPU e a memória de vídeo. Importam a vazão, a latência e a concorrência: o DMA quer uma palavra por ciclo enquanto a CPU acessa outra coisa.
- **Controle:** a CPU lendo o estado da UART, configurando um temporizador, ligando um LED. São poucos acessos, espaçados, a registradores; alguns ciclos a mais em cada um não mudam nada.

Pôr os dois no mesmo barramento obriga a escolher um protocolo que sirva a ambos, e qualquer escolha custa caro de um lado:

| Um barramento só, para tudo | Consequência |
|---|---|
| Simples, como o `vld`/`rdy` de hoje | O caminho de dados herda a lógica combinacional de todos os subordinados: é o caminho crítico do SoC hoje |
| Completo (AXI) em todos os subordinados | Cada periférico de controle implementa cinco canais e *handshakes* independentes para receber meia dúzia de escritas |

<figure class="ax-figura" markdown>
  ![Um barramento só contra a hierarquia AXI4-Lite e APB](../assets/figuras/barramentos_divisao.svg){ width="100%" }
  <figcaption>(a) Com um barramento só, o <em>crossbar</em> tem uma chave para cada par gerenciador × subordinado e um árbitro por subordinado, e todos os subordinados ficam no mesmo caminho combinacional. (b) Na hierarquia, só quem move dados fica no <em>crossbar</em>; os periféricos de controle ficam num barramento simples, atrás de uma ponte, que conta como um subordinado só.</figcaption>
</figure>

A divisão resolve os dois lados:

1. **Temporização.** O *crossbar* encolhe de 11 subordinados para 5: cada gerenciador passa a ter um multiplexador de resposta de 5 entradas em vez de 11, e a decodificação tem 5 destinos. Além disso, os periféricos de controle ficam espalhados pela FPGA, perto dos pinos que usam (os Pmods, a UART, os LEDs), e os fios até eles são longos. Com a ponte, esses fios começam num registrador e não entram mais no caminho crítico. No relatório de síntese, 79% do atraso do pior caminho de hoje é roteamento.
2. **Área.** Um subordinado APB tem uma máquina de duas fases e poucos sinais; um subordinado AXI4-Lite tem cinco canais com *handshake* próprio. Multiplicado pelos 7 periféricos de controle de hoje e pelos 4 do roteiro (SPI, I²C, *timers*, ID do SoC), a diferença em LUTs e registradores é grande.
3. **Crescimento sem risco.** Um periférico novo no APB não muda o *crossbar*, não acrescenta árbitro e não toca o caminho da CPU e do DMA. Hoje cada periférico novo é um destino a mais no caminho crítico.
4. **Simplicidade.** O subordinado APB é quase o barramento atual (`PSEL`/`PENABLE` fazem o papel do `vld`, e `PREADY` o do `rdy`). Converter um periférico é uma mudança pequena, e o tutorial do guia "Como contribuir" continua acessível para quem está começando.
5. **Isolamento.** Um periférico lento segura o `PREADY` em 0 e ocupa só a ponte. O DMA continua movendo dados entre a RAM e a NPU, e a CPU continua acessando a RAM pelo caminho direto.
6. **Espaço para depois.** Com o APB isolado atrás da ponte, é possível rodá-lo num relógio menor, como os STM32 fazem com o APB1, ou desligar o relógio dos periféricos parados para economizar energia. A v2.0 não faz isso, mas a divisão permite.

**O que custa:**
- **Latência nos acessos de controle:** cerca de 3 ciclos a mais por acesso (veja [Impacto esperado](#impacto-esperado)).
- **Um acesso por vez no APB:** o DMA para um periférico de controle, como uma transmissão longa pela UART, fica limitado pela ponte. A própria UART é milhares de vezes mais lenta, então isso não aparece.
- **Um bloco a mais:** a ponte, que é pequena.

**Quando não dividir:** num SoC mínimo, com uma CPU sem DMA e poucos periféricos (como o PicoRV32 ligado direto à memória), um barramento simples só basta. Foi o caso deste SoC até a v1.x; o DMA, a NPU e o crescimento do roteiro é que tornaram a divisão vantajosa. É a mesma organização dos STM32 (matriz AHB e pontes APB), do Zynq, do PULPino e do OpenTitan.

## Os dois protocolos

O **AXI4-Lite** separa uma transação em canais independentes, cada um com o seu par `VALID`/`READY`. Endereço e dado viajam em canais diferentes, e leitura e escrita não se misturam. É isso que permite registrar cada canal sem perder vazão e ter várias transações em andamento.

<figure class="ax-figura" markdown>
  ![Os cinco canais do AXI4-Lite](../assets/figuras/axi_canais.svg){ width="100%" }
  <figcaption>Os cinco canais do AXI4-Lite: três para a escrita (endereço, dado e resposta) e dois para a leitura (endereço e dado com resposta). A transferência acontece na borda do relógio em que <code>VALID</code> e <code>READY</code> valem 1.</figcaption>
</figure>

O **APB** é um barramento de um acesso por vez, em duas fases: a de preparação, em que o gerenciador seleciona o periférico (`PSEL`) e apresenta o endereço, e a de acesso (`PENABLE`), que dura até o periférico responder `PREADY`.

<figure class="ax-figura" markdown>
  ![Leitura no AXI4-Lite e no APB](../assets/figuras/axi_apb_tempo.svg){ width="100%" }
  <figcaption>(a) Uma leitura no AXI4-Lite: o endereço é transferido no canal AR e, ciclos depois, o dado volta no canal R. (b) Uma leitura no APB, com um estado de espera: o periférico segura <code>PREADY</code> em 0 por um ciclo antes de entregar o dado.</figcaption>
</figure>

## Decisões

### 1. Hierarquia de barramentos: AXI4-Lite para banda, APB para controle

É a organização dos microcontroladores e SoCs comerciais (STM32, Zynq, PULPino, OpenTitan): um barramento rápido para quem move dados e, atrás de uma ponte, um barramento simples para os registradores de controle dos periféricos.

| Barramento | Subordinados | Por quê |
|---|---|---|
| **AXI4-Lite** (*crossbar*) | Boot ROM (dados), RAM (porta do DMA), NPU, VGA e a ponte para o APB. No futuro, a DDR2 | Recebem dados em volume, quase sempre pelo DMA |
| **APB** | UART, UART2, GPIO, cartão SD, configuração do DMA, CLINT, PLIC e a [identificação do SoC](identificacao.md). No futuro, SPI, I²C e timers | Só registradores de controle: um acesso por vez basta |

Os motivos estão em [Por que dividir os barramentos](#por-que-dividir-os-barramentos). As interrupções continuam por fios diretos, fora dos dois barramentos.

O APB fica no mesmo relógio de 100 MHz. Pôr o APB num relógio menor, como nos STM32, exigiria cruzamento de domínio de relógio e fica fora do escopo.

### 2. *Crossbar* AXI4-Lite com arbitragem por subordinado

Cada subordinado do AXI4-Lite tem o seu árbitro, e gerenciadores que miram subordinados diferentes andam em paralelo. No AXI4-Lite, leitura (canais AR e R) e escrita (AW, W e B) são independentes, então **cada subordinado tem um árbitro de leitura e um de escrita**.

| Gerenciador | Canais | Origem |
|---|---|---|
| CPU (dados) | AR, R, AW, W, B | Porta de dados do núcleo, fora da RAM local (decisão 4) |
| DMA leitura | AR, R | Motor de leitura do DMA |
| DMA escrita | AW, W, B | Motor de escrita do DMA |

A **prioridade continua fixa: DMA leitura > DMA escrita > CPU**, com a posse travada até o fim da transação (o *sticky lock* de hoje vira "posse até o *handshake* de R ou de B"). É a política com que o `bench_v2` foi medido; trocá-la mudaria os números do TCC sem necessidade. A CPU raramente disputa um subordinado com o DMA, e na RAM ela tem caminho próprio. Um *generic* `G_ROUND_ROBIN` fica previsto para o árbitro, desligado por padrão.

Um subordinado nativo atende leitura e escrita de gerenciadores diferentes no mesmo ciclo. Atrás da ponte APB, onde só cabe um acesso por vez, a leitura vai primeiro.

### 3. Registradores entre gerenciador e subordinado (*register slices*)

Um *register slice* é um registrador com *skid buffer* em um canal: corta o caminho combinacional e mantém a vazão de uma transferência por ciclo, ao custo de **1 ciclo de latência** por canal registrado.

<figure class="ax-figura" markdown>
  ![Register slice com skid buffer](../assets/figuras/register_slice.svg){ width="680" }
  <figcaption>Um <em>register slice</em>. O registro principal guarda o <code>VALID</code> e o dado; o <code>READY</code> de volta também é registrado. O registro de reserva (<em>skid</em>) guarda o dado que chega no ciclo em que o <code>READY</code> registrado ainda não caiu.</figcaption>
</figure>

**Onde:** na saída de cada gerenciador (pedidos: AR, AW, W) e na entrada de cada gerenciador (respostas: R, B). Com isso, o caminho de hoje se divide em três trechos, cada um começando num registrador:

1. gerenciador → *slice* de pedido (curto);
2. *slice* de pedido → decodificação → arbitragem → subordinado (que registra o pedido);
3. saída registrada do subordinado → seleção da resposta → *slice* de resposta.

**Configurável:** os *generics* `G_SLICE_REQ` e `G_SLICE_RSP` (por gerenciador) e `G_SLICE_SUB` (por subordinado, desligado por padrão) permitem tirar ou acrescentar registros se a síntese pedir. A NPU, fisicamente grande, é candidata ao `G_SLICE_SUB`.

**Custo estimado:** cerca de 70 *flip-flops* por canal de 32 bits com *skid buffer*; perto de 600 FFs para os três gerenciadores (hoje o SoC usa 7.984 de 126.800).

### 4. Interface de memória do núcleo e caminhos diretos

O núcleo deixa de falar com a interconexão. Ele expõe **duas portas de memória independentes**, uma de instruções e uma de dados, com uma interface própria e simples:

- **Pedido:** endereço, dado, máscara de bytes e atributos: busca ou dado, leitura ou escrita e nível de privilégio.
- **Resposta:** dado, pronto e erro.

O multiciclo e o futuro *pipeline* implementam a mesma interface, e tudo do lado do SoC é reaproveitado. As duas portas funcionam ao mesmo tempo, que é o que o *pipeline* precisa: uma busca por ciclo enquanto o estágio MEM acessa dados.

Do lado do SoC, um roteador decide o caminho de cada pedido:

| Porta | Destino | Latência |
|---|---|---|
| Instruções | Porta A da Boot ROM ou da RAM, direto | 1 ciclo até o dado (fixa) |
| Dados na RAM (`0x8`) | Porta B da RAM, direto | Leitura: dado no ciclo seguinte; escrita: no mesmo ciclo |
| Demais dados | Gerenciador AXI4-Lite da CPU | Variável: o núcleo espera o pronto |

É a organização dos núcleos Cortex-M7 e de muitos RISC-V de microcontrolador: memória local de latência fixa (TCM, *tightly coupled memory*) fora do barramento, e o barramento só para o resto. O *pipeline* conta com a latência fixa da RAM local para não perder ciclos; num acesso a periférico, ele para até o pronto, como o multiciclo faz hoje.

A porta B da RAM passa a ter dois usuários: a CPU (direto) e o adaptador AXI da RAM, pelo qual o DMA lê e escreve. Um multiplexador arbitra os dois com a prioridade de hoje (DMA primeiro, com posse travada). A latência da CPU na RAM fica **igual à atual**.

### 5. Preparação para a hierarquia de memória

*Caches* não entram na v2.0, mas a arquitetura reserva o lugar delas. Na v2.5, a RAM foi dividida em bancos e a DDR2 entrou com uma *cache* dentro do controlador, como a figura do começo da página mostra. O funcionamento está em [Hierarquia de memória](hierarquia.md), e as decisões, em [Hierarquia de memória e armazenamento](hierarquia-memoria.md).

O que precisa estar certo desde já:

**Onde fica a *cache*:** dentro do controlador DDR2, do lado da memória, como a *system cache* de muitos SoCs. A CPU chega a ela por uma porta própria, vinda do roteador, e o DMA pelo *crossbar*. Os dois passam pela mesma *cache*, então sempre veem o mesmo dado. A RAM local continua fora dela, como TCM, e os periféricos nunca passam por ela.

O projeto não prevê MMU: o objetivo é rodar aplicações maiores com o FreeRTOS, no modo de máquina, e não o Linux. Por isso não há tradução de endereços nem TLBs ao lado das *caches*.

A interface de memória do núcleo já leva os atributos que a proteção de memória precisa: busca ou dado, leitura ou escrita e privilégio.

**Atributos das regiões (PMA):** o `soc_config.yml` passa a declarar, para cada região, se ela é:
- **executável:** pode ter instruções buscadas;
- **cacheável:** pode ir para a *cache*;
- **idempotente:** ler duas vezes não tem efeito colateral. Uma FIFO de periférico não é: cada leitura consome um dado.

O gerador leva esses atributos para o `soc_map_pkg.vhd` e o `soc_config.h`. Na v2.0 eles já são usados: uma busca numa região não executável gera *instruction access fault* (decisão 7). Depois, dizem de onde a CPU pode buscar instruções na DDR2. É o mecanismo de PMA (*physical memory attributes*) da especificação privilegiada do RISC-V.

**Memória externa:** a região `0xC` (256 MB, `0xC000_0000`–`0xCFFF_FFFF`) fica reservada para a DDR2 de 128 MB da Nexys A7 (veja [DDR2](#ddr2) abaixo). Na Nexys 4, a memória externa é uma PSRAM de 16 MB. A memória externa é lenta, e as *caches* existem por causa dela; a RAM local continua sendo a memória rápida.

**Rajadas no futuro:** o reabastecimento de uma linha de *cache* (*refill*) é o caso típico de rajada AXI4. Quando a DDR2 entrar, o caminho *cache* ↔ MIG, dentro do controlador, é AXI4 completo, com rajadas `INCR` e `WRAP`. O *crossbar* continua AXI4-Lite ([por quê](hierarquia-memoria.md#por-que-o-crossbar-continua-axi4-lite)). Os tipos do barramento em `bus_pkg.vhd` seguem os nomes de sinais do AXI4 desde já, com o AXI4-Lite como subconjunto, para que essa extensão não exija renomear tudo.

**Coerência, por software:**
- **Instruções:** com uma I\$, código escrito na memória (como o programa que o *bootloader* recebe pela UART) só pode ser executado depois de um `fence.i` (extensão Zifencei). Hoje o núcleo trata o `fence.i` como NOP, e o *bootloader* já o executa antes de saltar: sem custo agora e obrigatório depois.
- **Dados e DMA:** sem problema de coerência, porque a CPU e o DMA passam pela mesma *cache*.

#### DDR2

**O controlador.** O Artix-7 não tem controlador de DDR pronto no silício. O IP MIG (*Memory Interface Generator*) da Xilinx gera o controlador e a interface física e oferece uma porta **AXI4 subordinada**. Na configuração de referência da Digilent para a Nexys A7:
- a memória (um chip de 16 bits, 128 MB) roda a 325 MHz;
- o lado do usuário roda a 81,25 MHz (razão 4:1), com 128 bits por ciclo;
- o MIG pede um relógio de referência de 200 MHz, gerado pelo MMCM.

Na energização, o controlador calibra a interface. O *bootloader* espera o sinal de fim da calibração antes de usar a DDR2.

**O problema é a latência, não a banda.** O pico, perto de 1,3 GB/s, é mais do que três palavras de 32 bits por ciclo do SoC: muito além do que uma porta de 32 bits consome. Em compensação, uma leitura avulsa leva da ordem de 20 a 30 ciclos do SoC, contra 1 ou 2 da RAM local.

**Como usar bem:**
1. **A *cache* esconde a latência:** cada falta traz uma linha inteira (32 bytes, ou duas transferências de 128 bits) numa única rajada AXI4. Ela pode já pedir a linha seguinte (pré-busca), porque o código e as cópias costumam ser sequenciais.
2. **128 bits do lado da memória:** a conversão de largura fica dentro do controlador, e o *crossbar* continua com 32 bits.
3. ***Write-back*:** as escritas se acumulam na linha e só vão para a DDR2 quando ela sai da *cache*. Sem isso, cada *store* seria um acesso à DDR2.
4. **Dois relógios:** o SoC fica em 100 MHz e o MIG em 81,25 MHz, com um conversor de relógio AXI (FIFOs assíncronas) entre os dois. Configurar a memória a 400 MHz deixaria o lado do usuário em 100 MHz e eliminaria o conversor; precisa ser validado na placa.
5. **DMA:** várias transações pendentes; na sequência, a *cache* atende uma palavra por ciclo.
6. **Cada memória no seu papel:** código e dados críticos (o *kernel* do RTOS, as pilhas, as rotinas de interrupção) ficam na RAM local; programas e dados grandes vão para a DDR2. A divisão é automática, pelo `link.ld` ([plano](hierarquia-memoria.md#divisao-automatica-entre-a-ram-e-a-ddr2)).

**Dois cuidados:**
- **Simulação:** o MIG é gerado em Verilog, e o GHDL só simula VHDL. Nos testes, a DDR2 vira o modelo AXI4 do `cocotbext-axi` (`AxiRam`) com latência configurável, e o MIG real só roda na placa.
- **BRAM:** a *cache* e os conversores precisam de ~4 BRAM36, e o uso, hoje em ~80%, vai para ~83%. Cabe sem reduzir a RAM local.

### 6. DMA: AXI4-Lite com transações pendentes, não rajadas

O DMA continua **AXI4-Lite**, emitindo um novo endereço por ciclo sem esperar a resposta do anterior (**até 8 transações pendentes por motor**; o projeto previa 4, mas a medida na placa mostrou que 8 são necessárias para cobrir a latência dos *slices*). Rajadas AXI4 ficam de fora nesta versão:

- A vazão que as rajadas trariam já existe: a pré-busca da porta B da RAM e a FIFO do DMA sustentam 0,916 palavra por ciclo hoje. Com transações pendentes suficientes para cobrir a latência dos *slices*, o AXI4-Lite também chega perto de 1 palavra por ciclo.
- Rajadas exigiriam AXI4 completo em todo subordinado que o DMA alcança, ou conversores na frente deles. Elas entram junto com a DDR2 (decisão 5), onde fazem diferença.

Como o AXI4-Lite não tem IDs, as respostas de um gerenciador precisam voltar **em ordem**. A interconexão garante isso com a regra de um destino por vez: cada gerenciador tem um contador de transações pendentes e o subordinado atual, e só troca de subordinado quando o contador chega a zero. O DMA nunca troca de subordinado no meio de uma transferência, então a regra não custa nada a ele.

!!! note "A NPU é subordinado"
    A NPU não acessa a memória sozinha: o DMA a alimenta e lê os resultados pelas portas de FIFO dela. Ela continua subordinado, e o "caminho da NPU" do roteiro é o do DMA até ela.

### 7. Erros: `DECERR`, `PSLVERR` e exceções de acesso

Hoje um acesso a endereço sem subordinado, ou a um periférico desabilitado no `soc_config.yml`, é respondido com `rdy = '1'` e dado zero (`C_BUS_RSP_NONE`). O erro passa despercebido.

| Situação | Resposta | Efeito na CPU | Efeito no DMA |
|---|---|---|---|
| Endereço sem subordinado | `DECERR` (*crossbar*) | Exceção de acesso | Para e sinaliza erro |
| Periférico desabilitado no `soc_config.yml` | `DECERR` (*crossbar* ou ponte) | Exceção de acesso | Para e sinaliza erro |
| Erro do próprio periférico | `PSLVERR` → `SLVERR` na ponte | Exceção de acesso | Para e sinaliza erro |
| Busca fora de região executável | Roteador da decisão 4 | *Instruction access fault* | — |

Na CPU, a resposta de erro vira as exceções do RISC-V:
- **Leitura com erro:** *load access fault* (`mcause` = 5), com o endereço em `mtval`.
- **Escrita com erro:** *store access fault* (`mcause` = 7), com o endereço em `mtval`.
- **Busca de instrução fora de região executável:** *instruction access fault* (`mcause` = 1). Hoje a porta de instruções responde `rdy = '0'` e o núcleo trava.

O núcleo já tem `mtval`; falta só a origem desse valor, já disponível no registrador da ULA no estágio MEM. Leituras com erro devolvem zero, e escritas com erro não têm efeito.

No DMA, um erro para a transferência e acende um bit novo de erro no registrador de estado, com a interrupção de fim de transferência. Na HAL, `hal_dma_memcpy` e `hal_dma_drain` passam a devolver um código de erro (hoje são `void`).

### 8. Ponte AXI4-Lite → APB e migração

`axil_to_apb_bridge.vhd` é um subordinado do *crossbar* e o único gerenciador do APB. Ela decodifica as regiões dos periféricos e conduz as duas fases do APB:
- **Preparação:** `PSEL`.
- **Acesso:** `PENABLE`, até o `PREADY` do periférico.

Uma transação por vez: as leituras vêm de AR e voltam em R; as escritas esperam AW e W, em qualquer ordem, e respondem em B, com `PSTRB` = `WSTRB`.

**Decodificação depois do registrador (v3.0).** A ponte captura o endereço e só no ciclo seguinte (estado `S_DECODE`) escolhe a janela de 4 KB do periférico. A comparação dos bits 27 a 12 sai do caminho que vem do *crossbar*, e `PSEL`, `PADDR` e `PWDATA` saem todos de registradores, que vão longe até os periféricos espalhados pela FPGA. O custo é 1 ciclo a mais por acesso a um periférico de controle, raro diante dos acessos à RAM. As interrupções dos periféricos também passam por um registrador antes da PLIC.

Para migrar sem quebrar nada, cada periférico atual entra no APB por um adaptador `apb_to_bus.vhd`, combinacional e de poucas portas:
- `vld` = `PSEL and PENABLE`;
- `PREADY` = `rdy`;
- `PSLVERR` = '0'.

A **primeira etapa** troca a interconexão e liga todos os periféricos assim, sem alterar nenhum. A **etapa dos periféricos** converte cada um para APB nativo e remove o adaptador dele. Os subordinados do AXI4-Lite seguem um caminho próprio:

- **NPU:** um *wrapper* AXI4-Lite do lado do SoC, sem alterar o submódulo. Sustenta uma palavra por ciclo nas portas de FIFO. É a primeira da fila, porque a vazão do DMA até ela é a que o `bench_v2` mede. *Feito de outro jeito:* o topo AXI4-Lite (`npu_axil`) entrou no próprio submódulo, com o banco de registradores dividido em canais de leitura e de escrita, para que a NPU seja reutilizável fora deste SoC e atenda leitura e escrita no mesmo ciclo.
- **VGA:** um *wrapper* AXI4-Lite com escrita a uma palavra por ciclo. *Feito de outro jeito:* a interface AXI4-Lite entrou no próprio `vga_peripheral`, sem *wrapper*.
- **Boot ROM e RAM:** adaptadores AXI4-Lite das portas B, com a pré-busca de hoje.

**Ordem da conversão dos periféricos:** NPU, VGA, UART e UART2, GPIO, cartão SD, CLINT, PLIC e a configuração do DMA. No fim, o tutorial do guia "Como contribuir" passa a ensinar o subordinado APB. *Feito:* os periféricos de controle respondem sem estados de espera, com a leitura registrada na fase SETUP, e o `apb_to_bus` saiu do projeto.

### 9. Verificação: `cocotbext-axi`

Os testes usam a biblioteca [`cocotbext-axi`](https://github.com/alexforencich/cocotbext-axi): `AxiLiteMaster`, `AxiLiteRam` e, para o APB, um modelo de gerenciador escrito no próprio teste (o protocolo tem duas fases e cabe em poucas linhas). A versão 0.1.28 funciona com o Cocotb 2.0 e 2.1 (conferido); o primeiro passo da interconexão é confirmar o comportamento num teste simples antes de escrever os demais. Como o Cocotb não acessa *records* pela VPI do GHDL, cada bloco tem um *wrapper* de simulação com portas planas no padrão de nomes da biblioteca (`s_axil_awaddr`, `s_axil_awvalid`, …), em `sim/soc/wrappers/`.

| Teste | O que confere |
|---|---|
| Ponte AXI4-Lite → APB | Leitura e escrita, `PSTRB` por byte, AW e W em ordens diferentes, estados de espera com `PREADY`, `PSLVERR` virando `SLVERR` |
| Adaptador APB → barramento atual | Um acesso por transação, sem escrita dupla |
| *Crossbar* | Decodificação, `DECERR`, concorrência em subordinados diferentes no mesmo ciclo, disputa pelo mesmo subordinado (prioridade e posse), ordem das respostas com transações pendentes, tráfego aleatório dos três gerenciadores contra um modelo de referência |
| Roteador e RAM local | Busca e dados em paralelo, disputa da porta B entre CPU e DMA, leitura sequencial com pré-busca |
| CPU | Exceções de acesso (`mcause` 1, 5 e 7 e `mtval`), num programa E2E novo |
| SoC | `soc_top`, conformidade, `make test-rtos-all` e os testes de placa de DMA, NPU e PLIC |

## Impacto esperado

<figure class="ax-figura" markdown>
  ![Caminho de um acesso na versão 2.0](../assets/figuras/caminho_acesso.svg){ width="100%" }
  <figcaption>O caminho de um acesso na v2.0. (a) Um <em>load</em> na RAM local leva 2 ciclos, como hoje. (b) Um <em>load</em> num periférico APB passa pelo <em>register slice</em>, pelo <em>crossbar</em>, pela ponte e pelas duas fases do APB: cerca de 5 ciclos. (c) O DMA pede um endereço por ciclo sem esperar o dado, e a latência dos registradores fica escondida.</figcaption>
</figure>

| Acesso | Hoje | v2.0 | Motivo |
|---|---:|---:|---|
| Busca de instrução | 2 ciclos | 2 ciclos | Porta A direta, sem mudança |
| *Load* na RAM | 2 ciclos | 2 ciclos | Caminho direto |
| *Store* na RAM | 1 ciclo | 1 ciclo | Caminho direto |
| *Load*/*store* na NPU ou na VGA | 2 ciclos | ~4 ciclos | *Slices* de pedido e de resposta |
| *Load*/*store* num periférico APB | 2 ciclos | ~5 ciclos | *Slices*, ponte e as duas fases do APB |
| DMA, primeira palavra | — | +2 ciclos | *Slices* do gerenciador |
| DMA, vazão RAM → NPU | 0,916 palavra/ciclo | ≥ 0,9 palavra/ciclo (meta) | Transações pendentes; NPU no AXI4-Lite |
| Latência de interrupção | igual | igual | Fios diretos, fora dos barramentos |

- **CPI do núcleo:** igual nos programas que rodam na RAM.
  - Um acesso a periférico APB custa ~3 ciclos a mais.
  - Num laço de impressão pela UART, o tempo é dominado pela própria UART.
  - Ler o `mtime` do CLINT (duas palavras) custa ~6 ciclos a mais.
- **`bench_v2`:**
  - A CPU configura a NPU com algumas dezenas de escritas por camada, ~2 ciclos a mais cada, menos de 1% das camadas do E1.
  - O E5 usa descritores (`F_DESC`), que reduzem essas escritas.
  - O DMA domina o resto e não passa pelo APB.
  - Os números reais saem na etapa de medição.
- **Área:** +~600 FFs dos *slices*. O *crossbar* fica menor que o de hoje (5 subordinados em vez de 11); a ponte e o barramento APB são pequenos.
- **Temporização:** nenhum caminho combinacional atravessa a interconexão de gerenciador a gerenciador. A meta da interconexão é WNS > +0,006 ns a 100 MHz; a da etapa de medição, medir a 125 MHz.

## Fora do escopo da v2.0

- **Caches, DDR2 e rajadas AXI4:** a decisão 5 deixa o lugar pronto, e o plano está em [Hierarquia de memória e armazenamento](hierarquia-memoria.md). MMU e modos supervisor e usuário ficaram fora do escopo, porque o projeto não vai rodar o Linux.
- **Núcleo como gerenciador AXI na busca de instruções:** a busca continua direta na porta A. Com a I\$, ela passa a reabastecer linhas pela DDR2.
- **Domínios de relógio:** tudo continua no relógio único de 100 MHz, inclusive o APB.

## Medições de referência (antes da migração)

Registradas para a comparação da etapa de medição, a partir da versão com o WFI e a correção de temporização:

| Item | Valor |
|---|---:|
| WNS (*setup*), 100 MHz | +0,006 ns |
| LUTs / FFs | 12.633 / 7.984 |
| Vazão do DMA RAM → NPU (placa) | 0,916 palavra/ciclo |
| CPI e `bench_v2` (E1 e E5) | a medir no início dos caminhos de alto desempenho, com o mesmo *bitstream* |

## Para estudar

**Especificações (gratuitas, no site da Arm e da RISC-V International)**
- *AMBA AXI Protocol Specification* (Arm IHI 0022): canais, *handshake* `VALID`/`READY`, ordem das respostas e as regras do AXI4-Lite, num capítulo próprio.
- *AMBA APB Protocol Specification* (Arm IHI 0024): curta; as fases de preparação e de acesso, `PREADY` e `PSLVERR`.
- *AMBA AHB Protocol Specification* (Arm IHI 0033): para entender a geração anterior, que ainda aparece em muitos microcontroladores.
- *The RISC-V Instruction Set Manual, Volume II: Privileged Architecture*: PMA, PMP, memória virtual Sv32, modos de privilégio e exceções de acesso.
- O capítulo Zifencei do Volume I da especificação do RISC-V: o `fence.i` antes de executar código recém-escrito.

**Livros**
- Harris & Harris, *Digital Design and Computer Architecture: RISC-V Edition*: o capítulo de sistemas de memória (*caches* e memória virtual) e o de entrada e saída, que mostra um barramento AHB-Lite.
- Patterson & Hennessy, *Computer Organization and Design: RISC-V Edition*, capítulo 5: hierarquia de memória, *caches*, memória virtual e TLB.
- Hennessy & Patterson, *Computer Architecture: A Quantitative Approach*, capítulo 2 e apêndice B: *caches* e memória virtual em profundidade.
- Pasricha & Dutt, *On-Chip Communication Architectures: System on Chip Interconnect*: topologias de barramento, arbitragem e *crossbars* em SoCs.

**Exemplos reais**
- Manual de referência de um STM32 (por exemplo, o RM0090, da família STM32F4): a figura da matriz AHB e das pontes APB é o exemplo clássico de hierarquia de barramentos.
- *Technical Reference Manual* do Cortex-M7: TCM ao lado de *caches* L1 e de uma porta AXI, a organização das decisões 4 e 5.
- [PULP Platform](https://github.com/pulp-platform): o repositório `axi` (interconexão, *register slices*, conversores) e o PULPino, um SoC RISC-V com AXI e APB.
- [OpenTitan](https://opentitan.org/): um SoC RISC-V aberto com *crossbars* hierárquicos (TileLink UL) e documentação de projeto detalhada.
- [verilog-axi](https://github.com/alexforencich/verilog-axi): *crossbar*, *register slices* e conversores AXI4-Lite em Verilog legível, do mesmo autor do `cocotbext-axi`.
- [ZipCPU](https://zipcpu.com/): artigos práticos sobre subordinados AXI4-Lite, *skid buffers* e verificação formal de barramentos.
