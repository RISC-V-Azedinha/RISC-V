# SoC RISC-V

![VHDL](https://img.shields.io/badge/VHDL-2008-1F5FA8?style=for-the-badge)
![RISC-V](https://img.shields.io/badge/ISA-RV32IM__Zicsr-283272?style=for-the-badge)
![C](https://img.shields.io/badge/C-00599C?style=for-the-badge&logo=c&logoColor=white)
![Python](https://img.shields.io/badge/Python-3776AB?style=for-the-badge&logo=python&logoColor=white)
![Cocotb](https://img.shields.io/badge/Testbench-Cocotb-E07B1A?style=for-the-badge)
![FPGA](https://img.shields.io/badge/Platform-FPGA-6A5ACD?style=for-the-badge)

O **SoC RISC-V** é um sistema-em-chip didático escrito em **VHDL-2008**: um núcleo `RV32IM_Zicsr` em *pipeline* de 5 estágios ligado por uma interconexão AXI4-Lite e APB a memórias, controladores de interrupção (CLINT e PLIC), DMA, periféricos e a uma [Unidade de Processamento Neural (NPU)](https://github.com/RISC-V-Azedinha/NPU) própria. A memória combina uma RAM interna de latência fixa com 128 MB de DDR2 atrás de uma *cache*, e o cartão microSD guarda o programa e os arquivos. O projeto nasceu como parte de um Trabalho de Conclusão de Curso (TCC) e foi validado em FPGA, na Digilent Nexys A7-100T a 100 MHz.

![Diagrama de blocos do SoC](docs/assets/figuras/soc_v2.svg)

*O SoC na versão 3.1: a CPU e o DMA, a memória local (Boot ROM e RAM em 4 bancos), o controlador DDR2 com a cache de 8 KB, o crossbar AXI4-Lite com a NPU e a VGA, e os periféricos de controle no APB, em janelas de 4 KB.*

Para a microarquitetura do processador, a interconexão, a hierarquia de memória, os periféricos, o software e as aplicações, veja a [documentação](https://risc-v-azedinha.github.io/RISC-V/).

## Características

![Core](https://img.shields.io/badge/Core-Pipeline_5_stages-blue)
![Bus](https://img.shields.io/badge/Bus-Crossbar-success)
![Accelerator](https://img.shields.io/badge/Accelerator-NPU_4x4-orange)

- Núcleo RV32IM_Zicsr_Zifencei em *pipeline* de 5 estágios (CPI de 1,33 medido na placa), em modo de máquina, com multiplicação e divisão em hardware, exceções e interrupções; as versões multiciclo e monociclo continuam disponíveis para estudo;
- Interconexão em dois níveis: *crossbar* AXI4-Lite com rodízio, transações pendentes e *register slices* para a CPU, o DMA, a RAM, a DDR2, a NPU e a VGA, e barramento APB, atrás de uma ponte, para os periféricos de controle. A CPU acessa a ROM, a RAM e a DDR2 por caminhos diretos, e um acesso inválido vira exceção (*access fault*);
- Hierarquia de memória: Boot ROM de 8 KB, RAM de 256 KB em 4 bancos entrelaçados, com um árbitro por banco entre a CPU e o DMA, e, na Nexys A7, DDR2 de 128 MB com uma *cache* de 8 KB *write-back* dentro do controlador. Um programa que não cabe na RAM é dividido sozinho pelo *linker*: o que precisa de latência fixa fica na RAM, e o resto vai para a DDR2;
- DMA com FIFO, perto de uma palavra por ciclo;
- Periféricos: GPIO (LEDs, chaves, botões, *displays*, LEDs RGB e Pmods), duas UARTs, SPI (acelerômetro da placa e Pmod) com DMA, I²C (sensor de temperatura da placa e Pmod), temporizador com 4 saídas PWM (Pmod e saída de áudio), VGA 320×240 e cartão microSD;
- Armazenamento: FAT e LittleFS no cartão microSD, com chave-valor e relógio, e boot em dois estágios a partir de `/boot/app.img`, sem o computador;
- NPU sistólica 4×4 INT8: executa uma CNN para o MNIST em 1.293 ciclos (13 µs) por imagem;
- FreeRTOS: o *port* oficial para RISC-V roda sem modificações, com o *tick* no CLINT e as interrupções da PLIC;
- Controlador de depuração pela UART: pausa, passo a passo, *breakpoint* em hardware e leitura dos registradores;
- Verificação com Cocotb (testes unitários, de integração, *end-to-end* e a suíte oficial de conformidade, conjuntos RV32I e RV32M) e integração contínua no GitHub Actions.

## Começando rápido

Pré-requisitos: `ghdl`, Python 3 com `cocotb`, `riscv64-unknown-elf-gcc` e, para a FPGA, o Xilinx Vivado.

```bash
# Clonar com o submódulo da NPU
git clone --recursive https://github.com/RISC-V-Azedinha/RISC-V.git

# Simular
make test-unit-alu
make test-e2e-soc_top

# Sintetizar, programar a placa e enviar um programa
make fpga-build BOARD=nexys_a7
make fpga-prog  BOARD=nexys_a7
make upload SW=fibonacci COM=/dev/ttyUSB0
```

Sem argumentos, `make` lista todos os alvos disponíveis.

### Firmware com o PlatformIO

Para escrever firmware sem clonar este repositório, use a plataforma do PlatformIO: **[PlatformIO-Azedinha](https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha)**. Ela compila, envia e depura programas com a HAL e o FreeRTOS, no VS Code ou no terminal. Só é preciso gravar na placa o *bitstream* de uma [release](https://github.com/RISC-V-Azedinha/RISC-V/releases) e criar um `platformio.ini`:

```ini
[env:nexys_a7]
platform  = https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha.git
board     = azedinha_nexys_a7
framework = azedinha-freertos        ; ou azedinha-baremetal
monitor_speed = 921600
```

A instalação, o primeiro projeto e a HAL de cada periférico estão na [documentação da plataforma](https://risc-v-azedinha.github.io/PlatformIO-Azedinha/).

## Documentação

A documentação completa do projeto — processador, SoC, periféricos, software, aplicações e verificação — está em [`docs/`](docs/) e é servida com [MkDocs](https://www.mkdocs.org/) + [Material for MkDocs](https://squidfunk.github.io/mkdocs-material/). É acessível em: [Documentação](https://risc-v-azedinha.github.io/RISC-V/)

Para visualizar localmente:

```bash
pip install -r docs/requirements.txt
mkdocs serve
```

Depois abra `http://127.0.0.1:8000`.

## Estrutura do repositório

```text
RISC-V/
├── rtl/
│   ├── core/        # Núcleos pipeline e multiciclo (RV32IM) e monociclo (RV32I)
│   ├── soc/         # soc_top, interconexão AXI4-Lite/APB, Boot ROM, RAM em bancos, cache da DDR2, DMA, CLINT, PLIC e depuração
│   └── perips/      # GPIO, UART, SPI, I²C, temporizador, VGA, cartão SD e NPU (submódulo)
├── sim/             # Testes Cocotb e suíte de conformidade (sim/compliance)
├── sw/              # Software do SoC: bootloader e estágio 2, HAL, linker scripts, armazenamento, programas e FreeRTOS
├── fpga/            # Síntese no Vivado: constraints das placas, MIG da DDR2 e scripts TCL
├── tools/           # Ferramentas do computador: envio de programas, cartão SD, depurador, benchmarks
├── scripts/         # Geração de configuração e seleção de testes da CI
├── docs/            # Documentação (MkDocs)
├── soc_config.yml   # Configuração do SoC: mapa de memória, periféricos e IRQs
└── makefile         # Testes, compilação, síntese e upload
```

## Contribuindo

As convenções de código, a política dos núcleos, os testes e o passo a passo para adicionar um periférico estão em [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Licença

Distribuído sob a [licença MIT](LICENSE). A suíte de conformidade em `sim/compliance/` vem do [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test) e mantém a licença original dos seus arquivos (BSD-3-Clause); a NPU (`rtl/perips/npu`) é um repositório próprio, com licença definida nele.
