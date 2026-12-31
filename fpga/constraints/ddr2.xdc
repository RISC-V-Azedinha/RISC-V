## =========================================================================================================================
## DDR2 (só nas placas com DDR2: lido pelo build.tcl quando hasDdr2 = 1)
## =========================================================================================================================
##
## Os pinos, os padrões de E/S e a temporização interna do controlador vêm do próprio MIG (fpga/ip/ddr2_mig.prj).
## Aqui ficam só as relações entre relógios: o relógio do SoC (sys_clk_pin, 100 MHz) e os do MIG, todos derivados
## dos 200 MHz do MMCM do topo (U_MMCM/CLKOUT0), são assíncronos entre si. Os dados cruzam pelo conversor de relógio
## AXI4 (ddr2_cdc, com as restrições dele) e o fim da calibração, por dois flip-flops (r_calib_sync, ASYNC_REG).

set_clock_groups -asynchronous \
    -group [get_clocks sys_clk_pin] \
    -group [get_clocks -include_generated_clocks -of_objects [get_pins U_MMCM/CLKOUT0]]
