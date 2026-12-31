# Identificação do SoC

O `sysid` (`rtl/soc/sysid.vhd`) é um subordinado APB pequeno e somente leitura que diz qual SoC está na placa: a versão, o relógio, o núcleo, os periféricos presentes e o commit de que o bitstream foi sintetizado. Ele existe desde a v2.3.

## Por que um periférico de identificação

Um SoC em FPGA muda o tempo todo: o mesmo projeto vira bitstreams diferentes conforme a release, os periféricos ligados no `soc_config.yml` e o núcleo escolhido. O software, por outro lado, é compilado para **uma** configuração: o `soc_config.h`, gerado do mesmo `soc_config.yml`, diz a versão e os periféricos com que o programa conta. Não há nada que garanta que o bitstream gravado na placa seja o que o programa espera.

Sem um jeito de perguntar ao hardware quem ele é, a diferença aparece como defeito, e longe da causa:

| Situação | O que se vê sem o `sysid` | O que se vê com ele |
|---|---|---|
| Programa novo, que usa o cartão SD, num bitstream sintetizado com o SD desligado | Um acesso a uma região sem subordinado e uma exceção de acesso (`mcause` 5 ou 7) no meio da inicialização | `hal_soc_check()` avisa que o bit `SOC_FEATURE_SD` está faltando |
| Bitstream de uma release antiga, depois de uma mudança no mapa de memória | Periférico que "não responde", ou responde errado | A versão maior.menor não bate, e o aviso diz qual é qual |
| Placa gravada com o núcleo errado (multiciclo × pipeline) | Diferenças de desempenho sem explicação; ferramentas que contam com um comportamento do depurador | O `upload.py` e o GDB mostram o núcleo ao conectar |
| Relatório de defeito de outra pessoa | "Na minha placa não funciona", sem saber o que está gravado | O *build* diz o commit exato do bitstream |

O problema cresce com o projeto. A partir da v2.3 coexistem o multiciclo, que é a última versão compatível com o GUI-TCC, e o pipeline, em desenvolvimento; e o SoC deve passar a outras equipes, que vão gerar os próprios bitstreams com periféricos diferentes. Cada combinação é um par software-bitstream que pode não casar. O `sysid` torna essa checagem automática: custa seis registradores e uma leitura no começo do programa, e transforma um defeito difícil de achar numa mensagem.

### A mesma ideia em outros sistemas

Identificar o hardware por registradores é prática comum:

- **Ferramentas de FPGA:** o Platform Designer, da Intel (antiga Altera), tem o *System ID Peripheral*, com um identificador e a data da geração do sistema, que as ferramentas de software conferem antes de gravar um programa. O LiteX grava no SoC uma string de identificação com a data e a configuração.
- **RISC-V:** a especificação privilegiada define `mvendorid`, `marchid` e `mimpid`, que identificam o fabricante, a microarquitetura e a implementação do núcleo. Aqui eles existem e leem zero (ver [CSRs](../processador/csrs.md)): dizem algo do núcleo, não do SoC em volta dele, e valores diferentes de zero pediriam números registrados na RISC-V International.
- **SoCs comerciais:** os chips trazem registradores de ID de peça e revisão (no ARM, os `PIDR`/`CIDR` dos componentes CoreSight), e o software de inicialização escolhe o caminho conforme o que lê.

O `sysid` segue o modelo do *System ID Peripheral*: poucos registradores fixos na síntese, num endereço conhecido, lidos sem efeito colateral.

### Decisões de projeto

- **Somente leitura, valores fixos na síntese.** Nada no `sysid` muda em execução; ele é uma tabela de constantes. Isso o deixa pequeno e impossível de corromper por software.
- **No APB, numa janela de 4 KB da região dos periféricos de controle.** O barramento de controle é o lugar dos subordinados lentos e raros. A leitura acontece uma vez por programa.
- **Um número mágico (`AZED`) antes de tudo.** Permite distinguir "SoC sem `sysid`" (exceção de acesso ou um valor qualquer) de "`sysid` com outra versão". Por isso a HAL lê o `ID` primeiro, com um tratador de exceção temporário.
- **Valores tirados da mesma fonte do software.** `VERSION`, `CLK_HZ` e `FEATURES` vêm do `soc_config.yml`, como o `soc_config.h`. Não há uma segunda lista para manter em dia, e a comparação usa as mesmas máscaras dos dois lados.
- **O commit no bitstream.** O `BUILD` amarra a placa a um ponto exato do histórico, o que nenhum número de versão faz entre duas releases.
- **Escrita é erro, não silêncio.** Uma escrita responde com `PSLVERR`; um ponteiro perdido que caia no `sysid` aparece na hora, em vez de passar despercebido.

### O que ele não faz

