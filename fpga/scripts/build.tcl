# ==========================================================================================
#                             CONFIGURACOES DO PROJETO
# ==========================================================================================

# Placa alvo (define targetPart, xdcFiles, hasDdr2, topEntity e outputDir). O topo é o da placa
# (rtl/fpga/<placa>_top.vhd), em volta do soc_top; o bitstream continua soc_top.bit (program.tcl, flash.tcl).
source [file join [file dirname [info script]] board.tcl]
set bitName "soc_top"

# Arquitetura do Core: pipeline (padrão) ou multi_cycle, pela variável SOC_CORE (make fpga-build CORE_ARCH=multi_cycle)
set coreArch [expr {[info exists ::env(SOC_CORE)] && $::env(SOC_CORE) ne "" ? $::env(SOC_CORE) : "pipeline"}]
puts "    + Núcleo: $coreArch"

# Define diretórios de saída
set bitDir    "$outputDir/bitstream"
set rptDir    "$outputDir/reports"
set dcpDir    "$outputDir/checkpoints"

# Cria a estrutura de pastas
file mkdir $outputDir
file mkdir $bitDir
file mkdir $rptDir
file mkdir $dcpDir

# ==========================================================================================
#                             PREPARACAO DO AMBIENTE
# ==========================================================================================
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [1/6] Configurando ambiente...\n"

# Suprime mensagens informativas padrao
set_msg_config -severity INFO -suppress
set_msg_config -severity STATUS -suppress

# Define o caminho do HEX de produção (FPGA)
set bootHex "build/fpga/boot/bootloader.hex"

# Commit do bitstream, lido pelo software no registrador BUILD do sysid (0 fora de um repositório git)
if {[catch {exec git rev-parse --short=8 HEAD} buildId] || ![regexp {^[0-9a-f]{8}$} $buildId]} {
    set buildId "00000000"
}
puts "    + Commit do bitstream (sysid BUILD): $buildId"

# ==========================================================================================
#                             LEITURA DE FONTES
# ==========================================================================================
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [2/6] Lendo arquivos fonte do projeto RISC-V...\n"

proc read_dir {dir pattern} {
    if {[file exists $dir]} {
        set files [glob -nocomplain -directory $dir $pattern]
        if {[llength $files] > 0} {
            read_vhdl -vhdl2008 $files
        }
    }
}

# Packages e Arquivos do Core (Arquitetura Ativa)
# Cada núcleo é autocontido: não há fontes compartilhadas entre núcleos (ver CONTRIBUTING.md).
read_dir "./rtl/core/$coreArch/pkg" "*.vhd"
read_dir "./rtl/core/$coreArch/core" "*.vhd"

# Arquivos da NPU
set npu_root "./rtl/perips/npu"

# NPU Package 
read_vhdl "$npu_root/pkg/npu_pkg.vhd"

# NPU Modules (Core, PPU, Common, Top)
read_dir "$npu_root/rtl/common" "*.vhd"
read_dir "$npu_root/rtl/core"   "*.vhd"
read_dir "$npu_root/rtl/ppu"    "*.vhd"
read_dir "$npu_root/rtl"        "*.vhd"

# Outros Periféricos (GPIO, UART, VGA)
set perip_dirs [glob -nocomplain -type d "./rtl/perips/*"]
foreach dir $perip_dirs {
    if {[string first "npu" $dir] == -1} {
        read_dir $dir "*.vhd"
    }
}

# Lê arquivos soltos na raiz de perips (se houver)
read_dir "./rtl/perips" "*.vhd"

# SoC Top Level
read_dir "./rtl/soc" "*.vhd"

# Topo da placa (só o dela: o da Nexys A7 usa os IPs da DDR2)
read_vhdl -vhdl2008 "./rtl/fpga/${topEntity}.vhd"

# IPs da DDR2 (MIG e conversor de relógio), só nas placas que a têm
if {$hasDdr2} {
    set_part $targetPart
    source [file join [file dirname [info script]] ip_ddr2.tcl]
}

# Constraints (comuns + pinagem da placa)
foreach xdc_file $xdcFiles {
    if {[file exists $xdc_file]} {
        puts "    + Lendo Constraints: [file tail $xdc_file]"
        read_xdc $xdc_file
    } else {
        puts "!!! ERRO: Arquivo de constraints nao encontrado: $xdc_file"
        exit 1
    }
}

# ==========================================================================================
#                             SINTESE
# ==========================================================================================
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [3/6] Executando Sintese do Projeto...\n"

