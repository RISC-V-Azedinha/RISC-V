# Projeto: interconexão AXI4-Lite

!!! abstract "Situação"
    Documento de projeto da versão 2.0 (issue #48), escrito **antes** do RTL. As decisões abaixo orientam as issues de implementação: #49 (interconexão e ponte), #50 (caminhos de alto desempenho), #51 (periféricos nativos) e #52 (medição). Enquanto elas não forem concluídas, o SoC usa o barramento descrito em [Interconexão](interconexao.md).

## Por que mudar

O barramento atual (`vld`/`rdy`, um pedido e uma resposta por escravo) é simples e rápido: uma leitura na RAM leva 2 ciclos, uma escrita leva 1. O custo é que **tudo é combinacional entre o registrador de um mestre e o registrador de um escravo, e de volta**: endereço do mestre → decodificação → arbitragem → escravo → seleção da resposta → mestre, num único ciclo. Esse é o caminho crítico do SoC desde a primeira síntese:

| Síntese | WNS | Pior caminho |
|---|---:|---|
| 01/12/2026, RV32I | +0,018 ns | `U_DMA/r_src_addr` → *crossbar* → `U_DMA/r_fifo_count` |
| 28/12/2026, extensão M | 0,000 ns | `r_PC` → *crossbar* → `U_DMA/r_fifo_count` |
| 28/12/2026, WFI (diretivas padrão) | −0,304 ns | DMA e PLIC → *crossbar* → CPU |
| 28/12/2026, WFI + `r_fifo_room` e `Irq_Req_o` registrados | **+0,006 ns** | (vários, todos pelo *crossbar*) |

Cada bloco novo perto da interconexão tem custado uma rodada de correções pontuais. Uma síntese de teste a 8 ns (125 MHz) termina com WNS de −1,2 ns, concentrado no *crossbar*, na NPU e no estágio EX. O objetivo da migração é **separar pedido e resposta em ciclos diferentes nos caminhos em que isso não custa desempenho** e adotar uma interface padrão (AXI4-Lite, da especificação AMBA da Arm) para que periféricos e verificação usem ferramentas prontas.

## Requisitos

1. **Não perder desempenho onde ele importa:** o CPI do núcleo (busca de instruções e *loads*/*stores* na RAM) e a vazão do DMA (hoje 0,916 palavra por ciclo da RAM para a NPU, medida na placa).
2. **Preservar a concorrência:** CPU e DMA acessando escravos diferentes no mesmo ciclo, como no *crossbar* atual.
3. **Migrar aos poucos:** cada PR deixa o SoC funcionando, com a E2E, a conformidade e os testes de placa passando.
4. **Folga de *setup* maior** que a atual (+0,006 ns) a 100 MHz, e um caminho para 125 MHz.
5. **Não modificar o submódulo da NPU** sem combinar com o repositório dela: a adaptação fica do lado do SoC.

## Decisões

### 1. Topologia: *crossbar* com arbitragem por escravo

Continua um *crossbar*: cada escravo tem o seu árbitro, e mestres que miram escravos diferentes andam em paralelo. No AXI4-Lite, leitura (canais AR e R) e escrita (AW, W e B) são independentes, então **cada escravo tem um árbitro de leitura e um de escrita**.

| Mestre | Canais | Origem |
|---|---|---|
| CPU (dados) | AR, R, AW, W, B | Porta de dados do núcleo, fora da região da RAM (ver a decisão 3) |
| DMA leitura | AR, R | Motor de leitura do DMA |
| DMA escrita | AW, W, B | Motor de escrita do DMA |

A **prioridade continua fixa: DMA leitura > DMA escrita > CPU**, com a posse travada até o fim da transação (o *sticky lock* de hoje vira "posse até o *handshake* de R ou de B"). É a política com que o `bench_v2` foi medido; trocá-la mudaria os números do TCC sem necessidade. A CPU raramente disputa um periférico com o DMA, e na RAM ela tem caminho próprio. Um *generic* `G_ROUND_ROBIN` fica previsto para o árbitro, desligado por padrão.

Um escravo que recebe leitura e escrita no mesmo ciclo (de mestres diferentes) atende os dois se for nativo; atrás da ponte (decisão 6), a leitura vai primeiro.

### 2. Registradores entre mestre e escravo (*register slices*)

Um *register slice* é um registrador com *skid buffer* em um canal: corta o caminho combinacional e mantém a vazão de uma transferência por ciclo, ao custo de **1 ciclo de latência** por canal registrado.

**Onde:** na saída de cada mestre (pedidos: AR, AW, W) e na entrada de cada mestre (respostas: R, B). São 3 mestres; registrar do lado dos escravos custaria 11 conjuntos de registradores para o mesmo efeito. Com isso, o caminho de hoje se divide em três trechos, cada um começando num registrador:

1. mestre → *slice* de pedido (curto);
2. *slice* de pedido → decodificação → arbitragem → escravo (que registra o pedido);
3. saída registrada do escravo → seleção da resposta → *slice* de resposta.

**Configurável:** os *generics* `G_SLICE_REQ` e `G_SLICE_RSP` (por mestre) e `G_SLICE_SLV` (por escravo, desligado por padrão) permitem tirar ou acrescentar registros se a síntese pedir. Escravos fisicamente grandes e distantes, como a NPU, são candidatos ao `G_SLICE_SLV`.

**Custo estimado:** cerca de 70 *flip-flops* por canal de 32 bits com *skid buffer*; perto de 600 FFs para os três mestres (hoje o SoC usa 7.984 de 126.800).

### 3. Caminho direto CPU ↔ RAM

Os *loads* e *stores* na RAM **não passam pelo AXI**. A porta de dados do núcleo decodifica `addr[31:28] = 0x8` e vai direto à porta B da `dual_port_ram`, como a busca de instruções já faz na porta A (equivalente à TCM dos núcleos Cortex-M). O restante dos endereços segue para o mestre AXI da CPU.

A porta B passa a ter dois usuários: a CPU (direto) e o adaptador AXI da RAM, pelo qual o DMA lê e escreve. Um multiplexador na frente da porta B arbitra os dois com a mesma prioridade de hoje (DMA primeiro, com posse travada). A latência da CPU na RAM fica **igual à atual**: leitura em 2 ciclos, escrita em 1.

A Boot ROM continua com a porta A direta para a busca de instruções; os acessos de dados a ela (raros: constantes do *bootloader*) passam pelo AXI.

### 4. DMA: AXI4-Lite com transações pendentes, não rajadas

O DMA continua **AXI4-Lite**, emitindo um novo endereço por ciclo sem esperar a resposta do anterior (**até 4 transações pendentes por motor**). Rajadas AXI4 completas (`AxLEN`, `AxBURST`, `RLAST`) ficam de fora:

- A vazão que as rajadas trariam já existe: a pré-busca da porta B da RAM e a FIFO do DMA sustentam 0,916 palavra por ciclo hoje. Com transações pendentes suficientes para cobrir a latência dos *slices*, o AXI4-Lite também chega perto de 1 palavra por ciclo.
- Rajadas exigiriam suporte a AXI4 completo em todo escravo que o DMA alcança (RAM, NPU, VGA, UART), ou conversores de rajada na frente deles.

Como o AXI4-Lite não tem IDs, as respostas de um mestre precisam voltar **em ordem**. A interconexão garante isso com a regra de um destino por vez: cada mestre tem um contador de transações pendentes e o escravo atual, e só troca de escravo quando o contador chega a zero. O DMA nunca troca de escravo no meio de uma transferência, então a regra não custa nada a ele.

!!! note "A NPU é escravo"
    A NPU não acessa a memória sozinha: o DMA a alimenta e lê os resultados pelas portas de FIFO dela. Ela continua escravo, e o "caminho da NPU" do roteiro é o do DMA até ela.

### 5. Erros: `DECERR` e exceções de acesso

Hoje um acesso a endereço sem escravo, ou a um periférico desabilitado no `soc_config.yml`, é respondido com `rdy = '1'` e dado zero (`C_BUS_RSP_NONE`). O erro passa despercebido.

| Situação | Resposta AXI | Efeito na CPU | Efeito no DMA |
|---|---|---|---|
| Endereço sem escravo (`0xB`–`0xF`) | `DECERR` | Exceção de acesso | Para e sinaliza erro |
| Periférico desabilitado no `soc_config.yml` | `DECERR` | Exceção de acesso | Para e sinaliza erro |
| Erro do próprio escravo | `SLVERR` | Exceção de acesso | Para e sinaliza erro |

Na CPU, a resposta de erro vira as exceções do RISC-V: *load access fault* (`mcause` = 5) e *store access fault* (`mcause` = 7), com o endereço em `mtval`. O núcleo já tem `mtval`; falta só a origem desse valor, já disponível no registrador da ULA no estágio MEM. Uma **busca de instrução fora da ROM e da RAM** passa a gerar *instruction access fault* (`mcause` = 1): hoje a porta de instruções responde `rdy = '0'` e o núcleo trava. Leituras com erro devolvem zero, e escritas com erro não têm efeito.

No DMA, um erro para a transferência e acende um bit novo de erro no registrador de estado, com a interrupção de fim de transferência. Na HAL, `hal_dma_memcpy` e `hal_dma_drain` passam a devolver um código de erro (hoje são `void`).

### 6. Migração: ponte para o barramento atual

`axil_to_bus_bridge.vhd` é um escravo AXI4-Lite que fala `vld`/`we`/`addr`/`data`/`rdy` do outro lado. Com ela, a #49 troca a interconexão sem tocar em nenhum periférico:

- **Leitura:** aceita AR, sobe `vld` até o `rdy` do periférico e devolve o dado em R.
- **Escrita:** espera AW e W (em qualquer ordem), sobe `vld` com `we` = `WSTRB` e responde em B.
- **Uma transação por vez:** os periféricos atuais não aceitam pedidos sobrepostos.

A ponte serializa: cerca de 2 ciclos por palavra nos periféricos atrás dela. Nos registradores de controle, isso não importa. Para o DMA lendo ou escrevendo as FIFOs da NPU, pode reduzir a vazão em relação a hoje; a #49 mede os dois sentidos (RAM → NPU e NPU → RAM) e, se cair, **a NPU é a primeira da fila da #51**.

**Ordem da #51:** NPU (por um *wrapper* do lado do SoC, sem alterar o submódulo), UART e UART2, GPIO, VGA, cartão SD, CLINT, PLIC e a porta de configuração do DMA. No fim, a ponte sai, e o tutorial do guia "Como contribuir" passa a ensinar o escravo AXI4-Lite.

### 7. Verificação: `cocotbext-axi`

Os testes usam a biblioteca [`cocotbext-axi`](https://github.com/alexforencich/cocotbext-axi) (`AxiLiteMaster` e `AxiLiteRam`). A versão 0.1.28 importa sem erro com o cocotb 2.0.1 da CI (conferido); o primeiro passo da #49 é confirmar o comportamento num teste simples antes de escrever os demais. Como o Cocotb não acessa *records* pela VPI do GHDL, cada bloco tem um *wrapper* de simulação com portas planas no padrão de nomes da biblioteca (`s_axil_awaddr`, `s_axil_awvalid`, …), como o `bus_interconnect_wrapper.vhd` de hoje.

| Teste | O que confere |
|---|---|
| Ponte | Leitura e escrita, `WSTRB` por byte, AW e W em ordens diferentes, periférico lento |
| Interconexão | Decodificação, `DECERR`, concorrência em escravos diferentes no mesmo ciclo, disputa pelo mesmo escravo (prioridade e posse), ordem das respostas com transações pendentes, tráfego aleatório dos três mestres contra um modelo de referência |
| Caminho direto da RAM | Disputa da porta B entre CPU e DMA, leitura sequencial com pré-busca |
| CPU | Exceções de acesso (`mcause` 1, 5 e 7 e `mtval`), num programa E2E novo |
| SoC | `soc_top`, conformidade, `make test-rtos-all` e os testes de placa de DMA, NPU e PLIC |

## Impacto esperado

| Acesso | Hoje | Com AXI4-Lite | Motivo |
|---|---:|---:|---|
| Busca de instrução | 2 ciclos | 2 ciclos | Porta A direta, sem mudança |
| *Load* na RAM | 2 ciclos | 2 ciclos | Caminho direto (decisão 3) |
| *Store* na RAM | 1 ciclo | 1 ciclo | Caminho direto |
| *Load*/*store* em periférico | 2 ciclos | ~4 ciclos | *Slice* de pedido + escravo + *slice* de resposta |
| DMA, primeira palavra | — | +2 ciclos | *Slices* do mestre |
| DMA, vazão RAM → NPU | 0,916 palavra/ciclo | ≥ 0,9 palavra/ciclo (meta) | Transações pendentes; NPU nativa na #51 |
| Latência de interrupção | igual | igual | Fios diretos, fora do barramento |

- **CPI do núcleo:** igual nos programas que rodam na RAM. Só os acessos a periféricos ficam ~2 ciclos mais lentos. Num laço de impressão pela UART, o tempo é dominado pela própria UART; o CLINT (`mtime` em duas palavras) custa ~4 ciclos a mais por leitura.
- **`bench_v2`:** a CPU configura a NPU com algumas dezenas de escritas por camada, o que dá ~2 ciclos a mais por escrita, menos de 1% das camadas do E1. O E5 usa descritores (`F_DESC`), que reduzem essas escritas. O DMA domina o resto e deve ficar igual depois da #51. Os números reais saem na #52.
- **Área:** +~600 FFs dos *slices* e lógica dos árbitros de leitura e escrita. A ponte é pequena e temporária.
- **Temporização:** nenhum caminho combinacional atravessa a interconexão de mestre a mestre. A meta da #49 é WNS > +0,006 ns a 100 MHz; a da #52, medir a 125 MHz.

## Fora do escopo

- **AXI4 completo** (rajadas, IDs, transações fora de ordem): só se a #50 mostrar que o AXI4-Lite com transações pendentes não sustenta a vazão do DMA.
- **Núcleo como mestre AXI na busca de instruções:** a busca continua direta na porta A.
- **Coerência e *caches*:** o SoC não tem *cache*.
- **Domínios de relógio:** tudo continua no relógio único de 100 MHz.

## Medições de referência (antes da migração)

Registradas para a comparação da #52, a partir da `main` com o PR #75 (WFI e correção de temporização):

| Item | Valor |
|---|---:|
| WNS (*setup*), 100 MHz | +0,006 ns |
| LUTs / FFs | 12.633 / 7.984 |
| Vazão do DMA RAM → NPU (placa) | 0,916 palavra/ciclo |
| CPI e `bench_v2` (E1 e E5) | a medir no início da #50, com o mesmo *bitstream* |
