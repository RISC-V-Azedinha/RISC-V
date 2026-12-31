# Hierarquia de memória e armazenamento

Esta página explica **por que** a memória do SoC é organizada como é: os objetivos, cada decisão com as alternativas que ela descartou, como cada bloco foi construído, como foi verificado e quanto custa em área, em temporização e em desempenho. O funcionamento do dia a dia (o caminho de cada acesso, o que o *linker* põe em cada memória e as orientações para quem programa) está em [Hierarquia de memória](hierarquia.md). O uso do cartão pelo software está em [Armazenamento no cartão](../software/armazenamento.md).

## Objetivos

1. **A CPU não esperar o DMA.** A CPU e o DMA são os dois gerenciadores do barramento; a NPU é subordinada e recebe os dados pelo DMA. Com uma porta de dados única na RAM, os *loads* e *stores* da CPU esperavam enquanto o DMA copiava.
2. **Rodar aplicações maiores com o FreeRTOS.** Toda a memória interna é BRAM: 256 KB de RAM, com a FPGA já perto de 80% de ocupação de BRAM. A Nexys A7 tem 128 MB de DDR2 que não eram usados.
3. **Usar o cartão microSD como a *flash* de um microcontrolador:** iniciar sem o computador, ter um sistema de arquivos que o computador lê e guardar dados que sobrevivem ao reinício.
4. **Não deixar nada mais lento.** O que rodava da RAM continua rodando com a mesma latência, e o SoC fecha a 100 MHz com folga de pelo menos +0,2 ns.

Fica fora do escopo rodar o Linux: não há MMU, modos supervisor e usuário nem tabelas de página. O núcleo roda só no modo de máquina, com o FreeRTOS.

