# ==========================================================================================
#                             IPs DA DDR2 (só nas placas com DDR2)
# ==========================================================================================
#
# Incluído pelo build.tcl quando a placa tem DDR2 (hasDdr2 no board.tcl). Gera, uma vez, em
# build/fpga/ip/<part>:
#
#   ddr2_mig : o controlador DDR2 da Xilinx (MIG 7 Series), configurado por fpga/ip/ddr2_mig.prj, com uma
#              porta AXI4 de 128 bits no relógio dele (ui_clk, 81,25 MHz)
#   ddr2_cdc : o conversor de relógio AXI4 (axi_clock_converter) entre o relógio do SoC e o ui_clk
#
# Os IPs são sintetizados junto com o projeto (sem checkpoint próprio), como o resto do RTL. Se o .prj mudar,
# apague build/fpga/ip para gerar de novo.

set ipDir [file normalize "./build/fpga/ip/$targetPart"]
file mkdir $ipDir
set prjSrc [file normalize "./fpga/ip/ddr2_mig.prj"]

proc ip_xci {ipDir name} { return "$ipDir/$name/$name.xci" }

if {![file exists [ip_xci $ipDir ddr2_mig]]} {
    puts "    + Gerando o IP ddr2_mig (MIG 7 Series)..."
    create_ip -name mig_7series -vendor xilinx.com -library ip -module_name ddr2_mig -dir $ipDir
    file copy -force $prjSrc "$ipDir/ddr2_mig/ddr2_mig.prj"
    set_property CONFIG.XML_INPUT_FILE {ddr2_mig.prj} [get_ips ddr2_mig]
    set_property CONFIG.RESET_BOARD_INTERFACE {Custom} [get_ips ddr2_mig]
    set_property GENERATE_SYNTH_CHECKPOINT false [get_files [ip_xci $ipDir ddr2_mig]]
    generate_target all [get_ips ddr2_mig]
} else {
    read_ip [ip_xci $ipDir ddr2_mig]
}

if {![file exists [ip_xci $ipDir ddr2_cdc]]} {
    puts "    + Gerando o IP ddr2_cdc (axi_clock_converter)..."
    create_ip -name axi_clock_converter -vendor xilinx.com -library ip -module_name ddr2_cdc -dir $ipDir
    set_property -dict [list \
        CONFIG.PROTOCOL {AXI4} CONFIG.DATA_WIDTH {128} CONFIG.ADDR_WIDTH {27} CONFIG.ID_WIDTH {4} \
        CONFIG.AWUSER_WIDTH {0} CONFIG.ARUSER_WIDTH {0} CONFIG.WUSER_WIDTH {0} CONFIG.RUSER_WIDTH {0} CONFIG.BUSER_WIDTH {0} \
        CONFIG.ACLK_ASYNC {1}] [get_ips ddr2_cdc]
    set_property GENERATE_SYNTH_CHECKPOINT false [get_files [ip_xci $ipDir ddr2_cdc]]
    generate_target all [get_ips ddr2_cdc]
} else {
    read_ip [ip_xci $ipDir ddr2_cdc]
}
