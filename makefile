# =========================================================
# MINIMALIST COCOTB MAKEFILE - UNIT, INT, E2E & FPGA
# =========================================================

PWD := $(shell pwd)
CORE_ARCH ?= pipeline

# Núcleo do SoC (testes de soc/perips, FreeRTOS e programas no SoC simulado, síntese): pipeline ou multi_cycle.
# Segue o CORE_ARCH quando ele é um núcleo (make fpga-build CORE_ARCH=multi_cycle, make test-rtos
# CORE_ARCH=multi_cycle); com CORE_ARCH=soc ou perips, escolha com SOC_CORE (padrão: pipeline).
SOC_CORE ?= $(if $(filter perips soc,$(CORE_ARCH)),pipeline,$(CORE_ARCH))
PKG_ARCH := $(if $(filter perips soc,$(CORE_ARCH)),$(SOC_CORE),$(CORE_ARCH))
export PKG_ARCH

PKG := $(PWD)/rtl/core/$(PKG_ARCH)/pkg/riscv_isa_pkg.vhd \
       $(PWD)/rtl/core/$(PKG_ARCH)/pkg/riscv_uarch_pkg.vhd

APP ?= hello
PROGRAM_PATH ?= $(PWD)/sim/core/$(PKG_ARCH)/e2e/sw/apps/build/$(APP).hex
SKIP_C_BUILD ?= 0
SIM_BOOT_ADDR ?= 0

export COCOTB_REDUCED_LOG_FMT := 1
export PYTHONPATH := $(PWD)/sim/core/$(CORE_ARCH)/unit:$(PWD)/sim/core/$(CORE_ARCH)/integration:$(PWD)/sim/core/$(CORE_ARCH)/e2e:$(PWD)/sim/core/$(CORE_ARCH)/include:$(PWD)/sim/perips/unit:$(PWD)/sim/perips/integration:$(PWD)/sim/soc/unit:$(PWD)/sim/soc/integration:$(PWD)/sim/soc:$(PWD)/sim/soc/e2e:$(shell echo $$PYTHONPATH)

# =========================================================
# 🛠️ CONFIGURAÇÕES DE DIRETÓRIOS E FONTES
# =========================================================
PERIPS_DIR := $(PWD)/rtl/perips
NPU_DIR    := $(PERIPS_DIR)/npu

# Coleta arquivos da NPU ignorando a pasta de testes
NPU_SOURCES := $(shell find $(NPU_DIR) -name "*.vhd" ! -path "*/fpga_tester/*")