## A arquitetura

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.5](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC na versão 2.5. A Boot ROM, a RAM em 4 bancos e o controlador DDR2 ficam na coluna das memórias. A CPU chega às três por caminhos diretos do roteador; o DMA chega à RAM e à DDR2 pelo <em>crossbar</em>. A <em>cache</em> de 8 KB fica dentro do controlador DDR2.</figcaption>
</figure>

A organização segue a dos microcontroladores que rodam FreeRTOS com memória externa, como o STM32H7 e o ESP32:

- **Memória interna de latência fixa** (a RAM em BRAM) para o que é crítico: interrupções, o núcleo do sistema operacional, as pilhas e os *buffers* do DMA.
- **Memória externa grande, com *cache*** (a DDR2) para o resto: código, constantes e dados grandes.
- **Armazenamento** (o cartão) para o programa, os arquivos e os dados persistentes.

As três decisões que definem o desenho:

1. **A RAM e a DDR2 são ligadas do mesmo jeito.** Cada uma tem uma porta para a CPU, direto do roteador dela, e uma porta para o DMA, no *crossbar*. A CPU nunca disputa uma fila com o DMA, e um acesso dela não atravessa o *crossbar*.
2. **A *cache* fica dentro do controlador DDR2, e não na CPU.** Quem acessa a DDR2 (a CPU ou o DMA) passa sempre pela mesma *cache*. Não há cópias da mesma linha em lugares diferentes, então não existe problema de coerência para o software resolver.
3. **Nenhum gerenciador tem prioridade fixa.** Os árbitros dos bancos da RAM, das portas da *cache* e do *crossbar* fazem rodízio, e a espera de cada um é limitada.

### O mapa de memória

O espaço de 32 bits é dividido em 16 regiões de 256 MB, escolhidas por `addr[31:28]`. Cada memória ocupa uma região inteira, e os periféricos dividem as regiões `0x1` e `0x2` em janelas ([Memória e DMA](memoria-dma.md#decodificacao-de-enderecos)):

| Região | Conteúdo | Tamanho | Atributos |
|---|---|---|---|
| `0x0` | Boot ROM | 8 KB | executável |
| `0x1` | periféricos de controle (APB), em janelas de 4 KB | — | — |
| `0x2` | VGA e NPU (AXI) | — | — |
| `0x8` | RAM (BRAM, 4 bancos) | 256 KB (configurável no `soc_config.yml`) | executável, idempotente |
| `0xC` | DDR2 | 128 MB, só na Nexys A7 | executável, cacheável, idempotente |

A DDR2 ocupa `0xC000_0000`–`0xC7FF_FFFF`. O controlador recebe só o deslocamento `addr[26:0]`, e os outros 128 MB da região respondem com erro de decodificação. Cada acesso tem um destino só, decidido por `addr[31:28]`:

| Quem acessa | `0x0` Boot ROM | `0x8` RAM | `0xC` DDR2 | Demais regiões |
|---|---|---|---|---|
| Busca da CPU | porta A da ROM | porta A da RAM | porta de busca da *cache* | erro: busca fora de região executável |
| Dados da CPU | porta B da ROM | porta B do banco, pelo árbitro | porta de dados da *cache* | *crossbar* AXI4-Lite |
| DMA | erro (`DECERR`) | *crossbar* → porta B do banco, pelo árbitro | *crossbar* → porta do DMA na *cache* | *crossbar* AXI4-Lite |

### Por que o crossbar continua AXI4-Lite

As rajadas só fazem diferença perto da DRAM. Ler uma palavra avulsa da DDR2 custa quase o mesmo que ler uma linha inteira, porque o tempo vai em abrir a linha da memória e em cruzar os relógios. Por isso as rajadas existem onde a DRAM está: entre a *cache* e o MIG, dentro do controlador, onde cada falta traz uma linha inteira numa rajada AXI4. Do lado do *crossbar*, os acessos são de uma palavra, mas um gerenciador pode ter várias leituras pendentes. Com a linha já na *cache*, ele recebe uma palavra por ciclo, quase o mesmo que uma rajada.

Passar o *crossbar* para AXI4 completo traria as rajadas e os IDs de transação, com um custo alto:

- o *crossbar*, a ponte APB, a RAM, a ROM, a NPU e a VGA teriam de aceitar rajadas, ou ganhar conversores na frente;
- o DMA teria de passar a emitir rajadas.

E o ganho seria pequeno:

- **a CPU não usa rajadas:** cada *load*, *store* ou busca é uma palavra;
- **o DMA já chega perto de 1 palavra por ciclo** em AXI4-Lite, com até 8 transações pendentes;
- **onde as rajadas fazem diferença, elas já existem**, entre a *cache* e o MIG.

Os tipos do `bus_pkg.vhd` já seguem os nomes do AXI4, para a extensão ficar fácil se um dia valer a pena. O que mais aumentaria a banda do barramento seria alargar os dados de 32 para 64 bits, e as medidas não pedem isso.

## RAM em bancos

### Organização

A RAM (`rtl/soc/banked_ram.vhd`) tem 256 KB em 4 bancos **entrelaçados por palavra**. O banco é `addr[3:2]`, e a linha dentro do banco é `addr[17:4]`. Palavras seguidas ficam em bancos seguidos: uma varredura sequencial do DMA passa pelos quatro bancos, e a chance de cruzar com a CPU no mesmo banco, no mesmo ciclo, é de 1 em 4.

Cada banco é uma BRAM de duas portas:

- **Porta A:** só a busca de instruções da CPU. Todos os bancos leem a mesma linha, e a resposta sai do banco da palavra pedida. A busca nunca espera ninguém.
- **Porta B:** um árbitro por banco escolhe, a cada ciclo, entre três clientes:
    - os dados da CPU (porta D), que chegam pelo roteador;
    - a leitura do *crossbar* (canais AR e R);
    - a escrita do *crossbar* (canais AW, W e B).

A interface AXI da RAM **separa a leitura da escrita**. Numa cópia RAM → RAM, a leitura e a escrita do DMA vão a bancos diferentes no mesmo ciclo, em vez de se alternarem numa porta só.

O entrelaçamento não acrescenta nível lógico à leitura. Uma RAM de 256 KB já é um multiplexador entre várias colunas de BRAM; os bancos mudam só quais bits do endereço escolhem a coluna.

### As portas da entidade

A RAM é uma entidade só. Por fora, ela tem as duas ligações da figura: o roteador da CPU (portas I e D, com o protocolo `vld`/`rdy` do `bus_pkg.vhd`) e uma porta subordinada AXI4-Lite no *crossbar*.

| Porta | Uso | Operações | Latência sem disputa |
|---|---|---|---|
| I | busca da CPU | leitura | dado no ciclo seguinte, fixa |
| D | dados da CPU | leitura e escrita, com máscara de bytes | leitura no ciclo seguinte; escrita no mesmo ciclo |
| AXI-L | leitura pelo *crossbar* | leitura | uma por ciclo, mais a latência dos *register slices* |
| AXI-E | escrita pelo *crossbar* | escrita, com máscara de bytes | uma por ciclo |

***Generics*:**

- `G_ADDR_WIDTH`: o número de palavras, em bits (16 = 256 KB);
- `G_PIPE_A`: a busca em *pipeline*, um pedido por ciclo (núcleo *pipeline*), ou com o pedido estável até o `rdy` (núcleo multiciclo).

**Pré-busca na porta D.** No ciclo da resposta de uma leitura em A, o banco seguinte lê A+4, se estiver livre. Uma leitura de A+4 logo em seguida responde na hora. A pré-busca tem prioridade mais baixa que os três clientes e fica fora do rodízio. A comparação do endereço com a pré-busca decide só o `rdy` e não entra no caminho do endereço das BRAMs, que é o caminho crítico.

### Arbitragem na porta B

O algoritmo é **rodízio** (*round-robin*): quem acabou de ser atendido vai para o fim da fila.

```text
a cada ciclo, em cada banco b:
  pedidos = portas com vld = 1 e banco(endereço) = b      (D, AXI-L, AXI-E)
  se houver pedidos:
      vence o primeiro pedido depois do último atendido,
      na ordem circular D → AXI-L → AXI-E → D
      último atendido = vencedor
  rdy = 1 só para quem venceu
```

- **Sem disputa, nada muda:** com um cliente só, cada acesso é atendido no ciclo em que chega.
- **Espera máxima de 2 ciclos,** quando as outras duas portas pedem o mesmo banco no mesmo ciclo.
- **Por que não prioridade fixa:** com prioridade para a CPU, o DMA pararia enquanto ela acessasse o mesmo banco; com prioridade para o DMA, a CPU pararia durante uma cópia, que era o problema original.
- **Colisão de endereço:** a CPU buscando uma instrução (porta A) no endereço que o DMA escreve (porta B), no mesmo ciclo, é código sendo modificado enquanto roda. Quem carrega código executa `fence.i` antes de saltar para ele.

**Resultado:** no `ram_concorrencia_test`, a CPU fica só 2% mais lenta com o DMA copiando para a RAM ao mesmo tempo. O CPI do `cpi_bench` (rv32im) caiu de 1,36 para 1,33, porque os *loads* da ROM e as leituras sequenciais ficaram mais rápidos.

**Temporização:** o árbitro fica no caminho do endereço da porta B, que vem do registrador EX/MEM do núcleo. Na primeira síntese, a comparação da pré-busca estava nesse caminho, e a folga ficou em −0,191 ns. Tirá-la de lá fechou a temporização sem registrar a decisão do árbitro, que custaria um ciclo, e sem trocar o entrelaçamento por palavra por um por bloco, que deixaria a disputa depender de onde o *linker* põe cada coisa.

## Boot ROM direto ao roteador

O DMA nunca lê a ROM. Por isso a porta B dela, usada pelos *loads* do *bootloader* (mensagens e tabelas), vai direto ao roteador da CPU, como a porta D da RAM. Uma leitura de dados na região `0x0` responde no ciclo seguinte, em vez de cruzar o *crossbar*. No `soc_config.yml`, a ROM tem `bus: cpu`, e um acesso do DMA à região `0x0` responde `DECERR`.

A ROM tem 8 KB (2 BRAM36). O *bootloader* tem 4,6 KB desde que ganhou o carregador de imagens segmentadas, que não coube nos 4 KB de antes.

## Rodízio no crossbar

O *crossbar* (`axil_crossbar.vhd`) faz rodízio entre os gerenciadores em cada subordinado. Como o AXI4-Lite não tem IDs, cada subordinado fica preso a um gerenciador enquanto houver transação dele pendente. Um DMA copiando em sequência mantém sempre algumas transações pendentes; sem cuidado, o subordinado nunca seria liberado, e a CPU esperaria a cópia inteira para acessar, por exemplo, a NPU.

Por isso, quando outro gerenciador espera pelo mesmo subordinado, o dono atual para de receber pedidos novos. As transações pendentes dele terminam, e o subordinado passa para o próximo da fila. A troca custa a ida e a volta de uma transação (uns 7 ciclos), e cada gerenciador espera no máximo as transações pendentes do outro.

## DDR2

### O subsistema

O Artix-7 não tem controlador de DDR no silício. O IP MIG da Xilinx gera o controlador e a interface física, numa configuração adaptada da referência da Digilent para a Nexys A7:

- o chip de 16 bits roda a 325 MHz;
- o lado do usuário roda a 81,25 MHz, com uma interface AXI4 de 128 bits;
- o relógio de referência de 200 MHz vem de um MMCM.

Um conversor de relógio AXI4 da Xilinx, com FIFOs assíncronas em LUTRAM, liga o MIG aos 100 MHz do SoC. O MIG e o conversor ficam no topo da placa (`rtl/fpga/nexys_a7_top.vhd`), fora do `soc_top`: são IPs em Verilog, só da síntese. A *cache* fica dentro do `soc_top`, em VHDL, e é simulada de verdade. Na simulação, o MIG vira o modelo `AxiRam` do `cocotbext-axi`, com latência configurável.

### Calibração e reset

Ao ligar, o MIG calibra a interface; na Nexys A7, isso leva uns 230 µs. O bit 0 do registrador `STATUS` do [`sysid`](identificacao.md) diz quando a calibração terminou, e o *bootloader* espera esse bit antes de gravar um segmento na DDR2.

O MIG só é reiniciado quando o MMCM perde o *lock*: ao ligar a placa ou programar a FPGA. Um reset da CPU (botão, `upload.py` ou depurador) não apaga a DDR2. O conteúdo sobrevive ao reset, como numa placa com memória externa. O estágio 2 do boot e o teste de queda do LittleFS dependem disso.

### Nexys 4: sem DDR2, decidido pela placa

A Nexys 4 tem outra memória externa (Cellular RAM de 16 MB). A DDR2 sai da síntese sem ninguém mexer no `soc_config.yml`:

- o `board.tcl` define `hasDdr2` para cada placa, e o `build.tcl` passa o valor ao `soc_top` como o *generic* `G_DDR2`. Com `G_DDR2 = false`, a *cache* e o MIG não são gerados, e o XDC da placa não tem os pinos;
- a região `0xC` continua no mapa, mas sem subordinado: um acesso volta com `DECERR` e vira exceção de acesso;
- o bit da DDR2 no `FEATURES` do `sysid` fica em 0, e o software descobre na partida se ela existe;
- um programa dividido entre a RAM e a DDR2 é recusado pelo *bootloader* com `segmento invalido`, em vez de travar a placa.

## A cache da DDR2

### Parâmetros

| Parâmetro | Valor |
|---|---|
| Tamanho | 8 KB de dados, mapeamento direto |
| Linha | 32 bytes (8 palavras, 2 batidas de 128 bits do MIG), 256 linhas |
| Divisão do endereço (27 bits) | *tag* `[26:13]`, linha `[12:5]`, batida `[4]`, palavra `[3:2]`, byte `[1:0]` |
| Dados | 4 BRAM36 de 512 × 32, uma por faixa de 32 bits da batida, com escrita por byte; as duas portas da BRAM leem e escrevem 128 bits |
| *Tags* | LUTRAM de 256 × 14, com duas leituras; bits de válida e suja em *flip-flops* |
| Política | *write-back* com *write-allocate* para a CPU; sem alocação para o DMA |
| Rajadas até o MIG | `INCR` de 2 batidas; IDs AXI4 0 (CPU) e 1 (DMA) |

### As três portas

- **Dados da CPU,** direto do roteador, com o protocolo `vld`/`rdy`:
    - um acerto, leitura ou escrita, responde no ciclo seguinte;
    - numa falta, a linha antiga volta para a DDR2 se estiver suja, a nova vem numa rajada, e o pedido, que continua na porta, acerta. Uma falta custa uns 40 ciclos (39 na simulação, com a linha antiga limpa).
- **Busca de instruções,** direto do roteador, só de leitura. Usa a porta A da BRAM e a mesma máquina de falta dos dados da CPU, com prioridade menor que eles, porque o dado é de uma instrução mais antiga. Um acerto responde no ciclo seguinte, um pedido por ciclo, como a RAM. A busca aproveita o protocolo do núcleo *pipeline*, em que um pedido sem resposta no ciclo seguinte é refeito: uma busca não atendida (por uma falta, ou porque os dados usaram a BRAM naquele ciclo) fica sem resposta e volta, e a *cache* não precisa guardar pedidos de busca. O núcleo multiciclo segura o pedido até a resposta.
- **DMA,** subordinado AXI4-Lite no *crossbar*. Usa a porta B da BRAM e **não aloca linhas**:
    - leitura que acerta: sai da *cache*, então o dado que a CPU acabou de escrever chega certo;
    - leitura que falta: a linha vem numa rajada para um ***buffer* de linha** à parte, e as leituras seguintes da mesma linha saem dele;
    - escrita que acerta: vai para a *cache*, e a linha fica suja;
    - escrita que falta: vai direto para a DDR2, uma batida com máscara de bytes (`WSTRB`).

**Por que o DMA não aloca:** copiar megabytes de pesos por uma *cache* de 8 KB expulsaria todo o código e os dados da CPU. Com o *buffer* de linha, uma cópia grande passa pela *cache* sem mexer no que a CPU está usando.

**Acerto durante uma falta (*hit-under-miss*).** Cada porta tem a sua máquina de falta. Enquanto uma porta espera a linha dela chegar da DDR2, a outra continua sendo atendida nos acertos. Os canais AR e AW/W até o MIG são divididos em rodízio entre as duas máquinas, e as respostas voltam pelo ID da transação.

**Por que uma porta própria para a CPU.** Numa porta AXI4-Lite só, as respostas voltam na ordem dos pedidos, porque não há IDs: um acerto da CPU teria de esperar a falta do DMA que chegou antes dele. Com portas separadas, cada um tem a sua fila. De quebra, a CPU não atravessa o *crossbar*, e um acerto custa 1 ciclo em vez de uns 5.

### Coerência

A CPU e o DMA passam pela mesma *cache*, e o software não limpa nem invalida nada. O controlador garante a ordem dos acessos:

- o DMA só escreve direto na DDR2 com a máquina da CPU parada, e a CPU só começa uma falta com o DMA fora de uma escrita. O preenchimento de uma linha nunca lê a DDR2 antes de uma escrita do DMA que veio antes;
- enquanto a linha antiga volta para a DDR2, o DMA não escreve nela; durante o preenchimento, a linha fica inválida, e uma escrita do DMA espera;
- o *buffer* de linha do DMA é descartado quando alguém escreve na linha dele;
- as duas portas nunca usam o mesmo endereço da BRAM no mesmo ciclo: a CPU espera um ciclo.

A única regra para o software vale para qualquer RISC-V: **código escrito na memória como dado precisa de um `fence.i` antes de rodar**, por causa das instruções que o *pipeline* já buscou. Os carregadores (o *bootloader* e o estágio 2) já fazem isso antes de saltar.

### Erros

O MIG sempre responde `OKAY`, então a porta de dados da CPU não tem sinal de erro. Um endereço além dos 128 MB nunca chega à *cache*: o roteador manda os acessos da CPU fora da faixa ao *crossbar*, que responde `DECERR`, e o DMA recebe `DECERR` na própria porta.

### Decisões de temporização

A *cache* fica no caminho entre o registrador EX/MEM do núcleo e o PC, que é o caminho crítico do SoC. As decisões que a fizeram caber nos 10 ns:

- **A escrita que acerta responde no ciclo seguinte,** e não no mesmo ciclo como na RAM. Com a resposta no mesmo ciclo, o `rdy` passava pela leitura da LUTRAM das *tags* e pela comparação antes de chegar ao núcleo: WNS de −0,471 ns.
- **A comparação da *tag* não chega aos pinos da BRAM:** a escrita que acerta é registrada e grava a BRAM no ciclo seguinte, que já era o da resposta.
- **A leitura da BRAM é feita sempre** que a máquina está livre; o acerto só decide se a resposta vale.
- **A falta é registrada:** a máquina sai do repouso no ciclo seguinte, já sabendo se a linha precisa voltar à DDR2. Custa um ciclo numa falta de uns 40.
- **Os bits de suja são gravados um ciclo depois,** de registradores.
- **O DMA também compara a *tag* num ciclo e usa o resultado no seguinte.** Custa um ciclo por palavra que ele lê da DDR2.
- **Os multiplexadores do roteador** que devolvem o dado ao núcleo são AND-OR com seleção registrada ou exclusiva, sem cadeia de prioridade.

### Por que mapeamento direto, sem bancos e sem L1

- **Mapeamento direto, 8 KB:** com o código e os *buffers* da CNN, as medidas não pedem mais. Duas vias com LRU de 1 bit ficam como opção se um programa sofrer com conflitos.
- **Sem bancos:** na RAM, os bancos deixam a CPU e o DMA acessarem ao mesmo tempo. Na *cache*, o gargalo é a falta, que espera a DDR2. Bancos só acelerariam os acertos simultâneos, que já são rápidos, e exigiriam mais máquinas de falta disputando a mesma DDR2.
- **Sem L1 de instruções no roteador:** a busca na *cache* da DDR2 já responde no ciclo seguinte num acerto, como a BRAM. Um laço rodando da DDR2 leva 4.012 ciclos contra 4.011 da RAM. Uma L1 só ajudaria código que não cabe nos 8 KB.
- **Sem L1 de dados na CPU:** uma L1 na CPU criaria uma segunda cópia das linhas, e o DMA, que não passa por ela, deixaria de ver os dados certos. Seriam necessárias instruções de manutenção de *cache* (Zicbom) e regras na HAL. Com a *cache* no controlador, nada disso existe.
- **Melhorias possíveis, se as medidas pedirem:** pré-busca da linha seguinte no *buffer* do DMA e para a CPU, um *buffer* para a linha antiga (buscar a nova antes de escrever a velha) e a escrita de linha inteira sem leitura, quando o DMA escreve 8 palavras seguidas.

### Desempenho medido

Na Nexys A7, com o núcleo *pipeline* a 100 MHz, comparando com um controlador sem *cache*, que fazia cada acesso numa transação AXI4 de uma batida e atravessava o conversor de relógio duas vezes:

| Medida | Sem *cache* | Com a *cache* |
|---|---:|---:|
| Escrita sequencial da CPU, por palavra (com o laço) | 40,6 ciclos | 24,2 ciclos |
| Leitura sequencial da CPU, por palavra (com o laço) | 69,0 ciclos | 22,8 ciclos |
| DMA DDR2 → RAM, 4.096 palavras | 203.580 ciclos (49,7 por palavra) | 42.432 ciclos (10,4 por palavra) |
| Soma de 1.024 palavras já na *cache* | — | 6.149 ciclos (na RAM: 5.124) |
| Laço de 3 instruções, 1.000 voltas, rodando da DDR2 | — | 4.012 ciclos (na RAM: 4.011) |

Numa varredura sequencial, cada linha de 8 palavras custa uma falta, e a linha antiga, suja, volta para a DDR2 antes: é o pior caso da *cache*. O DMA, com uma rajada por linha no *buffer*, fica 4,8 vezes mais rápido que sem a *cache*.

### Custo em área

| Bloco | LUTs | *Flip-flops* | BRAM36 |
|---|---:|---:|---:|
| *Cache* da DDR2 | ~1.460 (160 de LUTRAM) | ~1.050 | 4 |
| MIG | ~3.920 | ~3.600 | 0 |
| Conversor de relógio AXI4 | ~420 | ~1.150 | 0 (FIFOs em LUTRAM) |

O orçamento de BRAM da Nexys A7:

| Bloco | BRAM36 |
|---|---:|
| RAM principal (256 KB) | 64 |
| *Cache* da DDR2 | 4 |
| Memória de vídeo, NPU, DMA e Boot ROM | 44,5 |
| **Total (de 135)** | **112,5 (83%)** |

Se um dia faltar BRAM, há duas saídas, nesta ordem: dimensionar a memória de vídeo pelas 76.800 posições que ela usa, e diminuir a RAM no `soc_config.yml`. Os números completos estão em [Resultados da síntese](../desenvolvimento/resultados-sintese.md).

## Divisão automática entre a RAM e a DDR2

Quem escreve o programa não precisa escolher onde as coisas ficam. As decisões:

- **Dois *linker scripts*, escolhidos pelo tamanho.** O `make sw-fpga` liga com o `link.ld`, que põe tudo na RAM e roda nas duas placas. Se o *linker* acusar que a região `ram` estourou, o `makefile` avisa e liga de novo com o `link_ddr2.ld` (`MEM=auto`). `MEM=ram` e `MEM=ddr2` forçam um dos dois. O GNU `ld` não transborda uma região para outra sozinho, então a escolha é pelo programa inteiro. O PlatformIO faz o mesmo com `board_build.mem`.
- **O que precisa de latência fixa fica na RAM:** a entrada do programa, os tratadores de *trap* e as interrupções, o núcleo do FreeRTOS com o *heap* (e com ele as pilhas das tarefas e os objetos do *kernel*), a pilha das interrupções, os dados pequenos e a pilha do `main`. O resto vai para a DDR2.
- **O núcleo do FreeRTOS é reconhecido pelos nomes,** e não pelos arquivos. Com `-ffunction-sections` e `-fdata-sections`, cada função e variável tem uma seção com o próprio nome (`.text.xTaskCreate`, `.bss.ucHeap`), e o `link_ddr2.ld` escolhe pelos prefixos do *kernel* (`x`, `v`, `pv`, `ux`, `ul`, `prv`). Assim a regra não depende de onde os arquivos estão nem de como o *build* os organiza: vale igual no `makefile` e no PlatformIO.
- **Os dados pequenos vão para a RAM pelo próprio GCC:** com `-msmall-data-limit=64`, toda variável de até 64 bytes vai para `.sdata` ou `.sbss`.
- **Sem *heap* da libc:** os programas são ligados sem `malloc`. O que sobra da DDR2 fica entre os símbolos `__ddr_livre_inicio` e `__ddr_livre_fim`, para um alocador próprio.
- **Endereço de carga igual ao de execução:** o carregador grava cada segmento direto no endereço final, e o `start.s` não copia nada. Ele só zera as duas `.bss`, a da RAM e a da DDR2.
- **Macros para mudar a escolha caso a caso** (`mem_attrs.h`): `FAST_CODE`, `FAST_DATA`, `FAST_DATA_INIT`, `BIG_DATA`, `BIG_DATA_INIT` e `DMA_BUFFER`. As de dados zerados usam seções `.bss..fast`, `.bss..big` e `.bss..dma`: o GCC só trata uma seção com nome próprio como `.bss`, sem conteúdo no arquivo, se o nome começar com `.bss.`.

O efeito das macros, medido na CNN do MNIST (`bench_v2`, experimento E5):

| Onde está o programa | Ciclos por inferência |
|---|---:|
| Inteiro na RAM | 1.293 |
| Dividido, sem as macros | 2.009 |
| Dividido, com os *buffers* da NPU em `DMA_BUFFER` e os da CPU em `FAST_DATA` | 1.297 |

Sem as macros, o DMA lê as entradas e os pesos da DDR2 pelo *buffer* de linha, a uma rajada a cada 8 palavras. Com elas, o programa dividido fica a 0,3% do programa inteiro na RAM, e o código, que continua na DDR2, não pesa, porque cabe na *cache*.

A tabela completa do que vai para cada memória, as macros, a inicialização e o mapa da DDR2 estão em [Hierarquia de memória](hierarquia.md#como-um-programa-e-distribuido-entre-as-memorias) e em [Linker scripts](../software/linker.md).

## O cartão microSD como armazenamento

### A imagem segmentada

Com duas regiões (`0x8` e `0xC`), um binário contíguo não serve: o espaço de `0x8000_0800` a `0xC000_0000` daria 1 GB de zeros. A imagem é uma lista de segmentos, gerada dos cabeçalhos `PT_LOAD` do ELF pelo `tools/mkimage.py`:

| Campo | Tamanho | Conteúdo |
|---|---|---|
| `magic` | 4 B | `"RVIM"` |
| `entry` | 4 B | endereço de entrada (`_start`) |
| `nseg` | 4 B | número de segmentos (até 8) |
| para cada segmento | 12 B + dados | `addr`, `size` e a soma, seguidos dos dados |

- **Gravação enquanto recebe:** cada segmento traz o cabeçalho antes dos dados, e o carregador grava sem guardar a imagem inteira. A soma de cada segmento é acumulada enquanto os dados chegam; reler a memória depois deixava o FIFO de 64 bytes da UART transbordar.
- **Soma com rotação, e não CRC32:** é a que o cartão já usava, e cabe na ROM.
- **Os `.bss` não vão na imagem;** o `start.s` os zera.
- **Endereços conferidos:** na RAM, a partir de `0x8000_0800`; na DDR2, só se ela existir e estiver calibrada.
- **Um formato para tudo:** a mesma imagem serve para a UART, para os blocos fixos do cartão e para a FAT. Um programa só na RAM continua saindo como o binário contíguo de sempre no `.bin`, e o `.img` é sempre a imagem segmentada.

### Boot em dois estágios

1. **Estágio 1, na Boot ROM.** Espera ~1 s por um programa pela UART, para o desenvolvimento. Se não receber nada, carrega o que estiver nos blocos fixos do cartão, logo depois do MBR. A ROM não precisou mudar para o estágio 2: ele é uma imagem segmentada como qualquer outra.
2. **Estágio 2, nos blocos fixos do cartão** (`sw/platform/boot2/`, ligado com o `boot2.ld` no último 1 MB da DDR2, que os programas deixam livre):
    1. inicializa o cartão e monta a partição FAT;
    2. lê `/boot/app.img` e grava cada segmento no endereço dele, conferindo a soma;
    3. executa `fence.i` e salta para a entrada;
    4. sem cartão, sem FAT ou sem programa, espera pela UART. O estágio 2 fala o mesmo protocolo da ROM, e um programa recebido com `upload.py --save` é gravado como `/boot/app.img`.
3. **Sem DDR2 (Nexys 4):** não há onde rodar o estágio 2, e a Boot ROM carrega o programa direto dos blocos fixos.

Para trocar o programa, basta copiar o `.img` para o cartão como `/boot/app.img`, no computador, como se faz com a *flash* de uma placa de desenvolvimento. Do reset ao programa, a volta completa leva 2,2 s.

### Organização do cartão

| Faixa | Conteúdo | Visível no computador |
|---|---|---|
| bloco 0 | MBR (tabela de partições) | — |
| blocos 1 a 8191 (4 MB) | área do boot, em blocos fixos: o programa ou o estágio 2 | não |
| partição 1, a partir de 4 MB | FAT32 (FAT16 ou FAT12 em cartões pequenos): `/boot/app.img`, arquivos, *logs* em CSV | sim |
| partição 2, no fim (16 MB) | LittleFS, tipo `0xDA` no MBR | não |

**Por que dois sistemas de arquivos:**

- **FAT**, pela biblioteca FatFs: é o que o computador lê e escreve, para trocar programas e arquivos. Uma escrita interrompida pode corromper a FAT.
- **LittleFS:** copia os metadados antes de alterá-los (*copy-on-write*). Uma escrita interrompida deixa o arquivo como estava ou como ficaria, nunca pela metade. Os dados que precisam sobreviver ficam nele. O cartão tem o próprio controlador de desgaste, então o nivelamento de desgaste do LittleFS é um bônus, não o motivo.

### Pilha de software

| Camada | Componente |
|---|---|
| Aplicação | API da FatFs (`f_open`, `f_printf`...), do LittleFS, o chave-valor (`kv.h`) e o relógio (`relogio.h`) |
| Partições | `sw/platform/fs/`: MBR, montagem e formatação, ligação dos dois sistemas de arquivos ao disco |
| Sistemas de arquivos | FatFs R0.16 e LittleFS v2.11.3, em `sw/third_party/`, sem modificações |
| Dispositivo de blocos | `hal_sd`: blocos de 512 bytes, vários blocos por comando (CMD18 e CMD25), CRC16 nos dois sentidos, endereçamento SDHC |
| *Hardware* | o controlador SPI do cartão (`sd_spi`) |

- **Concorrência:** um *mutex* do FreeRTOS no `hal_sd`, porque os dois sistemas de arquivos dividem o mesmo SPI. A FatFs usa `FF_FS_REENTRANT`, e o LittleFS, os ganchos de `lock` e `unlock`.
- **LittleFS no cartão:** blocos lógicos de 4 KB (8 setores), leitura e escrita de 512 bytes, `block_cycles` de 500, sem `malloc` (`LFS_NO_MALLOC`).
- **Chave-valor:** `kv_set` e `kv_get` guardam cada registro num arquivo do LittleFS. A troca é atômica: a função escreve num arquivo novo e renomeia por cima do antigo. Equivale ao NVS do ESP32.
- **Relógio:** a Nexys A7 não tem relógio de tempo real com bateria. O `relogio.h` conta o tempo pelo `mtime` do CLINT, a hora é acertada pela UART, e a última hora conhecida fica no LittleFS. Depois de um reinício, o relógio continua dali, atrasado pelo tempo em que a placa ficou desligada. Um Pmod RTCC (MCP79410, I²C, com bateria) é a alternativa com hora de verdade.
- **Desempenho:** a 12,5 MHz, 841 KB/s na leitura e 786 KB/s na escrita; um programa de 1 MB carrega em ~1,2 s. A 25 MHz, o controlador amostra o MISO cedo demais, e as leituras falham. FIFO e DMA no controlador do cartão, ou um controlador SD nativo de 4 bits, aumentariam a velocidade.
- **Cartões falsificados:** há cartões que anunciam mais memória do que têm. O `hal_sd` confere o estado do cartão (`CMD13`) depois de cada comando, então um acesso além do que existe vira erro, e a formatação pela placa usa só o que o cartão lê de verdade.

## Verificação

| Bloco | Simulação (cocotb) | Placa (Nexys A7) |
|---|---|---|
| RAM em bancos | as quatro portas em bancos diferentes no mesmo ciclo; disputa no mesmo banco com a espera máxima conferida; máscara de bytes; tráfego aleatório contra um modelo | `ram_concorrencia_test`, `dma_test`, `dma_vazao_test`, `cpi_bench` |
| *Crossbar* | um gerenciador em fluxo contínuo e outro pedindo o mesmo subordinado, com a espera limitada | `npu_desc_test`, `dma_irq_test` |
| *Cache* da DDR2 | latência dos acertos; escrita de volta; DMA com acerto, falta, *buffer* e `DECERR`; acerto durante uma falta nas duas direções; tráfego aleatório nas três portas contra um modelo (`test_ddr2_cache.py`) | `ddr2_test`: linhas de endereço, bytes e meias palavras, os 128 MB inteiros, a coerência com o DMA escrevendo sobre linhas sujas da CPU e código rodando da DDR2 |
| Divisão entre as memórias | — | `rtos_teste`, `rtos_hal`, `sysid_test` e a CNN do `bench_v2` ligados com `MEM=ddr2`, com 0 divergências da NPU |
| Armazenamento | — | `fs_test`, `sd_test`, `rtos_sd`; a FAT gravada pela placa passa no `fsck.fat`; o LittleFS sobrevive a 24 resets em momentos aleatórios (`lfs_queda_test`) |
| Boot | — | a volta completa no cartão, com um programa só na RAM e com um dividido; o `.img` copiado pelo computador para a FAT e carregado pelo estágio 2 |

## Temporização

O SoC fecha a 100 MHz com folga de *setup* de pelo menos +0,2 ns, e não só ≥ 0. A folga absorve a variação entre sínteses: o posicionamento muda com qualquer detalhe, e o mesmo RTL já deu resultados até 0,15 ns diferentes. O `build.tcl` tenta até seis estratégias de implementação e fica com a primeira que passa da meta. Nos *bitstreams* da v2.5.0, a Nexys A7 fechou com WNS de +0,208 ns e a Nexys 4, sem DDR2, com +0,214 ns. Os caminhos críticos que sobram são os de antes: da RAM ao PC do núcleo, e a NPU.

## Arquivos

| Arquivo | Papel |
|---|---|
| `rtl/soc/banked_ram.vhd` | a RAM em bancos, com os árbitros, as portas I e D e a porta AXI4-Lite |
| `rtl/soc/cpu_mem_router.vhd` | o roteador da CPU: ROM, RAM e DDR2 direto; o resto pelo *crossbar* |
| `rtl/soc/axil_crossbar.vhd` | o rodízio com a troca de dono |
| `rtl/soc/ddr2_cache.vhd` | a *cache*, com as três portas e a porta AXI4 de rajadas |
| `rtl/fpga/nexys_a7_top.vhd`, `nexys4_top.vhd` | o topo de cada placa; o da Nexys A7 tem o MMCM de 200 MHz, o MIG e o conversor de relógio |
| `fpga/ip/ddr2_mig.prj`, `fpga/scripts/ip_ddr2.tcl` | a configuração do MIG e a geração dos IPs |
| `fpga/scripts/board.tcl` | `hasDdr2` por placa, passado como `G_DDR2` |
| `rtl/soc/sysid.vhd` | `STATUS` (calibração) e `FEATURES` com a DDR2 |
| `soc_config.yml` | as regiões, `bus: cpu` da ROM e o subordinado `ddr2` marcado como dependente da placa |
| `sw/platform/linker/link.ld`, `link_ddr2.ld`, `boot2.ld` | os três *linker scripts* |
| `sw/platform/bsp/mem_attrs.h` | as macros |
| `sw/platform/bootloader/`, `sw/platform/boot2/` | o carregador de segmentos e o estágio 2 |
| `sw/platform/fs/`, `sw/platform/bsp/hal/hal_sd.*` | partições, chave-valor, relógio e o dispositivo de blocos |
| `tools/mkimage.py`, `upload.py`, `sd_image.py` | a imagem segmentada, o envio e a gravação, e a formatação pelo computador |

O histórico está nas issues [#107](https://github.com/RISC-V-Azedinha/RISC-V/issues/107) (RAM em bancos), [#106](https://github.com/RISC-V-Azedinha/RISC-V/issues/106) (DDR2 com *cache*), [#118](https://github.com/RISC-V-Azedinha/RISC-V/issues/118) (armazenamento) e [#119](https://github.com/RISC-V-Azedinha/RISC-V/issues/119) (boot pelo cartão).
