# Verificação

A verificação do SoC usa testes **Cocotb**, escritos em Python, sobre o simulador **GHDL**. Cada teste gera os estímulos, calcula o resultado esperado com um modelo de referência em Python e o compara com a saída do RTL. Os testes são organizados em níveis, do bloco isolado ao SoC completo executando o bootloader.

## Níveis de teste

| Nível | Alvo | O que verifica | Exemplos |
|---|---|---|---|
| Unitário | `make test-unit-<bloco>` | Um bloco isolado, contra um modelo de referência | `alu`, `reg_file`, `imm_gen`, `lsu`, `main_fsm`, `csr_file`, `clint`, `plic`, `dma_controller`, `axil_crossbar`, `axil_to_apb_bridge`, `uart_controller`, `sd_spi` |
| Integração | `make test-int-<bloco>` | Vários blocos do núcleo juntos | `datapath`, `control` |
| *End-to-end* | `make test-e2e-<topo>` | Um programa em C compilado e executado | `processor_top` (núcleo + memória), `soc_top` (SoC com o bootloader) |
| Sistema operacional | `make test-rtos-all` (só local) | O FreeRTOS no SoC completo, carregado pelo bootloader pela UART | `rtos_teste` (preempção, contexto, *tick*, filas, mutex, interrupção externa) e `rtos_hal` (UART e DMA compartilhados por tarefas, com as linhas conferidas pelo testbench) |
| Conformidade | `make test-compliance` | A suíte oficial de testes de arquitetura (conjuntos I, M e Zifencei) | todas as instruções da ISA base, da extensão M e o `fence.i` |

Os testes do núcleo existem para as três microarquiteturas, escolhidas por `CORE_ARCH=pipeline` (padrão), `CORE_ARCH=multi_cycle` ou `CORE_ARCH=single_cycle`. O mesmo `CORE_ARCH` escolhe o núcleo dos testes do SoC, do FreeRTOS e da síntese (`make fpga-build CORE_ARCH=multi_cycle`); com `CORE_ARCH=soc` ou `perips`, o núcleo é o pipeline, ou o de `SOC_CORE`. Os testes de periféricos ficam em `sim/perips/`, e os do SoC, em `sim/soc/`. Para listar todos:

```bash
make list-tests
```

### Testes *end-to-end*

No teste `processor_top`, um programa de `sim/core/<núcleo>/e2e/sw/apps/` é compilado com o GCC e carregado na memória simulada; o teste acompanha a execução e confere o resultado. `APP=<programa>` escolhe o programa:

```bash
make test-e2e-processor_top APP=fibonacci
```

