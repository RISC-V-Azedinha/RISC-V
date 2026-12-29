# Resultados da síntese

Esta página resume os relatórios gerados pelo `make fpga-build` para a **Nexys A7-100T** (dispositivo `xc7a100tcsg324-1`), com o SoC completo da versão 2.1: núcleo multiciclo RV32IM, *crossbar* AXI4-Lite e ponte APB, memórias, DMA, controladores de interrupção, periféricos, UART2, NPU e o depurador para o GDB. Os relatórios ficam em `build/fpga/<placa>/reports/` e são refeitos a cada síntese; os números abaixo são da síntese de 29/12/2026, com o Vivado 2025.2, depois do roteamento e da otimização física.

| Relatório | Conteúdo |
|---|---|
| `utilization_synth.rpt` | Recursos estimados após a síntese |
| `utilization_route.rpt` | Recursos após o roteamento (os números desta página) |
| `timing_summary.rpt` | Folgas de *setup* e *hold* e os caminhos mais lentos |
| `power.rpt` | Estimativa de consumo |

## Utilização de recursos

| Recurso | Usado | Disponível | Utilização |
|---|---:|---:|---:|
| LUTs | 12.991 | 63.400 | 20,5% |
| — como lógica | 12.626 | 63.400 | 19,9% |
| — como memória (RAM distribuída e registradores de deslocamento) | 365 | 19.000 | 1,9% |
| Registradores (*flip-flops*) | 10.095 | 126.800 | 8,0% |
| Blocos de RAM (BRAM36 equivalentes) | 107,5 | 135 | **79,6%** |
| DSPs (DSP48E1) | 20 | 240 | 8,3% |
| Pinos de E/S | 117 | 210 | 55,7% |

A lógica ocupa um quinto da FPGA; o recurso que limita o projeto é a **memória em bloco**, com quase 80% ocupados. A RAM principal de 256 KB ocupa 64 blocos de 4 KB; a memória de vídeo é declarada com $2^{17}$ posições de 1 byte (128 KB) e ocupa 32 blocos, embora a imagem use só 76.800 bytes; a Boot ROM ocupa 1; e o restante fica com as memórias locais e as filas da NPU e dos periféricos. Dos 20 DSPs, 16 são os multiplicadores dos PEs do arranjo sistólico da NPU e 4, o multiplicador da extensão M.

!!! note "O que isso significa para o projeto"
    Aumentar a RAM principal ou as memórias da NPU esbarraria primeiro na BRAM, e não na lógica; dimensionar a memória de vídeo pelas 76.800 posições realmente usadas é a forma mais simples de liberar blocos. Há espaço de sobra em LUTs e DSPs para lógica nova, como um arranjo sistólico maior ou o núcleo com *pipeline*, desde que as memórias acompanhem.

## Recursos por bloco

