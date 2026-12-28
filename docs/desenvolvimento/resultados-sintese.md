# Resultados da síntese

Esta página resume os relatórios gerados pelo `make fpga-build` para a **Nexys A7-100T** (dispositivo `xc7a100tcsg324-1`), com o SoC completo: núcleo multiciclo, interconexão, memórias, DMA, controladores de interrupção, periféricos, UART2 e NPU. Os relatórios ficam em `build/fpga/<placa>/reports/` e são refeitos a cada síntese; os números abaixo são da síntese de 01/12/2026, com o Vivado 2025.2, depois do roteamento e da otimização física.

| Relatório | Conteúdo |
|---|---|
| `utilization_synth.rpt` | Recursos estimados após a síntese |
| `utilization_route.rpt` | Recursos após o roteamento (os números desta página) |
| `timing_summary.rpt` | Folgas de *setup* e *hold* e os caminhos mais lentos |
| `power.rpt` | Estimativa de consumo |

## Utilização de recursos

| Recurso | Usado | Disponível | Utilização |
|---|---:|---:|---:|
| LUTs | 12.034 | 63.400 | 19,0% |
| — como lógica | 11.669 | 63.400 | 18,4% |
| — como memória (RAM distribuída e registradores de deslocamento) | 365 | 19.000 | 1,9% |
| Registradores (*flip-flops*) | 7.537 | 126.800 | 5,9% |
| Blocos de RAM (BRAM36 equivalentes) | 107,5 | 135 | **79,6%** |
| DSPs (DSP48E1) | 16 | 240 | 6,7% |
| Pinos de E/S | 117 | 210 | 55,7% |
| *Buffers* globais de relógio | 2 | 32 | 6,3% |

A lógica ocupa menos de um quinto da FPGA; o recurso que limita o projeto é a **memória em bloco**, com quase 80% ocupados. Uma estimativa a partir dos tamanhos explica a conta: a RAM principal de 256 KB ocupa 64 blocos de 4 KB; a memória de vídeo é declarada com $2^{17}$ posições de 1 byte (128 KB), o que pode levar a até 32 blocos, embora a imagem use só 76.800 bytes; a Boot ROM ocupa 1; e o restante fica com as memórias locais e as filas da NPU e dos periféricos. Os 16 DSPs são os multiplicadores dos 16 PEs do arranjo sistólico da NPU.

A tabela por bloco, logo abaixo, confirma a conta.

