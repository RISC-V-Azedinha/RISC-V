# =========================================================
# 🏆 RISC-V COMPLIANCE TEST SUITE (riscv-arch-test)
# =========================================================
# Suíte única, compartilhada por todos os núcleos. Os testes descrevem a
# especificação, não a microarquitetura: o núcleo é escolhido por CORE_ARCH.
#
# Uso (a partir da raiz):  make test-compliance CORE_ARCH=multi_cycle [EXT=I]
#
# Variáveis:
#   CORE_ARCH   núcleo simulado (single_cycle | multi_cycle | ...)
#   EXT         subconjunto de rv32i_m/ a executar (padrão: I)
#   TARGET_DIR  ambiente do alvo (linker e model_test.h); um núcleo que precise
#               de um ambiente próprio pode apontar para outro diretório
#   As referências (references/) vêm da riscv-arch-test (conjunto I) e do QEMU
#   (scripts/gera_referencias_qemu.py), validado contra as referências oficiais do I.
#   TEST_TIMEOUT tempo máximo de cada teste, em segundos (padrão: 300); um teste
#               que passa do limite falha e mostra o fim do seu log
# =========================================================

# Cores
GREEN  = \033[0;32m
RED    = \033[0;31m
YELLOW = \033[0;33m
NC     = \033[0m

CORE_ARCH  ?= multi_cycle
EXT        ?= I
TARGET_DIR ?= target
TEST_TIMEOUT ?= 300

RISCV_GCC     = riscv64-unknown-elf-gcc
RISCV_OBJCOPY = riscv64-unknown-elf-objcopy
RISCV_NM      = riscv64-unknown-elf-nm

# Arquitetura de compilação por conjunto (o I não pode usar instruções de extensões)
MARCH_I        = rv32i
MARCH_M        = rv32im
MARCH_Zifencei = rv32i_zifencei
MARCH          = $(or $(MARCH_$(EXT)),rv32i)

# -mno-relax: a macro LA do arch_test.h liga ".option rvc" em volta dos .align; com relaxamento, o binutils do
# GCC 14 (Ubuntu 26.04) preenche esses alinhamentos com c.nop de 2 bytes, que os núcleos sem a extensão C não
# executam (no multiciclo, illegal instruction com mtvec = 0 e a simulação não termina: issue #66)
SW_COMPLIANCE_FLAGS = -march=$(MARCH) -mabi=ilp32 -mno-relax -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles \
                      -Ienv -I$(TARGET_DIR) -T$(TARGET_DIR)/compliance.ld -DXLEN=32 -DTEST_CASE_1=1

SRC_DIR   = rv32i_m/$(EXT)/src
REF_DIR   = references
BUILD_DIR = build/$(CORE_ARCH)

COMPLIANCE_SRCS  := $(wildcard $(SRC_DIR)/*.S)
COMPLIANCE_TESTS := $(patsubst $(SRC_DIR)/%.S, %, $(COMPLIANCE_SRCS))

# Raiz do projeto (sim/compliance -> ../..)
ROOT_DIR = $(abspath ../..)

.PHONY: all prepare test-compliance-all clean

all: test-compliance-all

prepare:
	@mkdir -p $(BUILD_DIR)

# 1. Compila o Assembly para ELF e HEX
$(BUILD_DIR)/%.elf: $(SRC_DIR)/%.S | prepare
	@$(RISCV_GCC) $(SW_COMPLIANCE_FLAGS) $< -o $@
	@$(RISCV_OBJCOPY) -O verilog $@ $(BUILD_DIR)/$*.hex

# 2. Roda um teste específico e compara a assinatura com a referência
test-compliance-%: $(BUILD_DIR)/%.elf
	@printf "  %-40s" "TESTING $*..."
	@SIG_START=$$( $(RISCV_NM) $< | grep begin_signature | awk '{print $$1}' ); \
	SIG_END=$$( $(RISCV_NM) $< | grep end_signature | awk '{print $$1}' ); \
	timeout $(TEST_TIMEOUT) $(MAKE) -C $(ROOT_DIR) -s test-e2e-processor_top \
		CORE_ARCH=$(CORE_ARCH) \
		SKIP_C_BUILD=1 \
		PROGRAM_PATH=$(abspath $(BUILD_DIR)/$*.hex) \
		SIM_BOOT_ADDR=-2147483648 \
		TARGET_BUILD_DIR=$(ROOT_DIR)/build/$(CORE_ARCH)/comp_$* \
		SIG_START=$$SIG_START \
		SIG_END=$$SIG_END \
		SIG_OUT=$(abspath $(BUILD_DIR)/$*.signature) \
		> $(BUILD_DIR)/$*.run.log 2>&1; \
	rc=$$?; \
	if [ $$rc -ne 0 ]; then \
		if [ $$rc -eq 124 ]; then printf "[ $(RED)FAIL$(NC) ] (Timeout: mais de $(TEST_TIMEOUT) s)\n"; \
		else printf "[ $(RED)FAIL$(NC) ] (Simulation Error)\n"; fi; \
		echo "--- fim de $(BUILD_DIR)/$*.run.log ---"; tail -n 30 $(BUILD_DIR)/$*.run.log; \
		exit 1; \
	fi
	@diff -q $(BUILD_DIR)/$*.signature $(REF_DIR)/$*.reference_output > /dev/null \
		&& printf "[ $(GREEN)PASS$(NC) ]\n" \
		|| (printf "[ $(RED)FAIL$(NC) ] (Signature Mismatch)\n" && diff -y $(BUILD_DIR)/$*.signature $(REF_DIR)/$*.reference_output | head -n 20 && exit 1)

# 3. Orquestrador final
test-compliance-all: $(addprefix test-compliance-, $(COMPLIANCE_TESTS))
	@printf "\n"
	@printf "$(GREEN)========================================================$(NC)\n"
	@printf "$(GREEN)              RISC-V COMPLIANCE TEST SUITE              $(NC)\n"
	@printf "$(GREEN)========================================================$(NC)\n"
	@printf "  CORE                : $(YELLOW)$(CORE_ARCH)$(NC)\n"
	@printf "  TEST SET            : $(YELLOW)rv32i_m/$(EXT)$(NC)\n"
	@printf "  VERIFICATION STATUS : $(GREEN)100%% PASSED$(NC)\n"
	@printf "  TOTAL TESTS RUN     : $(YELLOW)$(words $(COMPLIANCE_TESTS)) / $(words $(COMPLIANCE_TESTS))$(NC)\n"
	@printf "$(GREEN)========================================================$(NC)\n\n"

clean:
	rm -rf build