# Monta o RTL_SOURCES principal
RTL_SOURCES := $(wildcard $(PWD)/rtl/core/$(PKG_ARCH)/core/*.vhd) \
               $(wildcard $(PERIPS_DIR)/*/*.vhd) \
               $(wildcard $(PWD)/rtl/soc/*.vhd) \
               $(NPU_SOURCES)

# =========================================================
# ⚙️ CONFIGURAÇÕES DE FPGA E SOFTWARE
# =========================================================
CC           = riscv64-unknown-elf-gcc
OBJCOPY      = riscv64-unknown-elf-objcopy
VIVADO_BIN  ?= vivado
PYTHON_BIN  ?= python3
COM         ?= /dev/ttyUSB0

# Placa alvo: nexys4 | nexys_a7
BOARD       ?= nexys_a7
FPGA_BOARDS := nexys4 nexys_a7

# Perfil de síntese (soc_config.yml, "profiles"): tudo | minimo | nexys_a7 | nexys4. Gera o pacote VHDL e o
# soc_config.h do perfil em build/perfil/<perfil>/, que passam na frente dos padrões; o perfil pode fixar a placa.
PERFIL      ?=
ifneq ($(PERFIL),)
PERFIL_DIR   := $(CURDIR)/build/perfil/$(PERFIL)
PERFIL_BOARD := $(shell $(PYTHON_BIN) scripts/gen_soc_config.py --perfil $(PERFIL) >/dev/null && \
                        $(PYTHON_BIN) scripts/gen_soc_config.py --perfil $(PERFIL) --placa)
ifeq ($(wildcard $(PERFIL_DIR)/soc_config.h),)
$(error Perfil inválido: PERFIL=$(PERFIL) (veja "profiles" no soc_config.yml))
endif
ifneq ($(PERFIL_BOARD),)
override BOARD := $(PERFIL_BOARD)
endif
export SOC_PERFIL := $(PERFIL)
endif

FPGA_SW_DIR     := $(PWD)/sw
# Cabeçalhos do BSP; com PERFIL, o soc_config.h do perfil vem antes do padrão
BSP_INC         := $(if $(PERFIL),-I$(PERFIL_DIR)) -I$(FPGA_SW_DIR)/platform/bsp

# Diretórios com programas da FPGA (cada .c é um programa). Os de rtos/ são ligados ao FreeRTOS.
FPGA_APP_DIRS   := $(addprefix $(FPGA_SW_DIR)/,apps tests server rtos)

# FreeRTOS (submódulo em sw/third_party/FreeRTOS-Kernel): kernel, port RISC-V oficial com o CLINT do
# SoC (mtime/mtimecmp), heap_4 e a integração com a PLIC em sw/platform/freertos/
FREERTOS_DIR    := $(FPGA_SW_DIR)/third_party/FreeRTOS-Kernel
FREERTOS_PORT   := $(FREERTOS_DIR)/portable/GCC/RISC-V
FREERTOS_INC    := -I$(FPGA_SW_DIR)/platform/freertos -I$(FREERTOS_DIR)/include -I$(FREERTOS_PORT) \
                   -I$(FREERTOS_PORT)/chip_specific_extensions/RISCV_MTIME_CLINT_no_extensions
FREERTOS_SRCS   := $(addprefix $(FREERTOS_DIR)/,tasks.c queue.c list.c timers.c event_groups.c stream_buffer.c \
                   portable/MemMang/heap_4.c) $(FREERTOS_PORT)/port.c $(FREERTOS_PORT)/portASM.S \
                   $(wildcard $(FPGA_SW_DIR)/platform/freertos/*.c)
# Armazenamento no cartão (sw/platform/fs/): FatFs e LittleFS (sw/third_party/), o chave-valor e o relógio.
# Entra num programa que inclui fs.h, fs_exemplo.h, kv.h, relogio.h, ff.h ou lfs.h. O LittleFS sem malloc e com o lock da
# HAL; a libc (picolibc) e a libgcc só completam o que as bibliotecas usam (strlen, __clzsi2, divisão de 64 bits).
FS_INC          := -I$(FPGA_SW_DIR)/platform/fs -I$(FPGA_SW_DIR)/third_party/fatfs -I$(FPGA_SW_DIR)/third_party/littlefs
FS_DEFS         := -DLFS_NO_MALLOC -DLFS_NO_DEBUG -DLFS_NO_WARN -DLFS_NO_ERROR -DLFS_NO_ASSERT -DLFS_THREADSAFE
FS_SRCS         := $(addprefix $(FPGA_SW_DIR)/third_party/,fatfs/ff.c fatfs/ffunicode.c littlefs/lfs.c \
                   littlefs/lfs_util.c) $(wildcard $(FPGA_SW_DIR)/platform/fs/*.c)
FS_INCLUDES_RE  := '^\s*\#\s*include\s*"(fs|fs_exemplo|kv|relogio|ff|lfs)\.h"'
BUILD_FPGA      := $(PWD)/build/fpga
BUILD_FPGA_BIN  := $(BUILD_FPGA)/bin
BUILD_FPGA_BOOT := $(BUILD_FPGA)/boot
BUILD_FPGA_LOGS := $(BUILD_FPGA)/$(BOARD)$(if $(PERFIL),-$(PERFIL))/logs
FPGA_SCRIPTS    := $(PWD)/fpga/scripts

# Auto-detecta se o compilador atual suporta/exige a extensão _zicsr
ZICSR_EXT   := $(shell $(CC) -march=rv32i_zicsr -mabi=ilp32 -E - < /dev/null > /dev/null 2>&1 && echo "_zicsr" || echo "")

# Conjunto de instruções do software da FPGA. O núcleo multiciclo implementa a extensão M, então o padrão
# é rv32im (mul/div em hardware). ISA=rv32i gera código só com RV32I (multiplicação por software, __mulsi3),
# como nas medições do artigo do TCC: ex. make upload SW=bench_server ISA=rv32i
ISA         ?= rv32im

BASE_CFLAGS := -march=$(ISA)$(ZICSR_EXT) -mabi=ilp32 -nostdlib -nostartfiles -g --specs=picolibc.specs

# Otimização do bootloader: tamanho (a ROM tem 8 KB) e sem as funções do BSP que ele não usa
BOOT_OPT    := -Os -fno-tree-loop-distribute-patterns -ffunction-sections -fdata-sections -Wl,--gc-sections

# Otimização dos apps da FPGA
APP_OPT     ?= -O2 -fno-tree-loop-distribute-patterns  # sem libc: impede o GCC de gerar chamadas a memset/memcpy
# Onde fica o programa:
#   auto (padrão): tudo na RAM se couber; senão, dividido entre a RAM e a DDR2, com um aviso
#   ram:  link.ld, tudo na RAM (roda nas duas placas); um programa grande demais dá erro
#   ddr2: link_ddr2.ld, dividido entre a RAM e a DDR2 (só na Nexys A7)
# Uma seção por função e por variável: é por elas que o link_ddr2.ld separa o núcleo do FreeRTOS e os dados
# pequenos (-msmall-data-limit) do resto.
MEM         ?= auto
APP_MEM     := -ffunction-sections -fdata-sections -msmall-data-limit=64
APP_LD      := $(if $(filter ddr2,$(MEM)),link_ddr2.ld,link.ld)
APP_DEFS    ?=                                         # definições extras do programa (ex.: -DDDR2_SIM)

VIVADO_TCLARGS := -tclargs $(BOARD)


# =========================================================
# 🆘 MENU DE AJUDA ("make" ou "make help")
# =========================================================
.DEFAULT_GOAL := help

help:
	@echo " "
	@echo "      ██████╗ ██╗███████╗ ██████╗ ██╗   ██╗     "
	@echo "      ██╔══██╗██║██╔════╝██╔════╝ ██║   ██║     "
	@echo "      ██████╔╝██║███████╗██║█████╗██║   ██║     "
	@echo "      ██╔══██╗██║╚════██║██║╚════╝╚██╗ ██╔╝     "
	@echo "      ██║  ██║██║███████║╚██████╗  ╚████╔╝      "
	@echo "      ╚═╝  ╚═╝╚═╝╚══════╝ ╚═════╝   ╚═══╝       "
	@echo " "
	@echo "======================================================================"
	@echo "                 RISC-V Project Build System                          "
	@echo "======================================================================"
	@echo " "
	@echo " 🧪 SIMULAÇÃO E TESTES (Cocotb)"
	@echo " ────────────────────────────────────────────────────────────────────"
	@echo "   make test-unit-<nome>      Executa teste unitário"
	@echo "   make test-int-<nome>       Executa teste de integração"
	@echo "   make test-e2e-<nome>       Executa teste end-to-end (ex: soc_top)"
	@echo "   make test-rtos-all         FreeRTOS no SoC simulado: rtos_teste e rtos_hal (~30 min, só local)"
	@echo "   make test-compliance       Roda a suíte oficial do RISC-V"
	@echo "   make list-tests            Lista todos os testes em Python disponíveis"
	@echo " "
	@echo " 🔌 FPGA E SOFTWARE"
	@echo " ────────────────────────────────────────────────────────────────────"
	@echo "   make fpga-build            Sintetiza e gera o Bitstream/MCS (build.tcl)"
	@echo "   make fpga-prog             Programa a placa via JTAG (program.tcl)"
	@echo "   make fpga-flash            Grava o SoC na memória Flash (flash.tcl)"
	@echo "                              Placa: BOARD=nexys_a7 (padrão) | BOARD=nexys4"
	@echo "   make upload SW=<app>       Compila o C e envia via UART (ex: COM=/dev/ttyUSB0)"
	@echo "   make upload SW=<app> SAVE=1  Envia e grava também no cartão microSD (boot sem PC)"
	@echo "   make sd-erase              Apaga o programa do cartão microSD (volta a esperar a UART)"
	@echo "   make boot2-sd              Grava o estágio 2 do boot no cartão (carrega /boot/app.img da FAT)"
	@echo "   make list-apps             Lista todos os apps em C/Assembly disponíveis"
	@echo "   make sw-all                Compila o bootloader e todos os programas da FPGA (verificação)"
	@echo "   make pio-pacote            Gera o pacote framework-azedinha do PlatformIO (build/pio/)"
	@echo "   make soc-config            Regenera os arquivos derivados de soc_config.yml"
	@echo "   make soc-config-check      Confere se os arquivos gerados estão em dia (CI)"
	@echo " "
	@echo " 📚 DOCUMENTAÇÃO (mike: versões no site)"
	@echo " ────────────────────────────────────────────────────────────────────"
	@echo "   make docs-serve            Serve a documentação em http://127.0.0.1:8000"
	@echo "   make docs-deploy-dev       Publica a main como a versão 'dev' do site"
	@echo "   make docs-release VERSION=1.6   Publica uma release e move 'latest' para ela"
	@echo " "
	@echo " 🧹 UTILITÁRIOS"
	@echo " ────────────────────────────────────────────────────────────────────"
	@echo "   make clean                 Apaga a pasta build/ e arquivos temporários"
	@echo " "

.PHONY: pio-pacote clean list-tests fpga upload sd-erase boot2 boot2-sd boot-fpga sw-fpga check-board fpga-build fpga-prog fpga-flash sw-all soc-config soc-config-check docs-serve docs-deploy-dev docs-release test-rtos test-rtos-all test-sw-soc

# ---------------------------------------------------------
# 📋 Regra 0: LISTAR TESTES ("make list-tests")
# ---------------------------------------------------------
list-tests:
	@echo " "
	@echo "🔎 Testes disponíveis para CORE_ARCH=$(CORE_ARCH):"
	@echo "────────────────────────────────────────────────"
	@find $(PWD)/sim -name "test_*.py" | grep "$(CORE_ARCH)\|perips\|soc" | awk -F/ '{print $$NF}' | sed 's/\.py$$//' | sort | uniq | sed 's/^/  • /' || echo "  (Nenhum encontrado)"
	@echo " "

# ---------------------------------------------------------
# 📦 Regra 1: LISTAR APPs ("make list-apps")
# ---------------------------------------------------------
list-apps:
	@echo " "
	@echo "📦 APLICAÇÕES DISPONÍVEIS:"
	@echo "────────────────────────────────────────────────"
	@echo "🔌 FPGA (Apps, Tests e Servers):"
	@find $(FPGA_APP_DIRS) -type f \( -name "*.c" -o -name "*.s" \) 2>/dev/null | awk -F/ '{print $$NF}' | sed -E 's/\.(c|s)$$//' | sort | uniq | sed 's/^/  • /' || echo "  (Vazio)"
	@echo " "
	@echo "🧪 Simulação (E2E Apps):"
	@find $(PWD)/sim/core/$(PKG_ARCH)/e2e/sw/apps -type f \( -name "*.c" -o -name "*.s" \) 2>/dev/null | awk -F/ '{print $$NF}' | sed -E 's/\.(c|s)$$//' | sort | uniq | sed 's/^/  • /' || echo "  (Vazio)"
	@echo " "

# ---------------------------------------------------------
# 🎯 Regra 2: TESTES UNITÁRIOS ("make test-unit-<nome>")
# ---------------------------------------------------------
test-unit-%:
	@echo "================================================="
	@echo "🧪 Executando Teste Unitário: $* [$(CORE_ARCH)]"
	@echo "================================================="
	@mkdir -p build/$(CORE_ARCH)/$*
	@sim_args="--vcd=$(PWD)/build/$(CORE_ARCH)/$*/wave.vcd --ieee-asserts=disable"; \
    if [ "$*" = "boot_rom" ]; then \
        echo "[COMPILER] Detectado teste da Boot ROM! Compilando bootloader real..."; \
        $(MAKE) -C sim/soc/sw all || exit 1; \
        sim_args="$$sim_args -gINIT_FILE=$(PWD)/sim/soc/sw/build/bootloader.hex"; \
        echo "[SUCCESS] Bootloader compilado com sucesso!"; \
    fi; \
	wrapper_top=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_top); \
	wrapper_src=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_src); \
	if [ -n "$$wrapper_src" ]; then src_path="$(PWD)/$$wrapper_src"; else src_path=""; fi; \
	top_lvl=$${wrapper_top:-$*}; \
	target_src=$$(find $(PWD)/rtl/core/$(PKG_ARCH) $(PERIPS_DIR) $(PWD)/rtl/soc -type f -name "$*.vhd" ! -path "*/fpga_tester/*" | head -n 1); \
	if [ -z "$$target_src" ]; then echo "❌ Erro: Arquivo $*.vhd não encontrado em rtl/!"; exit 1; fi; \
	target_dir=$$(dirname "$$target_src"); \
	target_deps=$$(find "$$target_dir" -type f -name "*.vhd" | grep -v "$$target_src" | tr '\n' ' '); \
	HEX_PATH_FOR_TEST="$(PWD)/sim/soc/sw/build/bootloader.hex" \
    $(MAKE) -s --no-print-directory -f $(shell cocotb-config --makefiles)/Makefile.sim \
		SIM=ghdl \
		TOPLEVEL_LANG=vhdl \
		EXTRA_ARGS="--std=08 -frelaxed" \
		VHDL_SOURCES="$(PKG) $$target_deps $$target_src $$src_path" \
		TOPLEVEL=$$top_lvl \
		COCOTB_TEST_MODULES=test_$* \
		COCOTB_RESULTS_FILE=$(PWD)/build/$(CORE_ARCH)/$*/results.xml \
		SIM_BUILD=$(PWD)/build/$(CORE_ARCH)/$* \
		SIM_ARGS="$$sim_args"

# ---------------------------------------------------------
# 🌍 Regra 3: TESTES DE INTEGRAÇÃO ("make test-int-<nome>")
# ---------------------------------------------------------
test-int-%:
	@echo "================================================="
	@echo "🌍 Executando Teste de Integração: $* [$(CORE_ARCH)]"
	@echo "================================================="
	@mkdir -p build/$(CORE_ARCH)/$*
	@wrapper_top=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_top); \
	wrapper_src=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_src); \
	if [ -n "$$wrapper_src" ]; then src_path="$(PWD)/$$wrapper_src"; else src_path=""; fi; \
	top_lvl=$${wrapper_top:-$*}; \
	$(MAKE) -s --no-print-directory -f $(shell cocotb-config --makefiles)/Makefile.sim \
		SIM=ghdl \
		TOPLEVEL_LANG=vhdl \
		EXTRA_ARGS="--std=08" \
		VHDL_SOURCES="$(PKG) $(RTL_SOURCES) $$src_path" \
		TOPLEVEL=$$top_lvl \
		COCOTB_TEST_MODULES=test_$* \
		COCOTB_RESULTS_FILE=$(PWD)/build/$(CORE_ARCH)/$*/results.xml \
		SIM_BUILD=$(PWD)/build/$(CORE_ARCH)/$* \
		SIM_ARGS="--vcd=$(PWD)/build/$(CORE_ARCH)/$*/wave.vcd --ieee-asserts=disable"