!!! note "O que isso significa para o projeto"
    Aumentar a RAM principal ou as memórias da NPU esbarraria primeiro na BRAM, e não na lógica; dimensionar a memória de vídeo pelas 76.800 posições realmente usadas é a forma mais simples de liberar blocos. Por outro lado, há espaço de sobra em LUTs e DSPs para acrescentar lógica, como a [extensão M](#extensao-m) (que custou cerca de 420 LUTs e 4 DSPs) ou um arranjo sistólico maior, desde que as memórias acompanhem.

## Recursos por bloco

Extraído com `report_utilization -hierarchical` do *checkpoint* pós-roteamento (`build/fpga/<placa>/checkpoints/post_route.dcp`). As colunas BRAM somam blocos de 36 Kb e meios blocos de 18 Kb. A última coluna indica se o bloco pode sair da síntese pelo `soc_config.yml` (ver [Configuração do SoC](../soc/memoria-dma.md#configuracao-do-soc)).

| Bloco | LUTs | FFs | BRAM36 | DSPs | Opcional |
|---|---:|---:|---:|---:|:---:|
| NPU | 7.182 (59,7%) | 4.195 | 10 (4 + 12 × ½) | 16 | sim |
| — *datapath* (arranjo sistólico, im2col, PPU) | 4.747 | 2.560 | 10 | 16 | |
| — processador de comandos (descritores) | 1.286 | 87 | — | — | |
| — banco de registradores | 904 | 1.402 | — | — | |
| — controlador | 319 | 144 | — | — | |
| Núcleo RV32I multiciclo | 2.037 (16,9%) | 1.409 | — | — | não |
| DMA | 1.622 (13,5%) | 184 | 0,5 | — | sim |
| GPIO (portas, displays, LEDs RGB) | 300 | 828 | — | — | sim |
| Interconexão (*crossbar*) | 197 | 22 | — | — | não |
| Depurador (UART) | 176 | 161 | — | — | não |
| RAM principal (256 KB) | 143 | 21 | **64** | — | não |
| PLIC | 94 | 174 | — | — | sim |
| UART2 | 87 | 91 | — | — | sim |
| UART | 76 | 85 | — | — | não |
| VGA | 74 | 106 | **32** | — | sim |
| CLINT | 38 | 162 | — | — | não |
| Cartão SD (SPI) | 31 | 51 | — | — | sim |
| Boot ROM (4 KB) | — | — | 1 | — | não |
| **Total** | **12.034** | **7.537** | **107,5** | **16** | |

A Boot ROM não aparece separada no relatório, porque a síntese a absorve na hierarquia; o bloco que falta na soma (101 RAMB36 no total, contra 100 atribuídos) é o dela.

O que a tabela mostra:

* **A NPU domina a lógica:** quase 60% das LUTs e todos os DSPs. O processador de comandos e o banco de registradores somam 2.190 LUTs, quase tanto quanto o núcleo inteiro.
* **O DMA é grande para o que faz:** 1.622 LUTs, perto do núcleo, com só 184 *flip-flops*. É lógica combinacional, coerente com o caminho crítico abaixo, que nasce no DMA. É um candidato natural a otimização.
* **A memória está em dois blocos:** a RAM principal (64 BRAM36) e a memória de vídeo (32). Tirar o VGA da síntese libera 32 blocos, o suficiente para ampliar a RAM em 128 KB.
* **Os periféricos de microcontrolador são baratos:** UART, SD, PLIC e CLINT ficam abaixo de 100 LUTs cada; um SPI ou um I²C novo deve custar o mesmo.
* **Uma configuração mínima** (sem NPU, DMA, VGA, GPIO, SD, UART2 e PLIC) ficaria com cerca de 2.700 LUTs e 65 BRAM36, estimados pela soma dos blocos obrigatórios.

## Temporização

O relógio do sistema é o oscilador de 100 MHz da placa (`sys_clk_pin`, período de 10 ns), e o projeto **fecha a temporização** sem nenhuma violação:

| Verificação | Pior folga | Caminhos verificados | Violações |
|---|---:|---:|---:|
| *Setup* (WNS) | 0,018 ns | 28.307 | 0 |
| *Hold* (WHS) | 0,048 ns | 28.307 | 0 |
| Largura de pulso (WPWS) | 3,750 ns | 8.164 | 0 |

A folga de *setup* é a margem entre o instante em que o dado chega a um registrador e o instante em que ele precisa estar estável antes da borda do relógio. Uma folga positiva, mesmo pequena, significa que todos os caminhos cabem no período de 10 ns; a folga de 18 ps mostra que o projeto está no limite da frequência de 100 MHz.

### Caminho crítico

O caminho mais lento vai do endereço de origem do DMA ao contador da sua fila:

| Item | Valor |
|---|---|
| Origem | `GEN_DMA.U_DMA/r_src_addr_reg[30]` |
| Destino | `GEN_DMA.U_DMA/r_fifo_count_reg[1]` (*clock enable*) |
| Atraso total | 9,378 ns |
| Lógica | 2,016 ns (21%), em 11 níveis de LUT |
| Roteamento | 7,362 ns (79%) |

O endereço do DMA passa pela decodificação e pela arbitragem do *crossbar*, que são combinacionais, e a resposta do barramento volta para a lógica que controla a fila do DMA no mesmo ciclo. Logo atrás vem o estágio EX do núcleo (`r_IR` → `r_ALUResult`), que era o caminho crítico na síntese anterior. Os dois são dominados pelo **roteamento**, e não pela lógica, o que é típico de FPGAs: os fios entre as LUTs custam mais que as LUTs. Para chegar a esse resultado, o fluxo usa `phys_opt_design` antes e depois do roteamento, e alguns sinais de controle foram registrados um ciclo antes do uso (como a decisão de desvio, em EX_BR, e as escritas de configuração da NPU), quebrando caminhos combinacionais longos.

!!! warning "Margem para lógica nova"
    Com 18 ps de folga, qualquer bloco novo perto do *crossbar* ou do DMA pode quebrar a temporização. Registrar a interconexão (separar pedido e resposta, como no AXI4-Lite) é o passo que abre margem. Uma síntese de teste com período de 8 ns (125 MHz) termina com WNS de −1,2 ns, concentrado na NPU, no *crossbar* e no estágio EX.

## Extensão M

Os números acima são da síntese de 01/12/2026, com o núcleo RV32I. A [extensão M](../processador/multiciclo.md#extensao-m-multiplicacao-e-divisao) foi sintetizada em 28/12/2026 (Vivado 2025.2, Nexys A7-100T), com o restante do SoC igual:

| Item | Sem a extensão M | Com a extensão M | Diferença |
|---|---:|---:|---:|
| Núcleo multiciclo (LUTs) | 2.037 | 2.452 | +415 |
| Núcleo multiciclo (FFs) | 1.409 | 1.661 | +252 |
| Núcleo multiciclo (DSPs) | — | 4 | +4 |
| SoC (LUTs) | 12.034 | 12.677 | +643 |
| SoC (DSPs) | 16 | 20 | +4 |
| WNS (*setup*) | 0,018 ns | 0,000 ns | |

A unidade `muldiv_unit` sozinha ocupa 418 LUTs, 240 *flip-flops* e 4 DSPs (o multiplicador de 33 × 33 bits). Os caminhos que passam por ela têm folga de pelo menos 2,7 ns (4,3 ns nos DSPs), graças aos registradores antes e depois do multiplicador e ao divisor de um bit por ciclo.

A folga total caiu para zero, mas não por causa da unidade: o pior caminho continua sendo o do *crossbar* para a fila do DMA (agora a partir do PC do núcleo, `r_PC` → `r_fifo_count`), que varia de uma síntese para outra conforme o posicionamento. A temporização fecha, sem violações; o aviso acima, sobre registrar a interconexão, fica mais urgente.

## Potência

| Componente | Potência (W) |
|---|---:|
| Blocos de RAM | 0,180 |
| Sinais (roteamento) | 0,043 |
| Relógios | 0,028 |
| E/S | 0,027 |
| Lógica | 0,026 |
| DSPs | 0,006 |
| **Dinâmica** | **0,311** |
| Estática do dispositivo | 0,103 |
| **Total** | **0,414** |

O SoC consome cerca de 0,4 W, com a junção a 26,9 °C. A maior parte da potência dinâmica vem das **memórias em bloco**, coerente com a utilização. A estimativa tem confiança baixa, porque foi feita sem dados de atividade dos sinais (o Vivado supõe taxas de chaveamento padrão, e por isso o número varia alguns centésimos de watt entre sínteses); para um número mais preciso, seria preciso alimentar o estimador com a atividade obtida em simulação.

## Como reproduzir

```bash
make fpga-build BOARD=nexys_a7
```

A tabela por bloco sai de `report_utilization -hierarchical -hierarchical_depth 2`, executado no Vivado sobre o *checkpoint* `build/fpga/nexys_a7/checkpoints/post_route.dcp`. Os relatórios saem em `build/fpga/nexys_a7/reports/`, e o registro completo do Vivado, em `build/fpga/nexys_a7/logs/build.log`. Para a Nexys 4, use `BOARD=nexys4`; o dispositivo é o mesmo, e os números são praticamente iguais (na última síntese, 11.912 LUTs e os mesmos 107,5 blocos de RAM). O fluxo está descrito em [Síntese em FPGA](sintese.md).