No teste `soc_top`, o bootloader real é compilado e embutido na Boot ROM, e o SoC inteiro é simulado a partir do *reset*. O `make test-rtos` vai além: o testbench envia o `rtos_teste` pela UART ao bootloader, como o `upload.py` faz na placa, e o FreeRTOS roda no SoC simulado (veja [FreeRTOS](../software/freertos.md#simulacao)).

### Suíte de conformidade

A suíte oficial (`riscv-arch-test`) fica em `sim/compliance/` e é **compartilhada** pelos núcleos: os testes descrevem a especificação, não a microarquitetura. Cada teste é compilado, executado no `processor_top` do núcleo escolhido e tem a assinatura de memória comparada com a referência em `sim/compliance/references/`.

```bash
make test-compliance                                  # conjunto I no pipeline (padrão)
make test-compliance CORE_ARCH=multi_cycle EXT=M      # outro conjunto, outro núcleo
```

Estão no repositório os conjuntos que o projeto usa ou deve usar em breve (`I`, `M`, `A`, `C`, `Zifencei` e `privilege`). Os conjuntos `I` e `M` têm as assinaturas de referência: as do `I` vêm da própria `riscv-arch-test`, e as do `M` foram geradas executando cada teste no QEMU, um modelo da ISA independente do RTL:

```bash
python3 scripts/gera_referencias_qemu.py M            # gera references/ do conjunto M
python3 scripts/gera_referencias_qemu.py I --check    # confere o método contra as referências oficiais do I
```

O método foi validado antes de ser usado: o QEMU reproduz, bit a bit, as 39 referências oficiais do conjunto `I`. Para um conjunto novo, gere as referências da mesma forma e confira o `I` com `--check`.

### Formas de onda

Cada teste grava as formas de onda em `build/<núcleo>/<teste>/wave.vcd` e os resultados em `results.xml` no mesmo diretório:

```bash
make test-unit-alu
gtkwave build/pipeline/alu/wave.vcd
```

## Técnicas de teste

Os níveis acima dizem **o que** é testado; esta seção diz **como**. Cada teste combina uma ou mais das técnicas abaixo, escolhidas pelo tipo de erro que cada uma costuma revelar.

| Técnica | Em uma frase | Que erro revela | Onde é usada |
|---|---|---|---|
| Modelo de referência (*golden model*) | O resultado esperado é calculado por um modelo independente em Python | Erros de lógica e de especificação | ULA, gerador de imediatos, banco de registradores, RAM, DMA, GPIO, NPU |
| Estímulos aleatórios (*fuzzing*) | Milhares de entradas sorteadas, comparadas com o modelo | Casos que ninguém pensou em testar | ULA, barramento, DMA, RAM, GPIO, cartão SD, NPU |
| Casos de borda | Valores extremos escolhidos a dedo | Erros de "um a mais", estouros, saturação | ULA (deslocamentos, comparações), DMA (`COUNT` 0 e 1), NPU |
| Concorrência e arbitragem | Vários gerenciadores disputando o mesmo recurso no mesmo ciclo | Erros de arbitragem, travas e prioridade | Barramento, PLIC |
| Robustez a uso indevido (*chaos monkey*) | Ações proibidas no meio de uma operação | Corrupção de estado por software mal-comportado | DMA, cartão SD, NPU |
| Contrapressão (*backpressure*) | O outro lado do *handshake* demora de propósito | Dados perdidos ou duplicados quando o fluxo para | FSM do núcleo, DMA, NPU |
| Modelos de dispositivos externos | O periférico conversa com uma imitação do dispositivo real | Erros de protocolo com o mundo externo | Cartão SD, memória do processador, subordinados do DMA |
| Teste de regressão de bug | Cada bug corrigido vira um teste que o reproduz | O mesmo bug voltando | RAM (escrita dupla), barramento |
| Ponta a ponta com *software* real | Programas em C compilados executam no RTL | Erros de integração entre *hardware* e *software* | `processor_top`, `soc_top` |
| Conformidade com a especificação | A suíte oficial compara a memória com assinaturas de referência | Desvios da ISA RV32I e da extensão M | Os dois núcleos (o M só no multiciclo) |
| Teste diferencial em *hardware* | Dois executores calculam a mesma coisa e os resultados são comparados | Erros que só aparecem na placa | NPU contra CPU (`bench_v2`) |
| *Hardware-in-the-loop* | Programas autoverificados rodam na FPGA | Erros de síntese, temporização e pinagem | `sw/tests/` |

### Modelo de referência (*golden model*)

O teste não traz respostas prontas: um modelo em Python, escrito a partir da especificação e sem olhar o VHDL, calcula o resultado esperado para cada estímulo, e o teste compara com a saída do RTL.

- `test_alu.py` implementa a ULA em Python (soma, deslocamentos, comparações com e sem sinal) e confere cada operação.
- `test_banked_ram.py` mantém uma memória espelho, atualizada a cada escrita (com a máscara de bytes), para conferir cada leitura das três portas.
- `test_dma_controller.py` liga o DMA a uma memória AXI4-Lite do `cocotbext-axi` e confere o conteúdo depois de cada cópia; `test_axil_crossbar.py` compara o tráfego aleatório dos três gerenciadores com um modelo da memória de cada subordinado.
- `test_gpio_controller.py` compara leituras e escritas aleatórias com um modelo das portas.

A independência é o que dá valor à técnica: se o modelo fosse uma tradução do VHDL, os dois errariam juntos.

### Estímulos aleatórios (*fuzzing*)

Em vez de poucos casos escolhidos, o teste sorteia muitos e confere todos com o modelo:

- `test_alu.py::test_randomized`: 1.000 operações com operandos aleatórios de 32 bits;
- `test_axil_crossbar.py::test_trafego_aleatorio`: leituras e escritas sorteadas dos três gerenciadores, com máscara de bytes, em todos os subordinados;
- `test_dma_controller.py::test_fuzzing`: 40 cópias com origem, destino e tamanho aleatórios, com o subordinado parando os canais AXI ao acaso;
- `test_banked_ram.py::test_aleatorio` (as três portas ao mesmo tempo), `test_gpio_controller.py::test_random_stress` e `test_sd_spi.py::test_random_stream` (bytes aleatórios com vários divisores de relógio).

Todos usam o gerador do Python, que o Cocotb inicializa com uma semente diferente a cada execução e registra no log (`Seeding Python random module with ...`) e no `results.xml`. Para reproduzir exatamente uma execução que falhou:

```bash
COCOTB_RANDOM_SEED=1796163403 make test-unit-alu
```

### Casos de borda

Complementam o *fuzzing* nos pontos onde a chance de erro é maior e a chance de um sorteio acertá-los é pequena:

- `test_alu.py::test_shifts` e `test_slt_logic`: deslocamento de um número negativo nas três variantes (SLL, SRL e SRA), onde a extensão de sinal faz diferença, e comparações entre os mesmos valores com e sem sinal (SLT e SLTU);
- `test_dma_controller.py::test_tamanho_zero_e_ocupado` e `test_memcpy`: uma cópia com `COUNT = 0` não pode acessar nada, e os tamanhos em volta da profundidade da FIFO (31, 32 e 33 palavras) são conferidos;
- `test_dma_controller.py::test_erro_leitura` e `test_erro_escrita`: um erro de barramento no meio da cópia para o DMA, acende o bit de erro e gera a interrupção; o início seguinte apaga o bit;
- `test_acesso.c` (E2E do núcleo): *load*, *store* e busca em endereços sem subordinado geram as exceções de acesso, com `mcause`, `mtval` e `mepc` certos, sem escrever no registrador de destino e sem contar no `minstret`.

### Concorrência e arbitragem

Testam o que acontece quando vários gerenciadores agem ao mesmo tempo, onde estão os erros mais difíceis de achar à mão:

- `test_axil_crossbar.py`: os três gerenciadores ao mesmo tempo, em subordinados diferentes e no mesmo subordinado (`test_concorrencia`), e as transações pendentes de um gerenciador que troca de subordinado, com as respostas na ordem dos pedidos (`test_pendentes_em_ordem`);
- `test_axil_to_apb_bridge.py`: leitura e escrita chegando juntas à ponte, atendidas uma por vez;
- `test_plic.py::test_plic_arbitration`: interrupções simultâneas resolvidas pela prioridade.

### Robustez a uso indevido (*chaos monkey*)

Simulam um *software* mal-comportado: durante uma operação, o teste faz exatamente o que não deveria, e verifica que o *hardware* se protege.

- `test_dma_controller.py::test_tamanho_zero_e_ocupado`: com uma cópia em andamento, o teste reescreve o endereço de origem; o DMA precisa ignorar a escrita;
- `test_sd_spi.py::test_write_while_busy`: uma escrita no registrador de dados durante uma transferência é ignorada;
- na NPU, `test_chaos_monkey_mmio` escreve lixo em registradores críticos enquanto ela calcula (ver a [documentação da NPU](https://risc-v-azedinha.github.io/NPU/)).

### Contrapressão (*backpressure*)

Num *handshake* (`vld`/`rdy`, VALID/READY do AXI4-Lite ou PREADY do APB), o outro lado pode demorar. Os testes inserem esperas de propósito para conferir que nada se perde nem se duplica quando o fluxo para:

- `test_main_fsm.py::test_load_stall_flow`: a memória segura o `rdy` e a FSM do núcleo precisa esperar sem avançar;
- os subordinados simulados do DMA respondem com latência configurável (`latency_cycles`);
- `test_vga_peripheral.py::test_vga_vazao`: uma rajada de escritas com o BREADY oscilando ao acaso; nenhuma resposta B pode se perder;
- `test_axil_to_apb_bridge.py`: periféricos simulados que seguram o PREADY por alguns ciclos;
- na NPU, `test_backpressure_torture` lê os resultados com atrasos aleatórios e longos, forçando a fila de saída a encher.

### Modelos de dispositivos externos

Quando o periférico conversa com algo de fora do chip, o teste imita esse algo:

- `test_sd_spi.py` traz um modelo de cartão microSD em modo SPI;
- o teste do `processor_top` tem um controlador de memória em Python que atende o núcleo e implementa endereços especiais de console (imprimir caractere e número) e de encerramento da simulação;
- o DMA é testado contra subordinados de barramento simulados.

### Teste de regressão de bug

Quando um bug é encontrado, primeiro escreve-se um teste que o reproduz (e falha), depois corrige-se o RTL até o teste passar; o teste fica no repositório para o bug não voltar. Exemplo: `test_axil_crossbar.py::test_troca_de_dono`, que reproduz um gerenciador em fluxo contínuo prendendo um subordinado: sem a troca de dono no rodízio do *crossbar*, o segundo gerenciador espera para sempre e o teste estoura o tempo.

### Ponta a ponta com *software* real

Os testes `processor_top` e `soc_top` (ver [Testes *end-to-end*](#testes-end-to-end)) executam programas compilados com o GCC no RTL. O do `soc_top` parte do *reset*, executa o bootloader real na Boot ROM e acompanha as escritas do programa na memória, conferindo os 18 primeiros termos da sequência de Fibonacci.

### Conformidade com a especificação

A [suíte oficial](#suite-de-conformidade) é um oráculo externo: as assinaturas de referência foram geradas por um modelo da ISA (o da própria `riscv-arch-test`, no conjunto I, e o QEMU, no M), e não pelo RTL do projeto. Ela cobre cada instrução do RV32I, incluindo os casos de desalinhamento, e cada instrução da extensão M, incluindo divisão por zero e estouro.

### Teste diferencial em *hardware*

Na placa, o `bench_v2` (`sw/server/bench_server.c` com `tools/bench_v2.py`) executa cada camada na NPU e recalcula o mesmo resultado na CPU, comparando byte a byte. Como os dois executores são independentes, uma divergência aponta um erro em um deles. Em todas as configurações medidas não houve divergência, e a NPU levou exatamente o mesmo número de ciclos em todas as repetições, o que também confirma o determinismo do acelerador. No estudo de caso da CNN, os resultados da FPGA também são comparados, bit a bit, com uma emulação da aritmética da NPU em Python.

### *Hardware-in-the-loop*

Os programas de [Testes na placa](#testes-na-placa) se autoverificam e imprimem `[ OK ]` ou `[FAIL]`, verificando o que a simulação não alcança: a síntese, a temporização a 100 MHz, a pinagem e a interação com dispositivos reais (cartão, Pmods, UART). Eles são rodados antes de cada versão publicada, com o *bitstream* que vai na *release*.

### O que não é feito

Para registro, duas técnicas comuns na indústria **não** são usadas:

- **Cobertura de código** (linhas, desvios, transições das FSMs): o GHDL usado no projeto (versão *mcode*) não a mede. O simulador NVC mede e é suportado pelo Cocotb; adotá-lo é o caminho para quantificar o quanto do RTL os testes exercitam.
- **Verificação formal** (provar propriedades para todas as entradas, por exemplo com SymbiYosys): nenhum bloco tem propriedades formais escritas.

## Testes na placa

Além da simulação, `sw/tests/` reúne programas que verificam cada periférico no hardware real, com autoverificação pela UART: `gpio_test`, `uart2_test`, `vga_test`, `timer_test`, `clint_test`, `plic_test`, `dma_test`, `dma_irq_test`, `npu_test`, `npu_irq_test` e `debug_test`. Eles são enviados como qualquer programa:

```bash
make upload SW=plic_test
```

## Integração contínua

O *workflow* do GitHub Actions (`.github/workflows/ci.yml`) roda a cada *push* e *pull request* na `main`:

1. **Detecção de mudanças:** um filtro de caminhos verifica se o RTL, os testes ou os *scripts* mudaram; se não, a simulação não roda.
2. **Testes seletivos:** o `scripts/smart_test.py` compara os arquivos alterados com o grafo de dependências de `soc_deps.yml` (gerado por `scripts/gera_deps.py`) e executa apenas os testes afetados.
3. **Conformidade:** a suíte oficial RV32I (`sim/compliance/`) roda para as duas microarquiteturas, monociclo e multiciclo; o conjunto M e os programas E2E `test_muldiv`, `test_csrs_maquina`, `test_wfi` e `test_acesso` rodam no multiciclo.
4. **Software:** o bootloader e todos os programas da FPGA (`sw/`) são compilados, para que uma mudança na HAL ou no BSP não quebre nenhum programa sem aviso.
