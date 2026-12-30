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
| `axil_to_bus.vhd`, `bus_mux2.vhd` | Adaptador AXI4-Lite → protocolo local (ROM e RAM) e multiplexador das portas B |
| `boot_rom.vhd`, `dual_port_ram.vhd` | Boot ROM (4 KB) e RAM principal (256 KB) |
| `dma_controller.vhd` | DMA: dois gerenciadores AXI4-Lite e configuração pelo APB |
| `clint.vhd`, `plic.vhd` | Controladores de interrupção |
| `debug_controller.vhd` | Depurador pela UART |

## Periféricos (`rtl/perips/`)

- `uart/`, `gpio/`, `sd/`: subordinados APB.
- `vga/`: subordinado AXI4-Lite.
- `npu/`: a [NPU](https://github.com/RISC-V-Azedinha/NPU), como submódulo; subordinado AXI4-Lite.