Extraído com `report_utilization -hierarchical` do *checkpoint* pós-roteamento (`build/fpga/<placa>/checkpoints/post_route.dcp`). As colunas BRAM somam blocos de 36 Kb e meios blocos de 18 Kb. A última coluna indica se o bloco pode sair da síntese pelo `soc_config.yml` (ver [Configuração do SoC](../soc/memoria-dma.md#configuracao-do-soc)).

| Bloco | LUTs | FFs | BRAM36 | DSPs | Opcional |
|---|---:|---:|---:|---:|:---:|
| NPU (`npu_axil`) | 6.408 (49,3%) | 4.251 | 10 (4 + 12 × ½) | 16 | sim |
| Núcleo RV32IM multiciclo | 2.679 (20,6%) | 1.875 | — | 4 | não |
| *Crossbar* AXI4-Lite (com os *register slices*) | 1.310 (10,1%) | 1.402 | — | — | não |
| Ponte AXI4-Lite → APB (com a decodificação dos periféricos) | 828 (6,4%) | 109 | — | — | não |
| Depurador (UART e GDB) | 608 (4,7%) | 571 | — | — | não |
| GPIO (portas, displays, LEDs RGB) | 303 | 827 | — | — | sim |
| DMA | 235 | 292 | 0,5 | — | sim |
| RAM principal (256 KB) | 156 | 21 | **64** | — | não |
| UART2 | 90 | 88 | — | — | sim |
| UART | 78 | 82 | — | — | não |
| VGA | 77 | 107 | **32** | — | sim |
| PLIC | 72 | 174 | — | — | sim |
| CLINT | 32 | 162 | — | — | não |
| Cartão SD (SPI) | 25 | 50 | — | — | sim |
| Roteador do núcleo, adaptadores da ROM e da RAM, Boot ROM (4 KB) e topo | 90 | 84 | 1 | — | não |
| **Total** | **12.991** | **10.095** | **107,5** | **20** | |

O que a tabela mostra:

* **A NPU domina a lógica:** metade das LUTs e 16 dos 20 DSPs.
* **A interconexão nova custa cerca de 2.100 LUTs e 1.500 *flip-flops*** (*crossbar*, *slices* e ponte), compensados pelo DMA, que caiu de 1.622 para 235 LUTs ao trocar o acesso combinacional ao barramento antigo pelos mestres AXI4-Lite, e pela NPU, de 7.182 para 6.376. O total de LUTs subiu só 4,5% desde a v1.5 (12.034), com a extensão M incluída.
* **A ponte APB não é tão grande quanto parece.** Das 806 LUTs da linha, só umas 130 são da ponte: FSM, endereço, dado de leitura e escolha do periférico. O resto é lógica dos periféricos que o Vivado põe na hierarquia da ponte, porque depende dos registradores de endereço e de dado que ficam nela (`-flatten_hierarchy rebuilt`): os multiplexadores de leitura (338 LUTs), as prioridades da PLIC (142), a escrita no `mtime` do CLINT (69) e as decodificações de escrita. Os periféricos de controle custam, então, mais do que as suas linhas mostram, e a ponte, bem menos. A origem de cada LUT sai do nome da célula no *checkpoint*.
* **Os periféricos de controle são baratos:** mesmo somando a parte deles que aparece na ponte, UART, SD e CLINT ficam perto de 100 LUTs cada e a PLIC, de 250; um SPI ou um I²C novo deve custar o mesmo que a UART.
* **O depurador para o GDB custou cerca de 440 LUTs e 410 *flip-flops*** na v2.1 (de 167 para 608 LUTs): leitura e escrita da memória, escrita de registradores, leitura de CSRs, quatro *breakpoints* e dois *watchpoints* de 32 bits cada. O SoC inteiro cresceu 3,3% (de 12.577 para 12.991 LUTs); o núcleo encolheu um pouco, pela variação normal da otimização entre sínteses.
* **A memória está em dois blocos:** a RAM principal (64 BRAM36) e a memória de vídeo (32). Tirar o VGA da síntese libera 32 blocos.

## Temporização

O relógio do sistema é o oscilador de 100 MHz da placa (`sys_clk_pin`, período de 10 ns), e o projeto **fecha a temporização** sem nenhuma violação:

| Verificação | Pior folga | Caminhos verificados | Violações |
|---|---:|---:|---:|
| *Setup* (WNS) | 0,118 ns | 34.139 | 0 |
| *Hold* (WHS) | 0,021 ns | 34.139 | 0 |
| Largura de pulso (WPWS) | 3,750 ns | 10.723 | 0 |

A folga de *setup* é a margem entre o instante em que o dado chega a um registrador e o instante em que ele precisa estar estável antes da borda do relógio. Na v1.5, ela era de 18 ps (0 ps com a extensão M); os *register slices* do *crossbar* a levaram a 164 ps na v2.0, e ela ficou em 118 ps na v2.1, com o depurador novo. As comparações dos *breakpoints* e *watchpoints* são registradas para ficar fora do caminho que congela o núcleo; sem isso, a v2.1 não fechava (WNS de −0,55 ns).

### Caminho crítico

| Item | Valor |
|---|---|
| Origem | `U_XBAR/GEN_SLAVES[2].U_B/GEN_REG.r_skid_vld_reg` (*slice* do canal B da RAM) |
| Destino | `U_CORE/U_DATAPATH/r_PC_reg[10]` (*clock enable*) |
| Atraso total | 9,504 ns |
| Lógica | 2,838 ns (30%), em 14 níveis |
| Roteamento | 6,666 ns (70%) |

A resposta de um acesso da CPU fora da RAM volta pelo adaptador, pelo *crossbar* e pelo roteador e decide, no mesmo ciclo, se a instrução termina ou vira exceção (o que atualiza o PC, o `minstret` e os CSRs de *trap*). É o mesmo caminho da v2.0, que nesta síntese terminou no PC em vez do `minstret`. Como nas versões anteriores, o atraso é dominado pelo **roteamento**: os fios entre as LUTs custam mais que as LUTs.

### Frequência máxima: teste a 125 MHz

Uma síntese de teste com período de 8 ns (125 MHz) termina com WNS de −0,898 ns e 2.822 caminhos violando, o que dá uma frequência máxima perto de **112 MHz**. Os caminhos que falham se dividem em quatro grupos de tamanho parecido, com piores folgas entre −0,85 e −0,90 ns:

| Grupo | Caminhos | Pior folga | Onde |
|---|--:|--:|---|
| Barramento → núcleo | 643 | −0,898 ns | Resposta do barramento até os CSRs de *trap*, o `minstret` e o PC |
| NPU | 795 | −0,892 ns | Acumuladores do arranjo sistólico e endereços do im2col |
| Núcleo | 1.012 | −0,873 ns | Do registrador de instrução à escrita no banco de registradores |
| *Crossbar* | 263 | −0,851 ns | Do contador de transações pendentes à aceitação nos *slices* |

Chegar a 125 MHz exigiria mexer nos quatro: registrar a resposta do mestre da CPU no roteador (um ciclo a mais nos acessos fora da RAM), um estágio a mais no im2col da NPU, dividir o estado de execução do núcleo (ou o [núcleo *pipeline*](../processador/pipeline.md)) e pré-calcular a aceitação do *crossbar*. Além disso, um MMCM para gerar o relógio, com `clock_hz` atualizado no `soc_config.yml`.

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
| **Dinâmica** | **0,304** |
| Estática do dispositivo | 0,103 |
| **Total** | **0,407** |

O SoC consome cerca de 0,4 W, com a junção a 26,9 °C. A maior parte da potência dinâmica vem das **memórias em bloco**, coerente com a utilização. A estimativa tem confiança baixa, porque foi feita sem dados de atividade dos sinais (o Vivado supõe taxas de chaveamento padrão, e por isso o número varia alguns centésimos de watt entre sínteses); para um número mais preciso, seria preciso alimentar o estimador com a atividade obtida em simulação.

## Como reproduzir

```bash
make fpga-build BOARD=nexys_a7
```

A tabela por bloco sai de `report_utilization -hierarchical -hierarchical_depth 2`, executado no Vivado sobre o *checkpoint* `build/fpga/nexys_a7/checkpoints/post_route.dcp`. Os relatórios saem em `build/fpga/nexys_a7/reports/`, e o registro completo do Vivado, em `build/fpga/nexys_a7/logs/build.log`. Para a Nexys 4, use `BOARD=nexys4`; o dispositivo é o mesmo, e os números são praticamente iguais (na síntese da v2.1, 12.953 LUTs, os mesmos 107,5 blocos de RAM e WNS de +0,048 ns). O fluxo está descrito em [Síntese em FPGA](sintese.md).
