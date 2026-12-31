# Boot

Este documento descreve o processo de inicialização do processador RISC-V, desde o sinal de reset elétrico até a execução da aplicação do usuário. O fluxo segue uma hierarquia de níveis: primeiro o código em Assembly (`crt0.s`/`start.s`) prepara o ambiente mínimo para execução em C, e em seguida o bootloader em C (`boot.c`) assume o controle para carregar e executar a aplicação final.

---

## O Processo de Inicialização de Baixo Nível (Startup em Assembly)

### O Fluxo de Execução Imediatamente Após o Reset

Quando o processador RISC-V sai do estado de reset, o contador de programa (PC - Program Counter) é forçado ao endereço de boot definido pelo hardware. A especificação da arquitetura RISC-V não define um endereço fixo para o Reset Vector — este valor é estritamente determinado pelo projeto de hardware (SoC) específico.

No projeto documentado, o bootloader reside no endereço `0x00000000`. Esta escolha, porém, não é universal: o SoC SiFive FE310, por exemplo, inicia execução em `0x10040000` ou `0x20000000`, enquanto a plataforma virtual QEMU Virt começa em `0x1000`.

A partir deste ponto, o processador começa a executar instruções sequencialmente, sem qualquer contexto de software previamente estabelecido. Não existe pilha, não existem variáveis globais inicializadas, e os registradores possuem valores indeterminados (ou zero, dependendo da implementação). O código executado nesta fase é denominado **startup code** ou **bootloader primário**, e sua única função é preparar o ambiente para que código C possa ser executado de forma confiável.

O ponto de entrada é simbolizado pelo rótulo `_start`, que deve ser declarado como símbolo global para que o linker possa resolvê-lo. No RISC-V, a convenção de nomes com underscore prefixado (`_start`) é utilizada para distinguir o símbolo de entrada do padrão C que espera `main`.

### Análise do Código de Inicialização

#### Arquivo start.s

```asm
.section .text
.global _start

_start:
    # Inicializa o Stack Pointer (SP) definido no linker script
    la sp, _stack_start

    # Salta para a função main em C
    call main

    # Loop infinito caso o main retorne
_exit:
    j _exit
```

Este arquivo representa a forma mais minimalista de startup. A diretiva `.global _start` exporta o símbolo para que o linker possa localizá-lo como ponto de entrada do programa. A diretiva `.section .text` coloca o código na seção de texto (memória de programa).

#### Arquivo crt0.s

```asm
.section .globl _start

.equ HALT_MMIO, 0x10000008

_start:
    # Inicializa o Stack Pointer (sp) para o final da RAM
    lui sp, %hi(_stack_start)
    addi sp, sp, %lo(_stack_start)

    call main

    # Escreve no registrador de controle para interromper a simulação
    li a0, 1
    li t0, HALT_MMIO
    sw a0, 0(t0)
```

Este arquivo implementa a mesma função básica, porém com duas diferenças importantes:

1. **Forma de carregar o endereço da pilha**: Em vez de usar `la` (pseudoinstrução que pode ser transformada em duas instruções), utiliza explicitamente `lui` (Load Upper Immediate) seguido de `addi` para carregar os 20 bits superiores e inferiores do endereço. Esta forma é mais robusta e portátil.

2. **Halt da simulação**: Após o retorno de `main`, escreve o valor `1` no endereço MMIO `0x10000008`, que é conectado ao hardware de simulação para encerrar a execução controlada.

### Inicialização do Stack Pointer (sp)

A inicialização do registrador `sp` (Stack Pointer) é **obrigatória** antes de executar qualquer código em C. O motivo é profundamente enraizado na ABI (Application Binary Interface) do RISC-V e no funcionamento do modelo de chamadas de função.

#### Por que o Stack Pointer é Essencial

Quando o compilador gera código para uma função em C, ele assume que existe uma área de memória acessível para as seguintes operações:

1. **Armazenamento de variáveis locais**: Funções C podem declarar variáveis locais como `int x;` que são alocadas na pilha. O compilador gera instruções para decrementar o `sp` e armazenar valores nestas localizações.

2. **Preservação de registradores**: A ABI RISC-V define que os registradores `s0-s11` (saved registers) devem ter seus valores preservados entre chamadas de função. Quando uma função chama outra, ela deve salvar esses valores na pilha antes de modificá-los.

