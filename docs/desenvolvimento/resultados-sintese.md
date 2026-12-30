# Resultados da síntese

Esta página resume os relatórios gerados pelo `make fpga-build` para a **Nexys A7-100T** (dispositivo `xc7a100tcsg324-1`), com o SoC completo da versão 2.4.1: núcleo pipeline RV32IM, *crossbar* AXI4-Lite e ponte APB, memórias, DMA, controladores de interrupção, periféricos, UART2, NPU e o depurador para o GDB. Os relatórios ficam em `build/fpga/<placa>/reports/` e são refeitos a cada síntese; os números abaixo são da síntese da v2.4.1 (30/12/2026), com o Vivado 2025.2, depois do roteamento e da otimização física.

| Relatório | Conteúdo |
|---|---|
| `utilization_synth.rpt` | Recursos estimados após a síntese |
| `utilization_route.rpt` | Recursos após o roteamento (os números desta página) |
| `timing_summary.rpt` | Folgas de *setup* e *hold* e os caminhos mais lentos |
| `power.rpt` | Estimativa de consumo |

## Utilização de recursos

| Recurso | Usado | Disponível | Utilização |
|---|---:|---:|---:|
| LUTs | 12.207 | 63.400 | 19,3% |
| — como lógica | 11.842 | 63.400 | 18,7% |
| — como memória (RAM distribuída e registradores de deslocamento) | 365 | 19.000 | 1,9% |
| Registradores (*flip-flops*) | 10.661 | 126.800 | 8,4% |
| Blocos de RAM (BRAM36 equivalentes) | 107,5 | 135 | **79,6%** |
| DSPs (DSP48E1) | 36 | 240 | 15,0% |
| Pinos de E/S | 117 | 210 | 55,7% |

A lógica ocupa um quinto da FPGA; o recurso que limita o projeto é a **memória em bloco**, com quase 80% ocupados. A RAM principal de 256 KB ocupa 64 blocos de 4 KB; a memória de vídeo é declarada com $2^{17}$ posições de 1 byte (128 KB) e ocupa 32 blocos, embora a imagem use só 76.800 bytes; a Boot ROM ocupa 1; e o restante fica com as memórias locais e as filas da NPU e dos periféricos. Dos 36 DSPs, 32 são da NPU (o produto e a acumulação dos 16 PEs do arranjo sistólico) e 4, o multiplicador da extensão M.

!!! note "O que isso significa para o projeto"
    Aumentar a RAM principal ou as memórias da NPU esbarraria primeiro na BRAM, e não na lógica; dimensionar a memória de vídeo pelas 76.800 posições realmente usadas é a forma mais simples de liberar blocos. Há espaço de sobra em LUTs e DSPs para lógica nova, como um arranjo sistólico maior ou o núcleo com *pipeline*, desde que as memórias acompanhem.

## Recursos por bloco

