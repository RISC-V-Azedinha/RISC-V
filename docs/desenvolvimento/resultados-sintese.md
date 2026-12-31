# Resultados da síntese

Esta página resume os relatórios gerados pelo `make fpga-build` para a **Nexys A7-100T** (dispositivo `xc7a100tcsg324-1`), com o SoC completo da versão 2.5:
- núcleo *pipeline* RV32IM;
- *crossbar* AXI4-Lite e ponte APB;
- Boot ROM de 8 KB e RAM em 4 bancos;
- controlador DDR2, com a *cache* de 8 KB, o MIG e o conversor de relógio;
- DMA, controladores de interrupção, periféricos, UART2, NPU e o depurador para o GDB.

Os relatórios ficam em `build/fpga/<placa>/reports/` e são refeitos a cada síntese. Os números abaixo são da síntese de 31/12/2026, com o Vivado 2025.2, depois do roteamento e da otimização física.

| Relatório | Conteúdo |
|---|---|
| `utilization_synth.rpt` | Recursos estimados após a síntese |
| `utilization_route.rpt` | Recursos após o roteamento (os números desta página) |
| `timing_summary.rpt` | Folgas de *setup* e *hold* e os caminhos mais lentos |
| `power.rpt` | Estimativa de consumo |

## Utilização de recursos

| Recurso | Nexys A7 (com DDR2) | Utilização | Nexys 4 (sem DDR2) | Disponível |
|---|---:|---:|---:|---:|
| LUTs | 18.642 | 29,4% | 12.373 | 63.400 |
| — como lógica | 17.392 | 27,4% | | 63.400 |
| — como memória (RAM distribuída e registradores de deslocamento) | 1.250 | 6,6% | | 19.000 |
| Registradores (*flip-flops*) | 17.401 | 13,7% | 11.085 | 126.800 |
| Blocos de RAM (BRAM36 equivalentes) | 112,5 | **83,3%** | 108,5 | 135 |
| DSPs (DSP48E1) | 36 | 15,0% | 36 | 240 |
| Pinos de E/S | 163 | 77,6% | 117 | 210 |

Na Nexys A7, um terço das LUTs a mais vem da DDR2, e quase tudo é da Xilinx: o MIG ocupa 3.922 LUTs e o conversor de relógio AXI, 417. A *cache* do controlador, escrita no projeto, ocupa 1.639. Sem a DDR2, o SoC da Nexys 4 fica praticamente do tamanho da v2.4.1 (12.207 LUTs). Os 46 pinos a mais são os da DDR2.

O recurso que limita o projeto continua sendo a **memória em bloco**, com 83% ocupados:
- a RAM principal de 256 KB ocupa 64 blocos;
- a memória de vídeo, declarada com $2^{17}$ posições de 1 byte (128 KB), ocupa 32 blocos, embora a imagem use só 76.800 bytes;
- a NPU ocupa 10;
- a *cache* da DDR2, 4;
- a Boot ROM de 8 KB, 2;
- o DMA, meio.

Dos 36 DSPs, 32 são da NPU (o produto e a acumulação dos 16 PEs do arranjo sistólico) e 4 são do multiplicador da extensão M.

!!! note "O que isso significa para o projeto"
    Aumentar as memórias internas esbarraria primeiro na BRAM, e não na lógica. É por isso que a memória grande do SoC é a DDR2, atrás de uma *cache* pequena. Dimensionar a memória de vídeo pelas 76.800 posições realmente usadas é a forma mais simples de liberar blocos. Há espaço de sobra em LUTs e DSPs para lógica nova.

## Recursos por bloco

