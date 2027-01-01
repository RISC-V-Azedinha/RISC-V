# SoC RISC-V

Este repositório contém um **sistema-em-chip (SoC) RISC-V didático**, escrito em **VHDL-2008** e validado em FPGA (Digilent Nexys A7-100T, Xilinx Artix-7, 100 MHz). O núcleo implementa a ISA `RV32IM_Zicsr` em uma microarquitetura *pipeline* de 5 estágios, ligada por uma interconexão *crossbar* a memórias, controladores de interrupção, DMA, periféricos de entrada e saída e a uma [Unidade de Processamento Neural (NPU)](perifericos/npu.md) própria. A [hierarquia de memória](soc/hierarquia.md) combina uma RAM interna de latência fixa com 128 MB de DDR2 externa atrás de uma *cache*, e o cartão microSD guarda o programa e os arquivos, como a *flash* de um microcontrolador.

<figure class="ax-figura" markdown>
  ![Diagrama de blocos do SoC](assets/figuras/soc_v2.svg){ width="100%" }
  <figcaption>Diagrama de blocos do SoC na versão 2.5 (<code>soc_top.vhd</code>): os gerenciadores (CPU e DMA), a memória local de latência fixa (Boot ROM e RAM em 4 bancos), o controlador DDR2 com a <em>cache</em> de 8 KB, o <em>crossbar</em> AXI4-Lite com a NPU e a VGA, e os periféricos de controle no APB.</figcaption>
</figure>

## Motivação

O ensino de Arquitetura de Computadores costuma se apoiar em processadores escalares clássicos, enquanto os sistemas atuais são heterogêneos e combinam núcleos de uso geral com aceleradores de domínio específico. Simuladores didáticos abstraem o hardware, e projetos sintetizáveis de código aberto raramente são pensados para o ensino; nenhum dos ecossistemas didáticos analisados explora a aceleração neural.

Este projeto propõe uma plataforma que expõe, em hardware real, as decisões de projeto de um SoC completo: do caminho de dados do processador ao barramento, à hierarquia entre gerenciadores e subordinados, às interrupções e à integração de um acelerador. Todos os blocos são escritos para serem lidos e modificados, com testes automatizados e uma documentação que acompanha o código.

## A ISA RISC-V

A **arquitetura do conjunto de instruções** (ISA) define a interface entre o software e o hardware. O RISC-V é uma ISA aberta, livre de *royalties* e modular: um conjunto base obrigatório de instruções inteiras (como o RV32I) pode ser estendido por extensões padronizadas, como multiplicação (M) e ponto flutuante (F), ou por extensões próprias. Como toda arquitetura RISC, segue o modelo ***load/store***: só as instruções de carga e armazenamento acessam a memória, e as operações lógicas e aritméticas ocorrem entre registradores.

!!! note "RV32IM_Zicsr"
    O `RV32I` é o conjunto base de instruções inteiras de 32 bits. A extensão `M` acrescenta multiplicação e divisão inteiras (`mul`, `mulh`, `div`, `rem` e variantes), e a extensão `Zicsr` acrescenta as instruções que leem e escrevem os registradores de controle e estado (CSRs), necessárias para tratar [exceções e interrupções](processador/interrupcoes.md).

A **microarquitetura** é a forma como a ISA é implementada em hardware, e cada escolha é um compromisso. O tempo de execução de um programa é

$$
T_{\text{execução}}=N_{\text{instruções}}\times \mathrm{CPI}\times T_{\text{ciclo}},
$$

em que $N_{\text{instruções}}$ depende do programa e da ISA, o CPI (ciclos por instrução) da microarquitetura e $T_{\text{ciclo}}$ do caminho crítico. Uma organização [monociclo](processador/monociclo.md) tem CPI igual a 1, mas o período do relógio precisa acomodar a instrução mais lenta; a organização [multiciclo](processador/multiciclo.md) divide cada instrução em estágios, reaproveita as unidades funcionais e permite um relógio mais rápido; e a [pipeline](processador/pipeline.md), usada no SoC, sobrepõe os estágios de instruções seguidas e chega perto de uma instrução por ciclo, com o relógio do multiciclo.

## Recursos