3. **Passagem de argumentos**: A ABI RISC-V passa os primeiros 8 argumentos de função nos registradores `a0-a7`. Se uma função precisa salvar esses valores (por exemplo, porque chamará outra função que também usa `a0`), ela deve empilhá-los na pilha.

4. **Endereço de retorno**: A instrução `call` em RISC-V armazena o endereço de retorno no registrador `ra` (Return Address). Se uma função chama outra, ela deve salvar o valor anterior de `ra` na pilha para restaurar após o retorno.

Sem um `sp` válido apontando para uma região de memória RW (leitura-escrita), qualquer uma dessas operações causará uma falha de página (page fault) ou comportamento indefinido. O processador não inicializa automaticamente a pilha porque a localização da RAM física é desconhecida em tempo de projeto — ela depende do dispositivo (FPGA) e da configuração de memória definida no linker script.

No código, a inicialização é feita carregando o símbolo `_stack_start`, que é definido pelo linker script e aponta para o topo da região de RAM alocada para a pilha:

```asm
lui sp, %hi(_stack_start)
addi sp, sp, %lo(_stack_start)
```

A pilha cresce para baixo (endereços decrescentes), então inicializá-la no maior endereço disponível garante espaço máximo para crescimento sem colidir com o código ou dados.

### Limpeza da Seção .bss

Em programas C, variáveis globais declaradas sem inicialização explícita (como `int count;`) devem ser automaticamente inicializadas com zero pelo runtime. O compilador coloca essas variáveis na seção `.bss` (Block Started by Symbol), que é uma região de memória não inicializada.

Antes de executar qualquer código que possa acessar essas variáveis, o startup deve zerar toda a região `.bss`. Isso é feito através de um loop que escreve zero em toda a faixa de memória entre `__bss_start` e `__bss_end`:

```asm
la a0, __bss_start
la a1, __bss_end
bge a0, a1, .Lend
.Lloop:
    sw zero, 0(a0)
    addi a0, a0, 4
    blt a0, a1, .Lloop
.Lend:
```

Nos arquivos analisados (`start.s` e `crt0.s`), esta etapa está ausente porque são exemplos minimalistas. Em um ambiente de produção completo, o crt0.s deveria incluir esta limpeza.

### Transição para main()

Após inicializar `sp` (e opcionalmente limpar `.bss`), o startup executa `call main`. A instrução `call` é uma pseudoinstrução que expande para:

```asm
auipc ra, 0      # ra = PC + 0 (endereço da próxima instrução)
addi ra, ra, offset  # ajusta para o endereço de main
j main           # jump para main
```

O registrador `ra` (Return Address) é automaticamente configurado para apontar para a instrução após o `call`. Quando `main` retornar (via `ret`, que expande para `jr ra`), a execução continuará no código subsequente — o loop infinito em `start.s` ou o halt em `crt0.s`.

---

## O Bootloader em C

### Contexto e Propósito

Uma vez que o código C pode executar corretamente (ambiente preparado pelo startup), o bootloader assume o controle. No contexto deste projeto, o bootloader é um programa em C que reside em memória ROM/Flash on-chip (endereço `0x00000000` após o startup) e possui duas funções principais:

1. Estabelecer comunicação com um host externo via UART
2. Receber um binário da aplicação do usuário, gravá-lo na RAM, e saltar para sua execução

Este modelo permite que o hardware (FPGA) seja reprogramado com novas aplicações sem modificar o hardware bitstream.

### Análise do Código do Bootloader

#### Configuração de Periféricos UART

O bootloader utiliza registradores mapeados em memória (MMIO - Memory-Mapped I/O) para comunicar com o hardware UART:

```c
#define UART_BASE       0x10000000
#define UART_DATA_REG   (*(volatile uint32_t *)(UART_BASE + 0x00))
#define UART_CTRL_REG   (*(volatile uint32_t *)(UART_BASE + 0x04))
```

O endereço `0x10000000` é utilizado neste projeto para o mapeamento de periféricos UART. O mapeamento de periféricos em RISC-V é arbitrário e determinado pelo design do barramento do sistema escolhido pelo fabricante do chip. Este endereço é o padrão adotado em plataformas como QEMU e SiFive. Como exemplo de mapeamento diferente, o SoC ESP32-C3 aloja seus periféricos MMIO a partir do endereço `0x40000000`.