# ---------------------------------------------------------
# 🚀 Regra 4: TESTES END-TO-END ("make test-e2e-<nome>")
# ---------------------------------------------------------
TARGET_BUILD_DIR ?= $(PWD)/build/$(CORE_ARCH)/$*

test-e2e-%:
	@echo "================================================="
	@echo "🚀 Executando Teste End-to-End: $* [$(CORE_ARCH)]"
	@echo "================================================="
	@mkdir -p $(TARGET_BUILD_DIR)
	@if [ "$(SKIP_C_BUILD)" != "1" ]; then $(MAKE) -C sim/core/$(PKG_ARCH)/e2e/sw/apps APP=$(APP) > /dev/null; fi 
	@sim_args="--vcd=$(TARGET_BUILD_DIR)/wave.vcd --ieee-asserts=disable"; \
	if [ "$*" = "soc_top" ]; then \
		echo "[COMPILER] Compilando Bootloader do SoC..."; \
		$(MAKE) -C sim/soc/sw all || exit 1; \
		sim_args="--vcd=$(TARGET_BUILD_DIR)/wave.vcd --ieee-asserts=disable -gINIT_FILE=$(PWD)/sim/soc/sw/build/bootloader.hex"; \
	fi; \
	if [ "$(CORE_ARCH)" = "single_cycle" ] && [ "$*" = "processor_top" ]; then \
		sim_args="$$sim_args -gBOOT_ADDR_INT=$(SIM_BOOT_ADDR)"; \
	fi; \
	wrapper_top=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_top); \
	wrapper_src=$$(python3 scripts/query_yaml.py $(CORE_ARCH) $* wrapper_src); \
	if [ -n "$$wrapper_src" ]; then src_path="$(PWD)/$$wrapper_src"; else src_path=""; fi; \
	top_lvl=$${wrapper_top:-$*}; \
	SIM_BOOT_ADDR="$(SIM_BOOT_ADDR)" \
	PROGRAM_PATH="$(PROGRAM_PATH)" \
	$(MAKE) -s --no-print-directory -f $(shell cocotb-config --makefiles)/Makefile.sim \
		SIM=ghdl \
		TOPLEVEL_LANG=vhdl \
		EXTRA_ARGS="--std=08 -frelaxed" \
		VHDL_SOURCES="$(PKG) $(RTL_SOURCES) $$src_path" \
		TOPLEVEL=$$top_lvl \
		COCOTB_TEST_MODULES=test_$* \
		COCOTB_RESULTS_FILE=$(TARGET_BUILD_DIR)/results.xml \
		SIM_BUILD=$(TARGET_BUILD_DIR) \
		SIM_ARGS="$$sim_args"

