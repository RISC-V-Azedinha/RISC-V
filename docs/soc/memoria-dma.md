# Memória e DMA

## Espaço de Endereçamento

A arquitetura RV32I define um espaço de endereçamento linear de **32 bits**, resultando em **4 GB (2³² bytes)** de memória virtualmente endereçável. Este espaço é dividido em regiões distintas para memórias e periféricos, seguindo o modelo de **Memory-Mapped I/O (MMIO)** onde cada dispositivo é acessado através de endereços de memória específicos.

A Boot ROM fica no começo do mapa (`0x0`), onde o núcleo começa a executar, a RAM em `0x8000_0000`, como nos outros SoCs RISC-V, e a DDR2 em `0xC000_0000`. Os periféricos de controle ficam juntos em `0x1000_0000`, em janelas de 4 KB, e os de dados (VGA e NPU) em `0x2000_0000`. Como as três memórias funcionam juntas está em [Hierarquia de memória](hierarquia.md).

### Mapa de Endereços do SoC

O nibble superior do endereço escolhe uma região de 256 MB. Cada memória ocupa uma região inteira; os periféricos dividem uma região em janelas, e cada um usa só os bits de offset de que precisa dentro da sua (o detalhe de cada um está na sua página). A tabela é gerada a partir de `soc_config.yml` (ver [Configuração do SoC](#configuracao-do-soc)):

<!-- BEGIN soc_config: gerado por scripts/gen_soc_config.py, não edite -->
| Base | Tamanho | Subordinado | Descrição | Barramento | Atributos | IRQ da PLIC | Na síntese |
| :--- | ---: | :--- | :--- | :---: | :--- | :---: | :---: |
| `0x0000_0000` | 8 KB | `rom` | Boot ROM (bootloader) | CPU (direto) | exec, cacheable, idempotent | — | sempre |
| `0x1000_0000` | 4 KB | `uart` | UART do console (USB) | APB | — | 1 | sempre |
| `0x1000_1000` | 4 KB | `uart2` | UART2 no Pmod JA | APB | — | 5 | sim |
| `0x1000_2000` | 4 KB | `gpio` | GPIO (LEDs, chaves, botões, Pmods, displays e LEDs RGB) | APB | — | 4 | sim |
| `0x1000_3000` | 4 KB | `sd` | Cartão microSD (controlador SPI) | APB | — | — | sim |
| `0x1000_4000` | 4 KB | `dma` | Controlador de DMA (configuração) | APB | — | 2 | sim |
| `0x1000_5000` | 4 KB | `clint` | CLINT (temporizador e interrupção de software) | APB | — | — | sempre |
| `0x1000_6000` | 4 KB | `sysid` | Identificação do SoC (versão, relógio, núcleo e periféricos) | APB | — | — | sempre |
| `0x1000_7000` | 4 KB | `spi` | SPI de uso geral (acelerômetro da placa e Pmod JB) | APB | — | 6 | sim |
| `0x1000_8000` | 4 KB | `i2c` | I²C de uso geral (sensor de temperatura da placa e Pmod JC) | APB | — | 7 | sim |
| `0x1000_9000` | 4 KB | `timer` | Temporizador com 4 saídas PWM (Pmod JD e saída de áudio) | APB | — | 8 | sim |
| `0x1040_0000` | 4 MB | `plic` | PLIC (interrupções externas) | APB | — | — | sim |
| `0x2000_0000` | 128 KB | `vga` | Controlador VGA 320x240 | AXI4-Lite | — | — | sim |
| `0x2002_0000` | 4 KB | `npu` | Unidade de Processamento Neural | AXI4-Lite | — | 3 | sim |
| `0x8000_0000` | 256 KB | `ram` | RAM principal | AXI4-Lite | exec, cacheable, idempotent | — | sempre |
| `0xC000_0000` | 128 MB | `ddr2` | DDR2 externa (só nas placas que têm; na Nexys 4, DECERR) | AXI4-Lite | exec, cacheable, idempotent | — | se a placa tiver |
<!-- END soc_config -->

### Decodificação de Endereços

A decodificação é feita pelas funções de `rtl/soc/soc_map_pkg.vhd` (`decodifica` no roteador do núcleo, `decodifica_axi` no *crossbar* e `decodifica_apb` na ponte), em dois níveis:

1. **Região.** Os bits 31 a 28 escolhem uma de 16 regiões de 256 MB: `0x0` a Boot ROM, `0x1` os periféricos de controle (APB), `0x2` os periféricos de dados (AXI), `0x8` a RAM e `0xC` a DDR2. As memórias são decididas só por esse nível, de modo que o caminho do roteador até elas continua tão curto quanto antes.
2. **Janela.** Numa região dividida, cada subordinado tem uma janela alinhada ao próprio tamanho, e a função compara só os bits acima dela: os bits 27 a 12 para uma janela de 4 KB, 27 a 17 para os 128 KB da VGA e 27 a 22 para os 4 MB da PLIC.

No *crossbar*, a região `0x1` inteira vai à ponte APB, e é a ponte que escolhe a janela. Ela faz isso a partir do endereço já registrado, num estado próprio (`S_DECODE`), e por isso a comparação das janelas não fica no caminho que vem do *crossbar*; o custo é 1 ciclo a mais por acesso a um periférico de controle (ver [Barramentos AXI4-Lite e APB](axi4-lite.md)).

Um acesso a um endereço sem subordinado (uma região livre ou uma janela livre de uma região dividida) é respondido na hora com erro (`DECERR`), para que o gerenciador não fique esperando para sempre; a CPU recebe um *access fault*.

**Espaço livre.** Na região `0x1` há 6 janelas de 4 KB livres para periféricos de controle novos (`0x1000_A000` a `0x1000_F000`, e muito mais acima delas, antes da PLIC); na região `0x2`, todo o espaço depois da NPU; e as regiões `0x3` a `0x7`, `0x9` a `0xB` e `0xD` a `0xF` estão vazias. Os 128 MB de cima da região `0xC` (`0xC800_0000` em diante) respondem com erro, porque a DDR2 tem 128 MB.

**Por que não os endereços da SiFive para o CLINT e a PLIC.** Nos SoCs da SiFive o CLINT fica em `0x0200_0000` e a PLIC em `0x0C00_0000`, ambos na região `0x0`, que aqui é da Boot ROM e decidida só pelo nibble superior. Colocá-los lá obrigaria o roteador a comparar mais bits no caminho da ROM. Os registradores internos dos dois seguem o layout padrão (a PLIC com o limiar e o *claim* em `+0x20_0000`, por isso a janela de 4 MB), e o software os encontra por `SOC_CLINT_BASE` e `SOC_PLIC_BASE`.

### Configuração do SoC

O arquivo `soc_config.yml`, na raiz do repositório, é a **fonte única** do mapa de memória: a frequência do relógio, a base de cada subordinado, a fonte de interrupção na PLIC, os parâmetros (como a taxa das UARTs) e se cada periférico entra ou não na síntese. Depois de editá-lo, `make soc-config` regenera os arquivos derivados:

| Arquivo gerado | Para quem |
|---|---|
| `rtl/soc/soc_map_pkg.vhd` | RTL: tipo `subordinate_t`, funções de decodificação, constantes `C_BASE_*`, `C_IRQ_*`, `C_EN_*` e parâmetros |
| `sw/platform/bsp/soc_config.h` | Software: `SOC_*_BASE`, `SOC_*_IRQ`, `SOC_HAS_*` e `SOC_CLK_HZ` (usados pelo `memory_map.h`, pela HAL e pelo bootloader) |
| `sim/soc/soc_map.py` | Testes Cocotb |
| tabela acima | Documentação |

A CI roda `make soc-config-check` e falha se algum desses arquivos estiver desatualizado.

**Desabilitar um periférico** (`enabled: false`) o tira da síntese: no `soc_top`, a instância fica num bloco `if C_EN_<X> generate`, e o bloco complementar põe as saídas em repouso e responde aos acessos com `C_BUS_RSP_NONE` (conclui na hora, lendo zero), para que um programa que toque no periférico nunca trave o barramento. O endereço e a IRQ continuam reservados, e os pinos da entidade de topo continuam existindo, de modo que o XDC não muda. O software pode testar `SOC_HAS_<X>`; o bootloader, por exemplo, deixa de tentar o cartão quando `SOC_HAS_SD` é 0.

A ROM, a RAM, a UART do console, o CLINT e o `sysid` são obrigatórios (`required: true`): o bootloader e o depurador dependem deles.

### Perfis de síntese

A seção `profiles` do `soc_config.yml` define as combinações de periféricos sintetizadas a cada release:

| Perfil | Periféricos | Placa |
|---|---|---|
| `tudo` | todos ligados | a do `BOARD` |
| `minimo` | só os obrigatórios (ROM, RAM, UART, CLINT e `sysid`) | a do `BOARD` |
| `nexys_a7` | a configuração padrão (os `enabled` de cada subordinado) | Nexys A7 |
| `nexys4` | a configuração padrão, sem a DDR2, que a placa não tem | Nexys 4 |

`make fpga-build PERFIL=minimo` gera o pacote VHDL e o `soc_config.h` do perfil em `build/perfil/minimo/`, que entram no lugar dos padrões na síntese, no *bootloader* e nos programas (`make sw-all PERFIL=minimo`), e grava o *bitstream* em `build/fpga/<placa>-minimo/`. Sem `PERFIL`, valem os arquivos gerados no repositório, que são os dos *bitstreams* da release. O registrador `FEATURES` do `sysid` reflete o perfil, e `hal_soc_check()` acusa um programa compilado para um periférico que o *bitstream* não tem. A CI compila todos os programas nos perfis `minimo` e `tudo`; os recursos e a folga de cada perfil estão em [Resultados da síntese](../desenvolvimento/resultados-sintese.md).

---

## Memórias

O SoC tem três memórias: a **Boot ROM**, com o código de inicialização, a **RAM principal**, de latência fixa, e, na Nexys A7, a **DDR2** de 128 MB, com uma *cache* de 8 KB no controlador. Esta seção descreve as portas e os sinais da ROM e da RAM. A DDR2, a *cache* e a divisão dos programas entre as memórias estão em [Hierarquia de memória](hierarquia.md).

### Boot ROM 

A Boot ROM é uma memória apenas de leitura que armazena o bootloader do sistema. Ela é inicializada durante a síntese com o conteúdo de um arquivo HEX externo.

#### Características Técnicas

| Parâmetro | Valor |
|-----------|-------|
| **Tamanho** | 8 KB (2¹¹ palavras de 32 bits) |
| **Tipo** | Dual-port sincronizada |
| **Porta A** | Fetch de instruções (IMem) |
| **Porta B** | Leituras de dados (DMem) |
| **Inicialização** | Carrega conteúdo de arquivo `.hex` |

#### Interface de Sinais

A Boot ROM tem **duas portas de leitura independentes**, cada uma com o seu par `vld`/`rdy`: a porta A atende a busca de instruções (IMem), e a porta B, as leituras de dados (DMem). Assim, o bootloader pode buscar uma instrução e ler uma constante da própria ROM no mesmo ciclo. As duas portas vêm direto do roteador da CPU: a ROM fica fora do *crossbar*, e o DMA não a alcança (a região dela responde `DECERR` a ele).

#### Inicialização via arquivo

O conteúdo da ROM vem de um arquivo `.hex`, com uma palavra de 32 bits por linha, passado pelo *generic* `INIT_FILE`. Uma função VHDL lê o arquivo durante a elaboração e preenche o vetor da memória, de modo que o bootloader fica gravado no próprio *bitstream*: na síntese, o `build.tcl` passa o `bootloader.hex` compilado pelo `make boot-fpga`, e nos testes o Cocotb passa a versão de simulação.

A memória é descrita para que o Vivado a mapeie em **BRAM** (*Block RAM*), os blocos de memória dedicados da FPGA, e não em LUTs. Uma BRAM é síncrona: o dado sai um ciclo depois do endereço, e essa latência é o motivo de as memórias usarem o *handshake* `vld`/`rdy` (referência: [UG473 - 7 Series Memory Resources](https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources)).

### RAM Principal 

A RAM principal é uma memória de leitura e escrita utilizada para armazenamento temporário de dados e código durante a execução do programa.

#### Características Técnicas

| Parâmetro | Valor |
|-----------|-------|
| **Tamanho** | 256 KB (2¹⁶ palavras de 32 bits) |
| **Tipo** | 4 bancos entrelaçados por palavra, cada um uma BRAM de duas portas |
| **Largura de dados** | 32 bits |
| **Escrita** | Byte-a-byte (WE de 4 bits) |
| **Índices de acesso** | `addr(17 downto 2)` (palavras) |

#### Portas e escrita por byte

A RAM (`banked_ram.vhd`) tem 4 bancos entrelaçados por palavra (o banco é `addr(3 downto 2)`), cada um com duas portas: a porta A atende a busca de instruções, e a porta B é disputada, em rodízio, pelos dados da CPU e pela leitura e pela escrita do DMA, que só se esperam quando pedem o mesmo banco ([RAM em bancos](interconexao.md#ram-em-bancos)). As escritas têm uma máscara de **4 bits**, um por byte da palavra (`we(i)` habilita o byte *i*), de modo que uma escrita pode alterar 1, 2 ou 4 bytes sem tocar nos demais. O índice da palavra é `addr(17 downto 2)`; os dois bits mais baixos do endereço escolhem o byte e são tratados pela LSU.

##### Relação com a LSU e Endianness

O **Load Store Unit (LSU)** é a unidade responsável por formatar os acessos à memória de dados. Ela decodifica o campo `Funct3` das instruções para gerar os Byte Enables corretos:

| Instrução | Tamanho | Byte Enables |
|-----------|---------|---------------|
| `SB` | 1 byte | `"0001"`, `"0010"`, `"0100"` ou `"1000"` |
| `SH` | 2 bytes | `"0011"` (bytes 0-1) ou `"1100"` (bytes 2-3) |
| `SW` | 4 bytes | `"1111"` |

A LSU usa os dois bits mais baixos do endereço para escolher o byte e desloca o dado para a posição correspondente: num `sb`, o endereço terminado em `00` habilita o byte 0 (bits 7:0), em `01` o byte 1, e assim por diante; num `sh`, o bit 1 escolhe a metade baixa ou alta. Nas leituras, faz o caminho inverso: extrai o byte ou a meia palavra e estende o sinal (`lb`, `lh`) ou completa com zeros (`lbu`, `lhu`).

Este SoC utiliza **endianness little-endian**:

- Endereço com LSB=`00` → byte menos significativo (bits `[7:0]`)
- Endereço com LSB=`11` → byte mais significativo (bits `[31:24]`)

Essa arquitetura permite que o software escreva bytes individuais sem afetar os demais bytes da palavra, essencial para operações de strings e comunicação com periféricos.

---

## Registradores de Periféricos via MMIO

### Conceito: MMIO vs CSRs Internos do Core

Existem **duas formas distintas** de comunicação entre software e hardware neste SoC:

#### CSRs Internos do Core (RISC-V Privileged)

São registradores **dentro do núcleo processador** que controlam interrupções, traps e modo de execução. São acessados via instruções CSR dedicadas (`csrrw`, `csrrs`, `csrrc`) e ocupam um espaço de endereçamento separado de 12 bits (endereços `0x300`-`0x344`). Esses registradores fazem parte da arquitetura RISC-V Privileged e são implementados no módulo `csr_file.vhd`.

#### Registradores de Periféricos via MMIO

São registradores **fora do núcleo**, mapeados no espaço de memória endereçável. Cada periférico expõe seus registradores de controle e dados em endereços específicos dentro do mapa de memória. O software acessa esses registradores usando instruções normais de `load` e `store`. Isso vai de encontro à filosofia básica de arquiteturas RISC.

**Esta seção documenta os registradores MMIO dos periféricos.** Para o tratamento de *traps* e interrupções em Machine Mode, consulte o [Subsistema de Interrupções](../processador/interrupcoes.md).

### Arquitetura de Acesso a Periféricos

No SoC, periféricos são acessados como posições de memória através de **Memory-Mapped I/O (MMIO)**:

Os endereços base de cada periférico estão no [mapa de endereços](#mapa-de-enderecos-do-soc).

A CPU configura e lê periféricos usando instruções normais de memória:

```c
// Escrita: configurar source address do DMA
DMA_SRC_ADDR = (uint32_t)buffer_src;  // sw do compilador: store

// Leitura: verificar status da UART
status = UART_CTRL;                    // sw do compilador: load
```

### BSP: Macros de Acesso

O Board Support Package (BSP) fornece macros para acesso volátil:

```c
#define MMIO32(addr) (*(volatile uint32_t *)(addr))
#define MMIO8(addr)  (*(volatile uint8_t  *)(addr))
```
!!! note
    A palavra-chave `volatile` garante que o compilador não otimize away acessos consecutivos ao mesmo endereço, essencial para registradores de status que mudam de valor.


### Tabela Consolidada de Registradores MMIO

A seguir, todos os registradores mapeados em memória de cada periférico do SoC.

---

#### UART (`0x1000_0000`)

Controlador de comunicação serial UART.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `DATA` | RW | Registrador de dados TX/RX |
| `0x04` | `CTRL` | RW | Registrador de controle e status |

**Definições de bits do registrador CTRL:**

```c
#define UART_STATUS_TX_BUSY  (1 << 0)   // Transmissor ocupado
#define UART_STATUS_RX_VALID (1 << 1)   // Dado RX disponível
#define UART_CMD_RX_POP      (1 << 0)   // Comando: remover dado
#define UART_CMD_RX_FLUSH    (1 << 2)   // Comando: limpar buffer
```

---

#### GPIO (`0x1000_2000`)

Portas de entrada/saída no estilo de microcontrolador (Pmods, LEDs, chaves e botões), displays de 7 segmentos e LEDs RGB. Detalhes em [GPIO Controller](../perifericos/gpio.md).

| Offset | Bloco |
|--------|-------|
| `0x000` - `0x0FF` | Portas JA, JB, JC e JD (Pmods), 64 bytes cada |
| `0x100` | Porta LED (LD0..LD15) |
| `0x140` | Porta SW (SW0..SW15) |
| `0x180` | Porta BTN (BTNU, BTND, BTNL, BTNR) |
| `0x200` | Displays de 7 segmentos |
| `0x280` | LEDs RGB (PWM) |

Registradores de cada porta: `IN` (`0x00`), `OUT` (`0x04`), `DIR` (`0x08`), `OUTSET`/`OUTCLR`/`OUTTGL` (`0x0C`/`0x10`/`0x14`), `IE` (`0x18`), `IES` (`0x1C`) e `IFG` (`0x20`).

---

#### VGA (`0x2000_0000`)

Controlador de vídeo VGA com frame buffer de 320x240 pixels.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00000` - `0x1FFFC` | `FRAME_BUFFER` | RW | Pixels do frame buffer (24 bits/pixel) |
| `0x1FFFE` | `VSYNC` | RW | Registrador de sincronização vertical |

---

#### CLINT (`0x1000_5000`)

**Core Local Interrupt Controller** - Gerencia interrupções de timer e software localmente.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `MSIP` | RW | Machine Software Interrupt Pending |
| `0x08` | `MTIMECMP_LO` | RW | Timer Compare Low (32 bits inferiores) |
| `0x0C` | `MTIMECMP_HI` | RW | Timer Compare High (32 bits superiores) |
| `0x10` | `MTIME_LO` | RW | Timer Value Low |
| `0x14` | `MTIME_HI` | RW | Timer Value High |

O timer de 64 bits é implementado como dois registradores de 32 bits, permitindo contagens superiores a 4 segundos a 100 MHz.

---

#### PLIC (`0x1040_0000`)

**Platform-Level Interrupt Controller** - Gerencia prioridades e roteamento de interrupções externas.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x000000` | `PRIORITY` | RW | Prioridade das fontes de interrupção (escalável por ID) |
| `0x001000` | `PENDING` | RO | Bitmap de interrupções pendentes (bits 0-31) |
| `0x002000` | `ENABLE` | RW | Habilita interrupções por fonte |
| `0x200000` | `THRESHOLD` | RW | Limiar de prioridade (interrupções abaixo são ignoradas) |
| `0x200004` | `CLAIM` | RW | Claim: lê fonte; Complete: marca como tratada |

---

#### DMA (`0x1000_4000`)

**Direct Memory Access Controller** - Transferência de dados autônoma entre memória e periféricos.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `SRC_ADDR` | RW | Endereço de origem (RAM) |
| `0x04` | `DST_ADDR` | RW | Endereço de destino (RAM ou periférico) |
| `0x08` | `COUNT` | RW | Número de palavras de 32 bits a transferir (lido, as que faltam escrever) |
| `0x0C` | `CONTROL` | RW | Bits de controle e status |

**Bits do registrador CONTROL:**

| Bit | Escrita | Leitura | Descrição |
|-----|---------|---------|-----------|
| 0 | `START` | `BUSY` | Escrever 1 inicia a transferência; lido, indica transferência em andamento |
| 1 | `FIXED_DST` | `FIXED_DST` | 1 = destino fixo (porta de periférico, como as da NPU); 0 = o destino avança 4 bytes por palavra |
| 2 | `FIXED_SRC` | `FIXED_SRC` | 1 = origem fixa (por exemplo, a porta de saída da NPU); 0 = a origem avança 4 bytes por palavra |
| 3 | — | `ERROR` | 1 = a última transferência parou num erro de barramento (endereço sem subordinado ou periférico fora da síntese). Apaga-se no próximo início |

---

#### Cartão SD (`0x1000_3000`)

**Controlador SPI do slot de microSD** - Transfere bytes com o cartão; os comandos do cartão ficam no software (o bootloader usa o cartão para guardar um programa).

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `DATA` | RW | Escrita: envia um byte; leitura: byte recebido |
| `0x04` | `CTRL` | RW | Bit 0 `CS` (cartão selecionado), bit 1 `PWR` (cartão alimentado) |
| `0x08` | `DIV` | RW | `f_SCK = f_clk / (2 (DIV + 1))` (`f_clk` = 100 MHz) |
| `0x0C` | `STATUS` | RO | Bit 0 `BUSY`, bit 1 `CD` (cartão no slot) |

Detalhes em [Cartão microSD](../perifericos/sd.md).

---

#### SPI (`0x1000_7000`)

**SPI de uso geral** - Modos 0 a 3, FIFOs de 16 bytes, 4 *chip selects* (o 0 é o acelerômetro da placa; os outros, o Pmod JB) e DMA pelo `DATA`.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `DATA` | RW | Escrita: byte na FIFO de transmissão; leitura: byte da FIFO de recepção (bit 8 = havia byte) |
| `0x04` | `CTRL` | RW | `EN`, `CPOL`, `CPHA`, `LSB`, `RXOFF`, `PMOD` (bits 0 a 5), `FLUSH` (bit 8) |
| `0x08` | `DIV` | RW | `f_SCK = f_clk / (2 (DIV + 1))` |
| `0x0C` | `CS` | RW | Bit *i*: *chip select* *i* ativo |
| `0x10` | `STATUS` | RW | `BUSY`, `TX_FULL`, `TX_EMPTY`, `RX_VALID`, `RX_FULL`, `RX_OVF` e as ocupações |
| `0x14` | `IE` | RW | `DONE`, `TX_HALF`, `RX_HALF` |
| `0x18` | `COUNT` | RW | Bytes de enchimento a enviar, para só receber |

Detalhes em [SPI](../perifericos/spi.md).

---

#### I²C (`0x1000_8000`)

**I²C de uso geral** - Comandos de um byte (*start*, escrita ou leitura, *stop*), *clock stretching* e arbitragem; ligado ao sensor de temperatura da placa e, com `PMOD`, ao Pmod JC.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `DATA` | RW | Byte a enviar / último recebido |
| `0x04` | `CTRL` | RW | `EN`, `PMOD` |
| `0x08` | `DIV` | RW | `f_SCL = f_clk / (4 (DIV + 1) + 4)` |
| `0x0C` | `CMD` | W | `START`, `STOP`, `WRITE`, `READ`, `NACK` |
| `0x10` | `STATUS` | RW | `BUSY`, `NACK`, `ARB`, `BUS`, `DONE`, níveis do SCL e do SDA |
| `0x14` | `IE` | RW | `DONE`, `ERRO` |

Detalhes em [I²C](../perifericos/i2c.md).

---

#### Temporizador (`0x1000_9000`)

**Temporizador com 4 saídas PWM** - Contador de 32 bits com pré-escala; as saídas vão ao Pmod JD e, a 0, à saída de áudio.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `CTRL` | RW | `EN`, `PMOD`, `AUDIO`, `ONESHOT` |
| `0x04` | `PRESC` | RW | Pré-escala |
| `0x08` | `PERIOD` | RW | Último valor do contador |
| `0x0C` | `COUNT` | RW | Contador |
| `0x10` | `STATUS` | RW | `WRAP` e `CMP` de cada canal |
| `0x14` | `IE` | RW | Os mesmos bits |
| `0x18` | `POL` | RW | Inversão das saídas |
| `0x20`–`0x2C` | `DUTY0`–`DUTY3` | RW | Ciclo de trabalho de cada canal |

Detalhes em [Temporizador e PWM](../perifericos/timer.md).

---

#### NPU (`0x2002_0000`)

**Neural Processing Unit** - Acelerador de hardware para operações de redes neurais.

| Offset | Nome | Acesso | Descrição |
|--------|------|--------|-----------|
| `0x00` | `STATUS` | RO | Flags de status (BUSY, DONE, OUT_VLD) |
| `0x04` | `CMD` | WO | Comandos de controle (START, RST_PTRS) |
| `0x08` | `CONFIG` | RW | Dimensão K da matriz |
| `0x10` | `WRITE_W` | WO | Porta de escrita de pesos |
| `0x14` | `WRITE_A` | WO | Porta de escrita de ativações |
| `0x18` | `READ_OUT` | RO | Porta de leitura de resultados |
| `0x1C` | `WRITE_IMG` | WO | Porta da imagem crua do im2col em hardware |
| `0x20` | `W_BASE` | RW | Base da região de pesos na RAM local (pesos residentes) |
| `0x24` | `I_BASE` | RW | Base da região de ativações na RAM local |
| `0x28` | `IM2COL_EN` | RW | 1 = ativações geradas pelo im2col em hardware |
| `0x2C` | `IM2COL_GEOM` | RW | Geometria: `IN_W`, `OUT_W`, `STRIDE`, `KW` |
| `0x30` | `IM2COL_NWIN` | RW | Total de janelas da convolução |
| `0x0C` | `DESC` | WO | Programa de descritores de camada (processador de comandos) |
| `0x34` | `TILES` | RW | Tiles por START, volta dos ponteiros à base, bias por tile e banco inicial de bias |
| `0x38` | `OUT_CFG` | RW | Formato da saída: linhas em ordem / uma ativação por palavra / LOOP (saída na RAM de Inputs) |
| `0x3C` | `MODE` | RW | Bit 0 GEMV; bit 1 STREAM_I; bit 2 STREAM_W; bit 3 OVERLAP (tiles encadeados) |
| `0x40` | `QUANT_CFG` | RW | Configuração de quantização (shift, zero-point) |
| `0x44` | `QUANT_MULT` | RW | Multiplicador PPU |
| `0x48` | `FLAGS` | RW | Flags de controle (ReLU) |
| `0x80`–`0xFC` | `BIAS` | RW | Banco de bias: 8 tiles × 4 colunas |

**Bits de status (STATUS):**

```c
#define NPU_STATUS_BUSY     (1 << 0)  // Operação em andamento
#define NPU_STATUS_DONE     (1 << 1)  // Operação concluída
#define NPU_STATUS_OUT_VLD  (1 << 3)  // Saída válida disponível
```

**Bits de comando (CMD):**

```c
#define NPU_CMD_RST_PTRS     (1 << 0)  // Reseta ponteiros internos
#define NPU_CMD_START        (1 << 1)  // Inicia execução
#define NPU_CMD_ACC_CLEAR    (1 << 2)  // Limpa acumuladores
#define NPU_CMD_ACC_NO_DRAIN (1 << 3)  // Mantém resultado no array (tiling)
```

---

## Controlador DMA

### Gargalo de Desempenho: Transferência por Polling/Busy-Wait

#### O Problema da Cópia por Software

Quando o processador RISC-V executa uma cópia de memória via software (load/store em loop), cada palavra transferida consome ciclos de CPU que poderiam ser utilizados para outras tarefas. Para uma transferência de **256 KB** (tamanho total da RAM principal):

```
Palavras de 32 bits em 256 KB = 262.144 / 4 = 65.536 palavras

Ciclos consumidos por iteração do loop (estimativa realista para multi-cycle):
├── LOAD do endereço fonte:         ~3 ciclos (inclui wait states)
├── STORE no endereço destino:     ~3 ciclos (inclui wait states)
├── Incremento de ponteiros:      ~2 ciclos
└── Atualização de contador:      ~2 ciclos
                                      ──────────
Total por palavra transferida:  ~10 ciclos

Total para 256 KB: 65.536 × 10 ≈ 655.360 ciclos de CPU
```

!!! note "Nota sobre Gargalo de Von Neumann (Memory Wall)"

    A arquitetura RV32I_Zicsr deste SoC é uma **FSM multi-cycle** (não pipeline), onde cada instrução consome múltiplos ciclos de clock. O **memory wall** (gargalo de von Neumann) é o fenômeno onde a velocidade da memória não acompanha a velocidade do processador, criando um limite de desempenho fundamental.

Nesta estimativa, consideramos ~3 ciclos por LOAD/STORE, representando wait states típicos em acessos à memória de dados (DMem) com o *handshake* `vld`/`rdy`.

Durante esses aproximadamente **655.000 ciclos**, o processador fica **indisponível** para:

- Processamento de interrupções UART (podendo perder dados)
- Atualização de timers e agendamento
- Manipulação de outros periféricos
- Execução de lógica de aplicação

#### Impacto no Throughput do Sistema

| Cenário | Tempo (100 MHz) | Ciclos CPU | Utilização CPU |
|---------|-----------------|------------|----------------|
| Cópia 256 KB via CPU (busy-wait) | 6,55 µs | 655.360 | 100% |
| Cópia 256 KB via DMA | ~0,65 µs (efetivo) | ~6 | 0% (livre) |

A CPU poderia utilizar esses ~655.000 ciclos economizados para:

- Processar ~3.000 interrupções UART (200 ciclos cada)
- Executar ~80.000 operações aritméticas inteiras
- Atender múltiplas requisições de software

### Visão Geral do DMA

O **Direct Memory Access (DMA)** é um controlador que permite transferência de dados entre memória e periféricos **sem intervenção do núcleo de processamento**. Enquanto a CPU configura a transferência, o DMA executa a cópia de dados de forma autônoma, permitindo que o processador execute outras tarefas em paralelo.

O DMA deste SoC opera em **modo 1D (linear)**, transferindo um bloco contíguo de palavras de 32 bits de uma região de memória para outra. A arquitetura dual-interface permite que o DMA seja simultaneamente **subordinate** (configurado pela CPU) e **manager** (acesso autônomo ao barramento).

### Microarquitetura do Controlador DMA

O DMA possui uma arquitetura **dual-interface**:

- **Interface Subordinate (cfg_*)**: Utilizada pela CPU para configurar registradores de controle
- **Interface Manager (m_*)**: Utilizada para acessar o barramento de memória de forma autônoma

<figure class="ax-figura" markdown>
  ![Controlador DMA](../assets/figuras/dma.svg){ width="720" }
  <figcaption>Controlador DMA. A CPU configura os registradores pelo subordinado de configuração; o motor de leitura e o de escrita são gerenciadores independentes do <em>crossbar</em>, ligados por uma FIFO de 32 palavras. O registrador de saída faz a pré-busca da próxima palavra a cada ciclo livre, de modo que, com a FIFO preenchida, o DMA escreve uma palavra por ciclo.</figcaption>
</figure>

### Registradores de Configuração

Estes registradores também estão na [tabela consolidada](#tabela-consolidada-de-registradores-mmio). A configuração só é aceita com o DMA parado. Resumo:

| Offset | Nome | Tamanho | Descrição |
|--------|------|--------|-----------|
| `0x00` | `SRC_ADDR` | 32 bits | Endereço de origem (RAM) |
| `0x04` | `DST_ADDR` | 32 bits | Endereço de destino (RAM ou periférico) |
| `0x08` | `COUNT` | 32 bits | Número de palavras de 32 bits a transferir |
| `0x0C` | `CONTROL` | 32 bits | Bits de controle e status |

#### Detalhamento do Registrador CONTROL

| Bit | Escrita | Leitura | Descrição |
|-----|---------|---------|-----------|
| 0 | `START` | `BUSY` | Escrever 1 inicia a transferência; lido, indica transferência em andamento |
| 1 | `FIXED_DST` | `FIXED_DST` | 1 = destino fixo (porta de periférico, como as da NPU); 0 = o destino avança 4 bytes por palavra |
| 2 | `FIXED_SRC` | `FIXED_SRC` | 1 = origem fixa (por exemplo, a porta de saída da NPU); 0 = a origem avança 4 bytes por palavra |
| 3 | — | `ERROR` | 1 = a última transferência parou num erro de barramento (endereço sem subordinado ou periférico fora da síntese). Apaga-se no próximo início |

### Funcionamento

O DMA tem dois gerenciadores AXI4-Lite independentes, um de leitura (canais AR e R) e um de escrita (AW, W e B), ligados entre si por uma FIFO interna de 32 palavras. Em vez de uma máquina de estados que alterna "lê uma palavra, escreve uma palavra", os dois lados trabalham ao mesmo tempo, como um produtor e um consumidor:

- **Leitura (produtor):** enquanto restam palavras a ler, o DMA emite um endereço por ciclo, com até 8 leituras pendentes (o suficiente para cobrir a ida e volta de cerca de 7 ciclos pelo *crossbar*), sem esperar o dado da anterior. Só emite se houver lugar reservado na FIFO para o dado, então a resposta R é sempre aceita. Cada palavra lida entra na FIFO no ciclo seguinte, por um estágio de entrada registrado, e a origem avança 4 bytes (ou fica fixa, com `FIXED_SRC`).
- **Escrita (consumidor):** sempre que a FIFO tem dado, o DMA apresenta o endereço (AW) e a palavra (W) ao destino, também com até 8 escritas pendentes; o destino avança 4 bytes (ou fica fixo, com `FIXED_DST`). A transferência termina quando a última escrita é confirmada (B).
- **Erro:** uma resposta de erro (`DECERR` ou `SLVERR`) em R ou B para a transferência. O DMA não emite endereços novos, espera as transações pendentes e termina com o bit `ERROR` aceso e a interrupção de fim.
- **Fim:** quando a última palavra é escrita, o DMA baixa `BUSY` e gera um pulso em `irq_done_o`, ligado ao [PLIC](../processador/interrupcoes.md).

Como origem e destino costumam ser subordinados diferentes (a RAM e a NPU, por exemplo), o [*crossbar*](interconexao.md) atende a leitura e a escrita no mesmo ciclo. Com as transações pendentes cobrindo a latência dos *register slices*, o DMA sustenta perto de uma palavra por ciclo. Medido na placa da RAM para a porta de pesos da NPU (`sw/tests/dma_vazao_test.c`): 0,941 palavra por ciclo em 64 palavras, 0,984 em 256 e 0,996 em 1024. Com o barramento antigo, o mesmo teste dá 0,991 em 1024 palavras: a migração manteve a vazão. (O valor de 0,916, citado no projeto da versão 2.0, veio de outra medição e não é comparável com este teste.)

### Origem e destino fixos

A cada palavra escrita, o motor de escrita soma 4 ao endereço de destino, a menos que `FIXED_DST` esteja ligado; o motor de leitura faz o mesmo com a origem e `FIXED_SRC`. O modo fixo é o que permite ao DMA conversar com as **portas FIFO** dos periféricos: as portas de pesos, ativações e imagem da NPU recebem uma sequência inteira de palavras sempre no mesmo endereço, e a porta de saída da NPU é lida da mesma forma.

### Exemplo de Uso em Software

#### Transferência Memória-para-Memória

```c
// Transferir 1024 palavras de buf_src para buf_dst
DMA_SRC_ADDR  = (uint32_t)buf_src;    // Endereço de origem
DMA_DST_ADDR  = (uint32_t)buf_dst;    // Endereço de destino
DMA_COUNT     = 1024;                  // 1024 palavras (4 KB)
DMA_CONTROL   = 0x01;                  // START = 1

// Aguardar conclusão via polling
while (DMA_CONTROL & 0x04);  // Espera BUSY=0
```

#### Transferência para NPU (FIFO Mode)

```c
// Enviar pesos para a NPU (endereço fixo)
DMA_SRC_ADDR  = weights_buffer;                    // Endereço dos pesos
DMA_DST_ADDR  = NPU_BASE_ADDR + 0x10;             // WRITE_W da NPU
DMA_COUNT     = K_DIM * K_DIM;                     // K² palavras
DMA_CONTROL   = 0x03;                              // START | FIXED_DST

// Poll ou interrupção quando concluído
while (DMA_CONTROL & 0x04);  // Aguarda BUSY=0

// Iniciar execução da NPU após carregamento
NPU_CMD = NPU_CMD_START;
```

### Interação com a interconexão

O DMA disputa os subordinados com a CPU no [*crossbar*](interconexao.md), que arbitra cada subordinado separadamente:

1. **Subordinados diferentes:** CPU e DMA são atendidos no mesmo ciclo, sem espera.
2. **Mesmo subordinado:** o árbitro do subordinado faz rodízio entre os dois, e nenhum tem prioridade fixa.
3. **Posse:** um gerenciador com transações pendentes num subordinado fica com ele até a última resposta, para que as respostas voltem em ordem.
4. **RAM:** a CPU acessa a RAM por um caminho próprio; o DMA chega pelo *crossbar*. Os dois se encontram nos árbitros dos bancos, que fazem rodízio e só os fazem esperar quando pedem o mesmo banco ([RAM em bancos](hierarquia.md#ram-em-bancos)).
5. **DDR2:** a CPU usa a porta dela na *cache*, direto do roteador; o DMA, a porta dele, pelo *crossbar*. As duas portas têm máquinas de falta separadas ([DDR2 e a cache do controlador](hierarquia.md#ddr2-e-a-cache-do-controlador)).

### Eficiência do Sistema: Liberação do Núcleo RISC-V

#### Análise Comparativa de Ciclos

!!! info "Nota: Modelo Baseline Multi-cycle"
    Esta análise usa um modelo **baseline multi-cycle** baseado na arquitetura real do RV32I_Zicsr, onde LOAD/STORE consomem ~3 ciclos cada (incluindo wait states de memória).

A tabela a seguir compara os recursos consumidos pela CPU entre os dois métodos de transferência:

| Método | Ciclos CPU | Ciclos Totais (DMA) | CPU Disponível |
|--------|------------|---------------------|----------------|
| **Busy-Wait (256 KB)** | 655.360 | 655.360 | 0% |
| **DMA (256 KB)** | ~6 | 655.360 | 99,99% |

**Detalhamento dos ciclos de CPU com DMA:**
```
Configuração:        4 writes × 1 ciclo    =     4 ciclos
Poll/Interrupção:   ~2 verificações × 1   =     2 ciclos
                                              ─────────
Total CPU:                                      ~6 ciclos
```

#### Otimização do DMA vs CPU Multi-cycle

!!! info "DMA vs CPU"
    Enquanto o modelo multi-cycle da CPU requer ~10 ciclos para uma operação de LOAD seguida de STORE (incluindo overhead), a DMA realiza a mesma transferência através de sua FSM dedicada em apenas ~4 ciclos por palavra, representando uma redução de **~60%** nos ciclos de transferência.

| Componente | Estados FSM | Ciclos/Palavra | Observação |
|------------|-------------|----------------|------------|
| **DMA** | READ_REQ → READ_WAIT → WRITE_REQ → CHECK_DONE | ~4 | Sem fetch de instruções |
| **CPU** | LOAD + STORE + overhead | ~10 | Com fetch+execute+wb |

O DMA é otimizado para transferências massivas de dados pois:

1. Não gasta ciclos com fetch de instruções
2. Não precisa write-back em registradores
3. FSM dedicada com transição contínua entre palavras

#### Ganho de Eficiência

Para uma transferência de **256 KB**:

```
Ciclos economizados   = 655.360 - 6 = 655.354 ciclos
Taxa de liberação     = 655.354 / 655.360 × 100 ≈ 99,999%
```

#### Oportunidades de Paralelismo

!!! info "Interrupções com e sem DMA"
    Interrupções são mecanismos de hardware que desviam a execução para um handler especial, independente do método de transferência de dados. Com ou sem DMA, interrupções são atendidas (a menos que explicitamente desabilitadas via `mstatus.MIE`). A diferença é que, sem DMA, a CPU fica em busy-wait e não pode executar outras tarefas úteis durante a transferência.

Com o DMA em operação, a CPU pode executar **concorrentemente**:

1. **Processamento de dados anteriores** — já processa o bloco N-1 enquanto o bloco N é transferido
2. **Execução de código útil** — não fica bloqueada em loop de cópia
3. **Tarefas de controle** — lógica de aplicação continua executando

<figure class="ax-figura" markdown>
  ![Cópia por software e por DMA](../assets/figuras/dma_tempo.svg){ width="720" }
  <figcaption>Cópia de 256 KB pela CPU e pelo DMA (fora de escala). Com o DMA, a CPU só escreve os quatro registradores de configuração e fica livre durante a transferência; ao fim, a interrupção do DMA avisa que os dados estão prontos.</figcaption>
</figure>

#### Resumo: Benefícios Arquiteturais do DMA

| Aspecto | Sem DMA | Com DMA |
|---------|---------|---------|
| **Ciclos CPU (256 KB)** | 655.360 | ~6 |
| **Disponibilidade da CPU** | 0% durante cópia | 99,99% |
| **Latência outras tarefas** | Bloqueadas | Executam em paralelo |
| **Throughput do barramento** | Competição impossível | Arbiter gerencia |
| **Perda de interrupções** | Alta probabilidade | Mínima |

---

## Acesso ao barramento

O DMA é o segundo gerenciador do SoC, ao lado da CPU. Os dois se ligam aos subordinados pelo [*crossbar* AXI4-Lite](interconexao.md), com arbitragem por subordinado: quando CPU e DMA acessam subordinados diferentes, por exemplo a CPU lendo a UART enquanto o DMA copia da RAM para a NPU, os dois são atendidos no mesmo ciclo; só quando disputam o mesmo subordinado um deles espera. A busca de instruções e os acessos da CPU à ROM, à RAM e à DDR2 seguem por caminhos próprios, fora do *crossbar*.
