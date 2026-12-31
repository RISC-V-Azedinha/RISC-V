# Projeto: hierarquia de memória e armazenamento

!!! info "Documento de projeto, implementado na v2.5"
    Esta página é o plano da memória do SoC, escrito **antes** do RTL, com o estado de cada etapa registrado ao fim dela. Todas as etapas foram feitas, menos a 2d (L1-I), que as medidas mostraram desnecessária: a RAM em bancos ([#107](https://github.com/RISC-V-Azedinha/RISC-V/issues/107)), a DDR2 com *cache* ([#106](https://github.com/RISC-V-Azedinha/RISC-V/issues/106)), o cartão como armazenamento ([#118](https://github.com/RISC-V-Azedinha/RISC-V/issues/118)) e o boot pelo cartão ([#119](https://github.com/RISC-V-Azedinha/RISC-V/issues/119)). **O funcionamento atual está em [Hierarquia de memória](hierarquia.md)**, e o armazenamento, em [Armazenamento no cartão](../software/armazenamento.md). Onde a implementação ficou diferente do plano, a seção "Estado" da etapa explica o porquê.

## Objetivos

1. **A CPU não esperar os outros gerenciadores.** Hoje os dados da CPU e o DMA dividem a porta B da RAM. Enquanto o DMA copia, os *loads* e *stores* esperam.
2. **Rodar aplicações maiores com o FreeRTOS.** Toda a memória do SoC é BRAM (256 KB de RAM), já com 79,6% de ocupação ([Resultados da síntese](../desenvolvimento/resultados-sintese.md)). A Nexys A7 tem 128 MB de DDR2 sem uso.
3. **Usar o cartão microSD como a *flash* de um microcontrolador:** carregar o programa sem depender do computador, ter um sistema de arquivos e guardar dados entre reinícios.

Fica fora do escopo rodar o Linux. Por isso não há MMU, modos supervisor e usuário nem tabelas de página. O núcleo continua só no modo de máquina, como hoje.

## Arquitetura planejada

<figure class="ax-figura" markdown>
  ![Arquitetura do SoC na versão 2.5](../assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>O SoC como ficou na v2.5, igual ao planejado: os bancos da RAM, com os árbitros na porta B, a porta B da Boot ROM direto no roteador e o controlador DDR2, com a <em>cache</em> dentro, uma porta para a CPU e outra para o DMA.</figcaption>
</figure>

O SoC continua com dois gerenciadores, a CPU e o DMA. A NPU segue como subordinada, alimentada pelo DMA. As mudanças:

- **RAM em BRAM, em 4 bancos.** As ligações continuam as de hoje: a busca da CPU pela porta A, os dados da CPU direto pelo roteador, e o DMA pelo *crossbar* AXI4-Lite. A diferença está na porta B: os dados da CPU e os canais de leitura e de escrita do AXI deixam de passar por um multiplexador único. Um árbitro em cada banco atende os três em rodízio, e eles só se esperam quando pedem o mesmo banco no mesmo ciclo.
- **Boot ROM fora do *crossbar*.** O DMA nunca lê a ROM. A porta B dela, usada pelos *loads* do *bootloader* (mensagens e tabelas), vai direto ao roteador da CPU.
- **Arbitragem justa em todo lugar.** Nenhum gerenciador tem prioridade fixa: os árbitros fazem rodízio, e cada um espera no máximo alguns ciclos pelo outro.
- **DDR2 na região `0xC000_0000`, com a *cache* dentro do controlador.** O controlador tem duas portas, como a RAM: uma para a CPU, direto do roteador, e uma para o DMA, no *crossbar*. Os dois passam pela mesma *cache*, então ninguém precisa saber que ela existe.
- **A RAM em BRAM continua com 256 KB.** O que roda rápido hoje continua igual. O `link.ld` põe na BRAM o que precisa de latência fixa (o núcleo do FreeRTOS, as interrupções, as pilhas) e manda para a DDR2 o que não cabe ou não é crítico.
- **Cartão microSD como armazenamento:** boot em dois estágios, uma partição FAT32 para trocar arquivos com o computador e uma partição LittleFS para os dados persistentes.

É a organização dos microcontroladores que rodam FreeRTOS com memória externa, como o STM32H7 e o ESP32: memória interna de latência fixa para o que é crítico e memória externa grande, com *cache*, para o resto.

### O mapa de memória

| Região | Antes | Depois |
|---|---|---|
| `0x0` Boot ROM | 4 KB | 8 KB (o carregador de segmentos não coube em 4 KB) |
| `0x8` RAM (BRAM) | 256 KB | 256 KB (configurável no `soc_config.yml`) |
| `0xC` DDR2 | — | 128 MB, executável e cacheável |
| Periféricos | `0x1`–`0x7`, `0x9`–`0xB` | sem mudança |

### Como a DDR2 cabe no espaço de endereçamento

Os endereços têm 32 bits (4 GB). O mapa divide esse espaço em 16 regiões de 256 MB, escolhidas por `addr[31:28]`, e a região `0xC` estava livre. A DDR2 ocupa `0xC000_0000`–`0xC7FF_FFFF`. O controlador recebe só o deslocamento `addr[26:0]`. Os outros 128 MB da região respondem com erro de decodificação.

Não há conflito com o AXI, porque cada acesso tem um destino só, decidido por `addr[31:28]`:

| Quem acessa | Região `0x8` (RAM) | Região `0xC` (DDR2) | Demais regiões |
|---|---|---|---|
| Busca da CPU | porta I da RAM | porta da CPU no controlador DDR2 | porta A da ROM, ou erro se não for executável |
| Dados da CPU | porta D da RAM | porta da CPU no controlador DDR2 | porta B da ROM (`0x0`) ou *crossbar* AXI4-Lite |
| DMA | *crossbar* → porta AXI da RAM | *crossbar* → porta do DMA no controlador DDR2 | *crossbar* AXI4-Lite |

O *crossbar* perde a ROM e ganha o controlador DDR2. O roteador da CPU ganha dois destinos diretos: a porta B da ROM e a porta da CPU no controlador DDR2.

### Por que o crossbar continua AXI4-Lite

**A rajada continua existindo, onde ela importa.** Ela só faz diferença perto da DRAM. Ler uma palavra avulsa da DDR2 custa quase o mesmo que ler 8 seguidas: o tempo vai em abrir a linha da memória e cruzar os relógios. Por isso a rajada existe onde a DRAM está, entre a *cache* e o MIG, dentro do controlador. Cada falta traz uma linha inteira numa rajada AXI4. Do lado do *crossbar*, os acessos são de uma palavra, mas um gerenciador pode ter várias leituras pendentes ao mesmo tempo. Com a linha na *cache*, ele recebe uma palavra por ciclo, quase o mesmo que uma rajada.

Passar o *crossbar* para AXI4 completo traria as rajadas (várias palavras por endereço) e os IDs de transação. O custo:
- o *crossbar*, a ponte APB, a RAM, a ROM, a NPU e a VGA teriam de aceitar rajadas, ou ganhar conversores na frente;
- o DMA teria de passar a emitir rajadas.

E o ganho seria pequeno:
- **a CPU não usa rajadas:** cada *load*, *store* ou busca é uma palavra;
- **o DMA já chega perto de 1 palavra por ciclo** em AXI4-Lite, com até 8 transações pendentes;
- **onde as rajadas fazem diferença, elas já existem:** entre a *cache* e o MIG, dentro do controlador DDR2, onde cada falta traz uma linha inteira numa rajada AXI4.

Então o *crossbar* fica como está. Os tipos do `bus_pkg.vhd` já seguem os nomes do AXI4, para a extensão ficar fácil se um dia valer a pena. O que mais aumentaria a banda do barramento é alargar os dados de 32 para 64 bits, e isso também não é necessário agora.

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
- `G_ADDR_WIDTH`: o número de palavras, em bits (16 = 256 KB);
- `G_PIPE_A`: a busca em *pipeline* (núcleo *pipeline*) ou com o pedido estável até o `rdy` (multiciclo).

**Pré-busca na porta D**, como no `dual_port_ram`: no ciclo da resposta de uma leitura em A, a porta lê A+1 no banco seguinte, se ele estiver livre (prioridade mais baixa, fora do rodízio). Uma leitura de A+1 logo em seguida responde na hora. A comparação do endereço com a pré-busca decide só o `rdy`; ela não entra no caminho do endereço das BRAMs, que é o caminho crítico.

### Arbitragem na porta B de cada banco

O algoritmo é **rodízio** (*round-robin*): quem acabou de ser atendido vai para o fim da fila. Nenhum gerenciador tem prioridade fixa. Com prioridade fixa para a CPU, o DMA ficaria parado enquanto a CPU acessasse o mesmo banco; com prioridade para o DMA, como hoje, a CPU para durante uma cópia.

```text
a cada ciclo, em cada banco b:
  pedidos = portas com vld = 1 e banco(endereço) = b      (D, AXI-L, AXI-E)
  se houver pedidos:
      vence o primeiro pedido depois do último atendido,
      na ordem circular D → AXI-L → AXI-E → D
      último atendido = vencedor
  rdy = 1 só para quem venceu
```

- **Tempo máximo de espera:** cada porta espera no máximo 2 ciclos, quando as outras duas pedem o mesmo banco no mesmo ciclo. Como os bancos são entrelaçados por palavra, isso é raro: numa varredura sequencial, o DMA passa por um banco a cada 4 palavras.
- **Sem disputa, nada muda:** com um gerenciador só, cada acesso é atendido no ciclo em que chega. É o critério de "CPI sem regressão".
- **Colisão de endereço:** a CPU buscando uma instrução (porta A) no mesmo endereço que o DMA escreve (porta B), no mesmo ciclo, é código sendo modificado durante a execução. Já acontece hoje e fica como está: quem carrega código executa `fence.i` antes de saltar para ele.

### Boot ROM direto ao roteador

A porta B da ROM sai do *crossbar* e vai ao roteador, como a porta D da RAM. Uma leitura de dados na região `0x0` responde no ciclo seguinte, em vez de cruzar o *crossbar*. A ROM sai do mapa do *crossbar* no `soc_config.yml` (atributo novo, `port: cpu`), e um acesso do DMA à região `0x0` passa a responder `DECERR`.

### Rodízio no crossbar

O *crossbar* já tem rodízio (`G_ROUND_ROBIN`), mas falta um detalhe. Como o AXI4-Lite não tem IDs, cada subordinado fica preso ao gerenciador enquanto houver transação dele pendente. Um DMA copiando em sequência mantém sempre algumas transações pendentes, então o subordinado nunca é liberado, e a CPU espera a cópia inteira para acessar, por exemplo, a NPU.

A correção: quando outro gerenciador está esperando pelo mesmo subordinado, o dono atual para de receber pedidos novos. As transações pendentes dele terminam, e o subordinado passa para o próximo da fila. A troca custa a ida e a volta de uma transação (uns 7 ciclos), e cada gerenciador espera no máximo as transações pendentes do outro.

### O que muda

| Arquivo | Mudança |
|---|---|
| `rtl/soc/banked_ram.vhd` | novo: bancos, árbitros, as portas I e D e a porta AXI4-Lite com leitura e escrita separadas |
| `rtl/soc/soc_top.vhd` | saem o `dual_port_ram`, o `bus_mux2` e os dois `axil_to_bus`; entra o `banked_ram`; a porta B da ROM vai ao roteador |
| `rtl/soc/cpu_mem_router.vhd` | os dados da região `0x0` vão direto à porta B da ROM |
| `rtl/soc/axil_crossbar.vhd` | rodízio ligado, com a troca de dono quando outro gerenciador espera |
| `soc_config.yml`, `scripts/gen_soc_config.py` | o atributo `port: cpu` tira a ROM do *crossbar* |
| `sim/soc/` | testes novos do `banked_ram` e do rodízio do *crossbar* (abaixo) |

**Verificação:**
- **`banked_ram`:**
    - as quatro portas ao mesmo tempo, em bancos diferentes, atendidas no mesmo ciclo;
    - disputa no mesmo banco, com a espera máxima de cada porta conferida;
    - máscara de bytes;
    - teste aleatório contra um modelo de referência em Python.
- ***Crossbar*:** um gerenciador em fluxo contínuo e outro pedindo o mesmo subordinado; a espera do segundo fica limitada.
- **SoC:** o `npu_desc_test` e os testes do DMA.

**Critérios de aceitação:**
- o `cpi_bench` igual ao de hoje (1,36 no rv32im) sem DMA;
- o `cpi_bench` com uma cópia por DMA em paralelo, comparado com hoje;
- a banda do DMA com a CPU rodando;
- WNS ≥ 0 a 100 MHz.

**Risco:** o árbitro fica no caminho do endereço da porta B, e o endereço vem do registrador EX/MEM. Na primeira síntese, a comparação da pré-busca estava nesse caminho, e a folga ficou em −0,191 ns; tirá-la de lá foi a primeira correção. Se ainda não fechar, há duas saídas:
- registrar a decisão do árbitro, ao custo de um ciclo só para a porta AXI;
- entrelaçar por bloco (banco pelos bits altos): menos lógica, e a disputa passa a depender de onde o `link.ld` põe cada coisa.

## Etapa 2: DDR2 com cache no controlador

### O bloco

O controlador DDR2 tem duas portas, como a RAM:
- **porta da CPU**, direto do roteador, com o protocolo `vld`/`rdy` do `bus_pkg.vhd`: as buscas e os dados da CPU na região `0xC`;
- **porta do DMA**, subordinada AXI4-Lite no *crossbar*, com a leitura e a escrita separadas.

A porta própria da CPU é o que permite que um não espere o outro. Numa porta AXI4-Lite só, as respostas voltam na ordem dos pedidos, porque não há IDs: um acerto da CPU teria de esperar a falta do DMA que chegou antes. Com duas portas, cada uma tem a sua fila. De quebra, a CPU não cruza o *crossbar*, e um acerto custa 2 ciclos em vez de uns 5.

Por dentro, o controlador tem duas partes:

1. **A *cache*** (`ddr2_cache.vhd`, em VHDL e simulável). Atende os acessos de 32 bits das duas portas. Numa falta, ela troca uma linha inteira com a memória por rajadas AXI4.
2. **O subsistema da DDR2** (no topo da placa, `rtl/fpga/nexys_a7_top.vhd`). Tem o conversor de relógio AXI4 da Xilinx (100 → 81,25 MHz) e o MIG; a largura de 128 bits já sai do controlador do lado do SoC. O Artix-7 não tem controlador de DDR no silício, e o IP MIG gera o controlador e a interface física. Na configuração de referência da Digilent para a Nexys A7 ([Projeto: AXI4-Lite e APB](axi4-lite.md#ddr2)):
    - o chip de 16 bits roda a 325 MHz;
    - o lado do usuário roda a 81,25 MHz, com 128 bits por ciclo;
    - o relógio de referência de 200 MHz vem do MMCM.

**Na simulação,** o GHDL não simula o MIG, que é gerado em Verilog. O subsistema vira o modelo `AxiRam` do `cocotbext-axi`, com latência configurável (25 ciclos, por exemplo). A *cache* é simulada de verdade.

**Calibração:** na energização, o MIG calibra a interface. Até terminar, o controlador segura os pedidos. Um bit de *status* (calibração concluída) vai para o `sysid`, e o boot espera esse bit antes de usar a DDR2.

### Estado da etapa 2a

Feita: o controlador sem *cache* (`ddr2_ctrl`, trocado na 2b pela *cache*), os topos das placas, o MIG e o conversor de relógio, o `STATUS` no `sysid` e o `ddr2_test`. Na Nexys A7, a calibração termina em 229 µs, e os 128 MB passam no teste: linhas de endereço, bytes e meias palavras e a varredura inteira. Sem *cache*, cada acesso é uma transação AXI4 de uma batida e atravessa o conversor de relógio duas vezes:

| Medida (Nexys A7, CPU *pipeline*) | Sem *cache* (2a) |
|---|---|
| Escrita da CPU, por palavra (com o laço) | 40,6 ciclos |
| Leitura da CPU, por palavra (com o laço) | 69,0 ciclos |
| DMA DDR2 → RAM, 4.096 palavras | 203.580 ciclos (49,7 por palavra) |

O DMA não ganha com as transações pendentes, porque o controlador atende uma leitura por vez. A *cache* da 2b, com linhas inteiras por rajada e o *buffer* de linha do DMA, é o que deve aproximar a banda da DDR2 da banda da BRAM.

### Estado da etapa 2b

Feita: a *cache* (`ddr2_cache.vhd`) no lugar do `ddr2_ctrl`, com a porta da CPU ligada direto ao roteador (dados da região `0xC`), a porta do DMA no *crossbar* e a porta AXI4 de 128 bits até o conversor de relógio. O que ficou diferente do desenho abaixo, e por quê:

- **Uma linha são 2 batidas de 128 bits.** A rajada é `INCR` de 2 batidas, e a palavra pedida sai quando a linha inteira chega: com 2 batidas, a `WRAP` e a "palavra pedida primeiro" não ganham quase nada.
- **Dados em 4 BRAM36 de 512 × 32**, uma por faixa de 32 bits da batida, com as duas portas lendo e escrevendo 128 bits. A porta A atende a CPU, a escrita de volta e o preenchimento; a porta B, os acertos do DMA. As *tags* ficam numa LUTRAM com duas leituras; os bits de suja, em *flip-flops*.
- **O *buffer* de linha do DMA não busca a linha seguinte.** As leituras sequenciais pagam uma rajada a cada 8 palavras; a pré-busca fica para quando a medida pedir.
- **A escrita do DMA que erra** vai direto à DDR2, uma batida com `WSTRB`, sem *buffer* de escrita.
- **Coerência entre as portas** (tudo no *hardware*, o *software* não faz nada): o DMA só escreve direto na DDR2 com a máquina da CPU parada, e a CPU só começa uma falta com o DMA fora de uma escrita. Assim o preenchimento nunca lê a DDR2 antes de uma escrita do DMA que veio antes. A linha em troca fica inválida durante o preenchimento, o *buffer* do DMA é descartado quando alguém escreve na linha dele, e as duas portas não usam o mesmo endereço da BRAM no mesmo ciclo (a CPU espera um).
- **Erros:** a DDR2 não devolve erros (o MIG sempre responde `OKAY`), então a porta da CPU não tem um. Um endereço além dos 128 MB dá `DECERR` na porta do DMA, e o roteador manda os da CPU pelo *crossbar*, que também responde `DECERR`. A fonte de interrupção para erro na escrita de volta não foi feita.

Verificação: `test_ddr2_cache.py` (latência dos acertos, escrita de volta, DMA com acerto, falta, *buffer* e `DECERR`, acerto durante uma falta nas duas direções e tráfego aleatório nas duas portas contra um modelo) e o `ddr2_test` no SoC, que agora também mede os acertos e confere a coerência com o DMA escrevendo por cima de linhas sujas da CPU.

Medidas na Nexys A7 (CPU *pipeline*, mesmo `ddr2_test` da 2a):

| Medida | Sem *cache* (2a) | Com *cache* (2b) |
|---|---|---|
| Escrita sequencial da CPU, por palavra (com o laço) | 40,6 ciclos | 24,2 ciclos |
| Leitura sequencial da CPU, por palavra (com o laço) | 69,0 ciclos | 22,8 ciclos |
| DMA DDR2 → RAM, 4.096 palavras | 203.580 ciclos (49,7 por palavra) | 38.292 ciclos (9,3 por palavra) |
| Soma de 1.024 palavras já na *cache* | — | 6.149 ciclos (na RAM: 5.124) |

Na varredura sequencial, cada linha de 8 palavras custa uma falta, e a vítima suja volta para a DDR2 antes: é o pior caso da *cache*. Um acerto custa 2 ciclos, leitura ou escrita, e o laço da soma fica só 1 ciclo por palavra atrás da RAM, que tem a pré-busca da porta D. O DMA, com uma rajada por linha no *buffer*, ficou 5,3 vezes mais rápido.

**A escrita que acerta responde no ciclo seguinte**, e não no mesmo ciclo como na RAM. Com a resposta no mesmo ciclo, o `rdy` passava pela leitura da LUTRAM das *tags* e pela comparação antes de chegar ao núcleo, que decide o PC com ele: WNS de −0,471 ns. Com o `rdy` registrado, a escrita na DDR2 custa um ciclo a mais e a temporização fecha.

**Custo e temporização:** a *cache* ocupa 1.458 LUTs (160 delas de LUTRAM), 1.053 *flip-flops* e 4 BRAM36; o MIG, 3.917 LUTs e 3.600 *flip-flops*; o conversor de relógio, 417 LUTs e 1.146 *flip-flops*. O SoC da Nexys A7 inteiro tem 18.734 LUTs e 17.236 *flip-flops*, com WNS de +0,246 ns. O *script* de implementação tenta estratégias até chegar a +0,2 ns ([Síntese e implementação](../desenvolvimento/sintese.md)); nesta síntese, a primeira bastou.

### A cache

| Parâmetro | Valor |
|---|---|
| Tamanho | 8 KB, mapeamento direto (2 vias com LRU de 1 bit, se a medida justificar) |
| Linha | 32 bytes (8 palavras), 256 linhas |
| Divisão do endereço | palavra `[4:2]`, índice `[12:5]`, *tag* `[26:13]` (14 bits) |
| Dados | 4 BRAM36 (512 × 32 cada, uma por faixa da batida de 128 bits), com escrita por byte. A porta A atende a CPU, o preenchimento e a escrita de volta; a porta B, os acertos do DMA |
| *Tags* | LUTRAM (256 × 14); bits de válida e suja em *flip-flops* |
| Política | *write-back* com *write-allocate* |

**Acerto** (em *pipeline*, um acesso por ciclo):
1. O pedido chega por uma das portas. Quando as duas pedem no mesmo ciclo, elas se alternam (rodízio), e cada uma espera no máximo 1 ciclo.
2. A BRAM de dados e a LUTRAM das *tags* são lidas com o índice.
3. A *tag* é comparada. Num acerto, a leitura devolve a palavra, e a escrita grava os bytes e marca a linha como suja.

Na sequência, o DMA lê ou escreve uma palavra por ciclo. Para a CPU, um acerto custa 2 ciclos.

**Acerto durante uma falta (obrigatório):** cada porta tem a sua máquina de falta. Enquanto uma porta espera a linha dela chegar da DDR2, a outra continua sendo atendida nos acertos. Só quem errou espera.

**Falta** (a máquina de estados de cada porta):
1. A vítima é a linha no mesmo índice.
2. Se a vítima for válida e suja, a *cache* a escreve de volta: uma rajada AW `INCR` de 8 palavras e a espera da resposta B.
3. A *cache* busca a linha nova: uma rajada AR `WRAP` de 8 palavras, começando pela palavra pedida.
4. Assim que a palavra pedida chega, uma leitura já é respondida. Uma escrita é feita depois do preenchimento.
5. A *cache* grava a *tag* e marca a linha como válida e limpa.

Uma falta custa uns 25 a 30 ciclos a mais, ou o dobro quando a vítima está suja.

**As cópias do DMA não ocupam a *cache*.** Copiar MBs de pesos por uma *cache* de 8 KB expulsaria todo o código da CPU. Por isso uma leitura do DMA que erra **não aloca** a linha: ela passa por um *buffer* de uma linha, à parte, que já pede a linha seguinte enquanto a atual é consumida. Uma leitura do DMA que acerta é atendida pela *cache*, então o dado que a CPU acabou de escrever chega certo. Uma escrita do DMA que erra também não aloca: vai direto para a DDR2, linha a linha, por um *buffer* de escrita. Se a linha estiver na *cache*, a escrita atualiza a *cache* também. O campo `ARCACHE`/`AWCACHE` do AXI pode, depois, deixar o programa escolher, por transferência, se a cópia aloca ou não.

**Disputa na DDR2:** as faltas da CPU e do DMA vão à DDR2 em rodízio, uma linha por vez. A CPU espera no máximo a linha que o DMA está trazendo (uns 10 ciclos com a memória já aberta), e o DMA, no máximo a linha da CPU.

**Por que sem bancos:** na RAM, os bancos deixam a CPU e o DMA acessarem ao mesmo tempo. Na *cache*, o gargalo é a falta, que espera a DDR2 e trava todos. Bancos só acelerariam os acertos simultâneos, que já são rápidos, e exigiriam várias máquinas de falta disputando a mesma DDR2. As duas portas da BRAM bastam: uma para os acessos, outra para a DDR2.

**Melhorias, se as medidas pedirem:**
- um *buffer* para a vítima, que permite buscar a linha nova antes de escrever a velha;
- pré-busca da linha seguinte também para a CPU, que ajuda o código sequencial;
- escrita sem leitura quando o DMA escreve uma linha inteira.

**Coerência, de graça:** a CPU e o DMA passam pela mesma *cache*, então todos veem sempre o mesmo dado. Não há instruções de manutenção de *cache*, regras na HAL nem alinhamento obrigatório de *buffers*. Código carregado na DDR2 também é buscado pela mesma *cache*. O `fence.i` antes de saltar continua, como hoje, por causa das instruções que o *pipeline* já buscou.

**Erros:** uma leitura com erro da DDR2 volta como `SLVERR`, e a CPU recebe uma exceção de acesso. Um erro na escrita de volta chega depois do *store* que o causou, então vira uma fonte de interrupção na PLIC.

### A busca de instruções na DDR2

O roteador da CPU manda para a porta da CPU no controlador DDR2 as buscas e os dados da região `0xC`. Quando uma busca e um dado pedem ao mesmo tempo, o dado vem primeiro, porque é de uma instrução mais antiga. O *pipeline* já aceita uma busca de latência variável (`IMem_rdy`).

Cada busca na DDR2 custa 2 ciclos num acerto, então o código que roda da DDR2 fica mais lento que o da BRAM, mas não depende do que o DMA está fazendo. Duas medidas, em ordem:

1. **O `link.ld` mantém na BRAM o código que importa:** o FreeRTOS, as interrupções e o que tiver `FAST_CODE`. O laço quente de uma aplicação pode ir para lá com uma macro.
2. **L1-I de 4 KB no roteador** (etapa 2d, só se as medidas pedirem). Cada acerto custa 1 ciclo, como na BRAM. É só leitura: sem escrita de volta e sem coerência, só o `fence.i` para invalidar tudo.

### Estado da etapa 2c

Feita. O que ficou diferente do desenho acima:

- **A busca tem uma porta própria na *cache*,** só de leitura, além da porta de dados da CPU. As duas usam a porta A da BRAM e a mesma máquina de falta, e os dados têm prioridade. A busca aproveita o protocolo do núcleo *pipeline*: um pedido sem resposta no ciclo seguinte é refeito. Então a *cache* não precisa guardar pedidos de busca: um que não é atendido (falta, dado no mesmo ciclo) fica sem resposta e volta. **Num acerto, a busca responde no ciclo seguinte, um pedido por ciclo, como a BRAM:** um laço rodando da DDR2 leva o mesmo tempo que na RAM (4.012 contra 4.011 ciclos no `ddr2_test`, nos dois núcleos). A L1-I da etapa 2d deixa de ser necessária para o código que cabe na *cache*.
- **Temporização:** a comparação da *tag* não pode chegar aos pinos da BRAM nem ao `rdy` que vai ao núcleo. Por isso:
    - a escrita que acerta é registrada e grava a BRAM no ciclo seguinte, que já era o da resposta;
    - a leitura da BRAM é feita sempre que a máquina está livre, e o acerto só decide se a resposta vale;
    - a falta é registrada, e a máquina só sai do repouso no ciclo seguinte, já sabendo se a linha precisa ser escrita de volta (um ciclo a mais numa falta de ~40);
    - os bits de sujeira são gravados um ciclo depois, de registradores.
- **A imagem segmentada e o carregador** seguem o formato da seção [A imagem segmentada](#a-imagem-segmentada), com uma soma por segmento acumulada enquanto os dados chegam (reler a memória depois deixava o FIFO de 64 *bytes* da UART transbordar). O *bootloader* foi para 4,6 KB, e a Boot ROM, para 8 KB.
- **O `link.ld` dividido é escolhido pelo tamanho:** o `make sw-fpga` liga o programa inteiro na RAM, que roda nas duas placas, e só passa para o `link_ddr2.ld` se ele não couber (`MEM=auto`; `MEM=ram` e `MEM=ddr2` forçam um dos dois, [Linker scripts](../software/linker.md#programa-dividido-entre-a-ram-e-a-ddr2)). O *heap* da `newlib` do desenho não se aplica: os programas são ligados sem a libc e não usam `malloc`. O que sobra da DDR2 fica marcado pelos símbolos `__ddr_livre_inicio` e `__ddr_livre_fim`.

Medidas na Nexys A7 (CPU *pipeline*), com o mesmo programa ligado dos dois jeitos:

| Medida | `MEM=ram` | `MEM=ddr2` |
|---|---|---|
| Laço de 3 instruções, 1.000 voltas (`ddr2_test`, código copiado para a DDR2) | 4.011 ciclos | 4.012 ciclos |
| `cpi_bench`, CPI total | 1,33 | 1,43 |
| CNN do MNIST no `bench_v2` (E5), melhor configuração | 1.293 ciclos | 2.009 ciclos |
| A mesma CNN com os *buffers* do DMA em `DMA_BUFFER` e os da CPU em `FAST_DATA` | 1.293 ciclos | 1.297 ciclos |
| `rtos_teste`, `rtos_hal`, `dma_test`, `npu_desc_test`, `sysid_test` | PASS | PASS |
| Divergências da NPU contra a CPU (E1 e E5) | 0 | 0 |

O código que roda da DDR2 não perde nada quando acerta na *cache*. O que custa é dado na DDR2: no `cpi_bench`, os vetores do teste foram para lá; na CNN, as entradas e os pesos que o DMA leva à NPU saem da DDR2 pelo *buffer* de linha, a uma rajada a cada 8 palavras. É o caso para o qual existe o `DMA_BUFFER`: com os *buffers* que a NPU lê na RAM, o programa dividido fica a 4 ciclos (0,3%) do programa inteiro na RAM ([medidas completas](hierarquia.md#desempenho-medido)).

**Temporização:** a Nexys A7 fechou com WNS de +0,208 ns no *bitstream* da release v2.5.0 (tentativa 3 do `build.tcl`, que agora tem seis estratégias), e a Nexys 4, sem DDR2, com +0,214 ns (tentativa 2). Para chegar lá, além do que está na lista acima:

- o DMA também compara a *tag* num ciclo e usa o resultado no seguinte (estados `D_RD2` e `D_WR2`). Custa 1 ciclo por palavra que o DMA lê da DDR2: a cópia de 4.096 palavras passou de 38.292 para 42.432 ciclos, ainda 4,8 vezes mais rápida que a da etapa 2a;
- os multiplexadores do roteador que devolvem o dado ao núcleo viraram AND-OR com seleção registrada ou exclusiva, sem cadeia de prioridade.

O resto dos caminhos críticos é o de antes: da RAM ao PC do núcleo e a NPU.

### Orçamento de BRAM

| Bloco | BRAM36 hoje | BRAM36 depois |
|---|---:|---:|
| RAM principal (256 KB) | 64 | 64 |
| *Cache* da DDR2 (dados) | — | 4 |
| FIFOs do conversor de relógio da DDR2 | — | 0 (em LUTRAM) |
| Memória de vídeo, NPU, DMA e Boot ROM | 43,5 | 43,5 |
| **Total (de 135)** | **107,5 (79,6%)** | **111,5 (82,6%)** |

Cabe. Se um dia faltar BRAM, há duas saídas, nesta ordem:
1. dimensionar a memória de vídeo pelas 76.800 posições que ela usa;
2. diminuir a RAM no `soc_config.yml`.

### O que muda

| Arquivo | Mudança |
|---|---|
| `rtl/soc/ddr2_cache.vhd` | A *cache* (2b), com a porta da CPU, a porta AXI4-Lite do DMA e a porta AXI4 de rajadas; na 2a, o `ddr2_ctrl`, uma batida por acesso |
| `rtl/fpga/nexys_a7_top.vhd`, `nexys4_top.vhd` | novos, só na síntese: o topo de cada placa; o da Nexys A7 tem o MMCM de 200 MHz, o MIG e o conversor de relógio (os pinos da DDR2 vêm do MIG) |
| `fpga/ip/ddr2_mig.prj`, `fpga/scripts/ip_ddr2.tcl` | novos: a configuração do MIG (adaptada da Digilent) e a geração dos IPs |
| `rtl/soc/cpu_mem_router.vhd` | a busca e os dados da região `0xC` vão à porta da CPU no controlador |
| `soc_config.yml` | o subordinado `ddr2` (`0xC000_0000`, 128 MB, `axi`, `exec` e `cacheable`), marcado como dependente da placa |
| `fpga/scripts/board.tcl` | `hasDdr2` por placa (1 na Nexys A7, 0 na Nexys 4), passado à síntese como o *generic* `G_DDR2` |
| `sysid` | o registrador `STATUS` (bit 0: DDR2 calibrada) e o `FEATURES` sem a DDR2 nas placas que não a têm |
| `sim/soc/` | o modelo `AxiRam` atrás da *cache* |

**Verificação:**
- **Cache:**
    - acerto e falta;
    - escrita de volta;
    - rajada `WRAP` com a palavra crítica primeiro;
    - leitura e escrita do DMA em sequência, sem alocar;
    - acerto da CPU durante uma falta do DMA, e o contrário;
    - teste aleatório de leituras e escritas contra um modelo de memória.
- **Placa:** um teste de memória que escreve e confere os 128 MB.

**Medidas:**
- o CPI do `cpi_bench` rodando da DDR2;
- a taxa de acerto da *cache*;
- a banda de cópia da DDR2 para a RAM, pelo DMA;
- o tempo da CNN com os pesos na DDR2.

**Nexys 4: sem DDR2, decidido pela placa.** A memória externa dela é outra (Cellular RAM de 16 MB), e a DDR2 sai da síntese sem ninguém precisar mexer no `soc_config.yml`:

- o `board.tcl` define `hasDdr2` para cada placa, e o `build.tcl` passa o valor ao `soc_top` como `G_DDR2`; com `G_DDR2 = false`, o controlador e o MIG não são gerados e o XDC da placa não tem os pinos;
- a região `0xC` continua no mapa, mas sem subordinado: um acesso volta com erro (DECERR) e vira exceção de acesso, como qualquer região vazia;
- o bit da DDR2 no `sysid` fica em 0, e o software descobre na partida se ela existe (o carregador de segmentos e o `link.ld` usam a RAM no lugar dela, veja [Divisão automática no `link.ld`](#divisao-automatica-no-linkld));
- a simulação segue o mesmo *generic*, e o CI roda os testes com e sem DDR2.

## Como os dados chegam à RAM e à DDR2

A RAM em BRAM **não é uma cópia** da DDR2. São duas memórias com endereços diferentes, e cada variável mora numa delas:

1. **No boot:** o programa é uma imagem com segmentos (veja [O cartão microSD como armazenamento](#o-cartao-microsd-como-armazenamento)). O carregador grava os segmentos da BRAM na BRAM e os da DDR2 na DDR2. Ninguém copia nada depois.
2. **Durante a execução:** um acesso à região `0xC`, da CPU ou do DMA, passa pela *cache* do controlador (as cópias do DMA, pelo *buffer* de linha). Se a linha não está lá, a *cache* a busca na DDR2 sozinha, numa rajada, e quem pediu só percebe uns ciclos a mais. A *cache* é a única coisa que copia da DDR2 automaticamente, e só para ela mesma, não para a RAM.
3. **Quando o programa quer dados da DDR2 na BRAM** (os pesos de uma camada, por exemplo, para a NPU ler com latência fixa): ele pede ao DMA. O DMA lê da DDR2 e escreve na RAM, as duas pelo *crossbar*. A HAL ganha uma função para isso, como o `memcpy`, só que pelo DMA.

## O que é automático e o que é explícito

| O quê | Quem decide | Como |
|---|---|---|
| Onde ficam o código, as constantes e as variáveis globais | o `link.ld` da plataforma | automático (veja a tabela abaixo) |
| Onde ficam as pilhas das tarefas e os objetos do FreeRTOS (filas, semáforos) | o FreeRTOS, pelo `pvPortMalloc` | automático: o *heap* dele fica na BRAM |
| Onde fica um `malloc` do programa | a `newlib` | automático: o *heap* dela fica na DDR2 |
| Os *buffers* de DMA na BRAM, para latência fixa | quem programa | explícito e opcional, com a macro `DMA_BUFFER` |
| Mudar a escolha do *linker* | quem programa | explícito e opcional, com `FAST_CODE`, `FAST_DATA` ou `BIG_DATA` |
| Copiar dados da DDR2 para a BRAM | quem programa | explícito, pela função de cópia por DMA da HAL |
| Manter a *cache* coerente com o DMA | ninguém | não é preciso: todos passam pela mesma *cache* |

O FreeRTOS não sabe que existem duas memórias: ele só pede memória ao `pvPortMalloc`, e o *heap* dele está na BRAM. Por isso tudo que o FreeRTOS cria (as pilhas e os objetos do *kernel*) fica com latência fixa, sem que quem programa precise fazer nada. Um programa comum, sem as macros, roda certo: o que é crítico para o sistema já está na BRAM, e o resto vai para a DDR2.

## Divisão automática no `link.ld`

!!! note "Como ficou"
    A divisão foi feita num *linker script* separado, o `link_ddr2.ld`, escolhido pelo `make sw-fpga` quando o programa não cabe na RAM (`MEM=auto`). O núcleo do FreeRTOS é reconhecido pelos nomes das funções e variáveis (`-ffunction-sections` e `-fdata-sections`), e não pelos nomes dos arquivos; não há `REGION_ALIAS` nem *heap* da `newlib`, porque os programas são ligados sem `malloc`; e as seções das macros de dados zerados se chamam `.bss..fast`, `.bss..big` e `.bss..dma`. O esboço abaixo é o do plano; o que vale hoje está em [Hierarquia de memória](hierarquia.md#como-um-programa-e-distribuido-entre-as-memorias) e em [Linker scripts](../software/linker.md#programa-dividido-entre-a-ram-e-a-ddr2).

Quem escreve o programa não escolhe onde as coisas ficam: o `link.ld` da plataforma decide. As macros só servem para quem quiser mudar a escolha.

| Vai para a RAM em BRAM (rápida, latência fixa) | Vai para a DDR2 (grande, com *cache*) |
|---|---|
| `_start` e os tratadores de *trap* | o resto do código (`.text`) |
| o núcleo do FreeRTOS (`tasks`, `queue`, `list`, `timers`) e o *port* | as constantes (`.rodata`), como os pesos de uma rede |
| as rotinas de interrupção da HAL (seção `.text.isr`) | os dados inicializados e os não inicializados grandes (`.data`, `.bss`) |
| os dados pequenos (`.sdata`, `.sbss`) | o *heap* da `newlib` (`malloc`) |
| o *heap* do FreeRTOS (pilhas e objetos do *kernel*) e a pilha das interrupções | |
| o que tiver `DMA_BUFFER`, `FAST_CODE` ou `FAST_DATA` | o que tiver `BIG_DATA` |

**Como o *linker* decide:**
- **Por arquivo de objeto:** o núcleo do FreeRTOS é escolhido pelo nome dos arquivos (`*tasks.o(.text*)`).
- **Por seção:** as rotinas de interrupção da HAL e as macros usam seções próprias.
- **Por tamanho:** o GCC já põe em `.sdata`/`.sbss` os objetos até `-msmall-data-limit` bytes (8 por padrão). A plataforma sobe para 64, e as variáveis pequenas vão para a BRAM sozinhas.

Um esboço:

```ld
MEMORY
{
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 256K - 2K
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
    - o do FreeRTOS (`pvPortMalloc`) fica na BRAM, com `configAPPLICATION_ALLOCATED_HEAP = 1` e o `ucHeap` em `.fast.bss`, nos mesmos 96 KB de hoje;
    - o `malloc` da `newlib` usa a DDR2, para os dados grandes, protegido por `__malloc_lock`/`__malloc_unlock` com o FreeRTOS.
- **Estouro:** o GNU `ld` não transborda uma região para outra sozinho. Se a BRAM encher, ele para com `region 'ram' overflowed by N bytes`. O *build* imprime a ocupação de cada região, e o ajuste é mover algo com `BIG_DATA` ou aumentar a RAM.
- **Macros** (num cabeçalho novo da BSP, `mem_attrs.h`):
    - `FAST_CODE`, `FAST_DATA` e `BIG_DATA` escolhem a região;
    - `DMA_BUFFER` põe o *buffer* na BRAM.
- **PlatformIO:** o pacote `framework-azedinha` leva o `link.ld` novo e a *flag* `-msmall-data-limit=64`. O `SOC_HAS_DDR2` do `soc_config.h` escolhe o *alias*.

## O cartão microSD como armazenamento

### Hoje

O *bootloader* da Boot ROM espera ~1 s por um programa pela UART. Se não receber, carrega o programa gravado em blocos fixos do cartão, logo depois do MBR, sem sistema de arquivos ([Cartão microSD](../perifericos/sd.md#formato-no-cartao)). Até a etapa 2c, o programa era sempre um binário contíguo, a partir de `0x8000_0800`, e o *bootloader* ocupava 3,1 KB de 4 KB.

### A imagem segmentada

Com duas regiões (`0x8` e `0xC`), um binário contíguo não funciona mais: o espaço de `0x8000_0800` a `0xC000_0000` daria 1 GB de zeros. A imagem passa a ser uma lista de segmentos, gerada do ELF (os cabeçalhos `PT_LOAD`) por uma ferramenta nova, `tools/mkimage.py`. Feita na etapa 2c, assim:

| Campo | Tamanho | Conteúdo |
|---|---|---|
| `magic` | 4 B | `"RVIM"` |
| `entry` | 4 B | endereço de entrada (`_start`) |
| `nseg` | 4 B | número de segmentos (até 8) |
| para cada segmento | 12 B + dados | `addr`, `size` e a soma, seguidos dos dados |

Cada segmento traz o próprio cabeçalho antes dos dados, e o *bootloader* grava enquanto recebe, sem guardar a imagem inteira. A soma é a mesma soma com rotação que o cartão já usava (mais barata que um CRC32 na ROM). Os `.bss` não vão na imagem. O mesmo formato serve para a UART e para o cartão, e um programa só na RAM continua saindo como o binário de sempre ([Boot](../software/boot.md#imagem-segmentada-programas-com-partes-na-ddr2)).

### Boot em dois estágios

1. **Estágio 1, na Boot ROM.**
    - Continua aceitando o programa pela UART, para o desenvolvimento.
    - Se não receber nada, carrega o estágio 2 dos blocos fixos do cartão, como faz hoje com o programa. Confere o CRC e salta.
    - Com a DDR2, espera o bit de calibração e carrega o estágio 2 no último 1 MB dela, que o `link.ld` das aplicações deixa livre.
    - O carregador de segmentos não coube nos 4 KB (o *bootloader* foi para 4,6 KB), e a ROM foi para 8 KB (+1 BRAM36) na etapa 2c.
2. **Estágio 2, no cartão.**
    1. Inicializa o cartão e monta a partição FAT.
    2. Lê `/boot/app.img` e grava cada segmento no endereço dele, conferindo o CRC.
    3. Executa `fence.i` e salta para a entrada.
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
| Sistemas de arquivos | FatFs (licença BSD de 1 cláusula) e LittleFS (BSD de 3 cláusulas), em `sw/third_party/` |
| Dispositivo de blocos | `hal_sd`: ler e escrever blocos de 512 bytes, com comandos de múltiplos blocos (CMD18 e CMD25) e endereçamento SDHC |
| *Hardware* | o controlador SPI do cartão (`sd_spi`), que já existe |

- **Concorrência:** um *mutex* do FreeRTOS no `hal_sd`, porque os dois sistemas de arquivos dividem o mesmo SPI. A FatFs usa `FF_FS_REENTRANT` com os ganchos de *mutex*, e o LittleFS usa os ganchos de `lock` e `unlock`.
- **LittleFS no cartão:**
    - blocos lógicos de 4 KB (8 setores), com leitura e escrita de 512 bytes;
    - `block_cycles` de 500;
    - o número de blocos tirado do tamanho da partição.
- **Armazenamento chave-valor:** `kv_set` e `kv_get` guardam cada registro num arquivo do LittleFS. A troca é atômica: a função escreve num arquivo novo e renomeia por cima do antigo. Equivale ao NVS do ESP32.
- **Desempenho:** medido a 12,5 MHz (`DIV = 3`): 841 KB/s na leitura e 786 KB/s na escrita, e um programa de 1 MB carrega em ~1,2 s. A 25 MHz, o controlador amostra o MISO cedo demais, e as leituras falham ([Cartão microSD](../perifericos/sd.md#o-driver-dos-programas-hal_sd)). As evoluções possíveis:
    - FIFO e DMA no controlador do cartão, para liberar a CPU durante as transferências;
    - um controlador SD nativo de 4 bits, se o slot da placa tiver as quatro linhas de dados ligadas.

### Estado da etapa 3a

Feita, toda em *software* ([Armazenamento no cartão](../software/armazenamento.md)):

- **`hal_sd`:** vários blocos por comando, CRC16 nos dois sentidos e o estado do cartão (`CMD13`) conferido depois de cada comando. Medido: 841 KB/s na leitura e 786 KB/s na escrita.
- **FatFs R0.16 e LittleFS v2.11.3** em `sw/third_party/`, sem modificações, ligados por `sw/platform/fs/`: tabela de partições, montagem e formatação, um *mutex* da HAL em cada camada.
- **Chave-valor** (`kv.h`) e **relógio por software** (`relogio.h`), guardados no LittleFS.
- **Preparar o cartão:** `sd_formatar`, pela placa, ou `tools/sd_image.py --formatar`, pelo computador.
- **Exemplos:** `sd_arquivos`, `sd_kv`, `sd_relogio` e `rtos_sd`.

Critérios de aceitação, conferidos num disco na DDR2 (o mesmo código, com `fs_usar(fs_disco_ram(...))`), sem apagar o cartão do slot:

- **Arquivos dos dois lados:** a partição FAT gravada pela placa, baixada pela UART, passa no `fsck.fat`, e o conteúdo e as datas conferem; um arquivo gravado no computador é lido pela placa. A placa também monta a imagem que o `sd_image.py --formatar` cria.
- **O LittleFS sobrevive a resets no meio das escritas:** 24 resets da CPU em momentos aleatórios, sem perder nada do que já tinha sido gravado (`lfs_queda_test`).

Dois achados no caminho:

- **O cartão do slot é falsificado:** anuncia 32 GB e só lê ~250 MB. O `hal_sd` agora detecta o acesso além do que existe, e a formatação pela placa usa só o que o cartão lê de verdade.
- **O SPI não chega a 25 MHz** com a amostragem atual do controlador. O SPI fica em 12,5 MHz, a velocidade do *bootloader*.

Falta formatar um cartão de verdade e conferi-lo no computador. Os testes acima evitaram isso para não apagar o cartão que está no slot.

### Estado da etapa 3b

Feita, também só em *software* ([Boot](../software/boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao)). A Boot ROM não mudou: ela já carregava uma imagem segmentada na DDR2, e o estágio 2 é uma imagem assim, ligada no último 1 MB da DDR2 (`boot2.ld`). Ele monta a FAT, carrega `/boot/app.img` e salta.

O que ficou diferente do desenho:

- **O estágio 2 também fala o protocolo da UART.** É por ele que o `upload.py --save` grava o programa como `/boot/app.img`: o `upload.py` espera o `[BOOT2]` aparecer e só então manda o programa. Sem o estágio 2, o `--save` continua gravando nos blocos fixos.
- **A soma por segmento** da imagem segmentada faz o papel do CRC. O `make sw-fpga` gera o `.img` de cada programa.

Conferido na placa, primeiro com a FAT no disco da DDR2 e depois no cartão: a volta completa (Boot ROM → estágio 2 dos blocos fixos → `/boot/app.img`) funciona com um programa só na RAM e com um dividido entre a RAM e a DDR2, em 2,2 s do reset ao programa.

O PlatformIO (repositório `PlatformIO-Azedinha`, plataforma 0.5.0) gera o `.bin` e o `.img` pelo `mkimage.py` do pacote, divide entre a RAM e a DDR2 um programa que não cabe na RAM (`board_build.mem`) e compila o armazenamento como biblioteca.

### Relógio

A Nexys A7 não tem relógio de tempo real com bateria. Há duas opções:

1. **Relógio por software:** o `mtime` do CLINT conta o tempo desde o reset. A data e a hora são acertadas pela UART (pela GUI, por exemplo), e a última hora conhecida fica salva no LittleFS. Depois de um reinício, o relógio continua dali, mas atrasado pelo tempo em que a placa ficou desligada.
2. **Relógio de verdade:** um Pmod RTCC (MCP79410, I²C, com bateria). Exige um controlador I²C novo no APB.

### O que muda

| Arquivo | Mudança |
|---|---|
| `sw/third_party/fatfs/`, `sw/third_party/littlefs/` | bibliotecas externas, com as licenças |
| `sw/platform/bsp/hal/hal_sd.*` | novo: o dispositivo de blocos, a partir do código do *bootloader* |
| `sw/platform/bootloader/` | o estágio 1 com a imagem segmentada; o estágio 2 novo (`boot2/`) |
| `tools/mkimage.py`, `upload.py`, `sd_image.py` | a imagem segmentada e a gravação em `/boot/app.img` |
| `sw/apps/` | exemplos: arquivos na FAT32, chave-valor no LittleFS e o relógio |
| PlatformIO | o *build* gera também o `app.img` (`mkimage.py --segmentada`) |

## Roteiro

| Etapa | Conteúdo | Depende de | Critério de aceitação |
|---|---|---|---|
| 1 | RAM em bancos, com árbitro por banco; Boot ROM direto ao roteador; rodízio no *crossbar* (#107) | — | CPI sem regressão, banda CPU + DMA medida, WNS ≥ +0,2 ns |
| 2a | Controlador DDR2 no *crossbar*, ainda sem *cache*, e o teste dos 128 MB (#106); desligado sozinho na Nexys 4 | — | o teste de memória passa na Nexys A7; a Nexys 4 sintetiza sem DDR2 |
| 2b | A *cache* dentro do controlador, com a porta da CPU, o acerto durante uma falta e o *buffer* de linha do DMA | 2a | taxa de acerto e banda medidas, WNS ≥ +0,2 ns |
| 2c | Busca na DDR2 pelo roteador, `link.ld` com a divisão automática, `mkimage.py` e o carregador de segmentos | 2b | o FreeRTOS e a CNN rodando com a divisão |
| 2d | L1-I no roteador, se as medidas pedirem | 2c | CPI do código na DDR2 com o DMA rodando |
| 3a | `hal_sd`, FatFs e LittleFS, com os exemplos (#118) | — (só software) | arquivos lidos e escritos dos dois lados; o LittleFS sobrevive a resets no meio de escritas |
| 3b | Boot em dois estágios a partir da FAT32 (#119) | 2c e 3a | a placa liga e roda o `app.img` do cartão, sem o computador |

A etapa 3a não depende de *hardware* novo e pode correr em paralelo com a 1.

**Margem de temporização:** cada etapa fecha com WNS de pelo menos +0,2 ns a 100 MHz, e não só ≥ 0. A folga absorve a variação entre placas, temperatura e sínteses, e evita que uma mudança pequena em outro bloco derrube o relógio.

## Pontos em aberto

- **Entrelaçamento:** ficou por palavra, como planejado; o árbitro fechou a temporização.
- **Cache da DDR2:** ficou com 8 KB e mapeamento direto, sem pré-busca da linha seguinte; com o código e os *buffers* da CNN, as medidas não pediram mais.
- **L1-I no roteador (2d):** não foi feita. A busca na *cache* da DDR2 já responde no ciclo seguinte num acerto, como a BRAM; só valeria para código que não cabe nos 8 KB da *cache*.
- **Relógio da DDR2:** o MIG a 400 MHz, sem conversor de relógio, precisa ser validado na placa.
- **Boot ROM:** cresceu para 8 KB com o carregador de segmentos (etapa 2c).
- **Relógio:** ficou por software (`relogio.c`), guardado no LittleFS; o Pmod RTCC continua uma opção.