O `sysid` diz o que foi sintetizado, não se o hardware funciona: um periférico presente em `FEATURES` pode estar com defeito, e os testes de `sw/tests/` continuam sendo o jeito de verificá-lo. Ele também não descreve parâmetros finos de cada periférico, como o tamanho de uma FIFO; se um dia isso for necessário, o caminho é estender os registradores em posições novas, sem mudar as existentes.

## Registradores

Base `0x1000_6000` (até a v2.5, `0xB000_0000`; o `upload.py` e o `gdbserver.py` procuram nos dois). Todos são somente leitura; uma escrita responde com erro (`PSLVERR`), e a CPU recebe uma exceção de acesso no *store*. As posições livres leem 0.

| Offset | Nome | Conteúdo |
|---|---|---|
| `0x00` | `ID` | `0x44455A41`, os caracteres `AZED` na ordem da memória |
| `0x04` | `VERSION` | Versão do SoC: `maior << 16 \| menor << 8 \| correção`. A v2.5.0 é `0x00020500` |
| `0x08` | `CLK_HZ` | Frequência do relógio do sistema, em Hz |
| `0x0C` | `FEATURES` | Periféricos presentes: o bit *i* é o *i*-ésimo subordinado do `soc_config.yml` (`SOC_FEATURE_*`) |
| `0x10` | `CORE` | Núcleo sintetizado: 1 monociclo, 2 multiciclo, 3 pipeline |
| `0x14` | `BUILD` | Os 8 primeiros dígitos hexadecimais do commit do bitstream; 0 numa simulação |
| `0x18` | `STATUS` | Estado do hardware. Bit 0: a DDR2 terminou a calibração e está pronta (0 numa placa sem DDR2) |

De onde vem cada valor:

- **`VERSION`, `CLK_HZ` e `FEATURES`** saem do `soc_config.yml` (`version`, `clock_hz` e o `enabled` de cada subordinado), pelas constantes `C_SOC_VERSION`, `C_CLK_FREQ` e `C_SOC_FEATURES` do `soc_map_pkg.vhd`. O mesmo gerador escreve `SOC_VERSION`, `SOC_FEATURES` e `SOC_FEATURE_<X>` no `soc_config.h`, então o software compara os dois lados com as mesmas máscaras.
- **Blocos que dependem da placa** (`board: true` no `soc_config.yml`, hoje só a DDR2) ficam em `SOC_FEATURES_BOARD`. O `soc_top` zera o bit deles no `FEATURES` quando a placa não os tem (*generic* `G_DDR2`), e o software confere em tempo de execução com `hal_soc_has(SOC_FEATURE_DDR2)`. O `hal_soc_check()` não reclama da falta deles.
- **`STATUS`** é o único registrador que muda com o tempo: o bit 0 vem do fim da calibração do MIG. `hal_soc_ddr2_ready(timeout_ms)` espera por ele.
- **`CORE`** é a constante `C_CORE_ID` do `riscv_uarch_pkg` do núcleo. Cada núcleo tem a própria cópia desse pacote, então o valor acompanha o núcleo que entrou na síntese, sem configuração à parte.
- **`BUILD`** é o *generic* `BUILD_ID` do `soc_top`. O `build.tcl` o preenche com `git rev-parse --short=8 HEAD`.

!!! note "A ordem dos bits de `FEATURES`"
    O bit de cada periférico é a posição dele na lista `subordinates` do `soc_config.yml`. Um subordinado novo entra no fim da lista, para os bits dos antigos não mudarem.

## Quem usa

- **Bootloader:** o *banner* mostra a versão, `[BOOT] v2.5.0`.
- **HAL** (`hal/hal_soc.h`):
    - `hal_soc_info()` lê a identificação;
    - `hal_soc_check(true)` imprime a identificação e avisa quando a versão maior.menor ou os periféricos esperados não batem com o bitstream.
    - Num bitstream sem o `sysid`, a leitura do `ID` geraria uma exceção de acesso. A HAL a faz com um tratador de exceção temporário, que pula o `lw` que falhou, e responde "sem identificação" sem derrubar o programa.
    - A referência está em [HAL → Identificação do SoC](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/soc/).
- **`upload.py`:** antes de enviar o programa, com o núcleo parado pelo depurador, lê o `sysid` e mostra a placa, por exemplo `Placa: SoC v2.5.0 (pipeline, 100 MHz, build 1a2b3c4d)`.
- **Servidor do GDB:** mostra a identificação quando o GDB conecta, e `monitor info` a repete.

```c
#include "hal/hal_uart.h"
#include "hal/hal_soc.h"

int main(void) {
    hal_uart_init();
    if (hal_soc_check(true) != SOC_CHECK_OK) {
        hal_uart_puts("bitstream incompativel com este programa\r\n");
    }
    // ...
}
```

O teste `sw/tests/sysid_test.c` confere cada registrador contra o `soc_config.h`, a exceção na escrita e a sondagem segura (`make test-sw-soc SW=sysid_test` ou na placa).