Extraído com `report_utilization -hierarchical` do *checkpoint* pós-roteamento (`build/fpga/<placa>/checkpoints/post_route.dcp`). As colunas BRAM somam blocos de 36 Kb e meios blocos de 18 Kb. A última coluna indica se o bloco pode sair da síntese pelo `soc_config.yml` (ver [Configuração do SoC](../soc/memoria-dma.md#configuracao-do-soc)).

| Bloco | LUTs | FFs | BRAM36 | DSPs | Opcional |
|---|---:|---:|---:|---:|:---:|
| NPU (`npu_axil`) | 4.639 (38,0%) | 4.376 | 10 (4 + 12 × ½) | 32 | sim |
| Núcleo RV32IM pipeline | 3.321 (27,2%) | 2.295 | — | 4 | não |
| *Crossbar* AXI4-Lite (com os *register slices*) | 1.294 (10,6%) | 1.402 | — | — | não |
| Depurador (UART e GDB) | 842 (6,9%) | 588 | — | — | não |
| Ponte AXI4-Lite → APB (com a decodificação dos periféricos) | 834 (6,8%) | 110 | — | — | não |
| GPIO (portas, displays, LEDs RGB) | 302 | 827 | — | — | sim |
| DMA | 235 | 292 | 0,5 | — | sim |
| RAM principal (256 KB) | 233 | 21 | **64** | — | não |
| UART2 | 89 | 88 | — | — | sim |
| UART | 78 | 82 | — | — | não |
| VGA | 78 | 107 | **32** | — | sim |
| PLIC | 72 | 174 | — | — | sim |
| CLINT | 32 | 162 | — | — | não |
| Cartão SD (SPI) | 25 | 50 | — | — | sim |
| Roteador do núcleo, adaptadores da ROM e da RAM, Boot ROM (4 KB) e topo | 133 | 87 | 1 | — | não |
| **Total** | **12.207** | **10.661** | **107,5** | **36** | |

O que a tabela mostra:

* **A NPU continua o maior bloco,** com 38% das LUTs e 32 dos 36 DSPs. Na v2.4, o produto e a soma dos PEs passaram das LUTs para os DSP48: a NPU caiu de 6.408 para cerca de 4.640 LUTs e saiu da lista de caminhos críticos.
* **O núcleo pipeline custa cerca de 700 LUTs e 400 *flip-flops* a mais que o multiciclo** (3.321 contra 2.679 LUTs): os registradores de pipeline, a fila de busca, o encaminhamento e a detecção de *hazards*. Com a economia na NPU, o SoC da v2.4 ficou menor que o da v2.3.
* **A interconexão nova custa cerca de 2.100 LUTs e 1.500 *flip-flops*** (*crossbar*, *slices* e ponte), compensados pelo DMA, que caiu de 1.622 para 235 LUTs ao trocar o acesso combinacional ao barramento antigo pelos gerenciadores AXI4-Lite, e pela NPU, de 7.182 para 6.376. O total de LUTs subiu só 4,5% desde a v1.5 (12.034), com a extensão M incluída.
* **A ponte APB não é tão grande quanto parece.** Das 806 LUTs da linha, só umas 130 são da ponte: FSM, endereço, dado de leitura e escolha do periférico. O resto é lógica dos periféricos que o Vivado põe na hierarquia da ponte, porque depende dos registradores de endereço e de dado que ficam nela (`-flatten_hierarchy rebuilt`): os multiplexadores de leitura (338 LUTs), as prioridades da PLIC (142), a escrita no `mtime` do CLINT (69) e as decodificações de escrita. Os periféricos de controle custam, então, mais do que as suas linhas mostram, e a ponte, bem menos. A origem de cada LUT sai do nome da célula no *checkpoint*.
* **Os periféricos de controle são baratos:** mesmo somando a parte deles que aparece na ponte, UART, SD e CLINT ficam perto de 100 LUTs cada e a PLIC, de 250; um SPI ou um I²C novo deve custar o mesmo que a UART.
* **O depurador para o GDB custou cerca de 440 LUTs e 410 *flip-flops*** na v2.1 (de 167 para 608 LUTs): leitura e escrita da memória, escrita de registradores, leitura de CSRs, quatro *breakpoints* e dois *watchpoints* de 32 bits cada. O SoC inteiro cresceu 3,3% (de 12.577 para 12.991 LUTs); o núcleo encolheu um pouco, pela variação normal da otimização entre sínteses.
* **A memória está em dois blocos:** a RAM principal (64 BRAM36) e a memória de vídeo (32). Tirar o VGA da síntese libera 32 blocos.

## Temporização

O relógio do sistema é o oscilador de 100 MHz da placa (`sys_clk_pin`, período de 10 ns), e o projeto **fecha a temporização** sem nenhuma violação:

| Verificação | Pior folga | Caminhos verificados | Violações |
|---|---:|---:|---:|
| *Setup* (WNS) | 0,014 ns | 36.076 | 0 |
| *Hold* (WHS) | 0,030 ns | 36.076 | 0 |
| Largura de pulso (WPWS) | 3,750 ns | 11.303 | 0 |

A folga de *setup* é a margem entre o instante em que o dado chega a um registrador e o instante em que ele precisa estar estável antes da borda do relógio. Na v1.5, ela era de 18 ps (0 ps com a extensão M); os *register slices* do *crossbar* a levaram a 164 ps na v2.0, e ela ficou em 118 ps na v2.1, com o depurador novo. Com o núcleo pipeline (v2.4 e v2.4.1), ela fica entre 0 e 170 ps, conforme a síntese. O mesmo RTL deu +0,014 ns e +0,168 ns em duas sínteses, porque o posicionamento muda com qualquer detalhe, até uma constante diferente: os caminhos mais longos agora estão no próprio núcleo (veja abaixo e [Microarquitetura pipeline](../processador/pipeline.md#resultados)). As comparações dos *breakpoints* e *watchpoints* são registradas para ficar fora do caminho que congela o núcleo; sem isso, a v2.1 não fechava (WNS de −0,55 ns).

### Caminho crítico

| Item | Valor |
|---|---|
| Origem | `U_RAM/ram_reg_3_1_7` (porta A da RAM: a instrução buscada) |
| Destino | `U_CORE/r_pc_reg[13]` (uma das réplicas do PC) |
| Atraso total | 9,797 ns |
| Lógica | 3,322 ns (34%), em 7 níveis (inclui os ~2 ns de leitura da BRAM) |
| Roteamento | 6,475 ns (66%) |

A instrução sai da BRAM no início do ciclo e é decodificada em ID. Se for um `jal` ou um desvio para trás (previsão BTFN), o alvo carrega o PC e as réplicas dele no mesmo ciclo. É o grupo com mais caminhos perto do limite (cerca de 200 abaixo de 0,6 ns); os outros são o desvio em EX até o PC (+0,11 ns), o *crossbar* (+0,15 ns) e a NPU (+0,37 ns). As interrupções ficam longe do limite: o único caminho da PLIC na lista tem +0,46 ns de folga. Como nas versões anteriores, o atraso é dominado pelo **roteamento**: os fios entre as LUTs custam mais que as LUTs. Na v2.1, com o multiciclo, o caminho crítico era a resposta de um acesso fora da RAM, do *crossbar* até o PC.

### Frequência máxima: teste a 125 MHz (v2.1, multiciclo)

Uma síntese de teste com período de 8 ns (125 MHz) termina com WNS de −0,898 ns e 2.822 caminhos violando, o que dá uma frequência máxima perto de **112 MHz**. Os caminhos que falham se dividem em quatro grupos de tamanho parecido, com piores folgas entre −0,85 e −0,90 ns:

| Grupo | Caminhos | Pior folga | Onde |
|---|--:|--:|---|
| Barramento → núcleo | 643 | −0,898 ns | Resposta do barramento até os CSRs de *trap*, o `minstret` e o PC |
| NPU | 795 | −0,892 ns | Acumuladores do arranjo sistólico e endereços do im2col |
| Núcleo | 1.012 | −0,873 ns | Do registrador de instrução à escrita no banco de registradores |
| *Crossbar* | 263 | −0,851 ns | Do contador de transações pendentes à aceitação nos *slices* |

Chegar a 125 MHz exigiria mexer nos quatro: registrar a resposta do gerenciador da CPU no roteador (um ciclo a mais nos acessos fora da RAM), um estágio a mais no im2col da NPU, dividir o estado de execução do núcleo (ou o [núcleo *pipeline*](../processador/pipeline.md)) e pré-calcular a aceitação do *crossbar*. Além disso, um MMCM para gerar o relógio, com `clock_hz` atualizado no `soc_config.yml`.

## Extensão M

Comparação feita na v1.5, antes da interconexão nova: síntese de 01/12/2026 com o núcleo RV32I (12.034 LUTs, 7.537 *flip-flops*). A [extensão M](../processador/extensao-m.md) foi sintetizada em 28/12/2026 (Vivado 2025.2, Nexys A7-100T), com o restante do SoC igual:

| Item | Sem a extensão M | Com a extensão M | Diferença |
|---|---:|---:|---:|
| Núcleo multiciclo (LUTs) | 2.037 | 2.452 | +415 |
| Núcleo multiciclo (FFs) | 1.409 | 1.661 | +252 |
| Núcleo multiciclo (DSPs) | — | 4 | +4 |
| SoC (LUTs) | 12.034 | 12.677 | +643 |
| SoC (DSPs) | 16 | 20 | +4 |
| WNS (*setup*) | 0,018 ns | 0,000 ns | |

A unidade `muldiv_unit` sozinha ocupa 418 LUTs, 240 *flip-flops* e 4 DSPs (o multiplicador de 33 × 33 bits). Os caminhos que passam por ela têm folga de pelo menos 2,7 ns (4,3 ns nos DSPs), graças aos registradores antes e depois do multiplicador e ao divisor de um bit por ciclo.

A folga total caiu para zero, mas não por causa da unidade: o pior caminho era o do barramento antigo para a fila do DMA (`r_PC` → `r_fifo_count`), que variava de uma síntese para outra conforme o posicionamento. A interconexão da versão 2.0, com *register slices*, resolveu esse caminho.

## Potência

| Componente | Potência (W) |
|---|---:|
| **Dinâmica** | **0,329** |
| Estática do dispositivo | 0,103 |
| **Total** | **0,432** |

O SoC consome cerca de 0,43 W, com a junção a 27,0 °C. A maior parte da potência dinâmica vem das **memórias em bloco**, coerente com a utilização. A estimativa tem confiança baixa, porque foi feita sem dados de atividade dos sinais (o Vivado supõe taxas de chaveamento padrão, e por isso o número varia alguns centésimos de watt entre sínteses); para um número mais preciso, seria preciso alimentar o estimador com a atividade obtida em simulação.

## Como reproduzir

```bash
make fpga-build BOARD=nexys_a7
```

A tabela por bloco sai de `report_utilization -hierarchical -hierarchical_depth 2`, executado no Vivado sobre o *checkpoint* `build/fpga/nexys_a7/checkpoints/post_route.dcp`. Os relatórios saem em `build/fpga/nexys_a7/reports/`, e o registro completo do Vivado, em `build/fpga/nexys_a7/logs/build.log`. Para a Nexys 4, use `BOARD=nexys4`; o dispositivo é o mesmo, e os números são praticamente iguais (na síntese da v2.1, 12.953 LUTs, os mesmos 107,5 blocos de RAM e WNS de +0,048 ns). O fluxo está descrito em [Síntese em FPGA](sintese.md).
