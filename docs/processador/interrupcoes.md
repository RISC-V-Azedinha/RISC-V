# Exceções e interrupções

O subsistema de interrupções é um dos componentes mais críticos para a operação de um processador RISC-V. Ele permite que eventos assíncronos — originados de periféricos externos ou mecanismos internos — interrompam o fluxo normal de execução do programa, forçando o núcleo a tratar esses eventos de forma determinística. Este documento detalha a arquitetura de interrupções do SoC, desde os conceitos fundamentais até a integração entre hardware e software.

## Fundamentação: Exceções e Interrupções no RISC-V

Na especificação RISC-V, o termo **"trap"** (armadilha) é usado como denominação genérica para representar qualquer evento que altere o fluxo normal de execução. O trap engloba duas categorias principais:

* **Exceção:** Evento síncrono causado pela própria instrução que está sendo executada (ex: divisão por zero, acesso à memória não alinhado, instrução ilegal).
* **Interrupção:** Evento assíncrono causado por fontes externas ao processador (ex: timer, periféricos), que não tem relação direta com a instrução em execução.

### Tipos de Interrupções no Machine Mode

O RISC-V define três categorias principais de interrupções no modo de máquina (M-Mode), cada uma com uma finalidade específica:

| Tipo | Código MCAUSE | Descrição | Fonte |
| --- | --- | --- | --- |
| **Software** | 3 (0x3) | Interrupção de software | CLINT (MSIP) |
| **Timer** | 7 (0x7) | Interrupção de temporizador | CLINT (MTIP) |
| **External** | 11 (0xB) | Interrupção externa | PLIC (periféricos) |

