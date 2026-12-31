# ==========================================================================================
#                             SELECAO DE PLACA
# ==========================================================================================
#
# Incluído por build.tcl, program.tcl e flash.tcl. A placa é recebida como primeiro
# argumento do Vivado (vivado ... -tclargs <placa>), e define:
#
#   boardName   : nome da placa
#   targetPart  : part da FPGA usado na síntese
#   xdcFiles    : constraints (comuns + pinagem da placa)
#   flashPart   : memória Quad-SPI da placa (pode ser sobrescrita por FLASH_PART no ambiente)
#   hasDdr2     : 1 se a placa tem a DDR2 (gera o MIG e liga a região 0xC); 0 deixa a DDR2 fora, sozinha
#   topEntity   : entidade de topo da placa (rtl/fpga/<placa>_top.vhd), em volta do soc_top
#   outputDir   : diretório de saída (separado por placa, evita gravar bitstream da placa errada)

set boardName [expr {[llength $argv] > 0 ? [lindex $argv 0] : "nexys4"}]

switch -- $boardName {
    nexys4 {
        # Digilent Nexys 4 (XC7A100T-1CSG324C, Flash Spansion S25FL128S). A memória externa é uma Cellular RAM,
        # não DDR2: a DDR2 fica fora e a região 0xC responde DECERR.
        set targetPart "xc7a100tcsg324-1"
        set flashPart  "s25fl128sxxxxxx0-spi-x1_x2_x4"
        set hasDdr2    0
    }
    nexys_a7 {
        # Digilent Nexys A7-100T (XC7A100T-1CSG324C, Flash Spansion S25FL128S, DDR2 MT47H64M16HR-25E de 128 MB)
        set targetPart "xc7a100tcsg324-1"
        set flashPart  "s25fl128sxxxxxx0-spi-x1_x2_x4"
        set hasDdr2    1
    }
    default {
        puts "!!! ERRO: Placa desconhecida '$boardName'. Opcoes: nexys4, nexys_a7"
        exit 1
    }
}

if {[info exists ::env(FLASH_PART)] && $::env(FLASH_PART) ne ""} {
    set flashPart $::env(FLASH_PART)
}

set xdcFiles [list "./fpga/constraints/common.xdc" "./fpga/constraints/${boardName}.xdc"]
if {$hasDdr2} {
    # Relógios da DDR2 (os pinos dela vêm do próprio MIG, pelo fpga/ip/ddr2_mig.prj)
    lappend xdcFiles "./fpga/constraints/ddr2.xdc"
}
set topEntity "${boardName}_top"
set outputDir "./build/fpga/$boardName"
# Perfil de síntese (make ... PERFIL=<nome>): pacote do mapa em build/perfil/<nome>/ e saída separada
set perfil [expr {[info exists ::env(SOC_PERFIL)] ? $::env(SOC_PERFIL) : ""}]
if {$perfil ne ""} {
    append outputDir "-$perfil"
}

puts ">>> Placa alvo: $boardName ($targetPart, topo $topEntity, DDR2: [expr {$hasDdr2 ? "sim" : "não"}])"