# ---------------------------------------------------------
# 🕒 FreeRTOS na simulação do SoC ("make test-rtos")
# ---------------------------------------------------------
# Roda o soc_top completo com o bootloader real; o testbench envia o sw/rtos/rtos_teste.c pela UART
# (acelerada para 16 ciclos por bit; com 8, o laço de recepção do bootloader, que lê a UART pela ponte APB,
# fica mais lento que a chegada dos bytes e a fila transborda) e espera "RTOS PASS". O tick vai a 10 kHz (10 mil ciclos) para o
# teste caber em poucos milhões de ciclos, e o programa é compilado com -Os (menos bytes para enviar pela
# UART). Usa o núcleo de CORE_ARCH: multiciclo por padrão, ou o pipeline com CORE_ARCH=pipeline.
#
# Não roda na CI: cada programa leva ~15 min aqui e mais de 30 min nos runners do GitHub. Rode
# "make test-rtos-all" antes de abrir um PR que mexa no núcleo, no SoC, na HAL ou em sw/rtos/.
RTOS_SIM_TICK_HZ ?= 10000
RTOS_SIM_BIT_NS  ?= 160
RTOS_SIM_DIR     := $(PWD)/build/$(PKG_ARCH)/freertos
RTOS_APP         ?= rtos_teste

