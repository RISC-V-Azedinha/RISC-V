# Como contribuir

Este guia leva do zero até um *pull request* aceito: preparar o ambiente (no devcontainer ou na sua máquina), entender a organização do projeto, configurar o SoC, simular, escrever testes, rodar na placa e sintetizar. No fim, há um tutorial que cria um periférico completo, do VHDL ao programa em C, e uma lista de problemas comuns.

O [`CONTRIBUTING.md`](https://github.com/RISC-V-Azedinha/RISC-V/blob/main/CONTRIBUTING.md), na raiz do repositório, é o resumo deste guia para consulta rápida.

## O fluxo de uma contribuição

1. **Prepare o ambiente** (devcontainer ou instalação local) e ative os *git hooks*.
2. **Crie uma branch** a partir da `main`: `git switch -c feat/spi`.
3. **Faça a mudança**: RTL, software, testes e documentação andam juntos.
4. **Rode os testes** afetados localmente (o *hook* de `pre-commit` já roda os testes seletivos).
5. **Sintetize**, se mexeu em RTL que vai para a FPGA, e confira se a temporização fecha.
6. **Faça commits** no formato *Conventional Commits* e abra o *pull request* para a `main`.
7. **Acompanhe a CI**; ela precisa passar antes do *merge*.

---

## Preparando o ambiente

Há dois caminhos. O **devcontainer** monta um ambiente idêntico ao de referência com um clique e serve para simular, compilar programas e gerar a documentação. A **instalação local** é necessária para quem vai sintetizar e gravar a placa, porque o Vivado roda no hospedeiro.

| Tarefa | Devcontainer | Instalação local |
|---|:---:|:---:|
| Simulação (GHDL + Cocotb) | sim | sim |
| Compilar programas (RISC-V GCC + picolibc) | sim | sim |
| Documentação (MkDocs) | sim | sim |
| Enviar programas à placa pela UART | sim, com a porta repassada ao container | sim |
| Síntese e gravação (Vivado) | não | sim |

### Opção 1: devcontainer

O devcontainer (`.devcontainer/`) é um container Docker com tudo instalado, reconhecido pelo VS Code. Ele usa **Ubuntu 26.04**, com GHDL 5, `riscv64-unknown-elf-gcc` 14 com a picolibc e Python 3.14 com Cocotb 2.1; é a mesma imagem em que a CI roda. A instalação local no Ubuntu 24.04 (GHDL 4.1, GCC 13.2, Python 3.12), descrita a seguir, continua suportada: os testes passam nas duas.

**Pré-requisitos:** Docker, VS Code e a extensão **Dev Containers** (`ms-vscode-remote.remote-containers`).

**Para abrir:**

1. Clone o repositório com o submódulo da NPU (`git clone --recursive ...`) e abra a pasta no VS Code.
2. Na paleta de comandos (`Ctrl+Shift+P`), escolha **Dev Containers: Reopen in Container**.
3. Na primeira vez, a imagem é construída (alguns minutos). Ao terminar, o `postCreateCommand` ativa os *git hooks* e baixa o submódulo da NPU, se ainda não estiver lá.

O que vem instalado:

| Componente | Para quê |
|---|---|
| GHDL e GTKWave | Simular VHDL e ver formas de onda |
| `gcc-riscv64-unknown-elf` e `picolibc-riscv64-unknown-elf` | Compilar o bootloader e os programas (o `makefile` usa `--specs=picolibc.specs`) |
| Pacotes de `requirements.txt` | Cocotb, pytest, PyYAML (scripts do projeto) e pyserial (envio à placa) |
| Pacotes de `docs/requirements.txt` | MkDocs Material e o plugin de datas |
| `vsg`, NumPy e Matplotlib | Formatador de VHDL e as ferramentas de *benchmark* da NPU |
| Extensões do VS Code | Realce de VHDL, TerosHDL, Python e visualizador de VCD |

**Documentação:** a porta 8000 é repassada, então `mkdocs serve -a 0.0.0.0:8000` dentro do container abre a documentação em `http://localhost:8000` no navegador do hospedeiro.

**Placa:** para enviar programas de dentro do container, a porta serial precisa ser repassada a ele. Descomente a linha `runArgs` em `.devcontainer/devcontainer.json`, ajuste a porta (normalmente `/dev/ttyUSB0` na Nexys A7) e reconstrua o container (**Dev Containers: Rebuild Container**). A placa precisa estar ligada quando o container sobe. A gravação da FPGA continua sendo feita pelo Vivado no hospedeiro.

!!! note "Mudou uma dependência?"
    Ao acrescentar um pacote Python, coloque-o em `requirements.txt` (simulação e scripts) ou em `docs/requirements.txt` (documentação). O devcontainer e a CI instalam a partir desses arquivos (a CI constrói uma imagem nova sozinha), então todos ficam com o mesmo ambiente. Depois, reconstrua o container.

### Opção 2: instalação local (Ubuntu 24.04)

```bash
# Ferramentas do sistema
sudo apt install ghdl gtkwave gcc-riscv64-unknown-elf picolibc-riscv64-unknown-elf make git python3-pip

# Python: num ambiente virtual, para não misturar com o Python do sistema
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt -r docs/requirements.txt
```

Para a FPGA, instale o **Vivado 2025.2** (a edição gratuita *Standard* cobre o Artix-7 da Nexys A7) e deixe o binário `vivado` no `PATH`, ou indique o caminho com `VIVADO_BIN=/caminho/para/vivado`. Os *cable drivers* do Vivado precisam estar instalados para a gravação pelo JTAG, e o seu usuário precisa estar no grupo `dialout` para acessar a porta serial (`sudo usermod -aG dialout $USER`, e depois entre de novo na sessão).

### Clone, submódulo e *git hooks*

```bash
git clone --recursive https://github.com/RISC-V-Azedinha/RISC-V.git
cd RISC-V
git submodule update --init --recursive     # se clonou sem --recursive
git config core.hooksPath .githooks         # ativa os hooks do projeto (o devcontainer já faz isso)
```

Os *hooks* em `.githooks/` rodam a cada commit:

| *Hook* | O que faz |
|---|---|
| `pre-commit` | Roda `scripts/smart_test.py`: os testes afetados pelos arquivos alterados. O commit é recusado se algum falhar. |
| `commit-msg` | Recusa mensagens fora do formato `tipo(escopo): descrição` (ver [Commits](#commits-e-pull-requests)). |

### Conferindo a instalação

```bash
make soc-config-check                         # scripts Python e PyYAML
make sw-all                                   # toolchain RISC-V e picolibc
make test-unit-alu                            # GHDL e Cocotb
mkdocs build --strict                         # documentação
```

Se os quatro passarem, o ambiente está pronto.

---

## Organização do projeto

| Diretório ou arquivo | Conteúdo |
|---|---|
| `soc_config.yml` | **Fonte única** do mapa de memória, das interrupções e dos periféricos presentes |
| `rtl/core/<núcleo>/` | Um núcleo RISC-V completo e autocontido (`single_cycle`, `multi_cycle`) |
| `rtl/soc/` | Topo do SoC, interconexão, tipos do barramento, memórias, DMA, CLINT, PLIC e depurador |
| `rtl/perips/<periférico>/` | Um diretório por periférico; a NPU é um submódulo Git |
| `sim/core/<núcleo>/`, `sim/perips/`, `sim/soc/` | Testes Cocotb, separados em `unit/`, `integration/`, `e2e/` e `wrappers/` |
| `sim/compliance/` | Suíte oficial de conformidade, compartilhada pelos núcleos |
| `sw/` | Software da placa: `platform/` (bootloader, BSP, HAL, *linker*, *startup*), `apps/`, `tests/` e `server/` |
| `fpga/constraints/`, `fpga/scripts/` | XDC das placas e scripts do Vivado |
| `tools/` | Programas Python que rodam no computador (clientes da NPU, *benchmarks*, depurador) |
| `scripts/` | Geradores e automação da CI |
| `docs/` | Esta documentação |

Duas regras de organização valem a pena guardar:

- **Os núcleos são cópias independentes.** Arquivos como `alu.vhd` se repetem entre `single_cycle` e `multi_cycle` de propósito: uma mudança num núcleo não precisa manter os outros funcionando. Um núcleo novo começa como uma cópia de outro e segue sozinho.
- **Arquivos gerados não se editam à mão.** `rtl/soc/soc_map_pkg.vhd`, `sw/platform/bsp/soc_config.h`, `sim/soc/soc_map.py`, a tabela do mapa de memória e o `soc_deps.yml` saem de scripts. Edite a fonte e regenere.

---

## Configurando o SoC

O `soc_config.yml` descreve o SoC: a frequência do relógio, os subordinados do barramento com base e IRQ, os parâmetros de cada um e se cada periférico entra na síntese.

```yaml
clock_hz: 100000000

subordinates:
  - name: uart2                  # nome: vira SUB_UART2, C_EN_UART2, SOC_UART2_BASE...
    description: UART2 no Pmod JA
    base: 0x10001000             # janela de 4 KB na região dos periféricos de controle
    irq: 5                       # fonte na PLIC (1 a 31); omita se não houver interrupção
    enabled: true                # false tira o periférico da síntese
    params:
      baud: 115200               # vira C_UART2_BAUD e SOC_UART2_BAUD
```

| Campo | Obrigatório | Significado |
|---|:---:|---|
| `name` | sim | Identificador em minúsculas; define os nomes no VHDL, no C e no Python |
| `base` | sim | Endereço base, múltiplo da janela; a janela não pode se sobrepor à de outro subordinado |
| `bus` | não | `apb` (padrão), `axi` ou `cpu` (só a ROM) |
| `window` | não | Tamanho da janela; o padrão é 4 KB no APB, o `size` arredondado no AXI e a região inteira (256 MB) numa memória |
| `description` | não | Texto da tabela do mapa de memória |
| `irq` | não | Fonte na PLIC, de 1 a 31, única |
| `enabled` | não | `true` (padrão) ou `false` |
| `required` | não | Marca ROM, RAM, UART, CLINT e `sysid`, que não podem ser desabilitados |
| `size` | não | Tamanho em bytes (usado nas memórias) |
| `params` | não | Inteiros passados como constantes ao RTL e ao software |

Depois de editar, regenere os arquivos derivados:

```bash
make soc-config            # gera e mostra o que mudou
make soc-config-check      # só confere (é o que a CI roda)
```

| Arquivo gerado | Quem usa |
|---|---|
| `rtl/soc/soc_map_pkg.vhd` | O RTL: `subordinate_t`, `decodifica`, `C_BASE_*`, `C_IRQ_*`, `C_EN_*`, `C_CLK_FREQ` e parâmetros |
| `sw/platform/bsp/soc_config.h` | O software: `SOC_*_BASE`, `SOC_*_IRQ`, `SOC_HAS_*`, `SOC_CLK_HZ` |
| `sim/soc/soc_map.py` | Os testes Cocotb |
| Tabela em `docs/soc/memoria-dma.md` | A documentação |

O gerador recusa configurações inválidas: base desalinhada, duas regiões ou IRQs iguais, ou um periférico obrigatório desabilitado.

### Ligando e desligando periféricos

Com `enabled: false`, o periférico **sai da síntese**: no `soc_top`, a instância fica num bloco `if C_EN_<X> generate`, e o bloco complementar `if not C_EN_<X> generate` põe as saídas em repouso e responde aos acessos na hora, lendo zero. Assim, um programa que toque num periférico ausente não trava o barramento. O endereço e a IRQ continuam reservados, e os pinos do topo continuam existindo (o XDC não muda).

Do lado do software, use `SOC_HAS_<X>` para adaptar o código; o bootloader, por exemplo, deixa de tentar o cartão quando `SOC_HAS_SD` é 0:

```c
#include "memory_map.h"       /* inclui soc_config.h */

#if SOC_HAS_VGA
    hal_vga_clear(VGA_BLACK);
#endif
```

O ganho de recursos de cada periférico está na tabela de [Resultados da síntese](resultados-sintese.md#recursos-por-bloco). Desligar o VGA, por exemplo, libera 32 dos 135 blocos de BRAM.

!!! warning "Depois de mudar a configuração"
    Regenere (`make soc-config`), recompile o software (o `soc_config.h` mudou) e gere um bitstream novo. Programas compilados para uma configuração continuam com os mesmos endereços em outra, mas um programa que use um periférico desligado vai ler zeros dele.

---

## Testando

### Níveis de teste

| Nível | Comando | O que exercita |
|---|---|---|
| Unitário | `make test-unit-<bloco> CORE_ARCH=<área>` | Um bloco isolado contra um modelo em Python |
| Integração | `make test-int-<bloco>` | Vários blocos do núcleo juntos (`datapath`, `control`) |
| *End-to-end* do núcleo | `make test-e2e-processor_top APP=<programa>` | O núcleo executando um programa em C |
| *End-to-end* do SoC | `make test-e2e-soc_top CORE_ARCH=soc` | O SoC inteiro, do reset, com o bootloader |
| Conformidade | `make test-compliance CORE_ARCH=<núcleo>` | A suíte oficial `riscv-arch-test` |
| Software | `make sw-all` | Compila o bootloader e todos os programas da placa |
| Na placa | `make upload SW=<teste>` | Os programas de `sw/tests/` no hardware |

`CORE_ARCH` diz em que área o teste está:

| `CORE_ARCH` | Testes em | Exemplo |
|---|---|---|
| `pipeline` (padrão) | `sim/core/pipeline/` | `make test-unit-csr_file` |
| `multi_cycle` | `sim/core/multi_cycle/` | `make test-unit-main_fsm CORE_ARCH=multi_cycle` |
| `single_cycle` | `sim/core/single_cycle/` | `make test-unit-alu CORE_ARCH=single_cycle` |
| `perips` | `sim/perips/` | `make test-unit-uart_controller CORE_ARCH=perips` |
| `soc` | `sim/soc/` | `make test-unit-plic CORE_ARCH=soc` |

Atalhos úteis:

```bash
make list-tests                              # lista os testes da área de CORE_ARCH
python3 scripts/smart_test.py                # roda só os testes afetados pelas suas mudanças
make test-compliance CORE_ARCH=pipeline EXT=M      # outro conjunto da suíte (ver abaixo)
```

### Formas de onda

Todo teste grava as formas de onda em `build/<área>/<bloco>/wave.vcd`:

```bash
make test-unit-clint CORE_ARCH=soc
gtkwave build/soc/clint/wave.vcd             # ou a extensão VaporView, no VS Code
```

### Conformidade

A suíte em `sim/compliance/` traz os conjuntos `I`, `M`, `A`, `C`, `Zifencei` e `privilege`; os conjuntos `I` e `M` têm as assinaturas de referência em `sim/compliance/references/`. Antes de habilitar um conjunto novo na CI (por exemplo, ao implementar a extensão A), gere as referências com `scripts/gera_referencias_qemu.py` (que executa os testes no QEMU) e confira o método com `--check` no conjunto `I`, como descrito em [Verificação](verificacao.md#suite-de-conformidade). Inclua também o novo `-march` em `sim/compliance/makefile` (`MARCH_<conjunto>`).

---

## Escrevendo testes

### Onde fica e como o `make` encontra

Para um bloco `rtl/<...>/<bloco>.vhd`, o teste unitário é `sim/<área>/unit/test_<bloco>.py`, e o nome da entidade é o nome do arquivo. O alvo `make test-unit-<bloco>`:

1. procura `<bloco>.vhd` em `rtl/core/<núcleo>/`, `rtl/perips/` e `rtl/soc/`;
2. compila **os arquivos VHDL do mesmo diretório** do bloco, os pacotes da ISA (`riscv_isa_pkg`, `riscv_uarch_pkg`) e, se existir, o *wrapper*;
3. roda o módulo `test_<bloco>` com o GHDL e grava o resultado em `build/<área>/<bloco>/results.xml`.

A consequência prática do item 2: **um bloco só enxerga os arquivos do próprio diretório.** Se o seu periférico tiver submódulos, coloque-os no mesmo diretório (como `rtl/perips/vga/` faz com `vga_sync.vhd` e `video_ram.vhd`). Os testes de integração e *end-to-end* compilam todo o RTL.

### Esqueleto de um teste

Os testes usam **Cocotb 2**. Este é o padrão dos testes de periféricos: relógio de 100 MHz, reset e funções que fazem acessos pelo APB do mesmo jeito que a ponte, com o gerenciador de `sim/soc/apb.py`.

```python
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles, ReadOnly
from sim.soc.apb import ApbManager


async def reset(dut):
    """Inicia o relógio de 100 MHz e segura o reset por alguns ciclos."""
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    dut.rst_i.value = 1
    ApbManager(dut).ocioso()
    await ClockCycles(dut.clk_i, 3)
    dut.rst_i.value = 0
    await RisingEdge(dut.clk_i)


async def bus_write(dut, addr, data):
    """Escrita como a ponte APB faz: fase SETUP e fase ACCESS."""
    await ApbManager(dut).write(addr, data)


async def bus_read(dut, addr):
    return await ApbManager(dut).read(addr)


@cocotb.test()
async def test_registrador(dut):
    """Um teste por comportamento, com uma docstring dizendo o quê."""
    await reset(dut)
    await bus_write(dut, 0x4, 1234)
    assert await bus_read(dut, 0x4) == 1234, "o registrador não guardou o valor"
```

O `ApbManager` termina cada transação na borda que encerra a fase ACCESS, quando a escrita acabou de acontecer. Para conferir um sinal logo depois, espere `ReadOnly()` antes de lê-lo. `ApbManager.ciclos` guarda a duração da última transação (2 sem estados de espera) e `ApbManager.erro`, o `PSLVERR`. Os subordinados AXI4-Lite (VGA e NPU) usam o mesmo padrão, com funções que conduzem os canais AW, W e B (ou AR e R); veja `test_vga_peripheral.py`.

Boas práticas, seguidas pelos testes do projeto:

- **Um `@cocotb.test()` por comportamento**, cada um começando do reset, para que uma falha não contamine as outras.
- **Compare com um modelo**, não com números mágicos: calcule o esperado em Python (como os testes da ULA e da NPU fazem) e, quando der, use entradas aleatórias com semente fixa.
- **Mensagens de `assert` que expliquem a falha** ("COUNT deveria ser recarregado com LOAD"), para o log da CI ser útil sem abrir a forma de onda.
- **Teste os casos de borda do protocolo**: pedido que chega no ciclo em que outro termina, escrita em endereço inválido e reset no meio de uma operação.

### *Wrappers*: quando o bloco tem portas que o Cocotb não alcança

A VPI do GHDL não dá acesso a portas do tipo *record* ou *array* de *records*. Se o bloco tiver essas portas (como o `axil_crossbar`, com `m_req_i` e `s_req_o`), crie um *wrapper* com portas planas:

- arquivo `sim/<área>/wrappers/<bloco>_wrapper.vhd`, entidade `<bloco>_wrapper`;
- o *wrapper* instancia o bloco e liga cada campo a uma porta simples;
- o teste continua sendo `test_<bloco>.py` e acessa as portas do *wrapper*.

O `scripts/gera_deps.py` encontra o *wrapper* pelo nome e o registra no `soc_deps.yml`; o `make` o usa como topo automaticamente. Exemplos: `sim/soc/wrappers/axil_crossbar_wrapper.vhd` (portas no padrão do `cocotbext-axi`) e `sim/perips/wrappers/gpio_controller_wrapper.vhd`.

### Atualizando o grafo de dependências

O `soc_deps.yml` diz à CI quais testes rodar quando um arquivo muda. Depois de criar, mover ou renomear arquivos VHDL ou de teste:

```bash
python3 scripts/gera_deps.py
```

e inclua o `soc_deps.yml` atualizado no commit.

### Testes na placa

Para o que só se verifica no hardware, escreva um programa em `sw/tests/<nome>.c` que se autoverifique e imprima o resultado pela UART, no padrão dos testes existentes:

```c
hal_uart_puts(got == expected ? " [ OK ] " : " [FAIL] ");
hal_uart_puts("descrição do que foi verificado\r\n");
```

Ele roda com `make upload SW=<nome> COM=/dev/ttyUSB0`. O `make sw-all` (e a CI) garantem que ele continue compilando.

---

## Escrevendo software para a placa

| Onde | O quê |
|---|---|
| `sw/apps/` | Aplicações e demonstrações |
| `sw/tests/` | Testes do hardware que se autoverificam |
| `sw/server/` | Servidores da NPU, que conversam com os clientes de `tools/` |
| `sw/rtos/` | Programas com o [FreeRTOS](../software/freertos.md), ligados ao *kernel* do submódulo `sw/third_party/FreeRTOS-Kernel` |
| `sw/platform/bsp/hal/` | A HAL: uma API por periférico ([HAL](../software/hal.md)) |
| `sw/platform/bsp/memory_map.h` | Endereços dos registradores (as bases vêm do `soc_config.h`) |

Para criar um programa, basta um arquivo `.c` com `main()` numa dessas pastas; o nome do arquivo é o nome do programa:

```bash
make sw-fpga SW=meu_programa                   # só compila (build/fpga/bin/meu_programa.bin)
make upload SW=meu_programa COM=/dev/ttyUSB0   # compila, envia e abre o monitor serial
```

O `upload` reinicia o SoC pelo controlador de depuração, envia o binário ao bootloader e abre um monitor serial (`Esc` sai). Detalhes em [Compilação e build](../software/build.md) e [Boot](../software/boot.md).

Use sempre os nomes de `memory_map.h` e da HAL em vez de endereços fixos: assim o programa acompanha mudanças no `soc_config.yml`. Para um periférico com várias instâncias, siga o modelo da UART: uma estrutura com o endereço base (`hal_uart_t`) e funções que a recebem (`hal_uart_dev_putc(&hal_uart2, c)`).

### Programas com FreeRTOS

Um arquivo em `sw/rtos/` é compilado com o *kernel* e com `-DHAL_OS_FREERTOS`, que liga a [sincronização da HAL](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/sincronizacao/) ao FreeRTOS. O esqueleto, com o tratador de traps, o *tick* e as interrupções da PLIC já resolvidos, está em [FreeRTOS](../software/freertos.md#um-programa-com-freertos). Antes de compilar, o submódulo precisa estar presente:

```bash
git submodule update --init --depth 1 sw/third_party/FreeRTOS-Kernel
make upload SW=rtos_demo COM=/dev/ttyUSB0
```

Ao escrever um driver da HAL que **espera** o hardware (o fim de uma transferência, a chegada de um dado), use a camada `hal/hal_os.h` em vez de um laço de *polling*:

1. Um `hal_os_sem_t` liberado pela ISR com `hal_os_sem_give_isr()`, e `hal_os_sem_take()` na espera. Faça a espera só quando `hal_os_irq_ligadas()` valer 1; senão, nenhuma ISR rodaria para liberar o semáforo, e o driver deve fazer *polling*.
2. Um `hal_os_mutex_t` em volta do acesso aos registradores, se duas tarefas puderem usar o periférico ao mesmo tempo.
3. Uma função `hal_<periferico>_irq_enable()` que registra a ISR e liga a fonte na PLIC. Sem ela, o driver continua no *polling*, e os programas antigos não mudam.

O DMA (`hal_dma.c`) é o exemplo mais curto do padrão. O teste de aceitação é um programa em `rtos/` que use o periférico em várias tarefas, como o `rtos_hal.c`, rodado na placa e com `make test-rtos RTOS_APP=<programa>`.

---

## Sintetizando e rodando na placa

```bash
make fpga-build BOARD=nexys_a7     # síntese, implementação, bitstream e imagem da flash (~15 min)
make fpga-prog  BOARD=nexys_a7     # grava a FPGA pelo JTAG (volátil)
make fpga-flash BOARD=nexys_a7     # grava a flash: a placa passa a iniciar sozinha com o SoC
```

`BOARD` aceita `nexys_a7` e `nexys4`. O bootloader é compilado e embutido na Boot ROM durante a síntese. Os relatórios ficam em `build/fpga/<placa>/reports/`, e o registro do Vivado, em `build/fpga/<placa>/logs/build.log`.

### Conferindo o resultado

Depois de toda síntese, olhe pelo menos a temporização. **O projeto só é aceito com folga de *setup* (WNS) maior ou igual a zero:**

```bash
grep -A2 "WNS(ns)" build/fpga/nexys_a7/reports/timing_summary.rpt | head -3
grep -E "Slice LUTs|Block RAM Tile|DSPs" build/fpga/nexys_a7/reports/utilization_route.rpt | head -3
```

Para ver quanto cada bloco ocupa, rode no Vivado (modo Tcl), sobre o *checkpoint* da última síntese:

```tcl
open_checkpoint build/fpga/nexys_a7/checkpoints/post_route.dcp
report_utilization -hierarchical -hierarchical_depth 2
```

!!! warning "A margem de temporização é pequena"
    O SoC fecha 100 MHz com cerca de 160 ps de folga, e o caminho crítico vai da resposta do barramento aos CSRs do núcleo. Lógica nova perto da interconexão ou da porta de dados do núcleo pode quebrar a temporização. Se isso acontecer, veja o caminho que falhou no `timing_summary.rpt` e registre um ciclo nele (separar a decodificação do uso costuma bastar). Os [Resultados da síntese](resultados-sintese.md) trazem a análise atual.

O fluxo completo está em [Síntese em FPGA](sintese.md).

---

## Tutorial: criando um periférico do zero

Este exemplo cria um **contador regressivo com interrupção**, chamado `countdown`, e passa por todas as etapas. Ele foi verificado em simulação (teste unitário e *end-to-end* do SoC) e na compilação do programa.

| Offset | Registrador | Acesso | Função |
|---|---|---|---|
| `0x0` | `CTRL` | RW | Bit 0 = `EN`: com 1, o contador desce um por ciclo |
| `0x4` | `LOAD` | RW | Valor inicial; escrever recarrega `COUNT` e baixa a interrupção |
| `0x8` | `COUNT` | RO | Valor atual; ao chegar a zero, a interrupção sobe e a contagem para |

### 1. O RTL

Crie `rtl/perips/countdown/countdown.vhd`. Todo periférico de controle é um **subordinado APB** e tem as mesmas portas: `psel_i`, `penable_i`, `pwrite_i`, `paddr_i` (só os bits de offset), `pwdata_i`, `prdata_o`, `pready_o` e `pslverr_o`. A ponte `axil_to_apb_bridge` conduz cada transação em duas fases (AMBA APB, IHI 0024):

- **SETUP:** `PSEL = 1` e `PENABLE = 0`, com endereço, direção e dado de escrita já estáveis. Dura um ciclo;
- **ACCESS:** `PENABLE = 1`, com tudo o mais igual. Termina no ciclo em que o periférico responde `PREADY = 1`; numa leitura, o dado vai em `PRDATA` nesse ciclo. `PSLVERR = 1` junto com `PREADY` responde com erro, que vira *access fault* na CPU.

Os periféricos do SoC respondem **sem estados de espera** (`PREADY` sempre em 1), então uma transação leva dois ciclos. O padrão é:

- **leitura:** o dado é registrado na fase SETUP e apresentado na ACCESS. Assim a lógica que escolhe o registrador fica fora do caminho até a ponte;
- **escrita:** acontece na fase ACCESS (`PSEL and PENABLE and PWRITE`), uma única vez por transação. O efeito precisa aparecer já na fase SETUP da transação seguinte, que pode vir no ciclo seguinte; um registrador atualizado na borda que fecha o ACCESS garante isso;
- **leitura com efeito colateral** (retirar de uma FIFO, o *claim* da PLIC): na fase ACCESS, usando o valor registrado na SETUP, para que a resposta e o efeito não divirjam;
- um periférico que precise de mais tempo segura `PREADY = 0` na fase ACCESS até ter a resposta.

```vhdl
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity countdown is
    port (
        clk_i     : in  std_logic;
        rst_i     : in  std_logic;

        -- Subordinado APB (os mesmos sinais em todos os periféricos de controle)
        psel_i    : in  std_logic;
        penable_i : in  std_logic;
        pwrite_i  : in  std_logic;
        paddr_i   : in  std_logic_vector(3 downto 0);   -- Só o offset dentro da janela
        pwdata_i  : in  std_logic_vector(31 downto 0);
        prdata_o  : out std_logic_vector(31 downto 0);
        pready_o  : out std_logic;
        pslverr_o : out std_logic;

        irq_o     : out std_logic
    );
end entity;

architecture rtl of countdown is
    signal r_en     : std_logic := '0';
    signal r_load   : unsigned(31 downto 0) := (others => '0');
    signal r_count  : unsigned(31 downto 0) := (others => '0');
    signal r_irq    : std_logic := '0';
    signal r_prdata : std_logic_vector(31 downto 0) := (others => '0');
begin

    pready_o  <= '1';                                   -- Sem estados de espera
    pslverr_o <= '0';                                   -- Nunca responde com erro
    prdata_o  <= r_prdata;
    irq_o     <= r_irq;

    process(clk_i)
    begin
        if rising_edge(clk_i) then
            if rst_i = '1' then
                r_en     <= '0';
                r_load   <= (others => '0');
                r_count  <= (others => '0');
                r_irq    <= '0';
                r_prdata <= (others => '0');
            else
                -- Contagem
                if r_en = '1' and r_count /= 0 then
                    r_count <= r_count - 1;
                    if r_count = 1 then
                        r_irq <= '1';
                    end if;
                end if;

                -- SETUP (PSEL = 1, PENABLE = 0): registra o dado de leitura, que a fase ACCESS apresenta
                if psel_i = '1' and penable_i = '0' and pwrite_i = '0' then
                    case paddr_i is
                        when x"0"   => r_prdata <= (0 => r_en, others => '0');
                        when x"4"   => r_prdata <= std_logic_vector(r_load);
                        when x"8"   => r_prdata <= std_logic_vector(r_count);
                        when others => r_prdata <= (others => '0');
                    end case;
                end if;

                -- ACCESS (PSEL = PENABLE = 1): a escrita, uma vez por transação (depois da contagem, para
                -- prevalecer sobre ela)
                if psel_i = '1' and penable_i = '1' and pwrite_i = '1' then
                    case paddr_i is
                        when x"0"   => r_en <= pwdata_i(0);
                        when x"4"   => r_load <= unsigned(pwdata_i); r_count <= unsigned(pwdata_i); r_irq <= '0';
                        when others => null;
                    end case;
                end if;
            end if;
        end if;
    end process;

end architecture;
```

Convenções que o código segue: relógio e reset chamados `clk_i` e `rst_i`, reset **síncrono** ativo em nível alto, prefixo `r_` nos registradores e uma resposta definida (zero) para endereços que não existem. `PSTRB` e `PPROT` ficam de fora: os periféricos tratam toda escrita como de 32 bits. Se o bloco dependesse da frequência (uma taxa de comunicação, por exemplo), ele receberia um *generic* `CLK_FREQ` do topo.

### 2. O teste unitário

Crie `sim/perips/unit/test_countdown.py` com as funções `reset`, `bus_write` e `bus_read` do [esqueleto](#esqueleto-de-um-teste) e os testes:

```python
CTRL, LOAD, COUNT = 0x0, 0x4, 0x8


@cocotb.test()
async def test_registradores(dut):
    """LOAD e CTRL guardam o que foi escrito; COUNT recebe LOAD."""
    await reset(dut)
    await bus_write(dut, LOAD, 1234)
    assert await bus_read(dut, LOAD) == 1234
    assert await bus_read(dut, COUNT) == 1234, "COUNT deveria ser recarregado com LOAD"
    assert await bus_read(dut, CTRL) == 0, "o contador começa desabilitado"


@cocotb.test()
async def test_interrupcao(dut):
    """Com EN = 1, o contador chega a zero e sobe a interrupção; LOAD a limpa."""
    await reset(dut)
    await bus_write(dut, LOAD, 20)
    await bus_write(dut, CTRL, 1)
    for _ in range(40):
        if dut.irq_o.value:
            break
        await RisingEdge(dut.clk_i)
    assert dut.irq_o.value == 1, "a interrupção não subiu"
    assert await bus_read(dut, COUNT) == 0

    await bus_write(dut, LOAD, 5)
    await ReadOnly()
    assert dut.irq_o.value == 0, "escrever em LOAD deveria limpar a interrupção"
```

```bash
make test-unit-countdown CORE_ARCH=perips
python3 scripts/gera_deps.py        # registra o teste novo no soc_deps.yml
```

### 3. A configuração

Acrescente o subordinado ao fim da lista em `soc_config.yml`, com uma janela livre da região dos periféricos de controle (`0x1000_A000` a `0x1000_F000` estão livres) e uma IRQ livre, e regenere:

```yaml
  - name: countdown
    description: Contador regressivo com interrupção
    base: 0x1000A000
    irq: 9
    enabled: true
```

```bash
make soc-config
```

Sem o campo `bus`, o subordinado vai para o APB. Passam a existir `APS_COUNTDOWN`, `C_BASE_COUNTDOWN`, `C_EN_COUNTDOWN` e `C_IRQ_COUNTDOWN` no VHDL, `SOC_COUNTDOWN_BASE`, `SOC_HAS_COUNTDOWN` e `SOC_COUNTDOWN_IRQ` no C, e uma linha nova na tabela do mapa de memória. A decodificação de endereços vale automaticamente: o *crossbar* manda a região `0x1` inteira para a ponte, e a ponte, comparando os bits 27 a 12, manda a janela `0x1000_A000` para `APS_COUNTDOWN`.

### 4. A ligação no topo

Em `rtl/soc/soc_top.vhd`, declare o sinal da interrupção, ligue-o à PLIC e instancie o periférico num par de blocos `generate`:

```vhdl
-- Na região de declarações
signal s_countdown_irq : std_logic;

-- No processo das fontes da PLIC
s_plic_sources(C_IRQ_COUNTDOWN) <= s_countdown_irq;

-- Junto com os outros periféricos
GEN_COUNTDOWN: if C_EN_COUNTDOWN generate
    U_COUNTDOWN: entity work.countdown
        port map (
            clk_i     => CLK_i,
            rst_i     => s_sys_rst,
            psel_i    => s_apb_req(APS_COUNTDOWN).psel,
            penable_i => s_apb_req(APS_COUNTDOWN).penable,
            pwrite_i  => s_apb_req(APS_COUNTDOWN).pwrite,
            paddr_i   => s_apb_req(APS_COUNTDOWN).paddr(3 downto 0),
            pwdata_i  => s_apb_req(APS_COUNTDOWN).pwdata,
            prdata_o  => s_apb_rsp(APS_COUNTDOWN).prdata,
            pready_o  => s_apb_rsp(APS_COUNTDOWN).pready,
            pslverr_o => s_apb_rsp(APS_COUNTDOWN).pslverr,
            irq_o     => s_countdown_irq
        );
end generate;
GEN_COUNTDOWN_OFF: if not C_EN_COUNTDOWN generate
    s_apb_rsp(APS_COUNTDOWN) <= C_APB_RSP_IDLE;    -- a ponte já responde DECERR
    s_countdown_irq <= '0';
end generate;
```

`s_apb_req(APS_X)` traz as saídas da ponte para o periférico (o endereço vem inteiro; fatie só os bits de offset), e `s_apb_rsp(APS_X)` leva a resposta de volta. Com o periférico fora da síntese, a ponte responde DECERR sozinha; o bloco `_OFF` só fecha o sinal. Se o periférico tiver pinos, eles entram na entidade `soc_top` e nos dois arquivos XDC (`fpga/constraints/nexys_a7.xdc` e `nexys4.xdc`), e o bloco `_OFF` os põe em repouso.

!!! danger "Dois `generate`, nunca `if ... else generate`"
    A forma `if ... generate ... else generate` é VHDL-2008 válido, mas o GHDL 4.1 trava ao percorrer o ramo `else` com o Cocotb. Use sempre o par `GEN_X` / `GEN_X_OFF` com condições complementares.

Confira o SoC inteiro em simulação:

```bash
make test-e2e-soc_top CORE_ARCH=soc
```

### 5. O software

Para um periférico simples, os registradores podem ficar no próprio programa ou, se ele for usado por vários programas, em `memory_map.h` com uma HAL em `sw/platform/bsp/hal/hal_countdown.{h,c}`. Um teste para a placa, em `sw/tests/countdown_test.c`:

```c
#include <stdint.h>
#include "memory_map.h"          /* MMIO32 e soc_config.h (SOC_COUNTDOWN_BASE, SOC_HAS_COUNTDOWN) */
#include "hal/hal_uart.h"

#define CD_CTRL   MMIO32(SOC_COUNTDOWN_BASE + 0x0)
#define CD_LOAD   MMIO32(SOC_COUNTDOWN_BASE + 0x4)
#define CD_COUNT  MMIO32(SOC_COUNTDOWN_BASE + 0x8)

int main(void) {
    hal_uart_init();
#if !SOC_HAS_COUNTDOWN
    hal_uart_puts("countdown fora da sintese (soc_config.yml)\r\n");
#else
    CD_LOAD = 1000;                       /* recarrega COUNT */
    CD_CTRL = 1;                          /* EN = 1: comeca a contar */
    while (CD_COUNT != 0);                /* espera chegar a zero */
    hal_uart_puts(CD_LOAD == 1000 ? " [ OK ] countdown chegou a zero\r\n" : " [FAIL] LOAD mudou\r\n");
#endif
    while (1);
}
```

Para usar a interrupção, registre um *handler* para `SOC_COUNTDOWN_IRQ` com a API de [interrupções](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/hal/interrupcoes/) (`hal_irq_register`, `hal_plic_enable`), como o `plic_test.c` faz com a UART.

```bash
make sw-all                                          # tudo continua compilando?
make fpga-build BOARD=nexys_a7 && make fpga-prog BOARD=nexys_a7
make upload SW=countdown_test COM=/dev/ttyUSB0
```

### 6. A documentação

Crie `docs/perifericos/countdown.md` (registradores, comportamento e um exemplo de uso), acrescente-a ao `nav` do `mkdocs.yml` e confira com `mkdocs build --strict`. As funções da HAL são documentadas no repositório da plataforma, em [`docs/hal/`](https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha/tree/main/docs/hal), que é o site de quem escreve firmware.

---

## Documentação

A documentação é escrita em Markdown, em `docs/`, e gerada pelo MkDocs com o tema Material.

```bash
mkdocs serve                # http://127.0.0.1:8000, recarrega a cada mudança
mkdocs build --strict       # o que a CI roda: falha com link quebrado ou página fora do nav
```

- Uma página nova precisa entrar no `nav` do `mkdocs.yml`.
- Os recursos do tema disponíveis são os de `markdown_extensions` no `mkdocs.yml`: blocos `!!! note`, `!!! warning` e `!!! tip`, tabelas, fórmulas em `$...$` e realce de código.
- A tabela do mapa de memória em `docs/soc/memoria-dma.md` é gerada: edite o `soc_config.yml`, não a tabela.
- As figuras ficam em `docs/assets/figuras/`; as que são feitas em TikZ têm a fonte em `docs/assets/fontes-tikz/`. Para gerar o SVG a partir da fonte, use `scripts/tikz_svg.sh <nome>` (precisa de `pdflatex` e `dvisvgm`). Os diagramas do SoC seguem o estilo do artigo: blocos com as cores do `fig_soc.tex`, planos tracejados para agrupar e texto com a fonte Times (`mathptmx`).

### Publicando a documentação

O site é **versionado** com o [mike](https://github.com/jimporter/mike): cada versão fica numa pasta própria do `gh-pages` (`/RISC-V/1.5/`, `/RISC-V/dev/`...), e o seletor no cabeçalho alterna entre elas.

| Versão | O que é | Como publicar |
|---|---|---|
| `1.5` (v1.5, TCC) | A documentação da versão final do TCC, congelada | Já publicada; não muda mais |
| `dev` | O estado atual da `main` | `make docs-deploy-dev`, depois de um *merge* que mexa na documentação |
| `<maior.menor>` | Uma release nova | `make docs-release VERSION=1.6`, junto com a release no GitHub |

Ao publicar a release, o *workflow* `pio-pacote` anexa a ela o pacote `framework-azedinha` do [PlatformIO](../software/platformio.md), gerado da tag.

O apelido `latest` aponta para a release mais recente e é a versão que abre em `https://risc-v-azedinha.github.io/RISC-V/`; o `docs-release` o move para a versão nova. Os endereços antigos, de antes do versionamento (como `/RISC-V/processador/multiciclo/`), redirecionam para a mesma página na versão `1.5`.

!!! danger "Não use `mkdocs gh-deploy`"
    Ele substitui o conteúdo inteiro do `gh-pages` e apaga todas as versões. Para publicar, use só os alvos do `make` (ou o `mike` diretamente).

Para ver as versões localmente, com o seletor funcionando: `mike serve` (usa o conteúdo atual do `gh-pages`).

---

## Commits e *pull requests*

### Mensagens de commit

O *hook* `commit-msg` exige o formato *Conventional Commits*:

```
tipo(escopo opcional): descrição no imperativo, em português
```

| Tipo | Quando usar | Exemplo |
|---|---|---|
| `feat` | Funcionalidade nova | `feat(soc): UART2 no Pmod JA` |
| `fix` | Correção de erro | `fix(sw): zera a .bss no startup` |
| `perf` | Desempenho | `perf(npu): sobrepõe a carga dos pesos ao cálculo` |
| `refactor` | Reorganização sem mudar o comportamento | `refactor(soc): subordinados em arrays indexados` |
| `test` | Só testes | `test(plic): cobre a reivindicação simultânea` |
| `docs` | Só documentação | `docs: guia de contribuição` |
| `ci`, `build`, `chore` | CI, build e manutenção | `ci: limites de tempo no apt` |

Prefira commits pequenos e coerentes: um commit que muda o RTL junto com o seu teste e a sua documentação é melhor que três commits separados que quebram a CI no meio do caminho.

### Antes de abrir o *pull request*

- [ ] Os testes afetados passam (`python3 scripts/smart_test.py`).
- [ ] `make sw-all` compila sem avisos novos.
- [ ] `make soc-config-check` passa, se mexeu no `soc_config.yml`.
- [ ] `python3 scripts/gera_deps.py` foi rodado, se criou ou moveu arquivos VHDL ou de teste.
- [ ] A síntese fecha a temporização (WNS ≥ 0), se mexeu em RTL.
- [ ] `make test-rtos-all` passa, se mexeu num núcleo (pipeline ou multiciclo), no SoC, na HAL ou em `sw/rtos/` (cerca de 30 minutos; esse teste não roda na CI).
- [ ] A documentação foi atualizada e `mkdocs build --strict` passa.

### A integração contínua

A CI (`.github/workflows/ci.yml`) roda a cada *push* e *pull request* na `main`, só com os jobs que os arquivos alterados afetam. Os jobs rodam **dentro da imagem do devcontainer**, publicada em `ghcr.io/risc-v-azedinha/riscv-dev`: a CI tem exatamente o ambiente do devcontainer e não instala nada a cada execução.

A *tag* da imagem é um *hash* do `.devcontainer/Dockerfile` e dos dois `requirements.txt`. O primeiro job (*Devcontainer Image*) só constrói e publica a imagem quando essa *tag* ainda não existe, ou seja, quando um desses arquivos mudou; nos outros casos ele leva segundos. Um *pull request* que acrescenta uma dependência ganha a própria imagem e é testado com ela. Na `main`, a *tag* `latest` aponta para a imagem atual, e dá para usá-la fora do VS Code:

```bash
docker run --rm -it -v "$PWD":/w -w /w ghcr.io/risc-v-azedinha/riscv-dev:latest make test-unit-alu
```

| Job | Roda quando muda | O que faz |
|---|---|---|
| Devcontainer Image | sempre | Constrói e publica a imagem, se o `Dockerfile` ou os `requirements` mudaram |
| Cocotb Smart Tests | `rtl/`, `sim/`, `scripts/`, `makefile`, `soc_config.yml`, o ambiente | Os testes afetados, pelo `soc_deps.yml` |
| RV32I/RV32M Compliance Suite | um núcleo ou `sim/compliance/` | A suíte de conformidade nos núcleos afetados (conjunto M e os programas E2E `test_muldiv`, `test_csrs_maquina` e `test_wfi` no multiciclo) |
| FPGA Software Build | `sw/`, `soc_config.yml` e arquivos gerados | `make soc-config-check` e `make sw-all` |
| Documentation Build | `docs/`, `mkdocs.yml` | `mkdocs build --strict` |

A síntese não roda na CI (o Vivado não está disponível lá), nem o FreeRTOS no SoC simulado (`make test-rtos-all`), que leva mais de uma hora nos *runners* do GitHub; por isso os dois ficam na lista acima. Se um job falhar por um problema da infraestrutura (um *runner* sem rede ou o `apt` travando na construção da imagem), rode-o de novo pela página do *pull request*.

---

## Problemas comuns

| Sintoma | Causa e solução |
|---|---|
| `cannot find picolibc.specs` ao compilar | Falta a picolibc: `sudo apt install picolibc-riscv64-unknown-elf`. |
| `ModuleNotFoundError: No module named 'yaml'` | Faltam as dependências Python: `pip install -r requirements.txt`. |
| `❌ Erro: Arquivo X.vhd não encontrado em rtl/!` | O nome do teste (`test_X.py`) precisa ser o nome do arquivo e da entidade (`X.vhd`), ou o `CORE_ARCH` aponta para outra área. |
| Erro de unidade não encontrada num teste unitário | O bloco usa um arquivo de outro diretório; no teste unitário, só os arquivos do mesmo diretório são compilados. |
| `GHDL Bug occurred ... grt-avhpi` | Um `if ... else generate` foi percorrido pelo Cocotb; troque pelo par de `generate` complementares. |
| Cocotb não encontra uma porta do DUT | A porta é um *record*; crie um *wrapper* com portas planas. |
| `make soc-config-check` falha | Um arquivo gerado foi editado à mão ou o YAML mudou sem regenerar: rode `make soc-config`. |
| `Permission denied: '/dev/ttyUSB0'` | Seu usuário não está no grupo `dialout` (ou, no container, a porta não foi repassada). |
| O `upload` não encontra o bootloader | A FPGA não está gravada com o SoC, ou a porta está errada. O padrão é `/dev/ttyUSB0`; em alguns sistemas, o cabo da placa cria duas portas e a UART é a `/dev/ttyUSB0` (passe `COM=/dev/ttyUSB1`). Compare `ls /dev/ttyUSB*` com a placa ligada e desligada. |
| A placa inicia um programa antigo | O bootloader carregou o programa gravado no cartão microSD; `make sd-erase` o apaga. |
| A síntese termina com WNS negativo | A lógica nova está num caminho crítico; veja o caminho no `timing_summary.rpt` e registre um ciclo nele. |
| O submódulo `rtl/perips/npu` está vazio | `git submodule update --init --recursive`. |
| `❌ FreeRTOS ausente` ao compilar um programa de `rtos/` | Falta o submódulo do *kernel*: `git submodule update --init --depth 1 sw/third_party/FreeRTOS-Kernel`. |
| `make fpga-prog` diz `nenhum cabo JTAG encontrado` com a placa ligada | O chip USB da placa travou (acontece depois de encerrar o `hw_server` à força). Desconecte e reconecte o cabo USB, ou desligue e ligue a placa. Depois disso, a UART pode voltar como `/dev/ttyUSB0`. |
