# Sincronização e RTOS

A HAL funciona igual em programas *bare-metal* e sob o [FreeRTOS](../software/freertos.md). O que muda é como os drivers esperam e como dividem os periféricos entre tarefas. Isso fica concentrado em `hal/hal_os.h`, uma camada pequena com **mutex** e **semáforo binário**:

| | *Bare-metal* | FreeRTOS (`-DHAL_OS_FREERTOS`) |
|---|---|---|
| `hal_os_mutex_lock/unlock` | Não fazem nada (só há um fluxo de execução) | Mutex recursivo do *kernel*, com herança de prioridade |
| `hal_os_sem_take` | Dorme com `wfi` até a interrupção que libera o semáforo | A tarefa fica bloqueada e a CPU vai para as outras |
| `hal_os_sem_give_isr` | Marca o semáforo | `xSemaphoreGiveFromISR` e troca de tarefa se acordou uma mais prioritária |

O `makefile` define `HAL_OS_FREERTOS` só para os programas em `fpga/sw/rtos/`. Os demais programas e o *bootloader* compilam como antes. Os objetos do *kernel* são alocados estaticamente, dentro das estruturas da HAL, sem usar o *heap*.

## Quem usa

| Driver | Exclusão mútua | Espera por interrupção |
|---|---|---|
| [UART](uart.md) | A transmissão (`putc`, `puts`, `write`) de cada UART: uma *string* sai inteira, sem se misturar com a de outra tarefa | `hal_uart_dev_irq_enable()`: a recepção vai para um *buffer* circular, e quem lê espera no semáforo |
| [DMA](dma.md) | Cada transferência (`hal_dma_memcpy`, `hal_dma_drain`); `hal_dma_lock()` reserva uma sequência delas | `hal_dma_irq_enable()`: o fim da transferência chega pela PLIC |
| [NPU](npu.md) | `hal_npu_lock()`/`hal_npu_unlock()` em volta de um *job* inteiro | `hal_npu_irq_enable()`: `hal_npu_wait_done()` espera a interrupção de fim |

Sem o `*_irq_enable()`, os drivers continuam fazendo *polling*, como antes. Os programas antigos não mudam de comportamento.

## Quando bloquear é permitido

Uma tarefa só pode bloquear num mutex ou semáforo se o escalonador estiver rodando e as interrupções estiverem ligadas (`mstatus.MIE = 1`). Em qualquer outro caso, as funções não bloqueiam:

- **Tratadores de interrupção e de exceção:** nesses casos `MIE = 0`. Assim, a mensagem de erro fatal do *port* (`freertos_erro_fatal`), escrita de dentro de um trap, não trava no mutex da UART.
- **Seções críticas** (`taskENTER_CRITICAL`): também têm `MIE = 0`.
- **Antes de `vTaskStartScheduler()`:** o `main` pode imprimir e usar o DMA normalmente.

Nesses casos, o mutex não faz nada e os drivers voltam ao *polling* do hardware, porque nenhuma ISR rodaria para liberar o semáforo.

## Espera sem condição de corrida (*bare-metal*)

Sem RTOS, `hal_os_sem_take` usa a regra do [WFI](../processador/interrupcoes.md#espera-por-interrupcao-wfi): o núcleo acorda com a interrupção pendente mesmo com `mstatus.MIE = 0`.

```c
for (;;) {
    csrc mstatus, MIE          // desliga as interrupções
    if (semaforo) break;       // confere sem que a ISR mude o valor no meio
    wfi                        // dorme; acorda quando a interrupção chega (mesmo com MIE = 0)
    csrs mstatus, MIE          // religa: a ISR roda aqui e marca o semáforo
}
```

Se a interrupção chegar entre o teste e o `wfi`, ela fica pendente e o `wfi` retorna na hora. O aviso não se perde. Com *timeout*, a espera gira em vez de dormir, porque nada garante uma interrupção dentro do prazo.

## Exemplo: tarefas dividindo a UART e o DMA

O programa `fpga/sw/rtos/rtos_hal.c` tem três tarefas de mesma prioridade. Cada uma copia *buffers* com o DMA e escreve linhas longas na UART, enquanto uma quarta ecoa o que chega pela recepção por interrupção. O trecho essencial:

```c
static void tarefa_trabalhadora(void *arg) {
    for (;;) {
        hal_dma_memcpy((uint32_t)orig, (uint32_t)dest, 256, 0);   // espera bloqueada pelo fim (IRQ)
        confere(orig, dest);
        hal_uart_puts(linha_longa);                                // sai inteira, sem misturar
    }
}

static void tarefa_eco(void *arg) {
    char buf[8];
    for (;;) {
        int n = hal_uart_dev_read(&hal_uart0, buf, sizeof(buf), HAL_OS_FOREVER);   // bloqueia até chegar
        hal_uart_dev_write(&hal_uart0, buf, n);
    }
}

int main(void) {
    freertos_plataforma_init();
    hal_uart_dev_irq_enable(&hal_uart0);      // recepção por interrupção
    hal_dma_irq_enable();                     // fim do DMA por interrupção
    /* cria as tarefas e chama vTaskStartScheduler() */
}
```

Ele roda na placa (`make upload SW=rtos_hal`) e na simulação do SoC (`make test-rtos RTOS_APP=rtos_hal`). Na simulação, o testbench também confere que toda linha recebida está inteira (ver [FreeRTOS](../software/freertos.md#rtos_hal)).

!!! note "Transmissão por *polling*"
    O controlador da UART não tem interrupção de transmissão: o envio espera o bit `TX_BUSY` baixar, cerca de 1.100 ciclos por byte a 921.600 bit/s. A tarefa que transmite ocupa a CPU durante o envio, segurando o mutex. As de prioridade maior continuam a interrompê-la normalmente.