- `UART_DATA_REG` (offset `0x00`): Registrador de dados - leitura retorna o próximo byte do FIFO de recebimento; escrita envia um byte para transmissão.
- `UART_CTRL_REG` (offset `0x04`): Registrador de controle/status - o bit 1 indica se há dados disponíveis no FIFO de recebimento (`STATUS_RX_AVAIL`), e o bit 0 é usado para pop do FIFO (`CMD_POP_FIFO`).

A declaração `volatile` é essencial para periféricos MMIO porque impede o compilador de remover por otimização as leituras/escritas ou reordenar operações.

#### Recepção da Magic Word "CAFEBABE"

Antes de aceitar qualquer dado, o bootloader exige uma sequência mágica de 4 bytes: `0xCA`, `0xFE`, `0xBA`, `0xBE`. Esta funciona como um handshake de protocolo:

```c
while (1) {
    if (uart_get_byte() == 0xCA) {
        if (uart_get_byte() == 0xFE) {
            if (uart_get_byte() == 0xBA) {
                if (uart_get_byte() == 0xBE) {
                    break; // Magic word recebida
                }
            }
        }
    }
}
```

O motivo desta verificação é duplo:

1. **Sincronização**: Garante que o host e o bootloader estão sincronizados no início da transmissão.
2. **Validação básica**: Minimiza a chance de executar código espúrio que possa estar presente no buffer da UART.

Este mecanismo funciona como um **two-way handshake** simplificado: a magic word actua como a primeira mensagem de sincronização (equivalente ao SYN em protocolos tradicionais), e o ACK `!` enviado pelo bootloader confirma a sincronização (equivalente ao SYN-ACK). Um three-way handshake completo (com reconhecimento final do host) não é necessário neste contexto porque o fluxo de dados é unidirecional — do host para o bootloader — e o ACK apenas confirma que o bootloader está pronto para receber dados.

Após receber a magic word, o bootloader envia o caractere `!` como ACK (acknowledge) para confirmar ao host que está pronto para receber dados.

#### Recepção do Tamanho do Programa

O bootloader espera 4 bytes que representam o tamanho do programa em bytes, transmitidos em little-endian (menor byte primeiro):

```c
uint32_t program_size = uart_get_uint32();
```

Esta função lê 4 bytes e os combina em um `uint32_t` através de shifts e OR:

```c
val |= ((uint32_t)uart_get_byte()) << 0;   // byte 0 (LSB)
val |= ((uint32_t)uart_get_byte()) << 8;   // byte 1
val |= ((uint32_t)uart_get_byte()) << 16;  // byte 2
val |= ((uint32_t)uart_get_byte()) << 24;  // byte 3 (MSB)
```

#### Gravação do Binário na RAM

Com o tamanho conhecido, o bootloader simplesmente lê cada byte da UART e o escreve na memória RAM a partir do endereço `USER_APP_BASE` (`0x80000800`):

```c
volatile uint8_t *ram_ptr = (volatile uint8_t *)USER_APP_BASE;
for (uint32_t i = 0; i < program_size; i++) {
    *ram_ptr = uart_get_byte();
    ram_ptr++;
}
```

A palavra-chave `volatile` é usada para garantir que cada escrita seja realmente executada — sem isso, o compilador poderia otimizar o loop e fazer uma única escrita de 32 bits ou mesmo remover o loop completamente.

O offset de 2KB (`0x800`) foi escolhido para alinhar a aplicação do usuário a uma fronteira de setor/região de memória, separando-a claramente da área do bootloader.

#### Salto para a Aplicação do Usuário

Após gravar todos os bytes, o bootloader transfere o controle para a aplicação usando um ponteiro de função:

```c
void (*user_app)() = (void (*)())USER_APP_BASE;
user_app();
```

Esta técnica funciona porque:

1. O binário da aplicação foi compilado/linkado para executar a partir do endereço `0x80000800`, então seus endereços absolutos são válidos.
2. A aplicação tem sua própria função `main()`, que será chamada implicitamente quando o ponteiro for invocado.
3. A pilha não precisa ser reconfigurada — a aplicação pode usar a mesma pilha existente (pressupondo que não há conflito de uso).

Se a aplicação retornar (situação anormal), o bootloader entra em loop infinito.

### Persistência no Cartão microSD

Desde a v1.4.0, o bootloader também guarda um programa no cartão microSD, como a flash de um microcontrolador (detalhes em [Cartão microSD](../perifericos/sd.md)):

