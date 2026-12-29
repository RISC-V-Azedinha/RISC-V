# Extensão M (multiplicação e divisão)

A extensão M do RISC-V acrescenta oito instruções de multiplicação e divisão inteiras. Sem ela, o GCC troca cada `a * b` por uma chamada à rotina `__mulsi3`, que soma e desloca bit a bit e custa centenas de ciclos (veja [Aritmética em software](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/aritmetica/)). Com ela, o núcleo passa a ser **RV32IM**. A extensão entrou na versão 1.6 (PR #71) e é o padrão de compilação do software da FPGA (`ISA=rv32im`).

## As instruções

As oito instruções usam o formato R e o mesmo *opcode* das operações entre registradores (`OP`, `0110011`). O que as distingue das instruções da ULA é o `funct7 = 0000001`, e a operação é escolhida pelo `funct3`:

| `funct3` | Instrução | Resultado em `rd` |
| :-: | :-- | :-- |
| `000` | `mul` | 32 bits baixos de `rs1 × rs2` |
| `001` | `mulh` | 32 bits altos, `rs1` e `rs2` com sinal |
| `010` | `mulhsu` | 32 bits altos, `rs1` com sinal e `rs2` sem sinal |
| `011` | `mulhu` | 32 bits altos, `rs1` e `rs2` sem sinal |
| `100` | `div` | Quociente com sinal (truncado em direção a zero) |
| `101` | `divu` | Quociente sem sinal |
| `110` | `rem` | Resto com sinal (mesmo sinal do dividendo) |
| `111` | `remu` | Resto sem sinal |

O produto de dois números de 32 bits tem 64 bits. O `mul` devolve a metade baixa, que é igual com ou sem sinal. As três variantes `mulh*` devolvem a metade alta, que depende de como os operandos são interpretados. Para o produto completo, o compilador emite `mulh` e `mul` em sequência.

## Integração ao núcleo

<figure class="ax-figura" markdown>
  ![Integração da extensão M ao núcleo multiciclo](../assets/figuras/muldiv_integracao.svg){ width="100%" }
  <figcaption>A <code>muldiv_unit</code> (em vermelho) fica ao lado da ULA e recebe os mesmos operandos registrados. O resultado dela entra no <em>write-back</em> por um multiplexador depois do <code>WBSel</code>. Na FSM, um estado novo, <code>S_EX_MULDIV</code>, espera a unidade terminar.</figcaption>
</figure>

As operações ficam numa unidade separada, `muldiv_unit.vhd`, em vez de dentro da ULA:

- **O caminho da ULA não muda.** A ULA está no caminho crítico do estágio EX; pôr ali um multiplicador de 32 × 32 bits e um divisor alongaria esse caminho para todas as instruções.
- **A unidade leva vários ciclos.** Ela recebe os operandos já registrados (`r_RS1` e `r_RS2`), calcula no seu ritmo e entrega o resultado num registrador próprio.
- **O *write-back* ganha um multiplexador:** `MulDivSel` escolhe entre o que o `WBSel` selecionou (ULA, MDR, PC+4 ou CSR) e o resultado da unidade.

Na FSM, a decodificação (`S_ID`) manda as instruções `OP` com `funct7 = 0000001` para `S_EX_MULDIV`. A FSM fica nesse estado com `MulDivStart` ativo até a unidade responder `Done`, e segue para `S_WB_REG`, que escreve o resultado em `rd`.

O `Done` é um **nível**, não um pulso: ele só cai depois que `MulDivStart` cai. Se o depurador congelar a CPU (`soc_en_i = 0`) no meio de uma divisão, a unidade termina sozinha e segura o resultado até a FSM voltar a andar.

## A unidade de multiplicação e divisão

<figure class="ax-figura" markdown>
  ![Estrutura interna da muldiv_unit](../assets/figuras/muldiv_unidade.svg){ width="100%" }
  <figcaption>A <code>muldiv_unit</code> por dentro. (a) Uma máquina de estados própria escolhe entre o caminho da multiplicação e o da divisão. (b) A multiplicação estende os operandos para 33 bits e usa os blocos DSP da FPGA, com registros antes e depois. (c) A divisão é restauradora: um bit do quociente por ciclo.</figcaption>
</figure>

### Multiplicação: 33 bits e os DSPs da FPGA

Um único multiplicador **com sinal de 33 × 33 bits** atende às quatro variantes. O truque está no bit extra:

- operando **com sinal**: o bit 32 é a cópia do bit 31 (extensão de sinal);
- operando **sem sinal**: o bit 32 é 0, e o valor fica positivo.

Assim, `mulhsu` vira `(rs1 com sinal) × (rs2 estendido com 0)`, e o produto de 66 bits tem sempre o valor certo; o resultado é a fatia `[31:0]` ou `[63:32]`.

O produto passa por registradores antes e depois do multiplicador (`r_mul_a`/`r_mul_b`, `r_mul_p` e `r_mul_p2`). O Vivado absorve esses registros nos blocos DSP48 do Artix-7, que têm registradores internos, e o multiplicador inteiro roda a 100 MHz com folga: os caminhos que passam por ele têm pelo menos 2,7 ns sobrando. O resultado sai em 4 ciclos.

### Divisão restauradora: um bit por ciclo

A divisão é a do papel, em base 2. A unidade trabalha com os módulos dos operandos e corrige o sinal no fim:

1. **Início:** `rem` = 0, `quo` = |dividendo| e `den` = |divisor|.
2. **A cada ciclo, 32 vezes:**
    1. desloca o par (`rem`, `quo`) um bit para a esquerda: o bit mais alto do dividendo entra no resto;
    2. tenta subtrair: $d$ = `rem` − `den`;
    3. se $d \geq 0$, o divisor "coube": `rem` recebe $d$ e o novo bit do quociente é 1;
    4. senão, o resto fica como estava (por isso "restauradora") e o bit é 0.
3. **Fim (`S_DIV_FIX`):** o quociente troca de sinal se os sinais dos operandos eram diferentes, e o resto fica com o sinal do dividendo.

!!! example "13 ÷ 3 com 4 bits"
    | Passo | `rem` deslocado | $d$ = `rem` − 3 | Bit | `rem` | `quo` |
    |:-:|:-:|:-:|:-:|:-:|:-:|
    | início | | | | `0000` | `1101` |
    | 1 | `0001` | −2 | 0 | `0001` | `1010` |
    | 2 | `0011` | 0 | 1 | `0000` | `0101` |
    | 3 | `0000` | −3 | 0 | `0000` | `1010` |
    | 4 | `0001` | −2 | 0 | `0001` | `0100` |

    Quociente `0100` = 4 e resto `0001` = 1: 13 = 4 × 3 + 1. Com 32 bits são 32 passos, mais o de início e o de correção do sinal: 34 ciclos.

Um divisor que produz vários bits por ciclo (base 4, SRT) seria mais rápido, mas maior e mais lento por ciclo. Como a divisão é rara no software do SoC, a de um bit por ciclo é o melhor compromisso.

### Casos especiais

A especificação do RISC-V **não gera exceções** na divisão:

| Caso | Quociente | Resto | Ciclos na unidade |
|---|---|---|:-:|
| Divisão por zero | −1 (todos os bits em 1) | o dividendo | 1 |
| Estouro: $-2^{31} \div -1$ | $-2^{31}$ | 0 | 34 |

A divisão por zero é detectada logo na entrada e vai direto para `S_DONE`. O estouro sai naturalmente do algoritmo: $|-2^{31}| = 2^{31}$ cabe em 32 bits sem sinal, e a correção de sinal devolve $-2^{31}$.

## Ciclos por instrução

Contando busca, decodificação e *write-back* (sem esperas de memória):

| Instrução | Ciclos | Comparação |
| :-- | :-: | :-- |
| `mul`, `mulh`, `mulhsu`, `mulhu` | 8 | Uma soma (`add`) leva 4 |
| `div`, `divu`, `rem`, `remu` | 38 | |
| Divisão por zero | 5 | |

## Custo na síntese

Síntese de 28/12/2026 (Vivado 2025.2, Nexys A7-100T), com o restante do SoC igual (veja [Resultados da síntese](../desenvolvimento/resultados-sintese.md#extensao-m)):

| Item | Sem a extensão M | Com a extensão M | Diferença |
|---|---:|---:|---:|
| Núcleo multiciclo (LUTs) | 2.037 | 2.452 | +415 |
| Núcleo multiciclo (FFs) | 1.409 | 1.661 | +252 |
| DSPs | — | 4 | +4 |

São cerca de 3% das LUTs da FPGA; o multiplicador de 33 × 33 bits ocupa 4 dos 240 DSPs.

## Impacto no desempenho

O *benchmark* do TCC (`bench_v2`) foi medido na placa com o software compilado das duas formas, `ISA=rv32i` (multiplicação por software, como no artigo) e `ISA=rv32im`. A NPU é a mesma nas duas rodadas; muda a referência na CPU.

<figure class="ax-figura" markdown>
  ![Custo por MAC na CPU com e sem a extensão M](../assets/figuras/bench_m_cpu.png){ width="100%" }
  <figcaption>(a) Um MAC (multiplicação e acumulação) custa cerca de 610 ciclos na CPU RV32I e 43 na RV32IM. (b, c) Com esparsidade, a rotina de software termina cedo quando um operando é zero e fica mais barata; a instrução <code>mul</code> tem tempo constante.</figcaption>
</figure>

- **Cerca de 14 vezes mais rápida por MAC.** Numa camada densa sem zeros, a CPU passa de ~600 ciclos por MAC para ~43. Agora quem domina o custo é o laço (os *loads*, o endereçamento e o desvio), não a multiplicação.
- **Menos sensível aos dados.** A `__mulsi3` faz um passo por bit do multiplicador e termina antes com operandos pequenos ou nulos. Por isso, com 95% de zeros, a vantagem da instrução cai para cerca de 2 vezes. Com a `mul`, o tempo é o mesmo para qualquer valor.

<figure class="ax-figura" markdown>
  ![Camadas da CNN do MNIST na CPU RV32I, na CPU RV32IM e na NPU](../assets/figuras/bench_m_camadas.png){ width="760" }
  <figcaption>A CNN do MNIST na placa. A extensão M reduz o tempo da CPU em cerca de 8 a 15 vezes, e o ganho da NPU sobre a CPU cai na mesma proporção: na CNN completa, de 3.856 para 488 vezes.</figcaption>
</figure>

O ganho da NPU continua grande, mas a comparação justa passa a ser contra a CPU RV32IM. Os números do artigo do TCC foram medidos com a RV32I e continuam válidos para aquela configuração; para repeti-los, compile com `ISA=rv32i`. A comparação completa é refeita com `tools/bench_v2_compara.py` (veja [Servidores da NPU](../aplicacoes/servidores-npu.md)).

## Verificação

- **Unidade** (`test_muldiv_unit.py`): modelo de referência da especificação; produto cruzado de valores críticos nas oito operações (incluindo divisão por zero e estouro), 2.000 casos aleatórios, latência exata, *handshake* com a CPU congelada e *reset* no meio da divisão.
- **FSM, controle e caminho de dados**: o fluxo `S_EX_MULDIV` → `S_WB_REG`, o congelamento pelo depurador e o resultado chegando ao banco de registradores.
- **Ponta a ponta** (`test_muldiv.c`): 576 casos gerados pelo modelo de referência, executados com *assembly* inline, e código C comum compilado com `-march=rv32im`.
- **Conformidade**: os oito testes do conjunto M da `riscv-arch-test` (`make test-compliance CORE_ARCH=multi_cycle EXT=M`).
- **Placa**: o `muldiv_test.c` (`sw/tests/`) e o próprio `bench_v2`, que compara cada resultado da NPU com o da CPU byte a byte.