if {[catch {
    synth_design -top $topEntity -part $targetPart -generic "INIT_FILE=$bootHex" -generic "BUILD_ID=32'h$buildId" -flatten_hierarchy rebuilt -retiming -quiet
} err]} {
    puts "\n!!! FALHA NA SINTESE !!!"
    puts "$err"
    exit 1
}

write_checkpoint -force $dcpDir/post_synth.dcp
report_utilization -file $rptDir/utilization_synth.rpt

# ==========================================================================================
#                             IMPLEMENTACAO
# ==========================================================================================
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [4/6] Opt, Place & Route...\n"

# Incerteza extra da implementação, em ns (veja abaixo); pode ser mudada por OVERCONSTRAINT no ambiente
set overconstraint [expr {[info exists ::env(OVERCONSTRAINT)] && $::env(OVERCONSTRAINT) ne "" ? $::env(OVERCONSTRAINT) : 0.5}]

if {[catch {
    # Diretivas de timing: o SoC fecha a 100 MHz com pouca folga (caminhos longos de roteamento entre as BRAMs,
    # o barramento e o núcleo), e as diretivas padrão variam de +0,0 a -0,3 ns conforme o posicionamento
    opt_design -quiet
    # Super-restrição: 0,5 ns de incerteza a mais em toda a implementação (placement, otimização física e
    # roteamento). As ferramentas trabalham para um relógio de 9,5 ns, e a folga sobra no fim. Tirar a incerteza
    # antes do roteamento, como era antes, deixava o roteador parar em WNS = 0; mantendo-a, a mesma síntese fechou
    # com +0,475 ns. A meta do projeto é WNS >= +0,2 ns (veja o aviso abaixo).
    set_clock_uncertainty -setup $overconstraint [get_clocks]
    place_design -directive ExtraTimingOpt -quiet
    # Otimização física pós-placement: replica drivers de alto fanout e refaz caminhos críticos
    phys_opt_design -directive AggressiveExplore -quiet
    route_design -directive Explore -quiet
    # Uma passada pós-roteamento ainda melhora os piores caminhos
    phys_opt_design -directive AggressiveExplore -quiet
    # A restrição volta ao normal: o WNS abaixo e os relatórios são os do relógio real de 10 ns
    set_clock_uncertainty -setup 0.0 [get_clocks]
} err]} {
    puts "\n!!! FALHA NA IMPLEMENTACAO !!!"
    puts "$err"
    exit 1
}

write_checkpoint -force $dcpDir/post_route.dcp

# Avisa se o timing não fechou: o bitstream é gerado mesmo assim, mas pode falhar na placa
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
# Meta de folga do projeto: +0,2 ns, para absorver a variação entre placas, temperatura e sínteses
set wnsMeta 0.2
if {$wns < 0} {
    puts "\n!!! ATENCAO: TIMING NAO FECHOU (WNS = $wns ns). Veja $rptDir/timing_summary.rpt !!!\n"
} elseif {$wns < $wnsMeta} {
    puts "\n!!! ATENCAO: timing fechado com pouca folga (WNS = $wns ns, meta >= $wnsMeta ns). Veja $rptDir/timing_summary.rpt !!!\n"
} else {
    puts ">>> Timing fechado: WNS = $wns ns (meta >= $wnsMeta ns)"
}
report_utilization -file $rptDir/utilization_route.rpt
report_timing_summary -file $rptDir/timing_summary.rpt
report_power -file $rptDir/power.rpt

# ==========================================================================================
#                             BITSTREAM E CFGMEM (FLASH)
# ==========================================================================================
puts "\n--------------------------------------------------------------------------------------------------------------------------------"
puts ">>> [5/6] Gerando Bitstream e Arquivo de Memoria (MCS)...\n"

# Otimizações para boot rápido via Quad-SPI Flash
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 33 [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]

# Gera o bitstream tradicional (volátil)
write_bitstream -force $bitDir/${bitName}.bit -quiet

# Gera o arquivo MCS para a memória Flash (não volátil)
write_cfgmem -force -format mcs -size 16 -interface SPIx4 -loadbit "up 0x0 $bitDir/${bitName}.bit" -quiet $bitDir/${bitName}.mcs

puts " "
puts "================================================================"
puts "   SUCESSO! Arquivos gerados:"
puts "   Bitstream: $bitDir/${bitName}.bit"
puts "   Flash MCS: $bitDir/${bitName}.mcs"
puts "================================================================"

if {[file exists "clockInfo.txt"]} {
    puts ">>> Movendo clockInfo.txt para $rptDir..."
    file rename -force "clockInfo.txt" "$rptDir/clockInfo.txt"
}

exit