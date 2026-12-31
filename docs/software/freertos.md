# FreeRTOS

O SoC roda o [FreeRTOS](https://www.freertos.org/), um sistema operacional de tempo real (RTOS) pequeno, usado em microcontroladores e no ESP-IDF da Espressif. Com ele, um programa se divide em **tarefas** independentes, que o *kernel* alterna sozinho: uma tarefa pisca um LED, outra atende a UART, outra calcula, e cada uma é escrita como se tivesse a CPU só para ela.

O porte usa o *port* oficial do FreeRTOS para RISC-V (`portable/GCC/RISC-V`), sem modificações: os núcleos pipeline e multiciclo implementam tudo o que ele exige do *hardware*.

| Item | Valor |
|---|---|
| Versão do *kernel* | V11.3.3 (submódulo em `sw/third_party/FreeRTOS-Kernel`) |
| *Port* | `portable/GCC/RISC-V`, extensões `RISCV_MTIME_CLINT_no_extensions` |
| *Tick* | 1 kHz (1 ms), gerado pelo temporizador do CLINT (`mtime`/`mtimecmp`) |
| Escalonamento | Preemptivo por prioridade, com divisão de tempo (*time slicing*) entre tarefas de mesma prioridade; 5 prioridades |
| Memória dinâmica | `heap_4` com 96 KB |
| Pilha das interrupções | 2 KB, separada das pilhas das tarefas |
| Interrupções externas | Pela PLIC, com as mesmas ISRs do *bare-metal* (`hal_irq_register`) |

## O que o *hardware* precisa oferecer

O *port* para RISC-V depende de poucos recursos do núcleo, todos presentes no multiciclo:

- **Modo máquina e traps:** `mstatus` (`MIE`/`MPIE`), `mie`, `mtvec`, `mepc`, `mcause`, `ecall` e `mret`. A troca de contexto pedida por uma tarefa (`taskYIELD`) é uma `ecall`; o *kernel* salva os 31 registradores na pilha da tarefa, escolhe a próxima e restaura os dela.
- **`mhartid`:** o *port* lê o número do núcleo para achar o `mtimecmp` dele (no SoC, um único núcleo, o *hart* 0). Sem esse CSR, o FreeRTOS travaria logo ao iniciar, com instrução ilegal.
- **Temporizador do CLINT:** o `mtime` conta os ciclos de *clock* (100 MHz) e a interrupção do temporizador dispara quando ele alcança o `mtimecmp`. A cada *tick*, o *port* soma 100.000 ao `mtimecmp` para marcar o próximo.
- **Interrupção precisa:** uma interrupção só é aceita entre instruções (no estado ID da FSM), e o `mepc` aponta a instrução que ainda não executou. O *port* volta para ela com `mret`, sem perder nem repetir nada.

O leiaute do CLINT do SoC é compacto (`mtimecmp` em `+0x08` e `mtime` em `+0x10`), diferente do CLINT da SiFive, mas o *port* recebe os dois endereços separadamente (`configMTIMECMP_BASE_ADDRESS` e `configMTIME_BASE_ADDRESS`), então funciona sem adaptação. Os CSRs estão descritos em [Registradores de controle e status](../processador/csrs.md).

## Organização

```text
sw/
├── third_party/FreeRTOS-Kernel/     # submódulo: kernel e port oficiais (não modificados)
├── platform/freertos/
│   ├── FreeRTOSConfig.h             # configuração do kernel para o SoC
│   ├── freertos_port.c / .h         # integração: mtvec, PLIC, erros fatais
│   └── freertos_libc.c              # memset e memcpy (os programas não usam a libc)
└── rtos/                            # programas que usam o FreeRTOS
    ├── rtos_demo.c                  # demonstração: tarefas, fila, ISR da UART, LEDs
    └── rtos_teste.c                 # teste autoverificável (placa e simulação)
```

O submódulo vem com o `git clone --recursive`; num clone antigo:

```bash
git submodule update --init sw/third_party/FreeRTOS-Kernel
```

Todo programa em `sw/rtos/` é compilado junto com o *kernel* (`tasks.c`, `queue.c`, `list.c`, `timers.c`, `event_groups.c`, `stream_buffer.c`, `heap_4.c`), o *port* (`port.c` e `portASM.S`) e a integração. Os demais diretórios de programas continuam *bare-metal*. Não há alvo novo: os mesmos comandos servem.

```bash
make sw-fpga SW=rtos_demo     # compila
make upload  SW=rtos_demo     # compila e envia à placa pela UART (SAVE=1 grava no cartão)
```

## Como um trap é tratado

O `mtvec` aponta para `freertos_risc_v_trap_handler`, do *port*. Ele salva o contexto da tarefa interrompida na pilha dela, troca para a pilha das interrupções e decide pelo `mcause`:

```mermaid
flowchart TD
  T["trap (mtvec)"] --> S["salva o contexto na pilha da tarefa<br/>troca para a pilha das interrupções"]
  S --> C{"mcause"}
  C -->|"0x80000007<br/>temporizador"| K["mtimecmp += 1 tick<br/>xTaskIncrementTick()<br/>troca de tarefa, se preciso"]
  C -->|"11 (ecall)"| Y["vTaskSwitchContext()<br/>(taskYIELD)"]
  C -->|"0x8000000B<br/>externa"| P["freertos_port.c:<br/>claim na PLIC → ISR registrada → complete"]
  C -->|outra exceção| E["freertos_port.c:<br/>erro fatal na UART"]
  K --> R["restaura o contexto da tarefa escolhida<br/>mret"]
  Y --> R
  P --> R
```

As ISRs registradas com `hal_irq_register()` rodam dentro desse tratador. Elas podem acordar tarefas com as funções `FromISR` da API e, no fim, pedir a troca de tarefa:

```c
static QueueHandle_t g_fila_rx;

static void isr_uart(void) {
    BaseType_t acordou = pdFALSE;
    while (hal_uart_kbhit()) {
        char c = hal_uart_getc();
        xQueueSendFromISR(g_fila_rx, &c, &acordou);   // entrega o caractere a uma tarefa
    }
    portYIELD_FROM_ISR(acordou);                      // se acordou uma tarefa mais prioritária, troca na saída
}
```

## Um programa com FreeRTOS

```c
#include "FreeRTOS.h"
#include "task.h"
#include "freertos_port.h"
#include "hal/hal_gpio.h"
#include "hal/hal_uart.h"

static void tarefa_pisca(void *arg) {
    TickType_t ultimo = xTaskGetTickCount();
    for (;;) {
        hal_leds_write(hal_leds_read() ^ 1);
        xTaskDelayUntil(&ultimo, pdMS_TO_TICKS(250));   // período exato de 250 ms
    }
}

int main(void) {
    hal_uart_init();
    freertos_plataforma_init();          // PLIC e mtvec do FreeRTOS (interrupções ainda desligadas)

    xTaskCreate(tarefa_pisca, "pisca", configMINIMAL_STACK_SIZE, NULL, 1, NULL);

    vTaskStartScheduler();               // liga o tick e as interrupções; não retorna
    return 0;
}
```

`freertos_plataforma_init()` inicializa a PLIC, habilita a interrupção externa no `mie` e aponta o `mtvec` para o tratador do FreeRTOS. As interrupções só são ligadas globalmente quando o escalonador começa, então as ISRs podem ser registradas entre as duas chamadas.

### Erros

Os ganchos de erro do *kernel* imprimem uma mensagem na UART e param a CPU com as interrupções desligadas:

| Situação | Mensagem |
|---|---|
| Estouro de pilha de uma tarefa (`configCHECK_FOR_STACK_OVERFLOW = 2`) | `estouro de pilha na tarefa (<nome>)` |
| `pvPortMalloc` sem memória (criação de tarefa, fila...) | `heap do FreeRTOS esgotado` |
| `configASSERT` falhou | `configASSERT (<arquivo> <linha>)` |
| Exceção inesperada (instrução ilegal, por exemplo) | `excecao (mcause ...)` |

A mensagem traz também o `mcause`, o `mepc` e o `mtval`. Numa instrução ilegal, o `mtval` é a própria instrução, e o `mepc`, o endereço dela (que se acha no `.elf` com `riscv64-unknown-elf-objdump -d`).

## Configuração

O `FreeRTOSConfig.h` fica em `sw/platform/freertos/`. Os pontos mais prováveis de ajuste:

| Opção | Valor | Observação |
|---|---|---|
| `configTICK_RATE_HZ` | 1000 | *Tick* de 1 ms. Pode ser redefinido na compilação (`-DconfigTICK_RATE_HZ=...`), como faz a simulação |
| `configTOTAL_HEAP_SIZE` | 96 KB | Pilhas das tarefas, filas e semáforos saem daqui; `xPortGetFreeHeapSize()` informa o que sobra |
| `configMINIMAL_STACK_SIZE` | 256 palavras (1 KB) | Tamanho de pilha da tarefa ociosa e referência para as demais |
| `configISR_STACK_SIZE_WORDS` | 512 palavras (2 KB) | Pilha usada durante as interrupções |
| `configMAX_PRIORITIES` | 5 | Prioridades de 0 (ociosa) a 4 |
| `configSUPPORT_STATIC_ALLOCATION` | 1 | Os mutexes e semáforos da [HAL](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/sincronizacao/) ficam dentro das estruturas dos drivers, sem usar o *heap*. Com `configKERNEL_PROVIDED_STATIC_MEMORY`, o *kernel* aloca as pilhas das tarefas ociosa e de *timers* |
| `configUSE_IDLE_HOOK` | 1 | A tarefa ociosa executa `wfi`: o núcleo dorme até o próximo *tick* ou interrupção, sem buscar instruções, e o barramento fica livre para o DMA |

### Consumo de memória

Medido com o GCC 13.2, `-O2` e `rv32im`:

| Parte | Código | Dados |
|---|---|---|
| *Kernel*: `tasks.c` | 15,6 KB | 3,5 KB (inclui as pilhas estáticas da tarefa ociosa, 1 KB, e de *timers*, 2 KB) |
| *Kernel*: `queue.c` (filas, semáforos e mutexes) | 8,0 KB | — |
| *Kernel*: `timers.c`, `list.c` | 3,8 KB | 0,3 KB |
| *Port*: `port.c` e `portASM.S` (troca de contexto e traps) | 2,5 KB | 2 KB (pilha das interrupções) |
| `heap_4.c` | 1,9 KB | 96 KB (o *heap*) |
| `event_groups.c`, `stream_buffer.c` | 8,2 KB | — |
| Integração (`freertos_port.c`, `freertos_libc.c`) e `hal_os.c` | 2,0 KB | — |

O *kernel* básico ocupa cerca de **32 KB de código**. Os grupos de eventos e os *stream buffers* somam mais 8 KB, que entram no binário mesmo sem uso, porque o *link* não descarta funções não chamadas.

Cada tarefa consome do *heap* a pilha pedida em `xTaskCreate` (em palavras de 4 bytes) e cerca de 100 bytes do seu descritor (TCB). Cada fila consome os itens e cerca de 80 bytes. O `rtos_demo` (5 tarefas e uma fila) ocupa 36 KB de código e 103 KB de `.bss`, de 254 KB de RAM do programa, e deixa 89 KB do *heap* livres (90.816 bytes, medidos na placa). O `xPortGetFreeHeapSize()` e o `uxTaskGetStackHighWaterMark()` mostram as folgas em tempo de execução, como faz o relatório do `rtos_demo`.

O programa e os dados ocupam a RAM a partir de `0x80000800`; o *heap* é um vetor na `.bss` (`ucHeap`). Um programa com o FreeRTOS que não cabe na RAM é dividido com a DDR2 pelo `link_ddr2.ld`, que mantém na RAM o núcleo do *kernel*, o *heap* (e com ele as pilhas e os objetos das tarefas), a pilha das interrupções e o tratador de *trap*, reconhecidos pelos nomes ([Hierarquia de memória](../soc/hierarquia.md#como-um-programa-e-distribuido-entre-as-memorias)). As tarefas não precisam saber disso: o `rtos_teste` e o `rtos_hal` rodam iguais nos dois jeitos.

## Programas

### `rtos_demo`

Cinco tarefas que mostram o escalonador funcionando:

| Tarefa | Prioridade | O que faz |
|---|---|---|
| `console` | 3 | Única tarefa que escreve na UART: recebe de uma fila os relatórios e os caracteres digitados |
| `pisca` | 2 | Alterna o LED LD0 a cada 250 ms e mede, pelo `mtime`, o erro de cada período |
| `relatorio` | 2 | A cada segundo, manda à fila o estado do sistema |
| `carga_a`, `carga_b` | 1 | Laços que nunca bloqueiam; avançam juntos porque o *tick* divide o tempo entre eles. LD8–LD15 mostram o progresso |

A cada segundo, uma linha na UART:

```text
[t=12s] A=17387612 B=17393144 pisca=48 erro_max=996us heap=90816 pilha_min=181
```

`A` e `B` crescem juntos (divisão de tempo entre tarefas de mesma prioridade), `erro_max` é o maior desvio do período de 250 ms e `pilha_min` é a menor folga de pilha entre as tarefas, em palavras. Qualquer tecla digitada volta como `tecla: x`, atendida pela ISR da UART com as tarefas rodando.

O `erro_max` perto de 1 ms não é erro do *tick*, que o `rtos_teste` mede em dezenas de microssegundos. A cada segundo, o `pisca` (prioridade 2) e o relatório acordam no mesmo *tick*, e o `console` (prioridade 3) passa na frente para transmitir a linha, cerca de 0,9 ms de envio por *polling*. O desvio mede essa latência imposta por uma tarefa de prioridade maior, que é o comportamento esperado de um escalonador por prioridades.

### `rtos_teste`

Teste autoverificável, que roda na placa e na simulação. Confere:

1. **Preempção e divisão de tempo:** duas tarefas de mesma prioridade que nunca bloqueiam avançam juntas.
2. **Contexto:** cada uma preenche os registradores `s1`–`s11`, espera num laço (onde o *tick* a interrompe) e confere se os valores sobreviveram às trocas de contexto.
3. ***Tick*:** uma tarefa periódica (`xTaskDelayUntil`) é medida pelo `mtime`; o erro tem de ser menor que 1 *tick* na placa. Na simulação, com *tick* de 10 kHz (cerca de 1.900 instruções por *tick*), o limite é de 2 *ticks*: a latência normal de acordar a tarefa já chega perto de 1 *tick* ali.
4. **Filas:** produtor e consumidor com uma fila de 4 posições trocam 40 itens, bloqueando dos dois lados; a soma é conferida.
5. **Mutex:** duas tarefas fazem 20 incrementos cada num contador protegido, cedendo a vez (`taskYIELD`, uma `ecall`) no meio da seção crítica.
6. **Interrupção externa:** depois de `PRONTO`, digita-se `ok` (em até 30 s); a ISR da UART entrega os caracteres a uma tarefa por uma fila.

As prioridades organizam o teste: o verificador (4) espera as tarefas de fila e mutex (2 e 3) terminarem e dá mais 20 *ticks* às de carga (1), que só rodam quando as demais estão bloqueadas. Termina com `RTOS PASS` ou `RTOS FAIL <n>`:

| `n` | Falha |
|---|---|
| 1 | Uma das tarefas de carga não avançou (sem divisão de tempo) |
| 2 | Registradores de uma tarefa corrompidos por uma troca de contexto |
| 3 | A tarefa periódica perdeu períodos |
| 4 | Erro de período maior ou igual a 1 *tick* |
| 5 | Itens perdidos ou trocados na fila |
| 6 | Violação do mutex ou contagem errada |
| 7 | Os caracteres da UART não chegaram à tarefa |

### `rtos_hal`

Teste autoverificável da [HAL sob o RTOS](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/sincronizacao/): periféricos compartilhados por várias tarefas.

| Tarefa | Prioridade | O que faz |
|---|---|---|
| `verif` | 4 | Imprime `PRONTO`, espera as demais e o `ok`, e confere |
| `eco` | 3 | Lê a UART com `hal_uart_dev_read` (recepção por interrupção, bloqueada até chegar algo) e ecoa cada caractere como `eco x` |
| `trabA`, `trabB`, `trabC` | 2 | Copiam um *buffer* de 256 palavras com o DMA (espera pela interrupção de fim), conferem a cópia e escrevem uma linha longa por lote na UART |

As três trabalhadoras têm a mesma prioridade e se alternam pelo *tick*, inclusive no meio de uma transferência ou de uma linha. Sem os mutexes da HAL, uma reprogramaria o DMA no meio da cópia da outra, e as linhas sairiam misturadas na UART. O `ok` é digitado enquanto a UART está inundada pelas linhas, o que testa a recepção por interrupção sob carga.

O programa confere as cópias e a recepção. A integridade das linhas é conferida do outro lado da UART: na simulação, pelo testbench; na placa, por quem lê o terminal. Termina com `RTOS PASS` ou `RTOS FAIL <n>`:

| `n` | Falha |
|---|---|
| 1 | Uma cópia do DMA veio errada |
| 2 | As trabalhadoras não terminaram em 30 s |
| 3 | O `ok` não chegou pela recepção por interrupção |
| 4 | Bytes perdidos porque o *buffer* de recepção encheu |

## Simulação

`make test-rtos` roda um programa de `sw/rtos/` no SoC completo em simulação, do mesmo jeito que na placa. Por padrão, roda o `rtos_teste`; `RTOS_APP` escolhe outro:

```bash
make test-rtos                       # rtos_teste
make test-rtos RTOS_APP=rtos_hal     # UART e DMA compartilhados por tarefas
```

O programa é compilado com `-DRTOS_SIM`, que o `rtos_hal` usa para reduzir o número de cópias. Para o `rtos_hal`, o testbench também confere o formato de cada linha impressa: uma linha misturada com a de outra tarefa reprova o teste.

1. O *bootloader* real da FPGA roda na Boot ROM e imprime `BOOT`.
2. O testbench (`sim/soc/e2e/test_freertos.py`) faz o papel do `upload.py`: envia a palavra mágica, o tamanho e o binário pela UART.
3. O FreeRTOS sobe e roda os testes; ao ver `PRONTO`, o testbench digita `ok`.
4. O teste passa com `RTOS PASS`.

Para caber num tempo razoável, a simulação usa um *tick* de 10 kHz (`RTOS_SIM_TICK_HZ`, 10 mil ciclos por *tick*), o programa é compilado com `-Os` e a UART é acelerada para 16 ciclos por bit (`RTOS_SIM_BIT_NS`, pelo *generic* `BAUD_RATE` do `soc_top`; com 8, o laço de recepção do *bootloader*, que lê a UART pela ponte APB, não acompanha a chegada dos bytes). Mesmo assim, simular o SoC inteiro é lento (alguns milhares de ciclos por segundo): o envio dos 28 KB pela UART domina o tempo, e cada programa leva de 12 a 15 minutos.

Por isso esse teste **não roda na CI**, onde os dois programas levavam mais de uma hora. Antes de abrir um *pull request* que mexa num núcleo (pipeline ou multiciclo), no SoC, na HAL ou em `sw/rtos/`, rode os dois localmente:

```bash
make test-rtos-all                   # rtos_teste e rtos_hal, cerca de 30 minutos
```

!!! note "Custo da troca de contexto"
    No núcleo multiciclo, salvar e restaurar os 31 registradores e escolher a próxima tarefa custa cerca de 2.400 ciclos (24 µs a 100 MHz). Com o *tick* de 1 ms da placa, isso é 2,4% da CPU por *tick*. No pipeline, que executa as mesmas instruções com um CPI quase 4 vezes menor, o custo cai na mesma proporção; na simulação, com 10 mil ciclos por *tick*, chega a um quarto do tempo, por isso as tarefas de carga do teste só rodam depois das demais.
