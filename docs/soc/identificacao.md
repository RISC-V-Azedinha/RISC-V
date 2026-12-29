# Identificação do SoC

O `sysid` (`rtl/soc/sysid.vhd`) é um escravo APB pequeno e somente leitura que diz qual SoC está na placa: a versão, o relógio, o núcleo, os periféricos presentes e o commit de que o bitstream foi sintetizado. Ele existe desde a v2.3.

O software é compilado para uma configuração: o `soc_config.h`, gerado do `soc_config.yml`, diz a versão e os periféricos com que ele conta. O bitstream na placa pode ser de outra, porque foi sintetizado com um periférico desligado ou porque é de uma release antiga. Sem o `sysid`, a diferença só aparece como um defeito estranho. Com ele, o software, o bootloader, o `upload.py` e o servidor do GDB conferem a placa e avisam.

## Registradores

Base `0xB000_0000`. Todos são somente leitura; uma escrita responde com erro (`PSLVERR`), e a CPU recebe uma exceção de acesso no *store*. As posições livres leem 0.

| Offset | Nome | Conteúdo |
|---|---|---|
| `0x00` | `ID` | `0x44455A41`, os caracteres `AZED` na ordem da memória |
| `0x04` | `VERSION` | Versão do SoC: `maior << 16 \| menor << 8 \| correção`. A v2.3.0 é `0x00020300` |
| `0x08` | `CLK_HZ` | Frequência do relógio do sistema, em Hz |
| `0x0C` | `FEATURES` | Periféricos presentes: o bit *i* é o *i*-ésimo escravo do `soc_config.yml` (`SOC_FEATURE_*`) |
| `0x10` | `CORE` | Núcleo sintetizado: 1 monociclo, 2 multiciclo, 3 pipeline |
| `0x14` | `BUILD` | Os 8 primeiros dígitos hexadecimais do commit do bitstream; 0 numa simulação |

De onde vem cada valor:

- **`VERSION`, `CLK_HZ` e `FEATURES`** saem do `soc_config.yml` (`version`, `clock_hz` e o `enabled` de cada escravo), pelas constantes `C_SOC_VERSION`, `C_CLK_FREQ` e `C_SOC_FEATURES` do `soc_map_pkg.vhd`. O mesmo gerador escreve `SOC_VERSION`, `SOC_FEATURES` e `SOC_FEATURE_<X>` no `soc_config.h`, então o software compara os dois lados com as mesmas máscaras.
- **`CORE`** é a constante `C_CORE_ID` do `riscv_uarch_pkg` do núcleo. Cada núcleo tem a própria cópia desse pacote, então o valor acompanha o núcleo que entrou na síntese, sem configuração à parte.
- **`BUILD`** é o *generic* `BUILD_ID` do `soc_top`. O `build.tcl` o preenche com `git rev-parse --short=8 HEAD`.

!!! note "A ordem dos bits de `FEATURES`"
    O bit de cada periférico é a posição dele na lista `slaves` do `soc_config.yml`. Um escravo novo entra no fim da lista, para os bits dos antigos não mudarem.

## Quem usa

- **Bootloader:** o *banner* mostra a versão, `[BOOT] v2.3.0`.
- **HAL** (`hal/hal_soc.h`):
    - `hal_soc_info()` lê a identificação;
    - `hal_soc_check(true)` imprime a identificação e avisa quando a versão maior.menor ou os periféricos esperados não batem com o bitstream.
    - Num bitstream sem o `sysid`, a leitura do `ID` geraria uma exceção de acesso. A HAL a faz com um tratador de exceção temporário, que pula o `lw` que falhou, e responde "sem identificação" sem derrubar o programa.
    - A referência está em [HAL → Identificação do SoC](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/soc/).
- **`upload.py`:** antes de enviar o programa, com o núcleo parado pelo depurador, lê o `sysid` e mostra a placa, por exemplo `Placa: SoC v2.3.0 (multiciclo, 100 MHz, build 1a2b3c4d)`.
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