As exceções síncronas que o núcleo gera são a instrução ilegal (`mcause` = 2), o `ecall` (11) e, a partir da versão 2.0, as três exceções de acesso: busca (1), *load* (5) e *store* (7), quando o barramento responde com erro. O endereço do acesso vai para o `mtval`; veja [Erros e exceções](../soc/interconexao.md#erros-e-excecoes).

Cada tipo de interrupção possui um bit dedicado no registrador **MIP** (*Machine Interrupt Pending*) e um bit correspondente em **MIE** (*Machine Interrupt Enable*) para habilitação individual.

### Mecânica de Desvio de Fluxo (Trap Entry)

Quando o hardware aceita uma interrupção, ele executa automaticamente uma sequência de ações determinísticas, sem a intervenção do software:

1.  **Salvamento do PC de retorno:** O endereço da instrução que seria executada a seguir é salvo no registrador **MEPC** (*Machine Exception Program Counter*). Para interrupções, este é o endereço da próxima instrução sequencial.
2.  **Registro da causa:** O registrador **MCAUSE** (*Machine Cause*) é atualizado com um valor codificado que identifica o tipo de evento. O bit mais significativo indica se é uma interrupção (1) ou exceção (0), e os bits inferiores contêm o código específico. O **MTVAL** recebe a informação extra do trap: a própria instrução, numa instrução ilegal; o endereço, numa exceção de acesso ([erro de barramento](../soc/interconexao.md#erros-e-excecoes)); e zero nos demais casos.
3.  **Desabilitação global:** O bit **MIE** (*Machine Interrupt Enable*) em **MSTATUS** é automaticamente zerado, impedindo que outras interrupções ocorram (aninhamento) durante o tratamento inicial.
4.  **Desvio para o vetor:** O contador de programa (PC) é carregado com o valor de **MTVEC** (*Machine Trap Vector*), que contém o endereço base da rotina de tratamento de interrupções.

Esta sequência é implementada diretamente no hardware pelo módulo `csr_file.vhd`, garantindo que o salvamento de contexto seja atômico e seguro.

### Retorno de Interrupção (Trap Return)

A instrução **MRET** (*Machine Return*) é usada para sair da rotina de tratamento e restaurar o fluxo normal de execução. Ao ser decodificada, o hardware executa:

1.  Restaura o valor de **MIE** a partir de **MPIE** (*Machine Previous Interrupt Enable*).
2.  Copia o conteúdo de **MEPC** para o PC, retornando para a instrução seguinte à interrupção.
3.  Restaura o nível de privilégio anterior do processador.

### Espera por interrupção (WFI)

A instrução **WFI** (*Wait For Interrupt*, `0x10500073`) para o núcleo até chegar uma interrupção. O núcleo multiciclo implementa a versão completa:

1.  No estado `S_EX_SYSTEM`, o `wfi` não escreve nada: o PC já aponta para a instrução seguinte (foi incrementado na busca). A FSM vai para o estado `S_WFI`.
2.  Em `S_WFI`, o núcleo não busca instruções nem acessa a memória, o que deixa o barramento livre para o DMA. O `mcycle` continua contando.
3.  O núcleo acorda quando alguma interrupção está **pendente e habilitada em `mie`** (`mip & mie ≠ 0`), **mesmo com `mstatus.MIE = 0`**, como manda a especificação. A instrução seguinte é buscada normalmente:
    - com `mstatus.MIE = 1`, a interrupção é tomada no decode dessa instrução e o `mepc` aponta para ela, porque o `wfi` já terminou;
    - com `mstatus.MIE = 0`, a execução só continua, sem trap. É o jeito de esperar um evento sem condição de corrida: desligar as interrupções, conferir a condição e só então executar o `wfi`.
4.  O `wfi` conta uma vez no `minstret`. Se já houver interrupção pendente, ele não espera e se comporta como um NOP.

O depurador também acorda o núcleo: a pausa e o passo a passo esperam pelo estágio de busca, que um `wfi` em espera nunca alcançaria (ver [Depuração](../soc/depuracao.md#espera-por-interrupcao-wfi)). A especificação permite acordar sem motivo, por isso o software sempre chama o `wfi` dentro de um laço que confere a condição esperada:

```c
while (!g_dado_pronto) {
    asm volatile ("wfi");      // dorme até a próxima interrupção
}
```

Como o núcleo só tem o modo M, o bit `mstatus.TW` não existe e o `wfi` é sempre permitido.

---

## O Controlador Local (CLINT)

O **CLINT** (*Core Local Interruptor*) é um periférico integrado que gerencia interrupções de baixa latência e de altíssimo determinismo: as interrupções de timer e software. Ele é implementado em `rtl/soc/clint.vhd` e possui conexão direta com o núcleo.

### Microarquitetura do CLINT

O CLINT é mapeado em memória e expõe quatro registradores principais através de uma interface de barramento (MMIO):

| Endereço | Registrador | Descrição |
| --- | --- | --- |
| 0x00 | **MSIP** | Machine Software Interrupt Pending (1 bit) |
| 0x08 | **MTIMECMP** (LOW) | Parte baixa do comparador de timer |
| 0x0C | **MTIMECMP** (HIGH) | Parte alta do comparador de timer |
| 0x10 | **MTIME** (LOW) | Parte baixa do contador de tempo |
| 0x14 | **MTIME** (HIGH) | Parte alta do contador de tempo |

### O Temporizador de Hardware (mtime / mtimecmp)

O CLINT implementa um contador de tempo de 64 bits chamado **MTIME** que incrementa continuamente enquanto o processador está ativo. Este valor é comparado com o registrador **MTIMECMP** (também de 64 bits):

```vhdl
-- Timer Interrupt: dispara quando mtime >= mtimecmp
irq_timer_o <= '1' when (r_mtime >= r_mtimecmp) else '0';
```

Quando `MTIME >= MTIMECMP`, a linha **MTIP** (*Machine Timer Interrupt Pending*) é ativada. O software tipicamente configura o `MTIMECMP` para gerar interrupções periódicas (ex: *ticks* de um sistema operacional).

> **Nota sobre o Determinismo do Timer:** Por ser um contador que incrementa linearmente junto com o clock do sistema, o timer oferece comportamento previsível. O momento exato da interrupção pode ser calculado matematicamente: `(MTIMECMP - MTIME_atual) / freq_clock`.

### Interrupção de Software (MSIP)

O registrador **MSIP** é um bit único que pode ser escrito via software para gerar uma interrupção local. O uso típico inclui:

* **Comunicação inter-processos (IPC)** ou sinalização.
* **Delegação de tarefas**, onde uma interrupção de hardware rápida agenda um trabalho de software de menor prioridade.

A escrita no bit 0 do MSIP (endereço 0x00) aciona o sinal, e o próprio software tratador deve limpar este bit ao final do processamento para baixar a linha de interrupção.

---

## O Controlador Global (PLIC)

O **PLIC** (*Platform-Level Interrupt Controller*) é o maestro das interrupções externas, gerenciando sinais de periféricos do SoC (UART, DMA, NPU, etc.). Diferente do CLINT, que lida com eventos íntimos ao núcleo, o PLIC concentra, prioriza e arbitra múltiplas fontes simultâneas.

### Arquitetura do PLIC

O PLIC (implementado em `rtl/soc/plic.vhd`) suporta até 32 fontes de interrupção. Sua arquitetura opera em três estágios:

1.  **Gateway:** Detecta e registra de forma assíncrona o pedido do periférico.
2.  **Arbiter:** Avalia as interrupções pendentes e seleciona a de maior prioridade.
3.  **Claim/Complete:** Protocolo de *handshaking* em duas vias com o processador.

### Fontes de interrupção

| ID | Fonte | Quando interrompe |
| --- | --- | --- |
| 1 | UART | Há dados na FIFO de recepção |
| 2 | DMA | Fim de uma transferência |
| 3 | NPU | Fim de um cálculo |
| 4 | GPIO | Borda habilitada em algum pino de qualquer porta |
| 5 | UART2 | Há dados na FIFO de recepção da UART2 (Pmod JA) |

O ID 0 significa "nenhuma interrupção". As constantes ficam em `fpga/sw/platform/bsp/hal/hal_plic.h` (`PLIC_SOURCE_UART`, `PLIC_SOURCE_DMA`...).

### Mapa de Memória do PLIC

| Endereço | Registrador | Descrição |
| --- | --- | --- |
| 0x000000 | Prioridade | Define a prioridade de cada fonte (0-7) |
| 0x001000 | Pending | Retorna quais fontes estão aguardando atendimento (Leitura) |
| 0x002000 | Enable | Máscara para habilitar fontes específicas |
| 0x200000 | Threshold | Prioridade mínima exigida para interromper o Core |
| 0x200004 | Claim/Complete | Leitura = Reivindica (Claim), Escrita = Conclui (Complete) |

### Protocolo Claim/Complete (O Ciclo de Vida da Interrupção)

Para garantir que nenhuma interrupção seja perdida ou tratada em duplicidade, o PLIC exige um protocolo rigoroso:

* **Fase 1 - Claim (Reivindicação):** O processador lê o endereço `0x200004`. O PLIC retorna o ID da interrupção de maior prioridade no momento e **limpa automaticamente** o bit de *pending* no Gateway, marcando a interrupção como "em tratamento".
* **Fase 2 - Complete (Conclusão):** Após executar a rotina do driver, o software escreve o mesmo ID de volta no endereço `0x200004`. Isso sinaliza ao PLIC que a tarefa acabou, liberando o Gateway para aceitar novos disparos daquele mesmo periférico.

---

## Integração Hardware/Software

A ponte entre os sinais físicos de silício e o código em C é feita pelos registradores CSR do núcleo e pela camada de abstração de hardware (HAL).

### CSRs implementados

Os CSRs de modo máquina do núcleo (os de traps e interrupções, os contadores e os de identificação), as instruções Zicsr que os acessam e a estrutura do `csr_file.vhd` estão em [Registradores de controle e status (CSRs)](csrs.md). Os que importam para as interrupções são `mstatus` (o `MIE` global), `mie`, `mip`, `mtvec`, `mepc`, `mcause` e `mtval`.

### Construção Dinâmica do Vetor MIP

No `csr_file.vhd`, o registrador **MIP** não armazena nada: cada bit é a cópia, em tempo real, de uma linha de interrupção que chega ao núcleo.

| Bit do `mip` | Nome | Origem |
|---|---|---|
| 11 | MEIP (externa) | Saída do PLIC |
| 7 | MTIP (temporizador) | CLINT, quando `mtime >= mtimecmp` |
| 3 | MSIP (software) | CLINT, registrador `MSIP` |

Como o `mip` é só um espelho das linhas, o software não "limpa" uma interrupção escrevendo nele: ela desaparece quando a causa desaparece na fonte, ao reprogramar o `mtimecmp`, ao zerar o `MSIP` ou ao completar o atendimento no PLIC.

### O Central Trap Handler (Software)

O fluxo de software começa no arquivo `fpga/sw/platform/bsp/irq/irq_dispatch.c`. A função principal utiliza o atributo de compilador `interrupt("machine")`, que instrui o GCC a gerar código de salvamento de contexto seguro e a instrução `mret` no final.

O despachante lê o `MCAUSE` para rotear o fluxo (versão simplificada):

```c
void __attribute__((interrupt("machine"))) irq_dispatch_handler(void) {
    uint32_t mcause;
    asm volatile ("csrr %0, mcause" : "=r"(mcause));

    if (mcause == 0x8000000B) {
        // Interrupção externa do PLIC: claim -> callback registrado -> complete
        hal_irq_dispatch_external();
    } else if ((mcause & 0x80000000u) == 0) {
        // Exceção síncrona: o tratador devolve onde continuar
        uint32_t mepc  = read_csr(mepc);
        uint32_t mtval = read_csr(mtval);
        write_csr(mepc, hal_irq_exception(mcause, mepc, mtval));
    }
}
```

A `hal_irq_exception()` padrão é fraca (`__attribute__((weak))`): escreve a causa, o `mepc` e o `mtval` na UART e para o núcleo, porque voltar para a mesma instrução repetiria o erro para sempre. Um programa pode definir a sua versão para tratar a exceção e devolver o endereço de retorno; o `fpga/sw/tests/acesso_test.c` faz isso para conferir as exceções de acesso na placa.