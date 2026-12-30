# Guia de contribuição

Este guia reúne as convenções do projeto e o passo a passo das tarefas mais comuns. A versão detalhada, com o devcontainer, a escrita de testes, a síntese, um tutorial que cria um periférico do zero e uma lista de problemas comuns, está na documentação: [Como contribuir](docs/desenvolvimento/contribuindo.md).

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
| `sw/` | Bootloader, BSP/HAL, aplicações, testes e servidores que rodam na placa |
| `tools/` | Clientes, benchmarks e depurador (Python, rodam no computador) |
| `scripts/` | Geração de arquivos (configuração do SoC, grafo de dependências) e seleção de testes da CI |
| `soc_config.yml` | **Fonte única** do mapa de memória, das IRQs, dos parâmetros e dos periféricos presentes na síntese |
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
- Portas: sufixos `_i` (entrada) e `_o` (saída). Relógio e reset são sempre `clk_i` e `rst_i`, com **reset síncrono** ativo em nível alto. Exceções conhecidas: a NPU (repositório próprio) usa `clk`/`rst_n`, e o núcleo e o `soc_top` mantêm `CLK_i`/`Reset_i` (no topo, são os nomes dos pinos no XDC).
- Frequência de relógio: receba-a como *generic* `CLK_FREQ` vindo do topo (que a recebe de `soc_config.yml`), nunca como valor fixo dentro do bloco. Se o bloco só funcionar em certas frequências, verifique com um `assert ... severity failure`, como faz o `vga_sync`.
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

## Configuração do SoC e arquivos gerados

`soc_config.yml` descreve o relógio, a base de cada subordinado, a fonte de interrupção na PLIC, os parâmetros e se cada periférico entra na síntese (`enabled`). Os arquivos abaixo são **gerados** a partir dele e não devem ser editados à mão:

| Arquivo | Conteúdo |
|---|---|
| `rtl/soc/soc_map_pkg.vhd` | `subordinate_t`, `decodifica`, `C_BASE_*`, `C_IRQ_*`, `C_EN_*`, `C_CLK_FREQ` e parâmetros |
| `sw/platform/bsp/soc_config.h` | `SOC_*_BASE`, `SOC_*_IRQ`, `SOC_HAS_*`, `SOC_CLK_HZ` |
| `sim/soc/soc_map.py` | Constantes para os testes |
| `docs/soc/memoria-dma.md` | Tabela do mapa de memória (entre os marcadores) |

```bash
make soc-config         # regenera depois de editar soc_config.yml
make soc-config-check   # o que a CI roda: falha se algo estiver desatualizado
```

Regras: endereços e IRQs nunca mudam conforme a habilitação; um periférico desabilitado continua com o endereço reservado, e um acesso a ele responde com erro de decodificação (DECERR), que vira *access fault* na CPU. ROM, RAM, UART e CLINT são obrigatórios.

## Como adicionar um periférico

1. **RTL** em `rtl/perips/<nome>/`, como subordinado APB, com as portas dos demais periféricos de controle: `psel_i`, `penable_i`, `pwrite_i`, `paddr_i` (só os bits de offset), `pwdata_i`, `prdata_o`, `pready_o`, `pslverr_o` e, se houver, `irq_o`. O padrão do SoC é responder sem estados de espera (`pready_o = '1'`): o dado de leitura é registrado na fase SETUP (`PSEL = 1`, `PENABLE = 0`) e a escrita acontece na fase ACCESS (`PSEL = PENABLE = 1`), uma vez por transação. Um periférico de dados com vazão alta (como a VGA e a NPU) pode ser subordinado AXI4-Lite, com `bus: axi` no `soc_config.yml`. O tutorial no fim do [guia de contribuição](docs/desenvolvimento/contribuindo.md) mostra um periférico completo.
2. **Teste unitário** Cocotb em `sim/perips/unit/test_<nome>.py`, com o gerenciador APB de `sim/soc/apb.py` (`ApbManager`). Se a entidade tiver portas que o Cocotb não acessa (records), crie um wrapper com portas planas em `sim/perips/wrappers/<nome>_wrapper.vhd`; o `gera_deps.py` o encontra sozinho.
3. **Configuração**: uma entrada em `soc_config.yml` (nome, base livre múltipla de `0x1000_0000`, `irq` se houver, `enabled`) e `make soc-config`. O subordinado `APS_<NOME>` passa a existir em `apb_subordinate_t` e na decodificação da ponte.
4. **Topo** (`rtl/soc/soc_top.vhd`): a instância dentro de `GEN_<NOME>: if C_EN_<NOME> generate`, ligada a `s_apb_req(APS_<NOME>)` e `s_apb_rsp(APS_<NOME>)`, e o bloco complementar `GEN_<NOME>_OFF: if not C_EN_<NOME> generate` com `s_apb_rsp(APS_<NOME>) <= C_APB_RSP_IDLE` e as saídas em repouso. Se houver interrupção, uma linha `s_plic_sources(C_IRQ_<NOME>) <= ...` no processo das fontes da PLIC.
5. **Pinos** em `fpga/constraints/*.xdc`, para as duas placas.
6. **Software**: registradores em `sw/platform/bsp/memory_map.h` (a base vem de `soc_config.h`) e uma HAL em `sw/platform/bsp/hal/`; se o periférico puder ter várias instâncias, siga o modelo da UART (`hal_uart_t` com o endereço base). Um programa de teste em `sw/tests/` ajuda a validar na placa.
7. **Documentação**: página em `docs/perifericos/` e entrada no `mkdocs.yml`.
8. `python3 scripts/gera_deps.py` para atualizar o `soc_deps.yml` e, antes do *pull request*, `make sw-all`, os testes afetados e `make test-e2e-soc_top`.

> **Atenção:** use dois `if generate` complementares (`GEN_X` e `GEN_X_OFF`), e não `if ... else generate`: o GHDL 4.1 quebra (VPI) ao percorrer o ramo `else` com o Cocotb.

## Commits

Mensagens em português no formato *Conventional Commits*, com o escopo entre parênteses:

```
feat(soc): UART2 no Pmod JA
fix(sw): zera a .bss no startup
docs: página de resultados da síntese
```

Tipos usados: `feat`, `fix`, `perf`, `docs`, `refactor`, `test`, `chore`, `ci`.
