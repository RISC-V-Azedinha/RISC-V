# Registradores de controle e status (CSRs)

Os CSRs (*Control and Status Registers*) são um espaço de endereços próprio do núcleo, separado da memória, com até 4.096 registradores. Por eles o software configura e consulta o processador: onde fica o tratador de traps, quais interrupções estão ligadas, qual foi a causa de uma exceção, quantos ciclos se passaram. A extensão **Zicsr** define as instruções que os acessam, e a especificação privilegiada do RISC-V define quais CSRs existem e o que cada um faz.

O núcleo multiciclo implementa os CSRs do **modo de máquina** (o único modo do SoC) no `csr_file.vhd`. Os de traps e interrupções existiam desde a versão 1.5; a versão 1.6 (PR #72) completou o conjunto que um sistema operacional e as ferramentas de medição esperam (veja [O que mudou na v1.6](#o-que-mudou-na-v16)).

## As instruções Zicsr

Toda instrução CSR faz duas coisas **no mesmo ciclo, de forma atômica**: devolve em `rd` o valor antigo do CSR e grava nele um valor novo, calculado a partir do antigo e de um operando.

| Instrução | Operando | Novo valor do CSR |
|---|---|---|
| `csrrw rd, csr, rs1` | `rs1` | `rs1` (troca) |
| `csrrs rd, csr, rs1` | `rs1` | antigo `or` `rs1` (liga bits) |
| `csrrc rd, csr, rs1` | `rs1` | antigo `and not` `rs1` (desliga bits) |
| `csrrwi`, `csrrsi`, `csrrci` | `uimm` (5 bits do campo `rs1`) | idem, com a constante |

O montador oferece as formas curtas: `csrr rd, csr` (`csrrs rd, csr, x0`), `csrw csr, rs` (`csrrw x0, csr, rs`), `csrs` e `csrc`. A atomicidade importa em sistemas com interrupções: `csrrc t0, mstatus, 8` desliga as interrupções e guarda o estado anterior numa só instrução, sem janela para uma interrupção entrar no meio.

Com `rs1 = x0` (ou `uimm = 0`), `csrrs` e `csrrc` **só leem**: não há escrita, e por isso podem ser usadas nos CSRs somente leitura. `csrrw` sempre conta como escrita, mesmo com `x0`.

## Estrutura do banco de CSRs

<figure class="ax-figura" markdown>
  ![Banco de CSRs do núcleo multiciclo](../assets/figuras/csr_file.svg){ width="100%" }
  <figcaption>O <code>csr_file.vhd</code>. Os CSRs se dividem em quatro grupos; o CLINT e o PLIC alimentam o <code>time</code> e o <code>mip</code> por fios diretos. Uma instrução CSR lê o valor antigo pelo endereço, calcula o novo (RW, RS ou RC) e o grava no <em>write-back</em>, sempre abaixo de um trap ou de um <code>mret</code> na prioridade. As saídas levam <code>mtvec</code> e <code>mepc</code> à lógica do PC e o estado das interrupções à FSM.</figcaption>
</figure>

Na FSM, uma instrução CSR passa por `S_EX_SYSTEM` e `S_WB_REG`:

1. **`S_EX_SYSTEM`:** o banco decodifica o endereço. Se o CSR não existe, ou se a instrução tenta escrever num CSR somente leitura, `Csr_Valid` vale 0 e a FSM gera **instrução ilegal** (`mcause = 2`, com a instrução em `mtval`) e volta para a busca, sem escrever nada.
2. **`S_WB_REG`:** `WBSel = 11` leva o valor antigo para `rd`, e `CSRWrite` grava o valor novo no CSR.

A escrita tem uma **prioridade fixa**. No mesmo ciclo, a entrada num trap vence o `mret`, que vence a escrita de uma instrução CSR. Os contadores incrementam a cada ciclo, mas uma escrita de software no mesmo ciclo prevalece sobre o incremento.

## CSRs implementados

Qualquer endereço fora desta tabela gera instrução ilegal, assim como uma escrita em CSR somente leitura (endereços `0xC00` a `0xFFF`, em que os bits `[11:10]` valem `11`).

| CSR | Endereço | Acesso | Conteúdo |
|---|---|---|---|
| `mstatus` | `0x300` | RW | `MIE` (bit 3) e `MPIE` (bit 7) graváveis; `MPP` fixo em `11` (só modo máquina) |
| `misa` | `0x301` | RW, escrita ignorada | `0x40001100`: 32 bits, extensões I e M |
| `mie` | `0x304` | RW | Habilitação individual das interrupções |
| `mtvec` | `0x305` | RW | Endereço do tratador; só o modo direto (bits 1:0 fixos em `00`) |
| `mscratch` | `0x340` | RW | Livre para o software (os sistemas operacionais o usam na troca de pilha) |
| `mepc` | `0x341` | RW | PC de retorno do trap |
| `mcause` | `0x342` | RW | Causa do trap |
| `mtval` | `0x343` | RW | Instrução que gerou a instrução ilegal; endereço de uma exceção de acesso; zero nos demais traps |
| `mip` | `0x344` | RO (escrita ignorada) | Interrupções pendentes (veja [Exceções e interrupções](interrupcoes.md#construcao-dinamica-do-vetor-mip)) |
| `mcycle`, `mcycleh` | `0xB00`, `0xB80` | RW | Ciclos de *clock* desde o *reset* (64 bits) |
| `minstret`, `minstreth` | `0xB02`, `0xB82` | RW | Instruções concluídas (64 bits) |
| `cycle`, `cycleh` | `0xC00`, `0xC80` | RO | Cópia de `mcycle` |
| `time`, `timeh` | `0xC01`, `0xC81` | RO | Cópia do `mtime` do CLINT |
| `instret`, `instreth` | `0xC02`, `0xC82` | RO | Cópia de `minstret` |
| `mvendorid`, `marchid`, `mimpid`, `mhartid` | `0xF11` a `0xF14` | RO | Zero (um único núcleo, o *hart* 0) |

### Traps: `mstatus`, `mepc`, `mcause` e `mtval`

Na entrada de um trap, no mesmo ciclo, o banco:

- salva o PC em `mepc` e a causa em `mcause`;
- grava em `mtval` a instrução, numa instrução ilegal; o endereço, numa exceção de acesso (busca, *load* ou *store* respondidos com erro pelo barramento, `mcause` = 1, 5 ou 7); zero nos demais casos;
- copia `MIE` para `MPIE` e zera `MIE`, desligando as interrupções durante o tratador.

O `mret` faz o caminho de volta: `MIE` recebe `MPIE`, e `MPIE` vai para 1. Como o SoC só tem o modo de máquina, o campo `MPP` fica fixo em `11`. O fluxo completo, com os controladores CLINT e PLIC, está em [Exceções e interrupções](interrupcoes.md).

### Contadores

O `mcycle` conta ciclos de relógio, e o `minstret`, instruções concluídas, ambos com 64 bits (um contador de 32 bits a 100 MHz daria a volta em 43 segundos). Num núcleo de 32 bits, cada um ocupa dois CSRs, a metade baixa e a alta (`mcycleh`, `minstreth`).

- O `minstret` conta uma instrução quando ela termina. O `wfi` conta uma vez, ao acordar.
- Não contam: `ecall`, `ebreak`, as instruções que geram instrução ilegal e a instrução interrompida por uma interrupção, que é executada de novo depois do `mret`.
- Com o depurador congelando a CPU, o `mcycle` continua contando (é um relógio), mas o `minstret` não avança.

Para medir um trecho de código:

```c
uint32_t inicio, fim;
asm volatile ("csrr %0, minstret" : "=r"(inicio));
trecho_medido();
asm volatile ("csrr %0, minstret" : "=r"(fim));     // instruções executadas: fim - inicio
```

Os CSRs `cycle`, `time` e `instret` são cópias somente leitura, no espaço que a especificação reserva ao modo usuário. O `time` vem do `mtime` do CLINT por fios diretos, então o software lê o tempo com uma instrução, sem acessar o barramento. Com `mcycle` e `minstret`, o CPI de um trecho sai de uma divisão: ciclos ÷ instruções.

!!! tip "Lendo 64 bits num núcleo de 32"
    Entre a leitura da metade alta e a da baixa, a baixa pode dar a volta. A leitura segura lê a alta, a baixa e a alta de novo, e repete se as duas leituras da alta diferem. A HAL faz o mesmo ao ler o `mtime` do CLINT, em `hal_timer_get_cycles()`.

## O que mudou na v1.6

Até a versão 1.5, o núcleo tinha só os CSRs do tratamento de traps e interrupções: `mstatus`, `mie`, `mtvec`, `mepc`, `mcause` e `mip`. A versão 1.6 acrescentou:

| Acréscimo | Para quê |
|---|---|
| `misa` | O software (e o depurador) descobre a ISA: RV32IM |
| `mscratch` | Livre para o software: os tratadores de traps de sistemas operacionais o usam para trocar de pilha |
| `mtval` | Diagnóstico: a instrução que gerou instrução ilegal (na versão 2.0, também o endereço de uma exceção de acesso) |
| `mvendorid`, `marchid`, `mimpid`, `mhartid` | Identificação exigida pela especificação; o `mhartid` = 0 identifica o único núcleo |
| `mcycle`, `minstret` (64 bits) e as cópias `cycle`, `time`, `instret` | Medição de desempenho e do tempo sem acessar o barramento |
| Instrução ilegal para CSR inexistente e para escrita em CSR somente leitura | Comportamento da especificação; antes, o acesso era ignorado |

Na mesma versão vieram a [extensão M](extensao-m.md) (por isso o `misa` anuncia RV32IM) e a instrução [WFI](interrupcoes.md#espera-por-interrupcao-wfi).

## Verificação

- **Unidade** (`test_csr_file.py`): as três operações, os CSRs de máquina da v1.6, as regras de somente leitura e de endereço inválido e os contadores (incremento, escrita sobre o incremento e as metades de 64 bits).
- **FSM** (`test_main_fsm.py`): instrução ilegal para CSR inválido, o `minstret` contando só as instruções concluídas e o congelamento pelo depurador.
- **Ponta a ponta** (`test_csr.c` e `test_csrs_maquina.c`): os CSRs lidos e escritos por instruções reais: a identificação (`misa` = RV32IM), o `mscratch` nas três operações, o `minstret` contando exatamente as instruções de um trecho conhecido, o `mtval` numa instrução ilegal provocada, a instrução ilegal ao escrever num CSR somente leitura e a leitura do `time`.
- **Placa**: o [FreeRTOS](../software/freertos.md), cuja troca de contexto depende de `mtvec`, `mepc`, `mcause` e `mstatus`, passa nos testes `rtos_teste` e `rtos_hal`.
