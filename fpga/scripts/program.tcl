puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [6/6] Tentando programar a placa...\n"

source [file join [file dirname [info script]] board.tcl]

set topEntity "soc_top"
set bitstreamPath "$outputDir/bitstream/${topEntity}.bit"

if {![file exists $bitstreamPath]} {
    puts "!!! ERRO: Bitstream nao encontrado: $bitstreamPath (rode 'make fpga-build BOARD=$boardName')"
    exit 1
}

open_hw_manager
connect_hw_server
# O hw_server pode levar alguns segundos para enxergar o cabo JTAG (sobretudo logo depois de iniciado ou de
# a placa ser conectada): sem esperar, open_hw_target falha com "There is no current hw_target".
set hwTargets {}
for {set i 0} {$i < 15} {incr i} {
    refresh_hw_server -quiet
    set hwTargets [get_hw_targets -quiet]
    if {[llength $hwTargets]} { break }
    after 2000
}
if {![llength $hwTargets]} {
    puts "ERRO: nenhum cabo JTAG encontrado. A placa está conectada e ligada?"
    exit 1
}
open_hw_target [lindex $hwTargets 0]

set device [lindex [get_hw_devices] 0]
current_hw_device $device
refresh_hw_device -update_hw_probes false $device

puts ">>> Programando dispositivo: $device"
set_property PROGRAM.FILE $bitstreamPath $device
program_hw_devices $device

close_hw_target
close_hw_manager
puts ">>> Sucesso! FPGA Programada."
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
exit