# Guia de contribuição

Este guia reúne as convenções do projeto e o passo a passo das tarefas mais comuns. A documentação técnica completa está em [`docs/`](docs/) (servida com `mkdocs serve`).

## Organização do repositório

| Diretório | Conteúdo |
|---|---|
| `rtl/core/<núcleo>/` | Um núcleo RISC-V completo e **autocontido** (`single_cycle`, `multi_cycle`) |
| `rtl/soc/` | Topo do SoC, interconexão, memórias, DMA, CLINT, PLIC e controlador de depuração |
| `rtl/perips/` | Periféricos (GPIO, UART, VGA, SD) e a NPU (submódulo Git) |
| `sim/core/<núcleo>/` | Testes Cocotb do núcleo (unitários, integração e *end-to-end*) |
| `sim/perips/`, `sim/soc/` | Testes Cocotb dos periféricos e do SoC |
| `sim/compliance/` | Suíte oficial de conformidade (`riscv-arch-test`), compartilhada pelos núcleos |
| `fpga/constraints/`, `fpga/scripts/` | XDC das placas e scripts do Vivado |
| `fpga/sw/` | Bootloader, BSP/HAL, aplicações, testes e servidores que rodam na placa |
| `tools/` | Clientes, benchmarks e depurador (Python, rodam no computador) |
| `scripts/` | Geração do grafo de dependências e seleção de testes da CI |
| `docs/` | Documentação (MkDocs) |

Saídas de ferramentas (`build/`, relatórios do Vivado, VCDs, binários) não são versionadas; veja o `.gitignore`.

## Política dos núcleos

Cada núcleo em `rtl/core/` é uma cópia independente, mesmo que arquivos como `alu.vhd` ou `riscv_isa_pkg.vhd` sejam iguais entre eles. **A duplicação é intencional**: um núcleo novo evolui sem a obrigação de manter os anteriores funcionando.

- Mudanças (extensões, CSRs, correções) valem só para o núcleo em que são feitas.
- Um núcleo novo (por exemplo, o pipeline) começa como uma cópia de outro e segue sozinho.
- O que descreve a **especificação**, e não a microarquitetura, é compartilhado: a suíte de conformidade em `sim/compliance/`.

## Convenções de VHDL

- VHDL-2008.
- Prefixos de nomes: `r_` para registradores, `s_` para sinais combinacionais, `c_` para constantes.
- Portas: sufixos `_i` (entrada) e `_o` (saída). **Código novo** usa `clk_i` e `rst_i` (reset síncrono, ativo em nível alto); há blocos antigos com `clk`/`rst` e a NPU usa `rst_n`, que serão uniformizados aos poucos.
- Frequência de relógio: receba-a como *generic* `CLK_FREQ` vindo do topo, nunca como valor fixo dentro do bloco.
- Cabeçalho de arquivo com nome e descrição, e comentários em português.

## Testes

```bash
make list-tests                                   # lista os testes
make test-unit-<bloco>                            # teste unitário
make test-int-<bloco>                             # teste de integração
make test-e2e-soc_top                             # SoC completo com o bootloader
make test-compliance CORE_ARCH=multi_cycle        # conformidade (conjunto I)
make sw-all                                       # compila todo o software da FPGA
```

- Todo bloco novo vem com um teste Cocotb em `sim/<área>/unit/test_<bloco>.py`.
- Depois de criar ou mover arquivos VHDL, regenere o grafo de dependências usado pela CI: `python3 scripts/gera_deps.py` (atualiza `soc_deps.yml`).
- A CI (`.github/workflows/ci.yml`) roda os testes afetados, a conformidade, a compilação do software e a documentação em modo estrito.

## Como adicionar um periférico (processo atual)

Enquanto o mapa de memória não tem uma fonte única (ver "Próximas etapas" na documentação), um escravo novo exige mudanças em vários lugares:

1. **RTL** em `rtl/perips/<nome>/`, com a interface de escravo usada pelos demais (`vld_i`, `we_i`, `addr_i`, `data_i`, `data_o`, `rdy_o`) e, se houver, `irq_o`.
2. **Interconexão** (`rtl/soc/bus_interconnect.vhd`): novo valor no tipo de escravos, entrada na função `decodifica`, portas e mapeamento das respostas e requisições.
3. **Topo** (`rtl/soc/soc_top.vhd`): sinais, instância e, se houver interrupção, a ligação a uma fonte da PLIC.
4. **Pinos** (`fpga/constraints/*.xdc`) para as duas placas.
5. **Software**: endereço base e registradores em `fpga/sw/platform/bsp/memory_map.h` e uma HAL em `fpga/sw/platform/bsp/hal/`.
6. **Testes**: teste unitário do periférico e, se fizer sentido, um programa em `fpga/sw/tests/`.
7. **Documentação**: página em `docs/perifericos/`, tabela do mapa de memória em `docs/soc/memoria-dma.md` e entrada no `mkdocs.yml`.

## Commits

Mensagens em português no formato *Conventional Commits*, com o escopo entre parênteses:

```
feat(soc): UART2 no Pmod JA
fix(sw): zera a .bss no startup
docs: página de resultados da síntese
```

Tipos usados: `feat`, `fix`, `perf`, `docs`, `refactor`, `test`, `chore`, `ci`.