- A magic word passa a ter um **prazo de ~1 s** (medido pelo `mtime` do CLINT). Sem upload nesse tempo, o bootloader tenta carregar o programa gravado no cartão; sem cartão ou sem programa válido, volta a esperar pela UART sem prazo, como antes.
- O **bit 31 do tamanho** pede a gravação no cartão (`upload.py --save` ou `make upload SAVE=1`). Os carregadores que não o usam (GUI-TCC, Eureka) continuam só carregando na RAM.
- Um upload de **tamanho 0 com o bit 31** apaga o programa do cartão (`make sd-erase`); o bootloader volta a esperar um programa.
- As mensagens do cartão (`SD: gravado`, `SD: sem cartao`...) saem antes do `>`, e o `upload.py` as mostra.

A pilha do bootloader fica nos 2 KB abaixo do app (`_stack_start = 0x80000800` em `boot.ld`), junto do bloco de trabalho do cartão: carregar um programa grande não sobrescreve a pilha. O bootloader é compilado com `-Os` e `--gc-sections`; desde a imagem segmentada ele tem 4,6 KB, e a Boot ROM passou de 4 para 8 KB (+1 BRAM36).

### Imagem segmentada (programas com partes na DDR2)

Um programa dividido entre a RAM e a DDR2 (`link_ddr2.ld`, escolhido pelo `make sw-fpga` quando o programa não cabe na RAM) tem segmentos na RAM (`0x8000_0800`) e na DDR2 (`0xC000_0000`). Um binário contíguo das duas regiões teria 1 GB de zeros no meio, então o `make sw-fpga` gera o `.bin` com o `tools/mkimage.py`, que lê os segmentos do ELF (`PT_LOAD`):

- **Programa só na RAM:** o binário de sempre, igual ao do `objcopy -O binary`.
- **Programa com segmentos fora da RAM:** a imagem segmentada, com palavras de 32 bits em *little endian*:

| Campo | Conteúdo |
|---|---|
| `"RVIM"` | identifica a imagem |
| entrada | endereço de `_start` |
| número de segmentos | até 8 |
| para cada segmento | endereço, tamanho (múltiplo de 4), soma e os dados |

O protocolo da UART não muda: a imagem vai como um programa qualquer, e o bootloader olha a primeira palavra. Se for `"RVIM"`, ele grava cada segmento direto no endereço dele e confere a soma (a mesma soma com rotação do cartão). Senão, carrega o binário em `0x8000_0800`, como sempre. Antes de gravar um segmento, ele confere o destino:
- na RAM, só depois da área dele (`0x8000_0800` em diante);
- na DDR2, só se a placa a tiver (bit da DDR2 no `FEATURES` do `sysid`) e depois da calibração (bit 0 do `STATUS`).

Um segmento recusado (por exemplo, uma imagem da Nexys A7 enviada à Nexys 4) imprime `segmento invalido`, e o bootloader volta a esperar um programa. No cartão, a imagem é gravada como chegou (o bootloader a remonta a partir da memória), e o `sd_image.py` grava os dois tipos de arquivo.

O `make sw-fpga` também gera `<programa>.img`, sempre como imagem segmentada (`mkimage.py --segmentada`), mesmo para um programa só na RAM. É o formato do `/boot/app.img` do estágio 2.

### Boot em dois estágios (programa na FAT do cartão)

Na Nexys A7, o programa também pode ficar como um arquivo na FAT do cartão, `/boot/app.img`. Para trocá-lo, basta copiar outro `.img` para o cartão no computador, como se faz com a *flash* de uma placa de desenvolvimento. Os blocos fixos guardam um **estágio 2**, que lê a FAT. A Boot ROM (estágio 1) não muda: ela carrega o estágio 2 como carregaria qualquer imagem segmentada.

1. **Estágio 1** (Boot ROM): espera ~1 s pela UART e, sem programa, carrega o que está nos blocos fixos do cartão. Com o estágio 2 ali, ele vai para o último 1 MB da DDR2, que o `link_ddr2.ld` deixa livre.
2. **Estágio 2** (`sw/platform/boot2/boot2.c`, ligado com `boot2.ld`, ~23 KB):
    1. escreve `[BOOT2]` e espera ~1 s pela UART, no mesmo protocolo do estágio 1;
    2. sem programa pela UART, monta a FAT (partição 1) e carrega `/boot/app.img`, segmento a segmento, direto nos endereços, conferindo a soma de cada um;
    3. executa `fence.i` e salta para a entrada.
