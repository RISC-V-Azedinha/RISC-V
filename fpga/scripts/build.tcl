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

# SoC Top Level (com um perfil, o pacote do mapa vem de build/perfil/<perfil>/ em vez do padrão)
if {$perfil eq ""} {
    read_dir "./rtl/soc" "*.vhd"
} else {
    puts "    + Perfil: $perfil"
    set socFiles [lsearch -all -inline -not [glob -directory "./rtl/soc" "*.vhd"] "*soc_map_pkg.vhd"]
    read_vhdl -vhdl2008 [concat [list "./build/perfil/$perfil/soc_map_pkg.vhd"] $socFiles]
}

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

# Meta de folga do projeto: +0,2 ns, para absorver a variação entre placas, temperatura e sínteses
set wnsMeta 0.2

# Estratégias de implementação: {incerteza extra (ns), diretiva do placement}. O resultado varia muito com o
# posicionamento inicial (a mesma síntese vai de +0,02 a +0,39 ns conforme a estratégia), então o build tenta uma
# por vez, do mesmo checkpoint, e para na primeira que chega à meta; se nenhuma chega, fica com a melhor.
# OVERCONSTRAINT no ambiente troca a incerteza da primeira; FPGA_TENTATIVAS limita quantas são tentadas.
set estrategias {
    {0.5 ExtraTimingOpt}
    {0.5 ExtraPostPlacementOpt}
    {0.7 ExtraTimingOpt}
    {0.6 AltSpreadLogic_high}
    {0.6 ExtraPostPlacementOpt}
    {0.4 Explore}
    {0.9 ExtraTimingOpt}
}
if {[info exists ::env(OVERCONSTRAINT)] && $::env(OVERCONSTRAINT) ne ""} {
    lset estrategias 0 0 $::env(OVERCONSTRAINT)
}
if {[info exists ::env(FPGA_TENTATIVAS)] && $::env(FPGA_TENTATIVAS) ne ""} {
    set estrategias [lrange $estrategias 0 [expr {$::env(FPGA_TENTATIVAS) - 1}]]
}

if {[catch {
    opt_design -quiet
    write_checkpoint -force $dcpDir/post_opt.dcp
} err]} {
    puts "\n!!! FALHA NA IMPLEMENTACAO !!!"
    puts "$err"
    exit 1
}

set melhor ""
set melhorWns -1e9
set n 0
foreach e $estrategias {
    lassign $e incerteza diretiva
    incr n
    puts ">>> Tentativa $n/[llength $estrategias]: incerteza extra de $incerteza ns, placement $diretiva"
    if {[catch {
        if {$n > 1} { open_checkpoint $dcpDir/post_opt.dcp }
        # Super-restrição: a incerteza extra vale em toda a implementação (placement, otimização física e
        # roteamento). As ferramentas trabalham para um relógio mais curto, e a folga sobra no fim; tirá-la antes do
        # roteamento deixava o roteador parar em WNS = 0.
        set_clock_uncertainty -setup $incerteza [get_clocks]
        place_design -directive $diretiva -quiet
        # Otimização física pós-placement: replica drivers de alto fanout e refaz caminhos críticos
        phys_opt_design -directive AggressiveExplore -quiet
        route_design -directive Explore -quiet
        # Uma passada pós-roteamento ainda melhora os piores caminhos
        phys_opt_design -directive AggressiveExplore -quiet
        # A restrição volta ao normal: o WNS e os relatórios são os do relógio real
        set_clock_uncertainty -setup 0.0 [get_clocks]
    } err]} {
        puts "\n!!! FALHA NA IMPLEMENTACAO !!!"
        puts "$err"
        exit 1
    }
    set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
    puts ">>> Tentativa $n: WNS = $wns ns"
    if {$wns > $melhorWns} {
        set melhorWns $wns
        set melhor $n
        write_checkpoint -force $dcpDir/post_route.dcp
    }
    if {$wns >= $wnsMeta} { break }
}

# Segue com a melhor tentativa (a última, se foi ela)
if {$melhor != $n} {
    open_checkpoint $dcpDir/post_route.dcp
}
set wns $melhorWns

# Avisa se o timing não fechou: o bitstream é gerado mesmo assim, mas pode falhar na placa
if {$wns < 0} {
    puts "\n!!! ATENCAO: TIMING NAO FECHOU (WNS = $wns ns). Veja $rptDir/timing_summary.rpt !!!\n"
} elseif {$wns < $wnsMeta} {
    puts "\n!!! ATENCAO: timing fechado com pouca folga (WNS = $wns ns, meta >= $wnsMeta ns). Veja $rptDir/timing_summary.rpt !!!\n"
} else {
    puts ">>> Timing fechado: WNS = $wns ns (meta >= $wnsMeta ns, tentativa $melhor)"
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