Extraído com `report_utilization -hierarchical` do *checkpoint* pós-roteamento da Nexys A7 (`build/fpga/nexys_a7/checkpoints/post_route.dcp`). As colunas BRAM somam blocos de 36 Kb e meios blocos de 18 Kb. A última coluna indica se o bloco pode sair da síntese pelo `soc_config.yml` (ver [Configuração do SoC](../soc/memoria-dma.md#configuracao-do-soc)).

| Bloco | LUTs | FFs | BRAM36 | DSPs | Opcional |
|---|---:|---:|---:|---:|:---:|
| NPU (`npu_axil`) | 4.720 (25,3%) | 4.905 | 10 (4 + 12 × ½) | 32 | sim |
| MIG da DDR2 (IP da Xilinx) | 3.922 (21,0%) | 3.600 | — | — | pela placa |
| Núcleo RV32IM *pipeline* | 3.417 (18,3%) | 2.317 | — | 4 | não |
| *Cache* da DDR2 (`ddr2_cache`) | 1.639 (8,8%) | 1.127 | 4 | — | pela placa |
| *Crossbar* AXI4-Lite (com os *register slices*) | 1.530 (8,2%) | 1.589 | — | — | não |
| Depurador (UART e GDB) | 912 | 592 | — | — | não |
| Ponte AXI4-Lite → APB (com a decodificação dos periféricos) | 806 | 108 | — | — | não |
| Conversor de relógio AXI (100 ↔ 81,25 MHz, IP da Xilinx) | 417 | 1.146 | — | — | pela placa |
| RAM principal em 4 bancos (256 KB) | 323 | 83 | **64** | — | não |
| GPIO (portas, *displays*, LEDs RGB) | 303 | 827 | — | — | sim |
| DMA | 238 | 296 | 0,5 | — | sim |
| UART2 | 90 | 88 | — | — | sim |
| VGA | 80 | 108 | **32** | — | sim |
| UART | 76 | 82 | — | — | não |
| PLIC | 73 | 174 | — | — | sim |
| CLINT | 32 | 162 | — | — | não |
| Cartão SD (SPI) | 25 | 50 | — | — | sim |
| Roteador do núcleo, Boot ROM (8 KB), `sysid` e topo | 40 | 147 | 2 | — | não |
| **Total** | **18.642** | **17.401** | **112,5** | **36** | |

O que a tabela mostra:

* **A DDR2 custa cerca de 6.000 LUTs, e dois terços são do MIG.** A *cache* (1.639 LUTs) é a maior parte do que o projeto escreveu para a DDR2: as *tags*, as três portas (dados, busca e DMA), as duas máquinas de falta, o *buffer* de linha e o rodízio dos canais AXI4. O MIG e o conversor só entram na Nexys A7. Na Nexys 4, o `soc_top` é sintetizado com `G_DDR2 = false`, e a região `0xC` responde com erro.
* **A RAM em bancos custa 90 LUTs a mais que a RAM antiga** (323 contra 233), pelos quatro árbitros e pela escolha do dado de leitura. Ela ocupa os mesmos 64 blocos.
* **A NPU continua o maior bloco escrito no projeto,** com 32 dos 36 DSPs. Na v2.4, o produto e a soma dos PEs passaram das LUTs para os DSP48: a NPU caiu de 6.408 para cerca de 4.700 LUTs e saiu da lista de caminhos críticos.
* **O núcleo *pipeline* custa cerca de 750 LUTs e 650 *flip-flops* a mais que o multiciclo** (3.417 contra 2.679 LUTs): os registradores de *pipeline*, a fila de busca, o encaminhamento e a detecção de *hazards*.
* **A ponte APB não é tão grande quanto parece.** Das 806 LUTs da linha, só umas 130 são da ponte: a FSM, o endereço, o dado de leitura e a escolha do periférico. O resto é lógica dos periféricos que o Vivado põe na hierarquia da ponte, porque depende dos registradores de endereço e de dado que ficam nela (`-flatten_hierarchy rebuilt`): os multiplexadores de leitura, as prioridades da PLIC, a escrita no `mtime` do CLINT e as decodificações de escrita.
* **Os periféricos de controle são baratos:** mesmo somando a parte deles que aparece na ponte, a UART, o SD e o CLINT ficam perto de 100 LUTs cada, e a PLIC, de 250.
* **A memória está em dois blocos grandes:** a RAM principal (64 BRAM36) e a memória de vídeo (32). Tirar o VGA da síntese libera 32 blocos.

## Temporização

O relógio do sistema é o oscilador de 100 MHz da placa (`sys_clk_pin`, período de 10 ns). O MIG gera os relógios dele a partir do mesmo oscilador: 325 MHz na memória e 81,25 MHz no lado do usuário. O projeto **fecha a temporização** sem nenhuma violação:

| Verificação | Nexys A7 | Caminhos | Nexys 4 |
|---|---:|---:|---:|
| *Setup* (WNS) | +0,208 ns | 57.003 | +0,214 ns |
| *Hold* (WHS) | +0,030 ns | 57.001 | |
| Largura de pulso (WPWS) | +0,206 ns | 19.738 | |

Os números são os dos *bitstreams* da release v2.5.0. A Nexys A7 fechou na tentativa 3 do `build.tcl`, e a Nexys 4, na tentativa 2.

O projeto mantém uma folga de *setup* de pelo menos +0,2 ns a 100 MHz, e não só ≥ 0. Ela absorve a variação entre sínteses: o posicionamento muda com qualquer detalhe, e o mesmo RTL da v2.4.1 já deu +0,014 ns e +0,168 ns em duas sínteses. Para chegar lá com a DDR2, o `build.tcl` tenta até seis estratégias de implementação e fica com a primeira que passa da folga pedida ([Síntese em FPGA](sintese.md)). O RTL também ajudou:
- a comparação de *tag* do DMA na *cache* passou a ser registrada;
- uma falta da CPU passou a ser decidida no ciclo seguinte;
- os multiplexadores do roteador viraram AND-OR com seleção registrada.

O histórico: na v1.5, a folga era de 18 ps (0 ps com a extensão M); os *register slices* do *crossbar* a levaram a 164 ps na v2.0, e ela ficou em 118 ps na v2.1, com o depurador novo. Com o núcleo *pipeline* (v2.4), ela ficou entre 0 e 170 ps, conforme a síntese. As comparações dos *breakpoints* e *watchpoints* são registradas para ficar fora do caminho que congela o núcleo; sem isso, a v2.1 não fechava (WNS de −0,55 ns).

### Caminho crítico

| Item | Valor |
|---|---|
| Origem | `U_RAM/GEN_BANKS[3].ram_reg_0_3` (um banco da RAM: a instrução buscada) |
| Destino | `U_CORE/r_pc_reg[29]` (o PC) |
| Atraso total | 9,794 ns |
| Lógica | 3,446 ns (35%), em 8 níveis (inclui os ~2 ns de leitura da BRAM) |
| Roteamento | 6,348 ns (65%) |

O caminho é o mesmo da v2.4.1, agora com a escolha do banco no meio. A instrução sai da BRAM no início do ciclo e é decodificada em ID. Se for um `jal` ou um desvio para trás (previsão BTFN), o alvo carrega o PC no mesmo ciclo. Como nas versões anteriores, o atraso é dominado pelo **roteamento**: os fios entre as LUTs custam mais que as LUTs. Na v2.1, com o multiciclo, o caminho crítico era a resposta de um acesso fora da RAM, do *crossbar* até o PC.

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
| E/S (sobretudo os pinos da DDR2) | 0,552 |
| MMCMs e PLL (relógios do sistema e do MIG) | 0,334 |
| Sinais e lógica | 0,163 |
| PHASERs do MIG | 0,110 |
| Relógios | 0,086 |
| Blocos de RAM | 0,069 |
| **Dinâmica** | **1,335** |
| Estática do dispositivo | 0,115 |
| **Total** | **1,450** |

Na Nexys A7, o SoC consome cerca de 1,45 W, com a junção a 31,6 °C. Na v2.4.1, sem a DDR2, eram 0,43 W. A diferença é quase toda da interface da DDR2: os pinos de E/S com terminação, os PHASERs, o PLL e o MMCM do MIG. A estimativa tem confiança baixa, porque foi feita sem dados de atividade dos sinais (o Vivado supõe taxas de chaveamento padrão, e por isso o número varia entre sínteses). Para um número mais preciso, seria preciso alimentar o estimador com a atividade obtida em simulação.

## Como reproduzir

```bash
make fpga-build BOARD=nexys_a7
```

A tabela por bloco sai de `report_utilization -hierarchical -hierarchical_depth 3`, executado no Vivado sobre o *checkpoint* `build/fpga/nexys_a7/checkpoints/post_route.dcp`. Os relatórios saem em `build/fpga/nexys_a7/reports/`, e o registro completo do Vivado, em `build/fpga/nexys_a7/logs/build.log`. Para a Nexys 4, use `BOARD=nexys4`: o dispositivo é o mesmo, mas a síntese sai sem a DDR2 (12.373 LUTs, 108,5 blocos de RAM e WNS de +0,491 ns na v2.5). O fluxo está descrito em [Síntese em FPGA](sintese.md).