3. **Sem cartão, sem FAT ou sem `/boot/app.img` válido**, o estágio 2 espera pela UART, como o estágio 1.

| Comando | O que faz |
|---|---|
| `make boot2-sd` | Grava o estágio 2 nos blocos fixos do cartão, pelo estágio 1 (`upload.py --save-boot`) |
| `make upload SW=<programa> SAVE=1` | Com o estágio 2 no cartão, o `upload.py` espera o `[BOOT2]` e manda o programa a ele, que o grava como `/boot/app.img`. Sem o estágio 2, grava nos blocos fixos, como antes |
| `make sd-erase` | Com o estágio 2: apaga `/boot/app.img`. Sem ele: apaga os blocos fixos |
| `upload.py --erase-boot` | Apaga os blocos fixos (remove o estágio 2) |
| copiar `build/fpga/bin/<programa>.img` como `/boot/app.img` | Troca o programa pelo computador |

O estágio 2 grava `/boot/app.new` e o renomeia por cima de `app.img`: um corte no meio deixa o programa antigo. Na Nexys 4, sem DDR2, o estágio 2 não roda (o estágio 1 recusa os segmentos dele), e o programa fica nos blocos fixos, como antes.

**Verificação.** Com o estágio 2 compilado para o disco na DDR2 (`make boot2 APP_DEFS=-DDISCO_RAM`) e enviado pela UART, os dois caminhos funcionaram na placa: um programa enviado com `--save` foi gravado como `/boot/app.img` e executado, e, no reset seguinte, o estágio 2 o carregou da FAT. Foram testados o `sysid_test`, só na RAM, e o `rtos_hal` com `MEM=ddr2`, dividido entre a RAM e a DDR2.

Depois, no cartão formatado pelo `sd_formatar`, a volta inteira também funcionou: `make boot2-sd`, depois `upload.py --save` (o programa foi para `/boot/app.img`) e um reset sem nada pela UART. A placa passou pela Boot ROM e pelo estágio 2 e executou o programa, com os mesmos dois programas. Do reset ao programa, foram 2,2 s, quase todos nas duas esperas de ~1 s pela UART. O `make sd-erase` apagou `/boot/app.img`, e o estágio 2 passou a esperar pela UART.

A cópia pelo computador também foi conferida. Como a máquina de teste não tem leitor de cartão, um programa na placa expôs os blocos do cartão pela UART. No computador, o pyfatfs, uma implementação de FAT independente do FatFs, copiou o `rtos_teste.img` (ligado com `MEM=ddr2`) como `/boot/app.img`, gravando só os 50 blocos que mudaram. No reset seguinte, o estágio 2 carregou o arquivo, o `rtos_teste` passou, e o FatFs da placa continuou lendo e escrevendo na FAT.

---

## Resumo do Fluxo de Boot

O processo completo pode ser visualizado como uma cascata de estágios:

1. **Reset Hardware**: O processador inicia no endereço de boot definido pelo hardware do SoC (conforme descrito na seção 1.1).

2. **Startup Assembly** (crt0.s/start.s):
    - Inicializa `sp` para o topo da RAM
    - Opcionalmente limpa `.bss`
    - Chama `main()`

3. **Bootloader C** (boot.c):
    - Espera magic word via UART por ~1 s
    - Recebeu: recebe o tamanho e grava o binário na RAM a partir de `0x80000800` (e no cartão SD, se pedido)
    - Não recebeu: carrega o programa do cartão SD, se houver um válido; senão, espera pela UART
    - Salta para o endereço da aplicação

3b. **Estágio 2** (boot2.c, opcional, na Nexys A7): quando o que está no cartão é o estágio 2, ele carrega `/boot/app.img` da FAT e salta para ele.

4. **Aplicação do Usuário**:
    - Executa a partir de `main()`
    - Pode usar a pilha pré-configurada e acessar periféricos normalmente

Esta arquitetura de boot em dois estágios — startup mínimo em Assembly seguido de bootloader completo em C — é um padrão amplamente adotado em sistemas embarcados porque equilibra a necessidade de código de inicialização robusto com a flexibilidade de um ambiente de programação de alto nível para a lógica de boot.