test-rtos: boot-fpga
	@mkdir -p $(RTOS_SIM_DIR)
	@$(MAKE) --no-print-directory sw-fpga SW=$(RTOS_APP) BUILD_FPGA_BIN=$(RTOS_SIM_DIR) \
		APP_OPT="-Os -fno-tree-loop-distribute-patterns -DconfigTICK_RATE_HZ=$(RTOS_SIM_TICK_HZ) -DRTOS_SIM"
	@echo "================================================="
	@echo "🕒 FreeRTOS no SoC: $(RTOS_APP) (simulação, tick de $(RTOS_SIM_TICK_HZ) Hz)"
	@echo "================================================="
	@RTOS_BIN=$(RTOS_SIM_DIR)/$(RTOS_APP).bin UART_BIT_NS=$(RTOS_SIM_BIT_NS) DDR2_AXIRAM=$(DDR2) \
	$(MAKE) -s --no-print-directory -f $(shell cocotb-config --makefiles)/Makefile.sim \
		SIM=ghdl \
		TOPLEVEL_LANG=vhdl \
		EXTRA_ARGS="--std=08 -frelaxed" \
		VHDL_SOURCES="$(PKG) $(RTL_SOURCES)" \
		TOPLEVEL=soc_top \
		COCOTB_TEST_MODULES=test_freertos \
		COCOTB_RESULTS_FILE=$(RTOS_SIM_DIR)/results.xml \
		SIM_BUILD=$(RTOS_SIM_DIR) \
		SIM_ARGS="--ieee-asserts=disable -gINIT_FILE=$(BUILD_FPGA_BOOT)/bootloader.hex -gBAUD_RATE=$$((1000000000 / $(RTOS_SIM_BIT_NS))) $(if $(filter 1,$(DDR2)),-gG_DDR2=true)"