| Bloco | Descrição |
|---|---|
| Núcleo | RV32IM_Zicsr_Zifencei em pipeline de 5 estágios (CPI 1,33 medido na placa, no `cpi_bench`), modo de máquina, com multiplicação e divisão em hardware, exceções e interrupções (CLINT e PLIC); o multiciclo continua disponível |
| Interconexão | *Crossbar* com arbitragem por subordinado: gerenciadores que acessam subordinados diferentes são atendidos no mesmo ciclo |
| Memórias | Boot ROM de 8 KB (bootloader), RAM de 256 KB em 4 bancos e, na Nexys A7, DDR2 de 128 MB com *cache* de 8 KB; os programas grandes são divididos entre a RAM e a DDR2 pelo *linker* ([Hierarquia de memória](soc/hierarquia.md)) |
| DMA | Controlador de acesso direto à memória, gerenciador do barramento ao lado da CPU |
| Periféricos | GPIO (LEDs, chaves, botões, *displays* de 7 segmentos, LEDs RGB e Pmods), UART pelo USB e UART2 no Pmod JA, [SPI](perifericos/spi.md) (acelerômetro da placa e Pmod JB), [I²C](perifericos/i2c.md) (sensor de temperatura da placa e Pmod JC), [temporizador com 4 saídas PWM](perifericos/timer.md) (Pmod JD e saída de áudio), VGA 320×240 e cartão microSD |
| Armazenamento | Cartão microSD com FAT (troca de arquivos com o computador) e LittleFS (dados que sobrevivem a quedas de energia), e boot em dois estágios a partir de `/boot/app.img` ([Armazenamento](software/armazenamento.md)) |
| NPU | Arranjo sistólico 4×4 INT8 para inferência de redes neurais ([documentação própria](https://risc-v-azedinha.github.io/NPU/)) |
| Depuração | Controlador pela UART: pausa, passo a passo, *breakpoint* em hardware e leitura dos registradores |
| Sistema operacional | [FreeRTOS](software/freertos.md) com o *port* oficial para RISC-V: tarefas preemptivas, *tick* no CLINT e interrupções da PLIC |

### Mapa de memória

| Região | Endereço base | Tamanho |
|---|---|---|
| Boot ROM | `0x0000_0000` | 8 KB |
| UART | `0x1000_0000` | 4 KB |
| UART2 | `0x1000_1000` | 4 KB |
| GPIO | `0x1000_2000` | 4 KB |
| Cartão SD | `0x1000_3000` | 4 KB |
| DMA | `0x1000_4000` | 4 KB |
| CLINT | `0x1000_5000` | 4 KB |
| ID do SoC (`sysid`) | `0x1000_6000` | 4 KB |
| SPI | `0x1000_7000` | 4 KB |
| I²C | `0x1000_8000` | 4 KB |
| Temporizador (PWM) | `0x1000_9000` | 4 KB |
| PLIC | `0x1040_0000` | 4 MB |
| VGA | `0x2000_0000` | 128 KB |
| NPU | `0x2002_0000` | 4 KB |
| RAM | `0x8000_0000` | 256 KB |
| DDR2 (só na Nexys A7) | `0xC000_0000` | 128 MB |

Os periféricos de controle ficam juntos em `0x1000_0000`, em janelas de 4 KB, e os de dados em `0x2000_0000`; até a v2.5, cada um tinha uma região de 256 MB. A decodificação e os registradores de cada região estão em [Memória e DMA](soc/memoria-dma.md).

## Organização desta documentação

1. **[Primeiros passos](primeiros-passos.md):** ferramentas, simulação, compilação e execução na placa.
2. **Processador:** as microarquiteturas [monociclo](processador/monociclo.md) e [multiciclo](processador/multiciclo.md) e o tratamento de [exceções e interrupções](processador/interrupcoes.md).
3. **SoC:** a [interconexão](soc/interconexao.md), a [hierarquia de memória](soc/hierarquia.md), a [memória e o DMA](soc/memoria-dma.md), o [controlador de depuração](soc/depuracao.md) e a [identificação do SoC](soc/identificacao.md).
4. **Periféricos:** [GPIO](perifericos/gpio.md), [UART](perifericos/uart.md), [VGA](perifericos/vga.md), [cartão microSD](perifericos/sd.md) e [NPU](perifericos/npu.md).
5. **Software:** a [compilação e o build](software/build.md), o [boot](software/boot.md), os [linker scripts](software/linker.md), o [FreeRTOS](software/freertos.md), o [armazenamento no cartão](software/armazenamento.md) e o [PlatformIO](software/platformio.md).
6. **[HAL](software/hal.md):** as bibliotecas de acesso aos periféricos, cada uma com a referência das funções e um programa de exemplo.
7. **Aplicações:** [programas e testes](aplicacoes/programas.md), os [servidores da NPU](aplicacoes/servidores-npu.md) e as [ferramentas do hospedeiro](aplicacoes/ferramentas.md).
8. **Desenvolvimento:** a [verificação](desenvolvimento/verificacao.md), a [síntese em FPGA](desenvolvimento/sintese.md) e os [resultados da síntese](desenvolvimento/resultados-sintese.md).

## Estrutura do repositório

```text
RISC-V/
├── rtl/
│   ├── core/          # Núcleos monociclo, multiciclo e pipeline (cada um com o seu pkg/ da ISA)
│   ├── soc/           # soc_top, roteador, crossbar, ponte APB, Boot ROM, RAM em bancos, cache da DDR2,
│   │                  # DMA, CLINT, PLIC, sysid e depuração
│   └── perips/        # GPIO, UART, VGA, cartão SD e NPU (submódulo)
├── sim/               # Testes Cocotb: unitários, de integração, end-to-end e conformidade
├── fpga/
│   ├── constraints/   # XDC comum e das placas Nexys 4 e Nexys A7
│   ├── ip/            # MIG da DDR2 (Nexys A7)
│   └── scripts/       # Síntese, programação e gravação da flash (Vivado em modo batch)
├── sw/
│   ├── platform/      # Bootloader, estágio 2 do boot, BSP/HAL, linker scripts, FreeRTOS e armazenamento
│   ├── apps/, tests/, server/, rtos/   # Programas, testes de placa, servidores da NPU e exemplos do FreeRTOS
│   └── third_party/   # FreeRTOS (submódulo), FatFs e LittleFS
├── tools/             # upload.py, mkimage.py, sd_image.py, clientes da NPU, benchmarks e depurador
├── scripts/           # Seleção de testes e dependências (CI)
├── docs/              # Esta documentação (MkDocs)
└── makefile           # Testes, compilação, síntese e upload
```
