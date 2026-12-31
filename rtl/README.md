# 📟 Register Transfer Level (RTL)

Código VHDL-2008 sintetizável do projeto. A documentação de cada bloco está em <https://risc-v-azedinha.github.io/RISC-V/>.

## Núcleo (`rtl/core/`)

O processador, sem nada do SoC: relógio, *reset*, interrupções e duas portas de memória (instruções e dados).

- `multi_cycle/`: núcleo `RV32IM_Zicsr` multiciclo, o usado no SoC.
- `single_cycle/`: núcleo RV32I monociclo, para estudo.

Cada um tem `core/` (VHDL), `pkg/` (pacotes) e `diagrams/`.

## SoC (`rtl/soc/`)

O que liga o núcleo às memórias e aos periféricos.

| Arquivo | Função |
|---|---|
| `soc_top.vhd` | Topo do SoC: instancia e liga tudo |
| `soc_map_pkg.vhd` | Mapa de memória, gerado do `soc_config.yml` (não editar à mão) |
| `bus_pkg.vhd` | Tipos do AXI4-Lite, do APB e do protocolo local |
| `cpu_mem_router.vhd` | Roteador do núcleo: caminhos diretos para a RAM e a ROM, o resto em AXI4-Lite |
| `axil_crossbar.vhd`, `axil_slice.vhd` | *Crossbar* AXI4-Lite e *register slices* |
| `axil_to_apb_bridge.vhd` | Ponte AXI4-Lite → APB para os periféricos de controle |
| `boot_rom.vhd` | Boot ROM (8 KB), ligada só ao roteador da CPU |
| `banked_ram.vhd` | RAM principal (256 KB) em 4 bancos, com um árbitro em rodízio por banco entre a CPU e o AXI |
| `dma_controller.vhd` | DMA: dois gerenciadores AXI4-Lite e configuração pelo APB |
| `clint.vhd`, `plic.vhd` | Controladores de interrupção |
| `debug_controller.vhd` | Depurador pela UART |
| `ddr2_cache.vhd` | *Cache* da DDR2 (8 KB, *write-back*), lado do SoC: as portas da CPU (dados e busca de instruções da região `0xC`, direto do roteador), a porta AXI4-Lite do DMA, que não aloca linhas, e a porta AXI4 de 128 bits até o MIG |
| `axil_decerr.vhd` | Subordinado que responde DECERR a tudo: ocupa a porta de um bloco que a placa não tem (a DDR2 na Nexys 4) |

## Topos das placas (`rtl/fpga/`)

Só na síntese: o `build.tcl` escolhe o topo pela placa, em volta do `soc_top`.

| Arquivo | Função |
|---|---|
| `nexys4_top.vhd` | Nexys 4: só o SoC, sem DDR2 |
| `nexys_a7_top.vhd` | Nexys A7: o SoC, o MMCM de 200 MHz, o MIG (DDR2 de 128 MB) e o conversor de relógio AXI4 |

## Periféricos (`rtl/perips/`)

- `uart/`, `gpio/`, `sd/`: subordinados APB.
- `vga/`: subordinado AXI4-Lite.
- `npu/`: a [NPU](https://github.com/RISC-V-Azedinha/NPU), como submódulo; subordinado AXI4-Lite.
