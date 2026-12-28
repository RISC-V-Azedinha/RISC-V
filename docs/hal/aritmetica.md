# Aritmética em software

O núcleo multiciclo implementa a extensão M, e o software da FPGA é compilado por padrão com `-march=rv32im`: `a * b`, `a / b` e `a % b` viram as instruções `mul`, `div` e `rem` (veja [Extensão M](../processador/multiciclo.md#extensao-m-multiplicacao-e-divisao)).

As rotinas desta página continuam na BSP para dois casos: o código compilado com `ISA=rv32i` (sem a extensão M, como nas medições do artigo do TCC), em que o GCC troca cada multiplicação e divisão por uma chamada a uma rotina de suporte, e a divisão de 64 bits, que não tem instrução própria nem no RV32IM. A BSP fornece essas rotinas em `math_ops.c`:

| Rotina | Operação |
|---|---|
| `__mulsi3`, `__muldi3` | Multiplicação de 32 e de 64 bits |
| `__divsi3`, `__udivsi3` | Divisão de 32 bits, com e sem sinal |
| `__modsi3`, `__umodsi3` | Resto de 32 bits, com e sem sinal |
| `__udivdi3`, `__umoddi3` | Divisão e resto de 64 bits sem sinal |

Nada precisa ser chamado explicitamente: basta escrever `a * b` ou `a / b`, e o *linker* encontra a rotina na BSP.

## Custo

Com a extensão M, uma multiplicação leva 8 ciclos e uma divisão 38, independentemente dos operandos (veja as latências em [Extensão M](../processador/multiciclo.md#extensao-m-multiplicacao-e-divisao)). Nas rotinas de software, usadas com `ISA=rv32i`, o custo é outro.

A multiplicação em software é feita por somas e deslocamentos, um bit do multiplicador por vez, e termina quando o multiplicador zera. Por isso, ela custa dezenas de ciclos e **depende dos dados**: multiplicar por um número pequeno, ou por zero, é bem mais rápido que por um número grande. É esse o motivo de o *benchmark* da NPU mostrar a CPU acelerando com ativações nulas, enquanto a NPU, que multiplica em hardware, gasta sempre o mesmo tempo.

!!! tip "Evitando multiplicações"
    Em laços críticos, multiplicações por potências de 2 podem ser escritas como deslocamentos (`x << 3` em vez de `x * 8`); o GCC já faz isso sozinho quando a constante é conhecida. Divisões de números sem sinal por potências de 2 também viram deslocamentos (`x >> 3`).