# Um programa autoverificável de sw/ (sem FreeRTOS) no SoC simulado, pelo mesmo testbench: bootloader, upload
# pela UART e "TESTE PASS"/"TESTE FAIL" na saída. Ex.: make test-sw-soc SW=npu_desc_test
# Com DDR2=1, o SoC tem a DDR2 (G_DDR2), simulada pelo AxiRam. Ex.: make test-sw-soc SW=ddr2_test DDR2=1 APP_DEFS=-DDDR2_SIM
# Com MEM=ddr2, o programa é dividido entre a RAM e a DDR2 (precisa de DDR2=1); vale também no test-rtos.
DDR2 ?= 0
SW_SOC_DIR := $(PWD)/build/$(PKG_ARCH)/sw_soc

test-sw-soc: boot-fpga
	@if [ -z "$(SW)" ]; then echo "❌ Defina SW=<programa> (ex: make test-sw-soc SW=npu_desc_test)"; exit 1; fi
	@mkdir -p $(SW_SOC_DIR)
	@$(MAKE) --no-print-directory sw-fpga SW=$(SW) BUILD_FPGA_BIN=$(SW_SOC_DIR)
	@RTOS_BIN=$(SW_SOC_DIR)/$(SW).bin UART_BIT_NS=$(RTOS_SIM_BIT_NS) MARCA=TESTE DDR2_AXIRAM=$(DDR2) \
	$(MAKE) -s --no-print-directory -f $(shell cocotb-config --makefiles)/Makefile.sim \
		SIM=ghdl \
		TOPLEVEL_LANG=vhdl \
		EXTRA_ARGS="--std=08 -frelaxed" \
		VHDL_SOURCES="$(PKG) $(RTL_SOURCES)" \
		TOPLEVEL=soc_top \
		COCOTB_TEST_MODULES=test_freertos \
		COCOTB_RESULTS_FILE=$(SW_SOC_DIR)/results.xml \
		SIM_BUILD=$(SW_SOC_DIR) \
		SIM_ARGS="--ieee-asserts=disable -gINIT_FILE=$(BUILD_FPGA_BOOT)/bootloader.hex -gBAUD_RATE=$$((1000000000 / $(RTOS_SIM_BIT_NS))) $(if $(filter 1,$(DDR2)),-gG_DDR2=true)"

# Os dois programas autoverificáveis do FreeRTOS, em sequência (o mesmo SIM_BUILD é reaproveitado)
test-rtos-all:
	@$(MAKE) --no-print-directory test-rtos RTOS_APP=rtos_teste
	@$(MAKE) --no-print-directory test-rtos RTOS_APP=rtos_hal

# ---------------------------------------------------------
# 🔌 Regra 5: FPGA (Síntese, Implementação e Upload)
# ---------------------------------------------------------
boot-fpga:
	@mkdir -p $(BUILD_FPGA_BOOT)
	@echo ">>> 🔨 [BOOT-FPGA] Compilando bootloader..."
	@$(CC) $(BASE_CFLAGS) $(BOOT_OPT) $(BSP_INC) -T $(FPGA_SW_DIR)/platform/linker/boot.ld \
		-o $(BUILD_FPGA_BOOT)/bootloader.elf $(FPGA_SW_DIR)/platform/startup/start.s \
		$(FPGA_SW_DIR)/platform/bootloader/boot.c $$(find $(FPGA_SW_DIR)/platform/bsp -name "*.c")
	@$(OBJCOPY) -O binary $(BUILD_FPGA_BOOT)/bootloader.elf $(BUILD_FPGA_BOOT)/bootloader.bin
	@od -An -t x4 -v -w4 $(BUILD_FPGA_BOOT)/bootloader.bin > $(BUILD_FPGA_BOOT)/bootloader.hex
	@echo ">>> ✅ Hex gerado: $(BUILD_FPGA_BOOT)/bootloader.hex"

