# Microarquitetura pipeline

!!! info "Núcleo implementado"
    Esta página nasceu como o **planejamento** do núcleo pipeline: as decisões, os mecanismos de tratamento de hazards e o plano de verificação, escritos antes da primeira linha de RTL. O núcleo está em `rtl/core/pipeline` e os números medidos na placa estão em [Resultados](#resultados).

    Desde a v2.4, o pipeline é o **núcleo padrão do SoC**: os *bitstreams* da release, o `make fpga-build` e os testes do SoC usam este núcleo. O [multiciclo](multiciclo.md) continua disponível com `CORE_ARCH=multi_cycle` e é o único compatível com a interface gráfica do TCC (GUI-TCC), que lê os sinais internos da FSM multiciclo; para ela, use os *bitstreams* da v2.3.

## Por que um pipeline

O multiciclo executa uma instrução de cada vez: a próxima só é buscada quando a anterior termina. Medido na placa com o programa `sw/apps/cpi_bench.c` (contadores `minstret` e `mcycle`), ele gasta **5,2 ciclos por instrução** em média:

| Núcleo de teste | O que exercita | Instruções | Ciclos | CPI (multiciclo) |
|---|---|---:|---:|---:|
| `ula` | cadeia de dependências na ULA (*xorshift*) | 16.010 | 80.042 | 5,00 |
| `memoria` | cópia e soma de vetores: *load*, uso do dado, *store* | 10.276 | 55.468 | 5,40 |
| `desvios` | ordenação por inserção: desvios dependentes de dados | 4.554 | 24.348 | 5,35 |
| `chamadas` | Fibonacci recursivo: `jal`, `jalr` e pilha | 19.256 | 102.372 | 5,32 |
| `mul` | produto de matrizes 8×8 (extensão M) | 4.540 | 26.788 | 5,90 |
| `crc32` | CRC-32 bit a bit: deslocamentos e desvios curtos | 15.373 | 76.857 | 5,00 |
| **total** | | **70.009** | **365.875** | **5,23** |

Mesmo uma instrução da ULA custa 5 ciclos: dois na busca (a porta de instruções da RAM responde no ciclo seguinte ao pedido e não aceita um pedido novo no mesmo ciclo da resposta), um em ID, um em EX e um em WB. Num pipeline, as cinco etapas trabalham ao mesmo tempo em instruções diferentes, e o ideal é **uma instrução por ciclo**. As perdas vêm dos *hazards*, as situações em que uma instrução não pode avançar; o resto desta página trata de cada um deles.

A meta é um **CPI de no máximo 1,5** no total do `cpi_bench`, ou seja, cerca de 3,5 vezes o desempenho do multiciclo na mesma frequência. O custo esperado de cada hazard entra no modelo da [seção de verificação](#modelo-de-desempenho).

## Decisões

| Decisão | Escolha | Por quê |
|---|---|---|
| Estágios | Cinco: IF, ID, EX, MEM e WB | O modelo clássico, com o mesmo corte de estágios do multiciclo e do material didático da disciplina |
| Código | Cópia independente em `rtl/core/pipeline/` | [Política de núcleos](../desenvolvimento/contribuindo.md): monociclo e multiciclo continuam intactos |
| Interface | A do `processor_top` do multiciclo, com duas extensões: a busca em *pipeline* e o par de parada do depurador | O SoC troca de núcleo pelo `CORE_ARCH`, sem outras mudanças |
| Hazards de dados | Encaminhamento EX/MEM → EX e MEM/WB → EX; o banco escreve antes de ler; uma bolha no *load-use* | Resolve quase todas as dependências sem perder ciclos |
| Hazards de controle | Previsão estática BTFN: desvio para trás tomado, para a frente não; `jal` e desvios para trás redirecionados em ID; desvios e `jalr` decididos em EX | Simples e sem caminho combinacional longo até o PC |
| Ponto de *commit* | O estágio MEM | É o último em que uma instrução pode falhar; dele em diante, nada mais é desfeito |
| Exceções, interrupções, CSRs, `mret`, `wfi` | Tratados no *commit*, em ordem | Exceções precisas por construção |
| Extensão M | A mesma `muldiv_unit` do multiciclo, com *stall* em EX | A unidade já tem o *handshake* `start`/`done` |
| Frequência | O SoC continua a 100 MHz; a meta do núcleo isolado é 125 MHz | O caminho crítico do SoC hoje está na NPU |

## O caminho de dados

<figure class="ax-figura" markdown>
  ![Caminho de dados do pipeline](../assets/figuras/datapath_pipeline.svg){ width="100%" }
  <figcaption>Caminho de dados planejado do núcleo pipeline, no mesmo padrão do multiciclo. Os quatro registradores de pipeline (barras azuis) separam os estágios; cada um tem <em>enable</em> (cai no <em>stall</em>) e <em>flush</em> (zera o bit <em>valid</em>: bolha ou descarte), e carrega, além dos dados, o <em>valid</em> e a exceção que a instrução já tiver. Os túneis (setas com nome) ligam sinais distantes: um túnel com o nome de um sinal recebe o valor do ponto do diagrama que tem o mesmo nome, como <code>dado<sub>WB</sub></code> e <code>result<sub>EX/MEM</sub></code>, as fontes do encaminhamento. Os sinais de controle que seguem pelos registradores e as unidades de detecção de hazards e de encaminhamento ficam nas figuras de hazards, mais abaixo.</figcaption>
</figure>

**IF.** O PC endereça a porta A da memória de instruções (BRAM). A saída da BRAM já é registrada, então ela **é** o campo de instrução do IF/ID: o endereço entra na borda que fecha o IF, e a instrução sai durante o ID. Uma **fila de duas entradas** guarda as instruções que chegam enquanto o ID está parado; o pedido de uma busca nova só depende de registradores (o espaço livre na fila), e não da lógica de *stall*, que passa pelo `rdy` da memória de dados. O próximo PC sai de um multiplexador de quatro entradas, comandado pelo controle do PC, com prioridade para o estágio mais avançado: trap ou `mret` (MEM), desvio tomado ou `jalr` (EX), `jal` (ID) e, por fim, PC + 4.

**ID.** A instrução é decodificada (sinais de controle e as exceções de ID: instrução ilegal, `ecall`, `ebreak`), o banco de registradores é lido e o imediato é estendido. Um somador calcula `PC + imm`: no `jal`, esse é o alvo e o PC é redirecionado já aqui; nos desvios, o alvo segue para EX, onde a condição é decidida. A unidade de detecção de hazards também fica em ID.

**EX.** Dois multiplexadores de encaminhamento escolhem cada operando entre o valor lido do banco, o resultado em EX/MEM e o dado em MEM/WB. Depois deles vêm os seletores de sempre (`rs1`, PC ou zero; `rs2` ou imediato), a ULA, o comparador de desvios e a unidade M. O resultado de EX é um só (`result`): o da ULA, o da unidade M ou o PC + 4 (endereço de retorno do `jal` e do `jalr`). Assim o encaminhamento tem uma única fonte por estágio.

**MEM.** A LSU acessa a memória de dados pela interface `vld`/`rdy`, que já existe. É também aqui que ficam o banco de CSRs e a lógica de traps, porque MEM é o **ponto de *commit***: a instrução que passa daqui não pode mais ser desfeita (ver [Exceções precisas](#excecoes-precisas-interrupcoes-e-wfi)).

**WB.** O multiplexador final escolhe entre o resultado, o dado lido e o valor do CSR, e escreve no banco.

O que cada registrador de pipeline carrega:

| Registrador | Campos |
|---|---|
| IF/ID | `valid`, `pc`, `instr` (a saída da BRAM ou a cabeça da fila), exceção de busca |
| ID/EX | `valid`, `pc`, `alvo` (PC + imm), `rs1v`, `rs2v`, `imm`, `rs1`, `rs2`, `rd`, controle, exceção |
| EX/MEM | `valid`, `pc`, `result`, `rs2v` (dado do *store*, já encaminhado), `rd`, controle, exceção |
| MEM/WB | `valid`, `result`, dado lido, valor do CSR, `rd`, `RegWrite`, seletor do WB |

## Hazards

Um *hazard* é uma situação em que a próxima instrução não pode executar no ciclo seguinte. Há três tipos, e o pipeline tem um mecanismo para cada caso:

| Hazard | Exemplo | Onde é detectado | Mecanismo | Custo |
|---|---|---|---|---|
| Dados | `add x1,…` seguida de `sub …,x1,…` | EX (unidade de encaminhamento) | Encaminhamento EX/MEM → EX ou MEM/WB → EX | 0 |
| Dados | Leitura de `x1` em ID enquanto WB o escreve | ID (banco) | O banco escreve antes de ler | 0 |
| Dados (*load-use*) | `lw x1,…` seguida de uma instrução que usa `x1` | ID (detecção de hazards) | *Stall* em IF e ID e uma bolha em EX | 1 ciclo |
| Dados (CSR-use) | `csrr x1,…` seguida de uma instrução que usa `x1` | ID | O mesmo do *load-use*: o CSR é lido em MEM | 1 ciclo |
| Controle | `jal` | ID | Redireciona o PC; descarta a busca de PC + 4 | 1 ciclo |
| Controle | Desvio tomado, `jalr` | EX | Redireciona o PC; descarta IF/ID e ID/EX | 2 ciclos |
| Controle | Trap, `mret` | MEM | Redireciona o PC; descarta IF/ID, ID/EX e EX/MEM | 3 ciclos |
| Estrutural | Unidade M calculando | EX | *Stall* de IF a EX; bolhas em MEM | 3 (`mul`) ou 33 (`div`) |
| Estrutural | Memória de dados sem `rdy` (AXI) | MEM | *Stall* de IF a MEM; bolhas em WB | a latência do periférico |

### Hazards de dados

#### Encaminhamento

Numa sequência como `add x1,x2,x3` seguida de `sub x4,x1,x5`, a `sub` chega a EX quando a `add` ainda nem escreveu `x1` no banco: ela está em MEM, e o seu resultado está no registrador EX/MEM. Em vez de esperar, o pipeline **encaminha** esse valor direto para a entrada da ULA. Uma instrução depois, o valor está no MEM/WB, e o encaminhamento vem de lá. Duas instruções depois, o próprio banco resolve: ele escreve na borda e a leitura do ID, que acontece no mesmo ciclo do WB, já vê o valor novo.

<figure class="ax-figura" markdown>
  ![Encaminhamento](../assets/figuras/pipe_encaminhamento.svg){ width="100%" }
  <figcaption>As três distâncias de uma dependência de dados, sem nenhum ciclo perdido: EX/MEM → EX (a instrução seguinte), MEM/WB → EX (a segunda) e a escrita antes da leitura no banco (a terceira).</figcaption>
</figure>

A unidade de encaminhamento compara os registradores de origem da instrução em EX com os registradores de destino das duas instruções à frente. A mais recente tem prioridade, porque é ela que tem o valor mais novo (por exemplo, em `add x1,…; add x1,…; sub …,x1,…`, vale o segundo `add`). O registrador `x0` nunca é encaminhado, porque vale sempre zero:

```vhdl
-- Operando A (o B é igual, com rs2)
if    exmem.valid and exmem.reg_write and exmem.rd /= 0 and exmem.rd = idex.rs1 then fwd_a <= "10"; -- EX/MEM
elsif memwb.valid and memwb.reg_write and memwb.rd /= 0 and memwb.rd = idex.rs1 then fwd_a <= "01"; -- MEM/WB
else                                                                                 fwd_a <= "00"; -- banco
end if;
```

Os operandos já encaminhados servem a tudo o que EX usa: a ULA, o comparador de desvios, a unidade M, o alvo do `jalr` e o dado de um *store*, que segue para o EX/MEM já com o valor certo.

#### O banco escreve antes de ler

O banco do multiciclo escreve na borda do relógio e é lido de forma combinacional. No pipeline, o ID lê o banco no mesmo ciclo em que o WB o escreve, e a leitura precisa ver o valor novo. A solução é um desvio dentro do banco:

```vhdl
rd1 <= wb_data when wb_we = '1' and wb_rd = ra1 and wb_rd /= "00000" else regs(ra1);
```

Assim o encaminhamento só precisa cobrir duas distâncias (EX/MEM e MEM/WB), e não três.

#### *Load-use*

Um *load* só tem o dado no fim de MEM. Se a instrução seguinte usa esse dado, ela chegaria a EX um ciclo cedo demais, e nenhum encaminhamento resolve isso: o valor ainda não existe. A unidade de detecção de hazards, em ID, segura a instrução dependente por um ciclo:

```vhdl
load_use <= idex.valid and idex.mem_read and idex.rd /= 0 and
            ((idex.rd = ifid.rs1 and usa_rs1) or (idex.rd = ifid.rs2 and usa_rs2));
```

Com `load_use = 1`, o PC e o IF/ID seguram o valor (*stall*: na BRAM, a habilitação da porta fica em zero e a saída se mantém), e o ID/EX recebe uma **bolha** (`valid = 0`, sem escrita no banco nem na memória). No ciclo seguinte o *load* está em WB, e o dado chega à instrução dependente pelo encaminhamento MEM/WB → EX.

<figure class="ax-figura" markdown>
  ![Load-use](../assets/figuras/pipe_load_use.svg){ width="100%" }
  <figcaption><em>Load-use</em>: o hazard é detectado no ciclo 3 (o <code>lw</code> está em EX, a <code>add</code> em ID), custa uma bolha no ciclo 4 e é resolvido pelo encaminhamento MEM/WB → EX no ciclo 5.</figcaption>
</figure>

Os sinais `usa_rs1` e `usa_rs2` evitam paradas falsas: no `lui`, no `jal` e nas instruções do tipo I, os bits do campo `rs2` são parte do imediato, e uma coincidência com o `rd` do *load* não é uma dependência. Na implementação eles saem direto dos bits 5..2 do *opcode*, sem o decodificador completo, porque a instrução chega da BRAM e este é um dos caminhos mais longos do núcleo (da memória ao controle da fila de busca). A regra é conservadora: `usa_rs1` vale para tudo menos `lui`, `auipc`, `jal` e `fence`, e `usa_rs2`, para desvios, *stores*, instruções do tipo R e SYSTEM. Só o CSR com imediato espera um ciclo sem precisar, o que não aparece no `cpi_bench`.

O mesmo mecanismo cobre a leitura de CSRs (**CSR-use**). O banco de CSRs fica em MEM, então o valor de um `csrr` também só existe no fim de MEM, como o de um *load*. Para a detecção, basta tratar as instruções Zicsr como *loads* (`idex.mem_read or idex.is_csr`).

Um compilador que conhece o pipeline separa o *load* do uso sempre que pode. O GCC já faz isso com `-O2`, e o custo real costuma ficar abaixo de uma bolha para cada *load*.

### Hazards de controle

O pipeline busca uma instrução por ciclo, mas só descobre que uma instrução desvia o fluxo alguns estágios depois. Até lá, ele continua buscando em sequência: é a previsão estática **"não tomado"**. Se o desvio não é tomado, a previsão acertou e nada se perde. Se é tomado, as instruções buscadas no caminho errado são descartadas (*flush*): o `valid` delas vai a zero, e elas seguem pelo pipeline como bolhas, sem escrever nada.

<figure class="ax-figura" markdown>
  ![Desvios](../assets/figuras/pipe_desvios.svg){ width="100%" }
  <figcaption>(a) O <code>jal</code> tem o alvo calculado em ID (PC + imm, sem depender de registradores): perde 1 ciclo. (b) O <code>beq</code> compara registradores, que podem depender do encaminhamento, e só decide em EX: perde 2 ciclos quando é tomado e nenhum quando não é.</figcaption>
</figure>

- **`jal`** não depende de registradores: o alvo é `PC + imm`, conhecido em ID. O PC é redirecionado ali, e só a instrução em IF é descartada.
- **Desvios condicionais** comparam registradores, e os operandos podem vir do encaminhamento, que só existe em EX. O alvo já vem pronto de ID (o mesmo somador do `jal`); em EX, o comparador decide. Um desvio tomado descarta IF/ID e ID/EX.
- **`jalr`** soma `rs1 + imm` na ULA, também em EX, e sempre redireciona.

**Previsão BTFN** (*backward taken, forward not taken*). Um desvio para trás (imediato negativo, o bit 31 da instrução) quase sempre fecha um laço e quase sempre é tomado. Por isso, ID o trata como o `jal`: redireciona a busca para o alvo, perdendo 1 ciclo em vez de 2. Desvios para a frente continuam previstos "não tomados".

EX confirma a decisão com o comparador. Se a previsão errou, EX redireciona para o outro caminho: o alvo, quando o desvio era previsto não tomado, ou `PC + 4`, quando era previsto tomado e não foi (a saída do laço). Esse endereço já vem pronto de ID, no campo `target` de ID/EX. A previsão errada custa os mesmos 2 ciclos de antes.

Resolver os desvios já em ID economizaria um ciclo por desvio tomado, mas exigiria encaminhar os resultados até ID e comparar ali. O caminho EX/MEM → comparador → próximo PC → endereço da BRAM ficaria no caminho crítico do núcleo. A decisão em EX mantém esse caminho curto. Com cerca de 15% de desvios e dois terços deles tomados, o custo esperado é de 0,2 ciclo por instrução.

O controle do PC segue uma regra de prioridade: **o estágio mais avançado vence**. Num mesmo ciclo podem coexistir um trap em MEM, um desvio em EX e um `jal` em ID, e só o mais velho conta, porque os mais novos estão no caminho errado e serão descartados. A outra regra é que **um estágio só redireciona o PC no ciclo em que avança**: um desvio em EX, com MEM parado esperando a memória, espera junto, e só redireciona quando sai de EX.

| Evento | Estágio | Próximo PC | Descarta |
|---|---|---|---|
| Trap (exceção ou interrupção) | MEM | `mtvec` | IF/ID, ID/EX, EX/MEM |
| `mret` | MEM | `mepc` | IF/ID, ID/EX, EX/MEM |
| Desvio com previsão errada | EX | `alvo` ou `PC + 4` (de ID/EX) | IF/ID, ID/EX |
| `jalr` | EX | `(rs1 + imm) & ~1` | IF/ID, ID/EX |
| `jal` e desvio para trás (previsto tomado) | ID | `PC + imm` | IF/ID |
| nenhum | — | PC + 4 | — |

### Hazards estruturais e de memória

O pipeline só funciona se cada estágio terminar o seu trabalho em um ciclo. Quando um recurso precisa de mais tempo, o estágio que o usa **para**, e a regra é sempre a mesma: um *stall* no estágio *k* congela os estágios de IF até *k* e insere uma bolha em *k* + 1, para que as instruções à frente continuem e terminem. Se dois estágios param no mesmo ciclo, vale o mais avançado.

| Evento | Estágio | Congela | Bolha em |
|---|---|---|---|
| Memória de instruções sem `rdy` | IF | PC | ID |
| *Load-use*, CSR-use | ID | PC, IF/ID | EX |
| Unidade M calculando | EX | PC, IF/ID, ID/EX | MEM |
| Memória de dados sem `rdy`; `wfi` esperando | MEM | PC, IF/ID, ID/EX, EX/MEM | WB |

<figure class="ax-figura" markdown>
  ![Paradas](../assets/figuras/pipe_paradas.svg){ width="100%" }
  <figcaption>(a) Um <em>load</em> de um periférico no AXI4-Lite fica 3 ciclos em MEM; as instruções de trás esperam congeladas, e WB recebe bolhas. (b) A <code>mul</code> fica 4 ciclos em EX; MEM recebe bolhas, e o produto chega à <code>add</code> pelo encaminhamento EX/MEM → EX.</figcaption>
</figure>

**Memória de instruções.** No multiciclo, a porta A da RAM responde no ciclo seguinte ao pedido e só aceita outro pedido depois da resposta (o *edge guard* de `dual_port_ram.vhd`), o que dá uma busca a cada dois ciclos. O pipeline precisa de uma busca por ciclo. A porta ganha um modo em *pipeline*, escolhido por um *generic*: um endereço novo a cada ciclo e o dado no ciclo seguinte, que é o comportamento natural da BRAM. O multiciclo continua com o modo atual. O roteador também ganha o modo (`PIPE_IF`): como o endereço já é outro quando a resposta chega, ele registra de onde ela vem (ROM ou RAM) e o erro de uma busca fora de região executável, que agora também chega no ciclo seguinte. Com o ID parado, as respostas que já estavam a caminho vão para a fila da busca.

**Memória de dados.** A interface `vld`/`rdy` atual já serve: MEM apresenta o pedido e espera o `rdy`. Na RAM, uma escrita é confirmada no mesmo ciclo; uma leitura, no ciclo seguinte. Na primeira versão, portanto, todo *load* da RAM fica dois ciclos em MEM, e os acessos ao AXI, o tempo que o periférico levar. A segunda fase elimina o ciclo extra dos *loads* da RAM com uma **leitura antecipada**: o endereço calculado em EX já vai à porta B da RAM no fim de EX, e o dado está pronto quando o *load* chega a MEM. Uma leitura da RAM não tem efeito colateral, então antecipá-la é seguro mesmo que a instrução seja descartada depois. Os acessos ao AXI (periféricos, em que uma leitura pode consumir um dado, como na FIFO da UART) continuam só em MEM.

Como a leitura antecipada funciona (desde a etapa 4):

- **Quando:** com um *load* em EX e MEM sem acesso à memória, o núcleo manda à porta B da RAM o endereço `rs1 + imm`. Ele sai do somador do `jalr` e vai como uma dica (`DMem_pre_addr_o`/`DMem_pre_vld_o`). A decisão de mandar sai só de registradores, e só o endereço chega tarde.
- **Roteamento:** o roteador do núcleo põe a dica na porta B quando não há pedido normal. O `soc_top` só a marca como leitura antecipada (`spec_b_i`) quando o DMA não está pedindo a porta.
- **Na RAM:** a leitura antecipada é sempre uma leitura nova, mesmo com a pré-busca sequencial ativa. A RAM responde no ciclo seguinte, exatamente quando o *load* chega a MEM e faz o pedido de verdade, que recebe o `rdy` na hora.
- **Leituras inúteis:** se o *load* for descartado, ou se o endereço for de um periférico, a leitura não serve para nada e não tem efeito. O *load* ao AXI segue pelo caminho normal.

**Unidade M.** É a mesma do multiciclo: `start` em EX, e EX parado até `done`. A multiplicação leva 4 ciclos e a divisão, 34. Como o resultado entra no `result` de EX, ele é encaminhado como o de qualquer outra instrução.

**CSRs.** O banco de CSRs é lido e escrito em MEM, no *commit*, e só por uma instrução de cada vez. Isso serializa o acesso sem nenhum mecanismo extra: quando um `csrw` escreve, todas as instruções mais velhas já passaram do *commit*. Uma escrita em `mtvec` vale para um `ecall` logo em seguida, e uma escrita em `mie` ou `mstatus` vale para a interrupção avaliada na instrução seguinte.

## Exceções precisas, interrupções e WFI

Uma exceção é **precisa** quando todas as instruções anteriores à que falhou terminaram, e nem ela nem as seguintes alteraram o estado. No multiciclo isso é automático, porque só existe uma instrução em andamento. No pipeline há até cinco, e uma delas pode falhar enquanto as mais novas já foram buscadas e decodificadas.

A solução é adiar a decisão até o ***commit***, em MEM:

1. Cada estágio que detecta uma exceção **anota** a causa na instrução em vez de agir: IF (falha de busca, causa 1, `mtval` = PC), ID (instrução ilegal, causa 2; `ebreak`, 3; `ecall`, 11) e MEM (falha de *load* ou de *store*, causas 5 e 7, `mtval` = endereço). A anotação segue pelos registradores de pipeline. Uma instrução anotada não faz mais nada: não acessa a memória nem escreve no banco.
2. Em MEM, se a instrução tem exceção, o trap é tomado: `mepc` recebe o PC dela, `mcause` e `mtval` recebem a anotação, `mstatus.MPIE` ← `MIE` e `MIE` ← 0, o PC recebe `mtvec`, e IF/ID, ID/EX e EX/MEM são descartados.
3. A instrução à frente, em WB, é mais velha, já passou do *commit* e termina normalmente. As mais novas não chegaram ao *commit* e são descartadas. É exatamente a definição de exceção precisa.

Uma instrução buscada no caminho errado, atrás de um desvio tomado, pode ter uma exceção anotada (uma busca fora da memória, por exemplo). Ela é descartada pelo desvio antes de chegar a MEM, e o trap nunca acontece, como deve ser.

<figure class="ax-figura" markdown>
  ![Exceções e interrupções](../assets/figuras/pipe_trap.svg){ width="100%" }
  <figcaption>(a) O <code>lw</code> falha em MEM no ciclo 5: a <code>add</code>, mais velha, termina; as três mais novas são descartadas; o tratador é buscado no ciclo 6. (b) Uma interrupção é tomada pela instrução que chega a MEM: o <code>sw</code> não escreve, e o <code>mepc</code> aponta para ele, que é executado de novo depois do <code>mret</code>.</figcaption>
</figure>

**`mret`** também é tratado no *commit*: o PC recebe `mepc`, `MIE` ← `MPIE`, e as três instruções mais novas são descartadas.

**Interrupções.** Uma interrupção pendente e habilitada (`mip & mie ≠ 0` e `mstatus.MIE = 1`) é tratada como uma exceção da instrução que chega a MEM: essa instrução não executa (um *store* não escreve, um *load* não lê), `mepc` recebe o PC dela, e o resto é igual ao trap de uma exceção. Ela é aceita só no ciclo em que a instrução **entra** em MEM, e nunca no meio de um acesso que já começou (um *load* esperando o AXI termina antes). Depois de um *flush* o pipeline fica vazio por alguns ciclos; a interrupção espera a próxima instrução válida, o que custa no máximo três ciclos de latência.

Na implementação, a decisão de tomar a interrupção usa valores registrados no ciclo anterior (`mip & mie` e `MIE`), porque ela também decide se o pedido à memória de dados sai, e esse pedido não pode depender de lógica longa. Para que um `csrc mie`, um `csrc mstatus` ou o *claim* do PLIC (um *load*) valha para a instrução seguinte, a interrupção fica dois ciclos sem ser tomada depois do *commit* de um CSR, *load* ou *store*. O efeito é só alguns ciclos a mais de latência.

**Falha de acesso.** Um acesso que termina com erro (`rdy` com `err`) fica mais um ciclo em MEM, com a falha registrada, e o trap é tomado no ciclo seguinte. Assim o `rdy` da memória não chega à lógica de trap, aos CSRs e ao PC.

**WFI.** O `wfi` espera em MEM, como um acesso à memória sem `rdy`: congela os estágios de trás, que não buscam nada, e deixa o barramento livre para o DMA. Ele termina quando alguma interrupção está pendente e habilitada em `mie` (com qualquer valor de `mstatus.MIE`) ou quando o depurador pede uma parada. Com `MIE = 1`, a interrupção é tomada na instrução seguinte, e o `mepc` aponta para ela, como no multiciclo ([WFI](interrupcoes.md#espera-por-interrupcao-wfi)).

**Contadores.** O `minstret` conta as instruções que passam do *commit* sem exceção; o `mcycle` conta todos os ciclos. Os *loads* e *stores* são somados ao `minstret` um ciclo depois (pelo mesmo motivo: o `rdy` da memória fica fora do contador de 64 bits), e a leitura do contador soma o pendente, então o software sempre vê o valor exato.

**`fence.i`.** Com várias instruções já buscadas, um programa que escreve código na memória (o *bootloader*, por exemplo) precisa garantir que as próximas buscas vejam o código novo. O `fence.i` faz isso: no *commit*, ele redireciona o PC para a instrução seguinte e descarta as três mais novas, que serão buscadas de novo. O `fence` comum é um NOP, porque o núcleo tem um só *hart*, executa os acessos em ordem e não tem *caches*.

## O depurador no pipeline

O [controlador de depuração](../soc/depuracao.md) para o multiciclo **na busca**: espera o núcleo chegar ao estado de busca e congela a FSM (`soc_en_i = 0`). Nesse ponto a instrução anterior terminou, a próxima ainda não começou, e o PC aponta para ela. No pipeline esse ponto não existe, porque sempre há várias instruções em andamento. O equivalente é parar no ***commit***, como numa interrupção que não desvia para o tratador.

<figure class="ax-figura" markdown>
  ![Depurador](../assets/figuras/pipe_depuracao.svg){ width="100%" }
  <figcaption>Estados da parada do depurador no pipeline. A parada acontece no <em>commit</em>: a instrução que chega a MEM não executa, o pipeline é descartado e o PC recebe o endereço dela. Depois que a instrução em WB termina, o núcleo está vazio, no mesmo estado em que o multiciclo fica parado na busca.</figcaption>
</figure>

- **Pausa.** Com a parada pedida, a próxima instrução que chega a MEM não executa; o PC recebe o endereço dela, os estágios de trás são descartados e a busca fica bloqueada. Um ciclo depois, a instrução em WB termina e o núcleo está vazio, com o PC apontando para a próxima instrução.
- **Passo a passo.** O núcleo sai da parada com a permissão de fazer o *commit* de **uma** instrução; a seguinte que chega a MEM é tratada como uma nova parada. Um passo sobre uma instrução que gera trap para na primeira instrução do tratador, como hoje.
- ***Breakpoints* de *hardware*.** O núcleo expõe o PC da instrução em EX (`dbg_pc_o`), e o controlador o compara com os *breakpoints*; o resultado (`dbg_bkp_i`) segue com a instrução para MEM, onde ela para sem fazer o *commit*. Comparar um estágio antes tira a comparação do caminho crítico do *stall*. Uma instrução buscada no caminho errado nunca chega a MEM, então não há paradas falsas atrás de um desvio tomado.
- **`ebreak`.** Com `CMD_SET_EBREAK 01`, o `ebreak` faz o *commit* como um NOP e a instrução seguinte para, com o PC em `ebreak + 4`. É o mesmo contrato do multiciclo, e o servidor do GDB continua corrigindo o PC do mesmo jeito.
- ***Watchpoints*.** Os comparadores continuam olhando a porta de dados. Quando um acesso vigiado termina em MEM, o controlador pede a parada, e a instrução seguinte para no *commit*: o acesso aconteceu e o GDB vê o valor novo.
- **`wfi`.** O pedido de parada acorda um `wfi` em espera, como no multiciclo.
- **Registradores, PC e memória.** Com o núcleo vazio, nada muda: o depurador escreve pela porta do banco e no PC, e empresta a porta de dados. Os **CSRs** ganham um endereço próprio do depurador no banco de CSRs, porque o truque do multiciclo (escrever o endereço no campo do IR) não serve para um banco que fica em MEM.

A interface com o controlador continua a mesma, com outro significado em cada sinal. `dbg_wake_i` é o **pedido de parada**; o controlador o mantém em pausa e passo a passo (como hoje) e também com um *breakpoint* em MEM, um `ebreak` ou um *watchpoint*. `is_fetch_stage_o` indica o núcleo **parado e vazio**, e só então o controlador o congela com `soc_en_i = 0`. Ao ser solto, o núcleo deixa a primeira instrução que chega a MEM fazer o *commit*: com o pedido ainda ativo, é um passo; sem ele, é a retomada, que não para de novo no mesmo *breakpoint*. As portas novas são `dbg_pc_o` e `dbg_bkp_i`. O controlador escolhe o modo por um *generic* (`PIPELINE`), que o `soc_top` liga pelo `C_CORE_ID` do núcleo, e o multiciclo continua com o protocolo atual.

## Verificação

### Testes

O pipeline herda **todos** os testes do multiciclo, e cada um precisa passar sem mudanças:

- conformidade oficial RV32I e RV32M (`make test-compliance CORE_ARCH=pipeline`, com e sem `EXT=M`);
- os programas E2E do `processor_top` (`test_muldiv`, `test_csrs_maquina`, `test_wfi`, `test_acesso`);
- os programas do SoC simulado (`make test-sw-soc`) e o FreeRTOS em simulação (`make test-rtos-all`);
- os testes de placa da *release*: `cnn_server`, GDB, FreeRTOS e os programas de teste dos periféricos.

Além deles, testes próprios do pipeline:

| Teste | O que cobre |
|---|---|
| Unidades de encaminhamento e de hazards (cocotb, exaustivo) | Todas as combinações de `rs1`/`rs2` × `rd` de EX/MEM e MEM/WB, `x0`, `RegWrite`, `valid`, *load* e CSR |
| Programa de hazards (`sim/core/pipeline/e2e/hazards.S`) | Cada distância de dependência para `rs1`, `rs2` e o dado do *store*; *load* seguido de desvio, de `jalr` e de *store*; `jal`/`jalr` atrás de uma dependência; CSR-use |
| Exceções no caminho errado | Instrução ilegal e busca fora da memória atrás de um desvio tomado: o trap **não** pode acontecer |
| Interrupções com *stall* | Interrupção durante um *load* AXI, uma divisão e um `wfi`; `mepc` sempre aponta para a instrução que não executou |
| Comparação de traços | Programas aleatórios executados no multiciclo e no pipeline; o traço de *commits* (PC, `rd`, valor) tem de ser idêntico |

A **comparação de traços** é o teste mais forte: o multiciclo já passa na conformidade e roda o FreeRTOS na placa, então serve de modelo de referência. Cada núcleo expõe, só na simulação, um sinal por instrução concluída com o PC, o registrador escrito e o valor; o teste gera programas aleatórios, roda os dois e compara as listas.

### Modelo de desempenho

Cada hazard custa ciclos com uma frequência que depende do programa. O CPI esperado é a soma:

$$
\mathrm{CPI} = 1 + f_\mathrm{load\text{-}use} + f_\mathrm{jal} + 2\,(f_\mathrm{desvio\ tomado} + f_\mathrm{jalr}) + f_\mathrm{load} + 3\,f_\mathrm{mul} + 33\,f_\mathrm{div} + \textstyle\sum \text{esperas de memória}
$$

O termo $f_\mathrm{load}$ é o ciclo extra de cada *load* da RAM na primeira versão. A leitura antecipada o elimina na maioria dos casos; ele continua quando a porta está ocupada (um *load* ou *store* logo antes, ou o DMA). O `cpi_bench` mede o CPI na placa, núcleo por núcleo, e cada termo pode ser conferido separadamente: o `ula` mostra o encaminhamento (o ideal é CPI 1,0), o `memoria`, o custo dos *loads*, o `desvios` e o `crc32`, a previsão "não tomado", e o `chamadas`, os saltos.

### Critérios de aceitação

- Conformidade I e M, E2E, FreeRTOS na simulação e todos os testes de placa com `CORE_ARCH=pipeline`.
- `cpi_bench` com CPI total **≤ 1,5** e as mesmas saídas de conferência (`chk`) do multiciclo.
- SoC fechando a 100 MHz com o pipeline; núcleo isolado (síntese fora de contexto) a 125 MHz.

## Resultados

Medidos na Nexys A7 a 100 MHz com o `cpi_bench`, nos dois núcleos e nos dois conjuntos de instruções. As saídas de conferência (`chk`) e o número de instruções são idênticos nos dois núcleos, e os números da placa batem, ciclo a ciclo, com a simulação do SoC.

| Núcleo de teste | Instruções (rv32im) | Ciclos multiciclo | CPI multiciclo | Ciclos pipeline | CPI pipeline | Aceleração |
|---|---:|---:|---:|---:|---:|---:|
| `ula` | 16.010 | 80.042 | 5,00 | 20.012 | **1,25** | 4,0× |
| `memoria` | 10.276 | 55.468 | 5,40 | 16.414 | **1,60** | 3,4× |
| `desvios` | 4.554 | 24.348 | 5,35 | 7.498 | **1,65** | 3,2× |
| `chamadas` | 19.256 | 102.372 | 5,32 | 27.995 | **1,45** | 3,7× |
| `mul` | 4.540 | 26.788 | 5,90 | 9.276 | **2,04** | 2,9× |
| `crc32` | 15.373 | 76.857 | 5,00 | 19.471 | **1,27** | 3,9× |
| **total** | **70.009** | **365.875** | **5,23** | **100.666** | **1,44** | **3,6×** |

Sem a extensão M (`ISA=rv32i`), a multiplicação vira uma rotina de software:

| Configuração | Instruções | Ciclos | CPI | Tempo relativo |
|---|---:|---:|---:|---:|
| multiciclo, rv32i | 102.974 | 528.480 | 5,13 | 5,25 |
| multiciclo, rv32im | 70.009 | 365.875 | 5,23 | 3,63 |
| pipeline, rv32i | 102.974 | 144.017 | 1,40 | 1,43 |
| pipeline, rv32im | 70.009 | 100.666 | 1,44 | **1,00** |

O CPI sem M é um pouco menor (as instruções da rotina são simples e quase não param), mas o programa executa 47% mais instruções. No `mul`, a extensão M reduz o tempo do pipeline de 52.197 para 9.276 ciclos (5,6×).

Onde os ciclos vão, núcleo por núcleo:

- `ula` (1,25): o encaminhamento resolve toda a cadeia de dependências; o que sobra são os desvios do laço.
- `memoria` (1,60): *loads* seguidos do uso do dado (*load-use*) e as esperas da porta de dados da RAM.
- `desvios` (1,65): desvios dependentes de dados; cada desvio tomado custa duas bolhas (nesta medida, a previsão era "não tomado").
- `chamadas` (1,45): `jal` (uma bolha) e `jalr` de retorno (duas bolhas) a cada chamada.
- `mul` (2,04): a unidade M leva alguns ciclos por multiplicação, com EX parado.

**Previsão BTFN.** Com os desvios para trás previstos tomados em ID, o CPI total caiu de 1,44 para **1,36** (rv32im, 5,7% menos ciclos), e sem a extensão M, de 1,40 para 1,31:

| Núcleo de teste | Ciclos sem BTFN | Ciclos com BTFN | CPI sem BTFN | CPI com BTFN |
|---|---:|---:|---:|---:|
| `ula` | 20.012 | 18.015 | 1,25 | **1,13** |
| `memoria` | 16.414 | 14.389 | 1,60 | **1,40** |
| `desvios` | 7.498 | 6.894 | 1,65 | **1,51** |
| `chamadas` | 27.995 | 28.839 | 1,45 | 1,50 |
| `mul` | 9.276 | 8.866 | 2,04 | **1,95** |
| `crc32` | 19.471 | 17.938 | 1,27 | **1,17** |
| **total** | **100.666** | **94.941** | **1,44** | **1,36** |

O ganho vem dos laços: o desvio que fecha cada volta passa a perder 1 ciclo, em vez de 2. O `chamadas` piora 3%, porque tem desvios para trás que quase nunca são tomados, e cada um deles agora erra a previsão. A temporização melhorou junto: WNS de +0,168 ns na Nexys A7. As saídas de conferência (`chk`) são as mesmas.

**Leitura antecipada da RAM.** Com a previsão BTFN e a leitura antecipada juntas, o CPI total chega a **1,28** (rv32im, 10,7% menos ciclos que a v2.4) e a 1,26 sem a extensão M:

| Núcleo de teste | v2.4 | BTFN | BTFN e leitura antecipada |
|---|---:|---:|---:|
| `ula` | 1,25 | 1,13 | **1,13** |
| `memoria` | 1,60 | 1,40 | **1,20** |
| `desvios` | 1,65 | 1,51 | **1,36** |
| `chamadas` | 1,45 | 1,50 | **1,40** |
| `mul` | 2,04 | 1,95 | **1,84** |
| `crc32` | 1,27 | 1,17 | **1,17** |
| **total** | **1,44** | **1,36** | **1,28** |

O `memoria` é o que mais ganha, porque cada *load* da RAM deixa de esperar um ciclo em MEM. O `chamadas` recupera o que tinha perdido com o BTFN, porque restaura registradores da pilha. O caminho novo, do encaminhamento ao endereço da RAM, tem 0,29 ns de folga.

O WNS do SoC caiu para +0,002 ns na Nexys A7, mas o pior caminho continua sendo o da busca até o PC: a RAM ganhou uma ligação nova com o núcleo, e o posicionamento de tudo em volta mudou.

**Recursos e frequência.** O SoC completo da v2.4, com o pipeline, usa 12.113 LUTs, 10.805 *flip-flops*, as mesmas BRAMs e 36 DSPs, e fecha a 100 MHz. O núcleo sozinho tem 3.391 LUTs e 2.259 *flip-flops*, cerca de 700 LUTs e 400 *flip-flops* a mais que o multiciclo (veja [Resultados da síntese](../desenvolvimento/resultados-sintese.md)).

A folga fica entre 0 e 40 ps, conforme a síntese. Na primeira versão do RTL ela era de −1,97 ns, e o diagnóstico mostrou que, em quase todos os caminhos longos, 70 a 80% do atraso é **roteamento**: uma decisão tomada no fim do ciclo vai, no mesmo ciclo, a muitos *flip-flops* espalhados pelo chip. O que foi feito, sem custo de CPI:

- o pedido à memória de dados sai só de registradores: a parada do depurador, a interrupção e a intenção de acesso são decididas um ciclo antes, e a comparação dos *breakpoints* é feita com o PC da instrução em EX;
- o `rdy` da memória não chega aos CSRs nem ao PC: CSRs, `mret`, `fence.i` e `ebreak` nunca acessam a memória e fazem o *commit* sem olhar o `rdy`; a falha de acesso e o `minstret` dos *loads* e *stores* ficam um ciclo depois;
- os seletores do encaminhamento são calculados em ID e chegam registrados a EX, e uma cópia de `r_exmem.result` serve só ao encaminhamento;
- o alvo do `jalr` tem somador próprio, e o do `jal` e dos desvios sai direto dos bits da instrução, sem o `imm_gen`; o *load-use* é detectado pelo *opcode*;
- o descarte da fila de busca zera só os bits `valid`, e não as ~130 entradas;
- na NPU, o produto e a acumulação dos PEs foram para os DSP48 (o produto 8×8 e a soma de 32 bits em LUTs tinham 16 níveis de lógica).

O que sobra é um só tipo de caminho: a instrução que sai da BRAM, decide o `jal` em ID e carrega o PC. Ganhar mais folga a partir daqui exige um registrador na saída da BRAM de instruções, o que custa um ciclo em cada desvio tomado.

**Critérios de aceitação.** Conformidade I, M e Zifencei, todos os E2E (incluindo o `test_hazards`), FreeRTOS na simulação e na placa, depuração pelo GDB na placa (*breakpoints*, passo a passo, *watchpoints*) e CPI total de 1,44: cumpridos. A síntese do núcleo isolado a 125 MHz não foi medida.

## Roteiro

| Etapa | Conteúdo | Situação |
|---|---|---|
| 0 | *Release* v2.3.0: multiciclo estável, última compatível com o GUI-TCC | feita |
| 1 | RV32I em 5 estágios: encaminhamento, *load-use*, desvios, busca em *pipeline*; conformidade I | feita |
| 2 | Exceções precisas, interrupções, CSRs, `wfi`, extensão M e depurador | feita |
| 3 | Medição (CPI, recursos e frequência), núcleo padrão do SoC e resultados nesta página | feita (v2.4.0) |
| 4 | Otimizações: previsão estática BTFN (desvios para trás tomados, decididos em ID) e leitura antecipada da RAM (*loads* sem *stall*) | feita |