sw-fpga:
	@if [ -z "$(SW)" ]; then echo "❌ Defina SW=... (ex: make sw-fpga SW=hello)"; exit 1; fi
	@echo ">>> 🏗️  Compilando $(SW) para FPGA..."
	@src_file=$$(find $(FPGA_APP_DIRS) -name "$(SW).c" -o -name "$(SW).s" 2>/dev/null | head -n 1); \
	if [ -z "$$src_file" ]; then echo "❌ Erro: $(SW) não encontrado"; exit 1; fi; \
	rtos=""; \
	case "$$src_file" in $(FPGA_SW_DIR)/rtos/*) \
		if [ ! -f $(FREERTOS_DIR)/tasks.c ]; then \
			echo "❌ FreeRTOS ausente: rode 'git submodule update --init sw/third_party/FreeRTOS-Kernel'"; exit 1; fi; \
		rtos="-DHAL_OS_FREERTOS $(FREERTOS_INC) $(FREERTOS_SRCS)";; \
	esac; \
	fs=""; fslibs=""; \
	if grep -qE $(FS_INCLUDES_RE) $$src_file; then fs="$(FS_INC) $(FS_DEFS) $(FS_SRCS)"; fslibs="-lc -lgcc"; fi; \
	mkdir -p $(BUILD_FPGA_BIN); \
	liga() { $(CC) $(BASE_CFLAGS) $(APP_OPT) $(APP_MEM) $(APP_DEFS) $(BSP_INC) \
		-T $(FPGA_SW_DIR)/platform/linker/$$1 -o $(BUILD_FPGA_BIN)/$(SW).elf $(FPGA_SW_DIR)/platform/startup/start.s \
		$$(find $(FPGA_SW_DIR)/platform/bsp -name "*.c") $$rtos $$fs $$src_file $$fslibs; }; \
	if [ "$(MEM)" = "auto" ]; then \
		log=$$(liga link.ld 2>&1); st=$$?; \
		if [ $$st -ne 0 ] && echo "$$log" | grep -q "region .ram' overflowed\|will not fit in region .ram'"; then \
			echo ">>> ⚠️  $(SW) não cabe na RAM: dividido entre a RAM e a DDR2 (só roda na Nexys A7; MEM=ram força a RAM)"; \
			liga link_ddr2.ld || exit 1; \
		else \
			[ -n "$$log" ] && echo "$$log"; [ $$st -eq 0 ] || exit 1; \
		fi; \
	else \
		liga $(APP_LD) || exit 1; \
	fi; \
	$(PYTHON_BIN) tools/mkimage.py $(BUILD_FPGA_BIN)/$(SW).elf $(BUILD_FPGA_BIN)/$(SW).bin > /dev/null || exit 1; \
	$(PYTHON_BIN) tools/mkimage.py --segmentada $(BUILD_FPGA_BIN)/$(SW).elf $(BUILD_FPGA_BIN)/$(SW).img > /dev/null || exit 1; \
	$(OBJCOPY) -O verilog $(BUILD_FPGA_BIN)/$(SW).elf $(BUILD_FPGA_BIN)/$(SW).hex
	@echo ">>> ✅ Binário pronto: $(BUILD_FPGA_BIN)/$(SW).bin"

# Pacote framework-azedinha do PlatformIO (HAL, startup, linker, FreeRTOS e upload.py), anexado a cada release
# e usado pela plataforma PlatformIO-Azedinha. Ver docs/software/platformio.md.
pio-pacote:
	@$(PYTHON_BIN) scripts/empacota_pio.py $(if $(VERSAO),--versao $(VERSAO))

# Documentação versionada (mike): cada versão fica em /<versão>/ no gh-pages, com um seletor no site.
# "dev" acompanha a main; cada release ganha a sua versão, e o apelido "latest" (padrão do site) aponta
# para a mais recente. Não use "mkdocs gh-deploy": ele substitui o gh-pages inteiro e apaga as versões.
MIKE ?= mike

docs-serve:
	@mkdocs serve

docs-deploy-dev:
	@$(MIKE) deploy --push --title "dev (main)" dev

docs-release:
	@if [ -z "$(VERSION)" ]; then echo "❌ Defina VERSION=<maior.menor> (ex: make docs-release VERSION=1.6)"; exit 1; fi
	@$(MIKE) deploy --push --update-aliases --title "v$(VERSION)" $(VERSION) latest

# Configuração do SoC: soc_config.yml é a fonte única do mapa de memória, das IRQs e dos periféricos
# presentes. Gera rtl/soc/soc_map_pkg.vhd, sw/platform/bsp/soc_config.h, sim/soc/soc_map.py e a
# tabela de docs/soc/memoria-dma.md.
soc-config:
	@$(PYTHON_BIN) scripts/gen_soc_config.py

soc-config-check:
	@$(PYTHON_BIN) scripts/gen_soc_config.py --check

# Compila o bootloader, o estágio 2 do boot e todos os programas de sw (apps, testes e servidores).
# Usado pela CI para detectar quebras na HAL/BSP; falha no primeiro programa que não compilar.
sw-all: boot-fpga boot2
	@progs=$$(find $(FPGA_APP_DIRS) -type f \( -name "*.c" -o -name "*.s" \) \
		| awk -F/ '{print $$NF}' | sed -E 's/\.(c|s)$$//' | sort -u); \
	for p in $$progs; do $(MAKE) --no-print-directory sw-fpga SW=$$p || exit 1; done; \
	echo ">>> ✅ Todos os programas compilaram: $$(echo $$progs | wc -w)"

check-board:
	@if [ -z "$(filter $(BOARD),$(FPGA_BOARDS))" ] || [ "$(words $(BOARD))" != "1" ]; then \
		echo "❌ Placa inválida: BOARD=$(BOARD). Opções: $(FPGA_BOARDS)"; exit 1; fi

fpga-build: check-board boot-fpga
	@echo ">>> ⚡ Sintetizando o projeto e gerando Bitstream/MCS [$(BOARD)$(if $(PERFIL), perfil $(PERFIL))]..."
	@mkdir -p $(BUILD_FPGA_LOGS)
	@SOC_CORE=$(SOC_CORE) $(VIVADO_BIN) -mode batch -notrace -source $(FPGA_SCRIPTS)/build.tcl -log $(BUILD_FPGA_LOGS)/build.log -journal $(BUILD_FPGA_LOGS)/build.jou $(VIVADO_TCLARGS)
	@rm -rf .Xil usage_statistics* vivado*.backup* vivado*.str
	@echo ">>> ✅ Síntese e geração de arquivos concluídas com sucesso."

fpga-prog: check-board
	@echo ">>> 🔌 Programando a FPGA via JTAG [$(BOARD)]..."
	@mkdir -p $(BUILD_FPGA_LOGS)
	@$(VIVADO_BIN) -mode batch -notrace -source $(FPGA_SCRIPTS)/program.tcl -log $(BUILD_FPGA_LOGS)/prog.log -journal $(BUILD_FPGA_LOGS)/prog.jou $(VIVADO_TCLARGS)
	@rm -rf .Xil usage_statistics* vivado*.backup* vivado*.str
	@echo ">>> ✅ FPGA programada com sucesso."

fpga-flash: check-board
	@echo ">>> 💾 Gravando o SoC na memória Flash [$(BOARD)]..."
	@mkdir -p $(BUILD_FPGA_LOGS)
	@$(VIVADO_BIN) -mode batch -notrace -source $(FPGA_SCRIPTS)/flash.tcl -log $(BUILD_FPGA_LOGS)/flash.log -journal $(BUILD_FPGA_LOGS)/flash.jou $(VIVADO_TCLARGS)
	@rm -rf .Xil usage_statistics* vivado*.backup* vivado*.str
	@echo ">>> ✅ Gravação na Flash concluída com sucesso."

upload: sw-fpga
	@echo ">>> 🚀 Enviando $(SW) para a FPGA via porta $(COM)..."
	@$(PYTHON_BIN) tools/upload.py -p $(COM) -f $(BUILD_FPGA_BIN)/$(SW).bin $(if $(filter 1,$(SAVE)),--save)

sd-erase:
	@$(PYTHON_BIN) tools/upload.py -p $(COM) --erase-sd

# Estágio 2 do boot (sw/platform/boot2/): roda no último 1 MB da DDR2, carrega /boot/app.img da FAT do cartão.
# make boot2 compila; make boot2-sd o grava nos blocos fixos do cartão, pelo estágio 1 (só na Nexys A7).
boot2:
	@mkdir -p $(BUILD_FPGA_BOOT)
	@echo ">>> 🔨 [BOOT2] Compilando o estágio 2 do boot..."
	@$(CC) $(BASE_CFLAGS) $(BOOT_OPT) $(APP_DEFS) $(FS_INC) $(FS_DEFS) $(BSP_INC) \
		-T $(FPGA_SW_DIR)/platform/linker/boot2.ld -o $(BUILD_FPGA_BOOT)/boot2.elf \
		$(FPGA_SW_DIR)/platform/startup/start.s $(FPGA_SW_DIR)/platform/boot2/boot2.c \
		$$(find $(FPGA_SW_DIR)/platform/bsp -name "*.c") $(FS_SRCS) -lc -lgcc
	@$(PYTHON_BIN) tools/mkimage.py $(BUILD_FPGA_BOOT)/boot2.elf $(BUILD_FPGA_BOOT)/boot2.bin
	@echo ">>> ✅ Estágio 2: $(BUILD_FPGA_BOOT)/boot2.bin"

boot2-sd: boot2
	@$(PYTHON_BIN) tools/upload.py -p $(COM) -f $(BUILD_FPGA_BOOT)/boot2.bin --save-boot --no-monitor

# ---------------------------------------------------------
# 🏆 SUÍTE DE COMPLIANCE OFICIAL RISC-V
# ---------------------------------------------------------
.PHONY: test-compliance test-compliance-clean

# Chama o orquestrador do compliance passando o paralelismo automaticamente
# A suíte é única (sim/compliance) e compartilhada pelos núcleos; EXT escolhe o conjunto (padrão: I)
test-compliance:
	@echo ">>> TESTING [$(CORE_ARCH)] RV32 COMPLIANCE ($(or $(EXT),I))"
	@$(MAKE) -C sim/compliance --no-print-directory CORE_ARCH=$(CORE_ARCH)

test-compliance-clean:
	@$(MAKE) -C sim/compliance clean

clean:
	@echo ">>> 🧹 Limpando..."
	@rm -rf build sim_build *.vcd *.cf results.xml .pytest_cache .Xil
	@find . -type d -name "__pycache__" -exec rm -rf {} +