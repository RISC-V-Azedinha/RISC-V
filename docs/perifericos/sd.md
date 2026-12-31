# Cartão microSD
## Visão Geral

O SoC usa o slot de microSD da placa (Nexys A7 ou Nexys 4) para **guardar um programa**, como a flash de um microcontrolador. Depois de gravado, a placa inicia com ele sozinha, sem o computador.

| Parte | Arquivo | Função |
| --- | --- | --- |
| Controlador SPI | `rtl/perips/sd/sd_spi.vhd` | Transfere bytes com o cartão (modo SPI do cartão, SPI modo 0) |
| Bootloader | `sw/platform/bootloader/boot.c` | Inicializa o cartão, grava e carrega o programa |
| Driver | `sw/platform/bsp/hal/hal_sd.c` | Dispositivo de blocos para os programas: vários blocos por comando, CRC nos dois sentidos ([Armazenamento](../software/armazenamento.md)) |
| Uploader | `tools/upload.py` | `--save` grava o programa no cartão; `--erase-sd` apaga |
| Estágio 2 do boot | `sw/platform/boot2/boot2.c` | Opcional, na Nexys A7: fica nos blocos fixos e carrega `/boot/app.img` da FAT ([Boot](../software/boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao)) |
| Gravação pelo computador | `tools/sd_image.py` | Grava o mesmo formato com o cartão num leitor USB |

**Nada muda para quem não usa o cartão.** Um upload normal (GUI-TCC, Eureka, `make upload`) só carrega na RAM, como antes; o cartão só é gravado quando o upload pede. Sem cartão no slot, a placa espera pela UART, como sempre.

## Fluxo de Boot

<figure class="ax-figura" markdown>
  ![Fluxo de boot com o cartão microSD](../assets/figuras/sd_boot.svg){ width="640" }
  <figcaption>Fluxo do bootloader: um programa pela UART tem prioridade e pode ser gravado no cartão; sem ele, o bootloader carrega o programa do cartão, se o cabeçalho for válido.</figcaption>
</figure>

Os carregadores (`upload.py`, GUI-TCC, Eureka, AXON-OS) resetam a placa pelo controlador de depuração e mandam a magic word cerca de 0,1 s depois do `[BOOT]`, dentro da janela de 1 s. Um programa gravado no cartão não atrapalha um upload novo.

O bootloader mostra o que aconteceu na UART:

| Mensagem | Significado |
| --- | --- |
| `SD: carregado` | Programa do cartão carregado; a seguir vem a saída do programa |
| `SD: sem cartao` | Cartão ausente ou não respondeu à inicialização |
| `SD: sem programa` | Cartão sem cabeçalho válido (nunca gravado ou apagado) |
| `SD: checksum invalido` | O programa no cartão não confere com o cabeçalho; não é executado |
| `SD: gravado` / `ja gravado` | Upload com `--save`: programa gravado (ou igual ao que já estava) |
| `SD: sem espaco antes da particao` | O programa não cabe antes da primeira partição; nada foi gravado |
| `SD: apagado` | `--erase-sd`: cabeçalho apagado |

## Uso

```bash
make upload SW=blink SAVE=1        # envia, grava no cartão e executa
make sd-erase                      # apaga: a placa volta a esperar pela UART no boot
make boot2-sd                      # grava o estágio 2 do boot: daí em diante, SAVE=1 grava /boot/app.img na FAT

# Pelo computador, com o cartão num leitor (o dispositivo é o cartão inteiro, não a partição)
sudo python3 tools/sd_image.py /dev/sdX build/fpga/bin/blink.bin
sudo python3 tools/sd_image.py /dev/sdX --erase
```

Gravar de novo o mesmo programa não reescreve o cartão (`SD: ja gravado`).

## Formato no Cartão

Sem sistema de arquivos: blocos fixos de 512 bytes, logo depois do MBR.

| Bloco | Conteúdo |
| --- | --- |
| 0 | MBR do cartão (nunca escrito) |
| 1 | Cabeçalho: `"RVSD"` (`0x44535652`), tamanho em bytes, checksum, `~"RVSD"` (little endian) |
| 2... | O programa (até 254 KB, 508 blocos) |

O checksum é uma soma com rotação, palavra a palavra: `sum = rotl(sum, 1) + palavra`.

Cartões formatados pelo padrão da SD Association deixam livre o começo do cartão: a primeira partição começa no bloco 8192 (4 MB). Por isso o cartão continua funcionando normalmente no computador. Há cartões que vêm com a partição no bloco 32 (o cartão dos testes, por exemplo): sobram só 31 blocos, programas de até ~15 KB. Nesse caso, ou o cartão é reparticionado com a partição em 4 MB, ou vira um cartão dedicado ao SoC, apagando a tabela de partições (zerar o bloco 0: `sudo dd if=/dev/zero of=/dev/sdX bs=512 count=1 conv=fsync`). Antes de gravar, o bootloader (e o `sd_image.py`) lê a tabela de partições e **recusa** se o programa invadir a primeira partição, ou se o cartão tiver um FAT direto no bloco 0, sem tabela de partições.

A gravação primeiro apaga o cabeçalho, depois grava o programa e só no fim grava o cabeçalho novo: se a energia cair no meio, o cartão fica sem programa, nunca com um programa pela metade.

## O controlador SPI

### Pinos

| Sinal do SoC | Pino (A7 e Nexys 4) | Sinal do cartão |
| --- | --- | --- |
| `SD_SCK_o` | B1 | SCK |
| `SD_CMD_o` | C1 | CMD (MOSI) |
| `SD_DAT0_i` | C2 | DAT0 (MISO), com pull-up |
| `SD_DAT_o(3)` | D2 | DAT3 (CS, ativo em nível baixo) |
| `SD_DAT_o(2..1)` | F1, E1 | DAT2, DAT1 (sem uso no modo SPI, em nível alto) |
| `SD_RESET_o` | E2 | Alimentação do cartão (1 = desligado) |
| `SD_CD_i` | A1 | Detecção do cartão (0 = cartão no slot), com pull-up |

### Registradores (`0x1000_3000`)

| Offset | Nome | Acesso | Descrição |
| --- | --- | --- | --- |
| `0x00` | `DATA` | RW | Escrita: envia o byte (ignorada com `BUSY`); leitura: último byte recebido |
| `0x04` | `CTRL` | RW | Bit 0 `CS`: 1 = cartão selecionado; bit 1 `PWR`: 1 = cartão alimentado |
| `0x08` | `DIV` | RW | `f_SCK = f_clk / (2 (DIV + 1))`, com `f_clk` = 100 MHz; após o reset, o valor que dá 400 kHz (124 a 100 MHz); mínimo 1 |
| `0x0C` | `STATUS` | RO | Bit 0 `BUSY`: transferência em curso; bit 1 `CD`: cartão no slot |

O controlador só move bytes; os comandos do cartão ficam no software. Cada transferência é full duplex: o byte escrito em `DATA` sai pelo MOSI enquanto o byte do cartão entra pelo MISO.

```c
uint8_t spi(uint8_t b) {
    SD_REG_DATA = b;
    while (SD_REG_STATUS & SD_STATUS_BUSY);
    return SD_REG_DATA;
}
```

No SPI modo 0, o SCK fica em 0 em repouso, o cartão amostra o MOSI na subida e muda o MISO na descida. O controlador amostra o MISO na subida, a partir de um registrador (por isso `DIV` mínimo 1). O bootloader inicializa o cartão a 400 kHz, como manda a especificação, e depois passa para 12,5 MHz (`DIV = 3`). Nessa velocidade o tempo é dominado pela CPU, não pelo SPI.

### Inicialização do Cartão (Modo SPI)

| Passo | Comando | Resposta esperada |
| --- | --- | --- |
| Liga o cartão, espera 20 ms, 80 clocks sem CS | - | - |
| Entra no modo SPI | `CMD0` | `0x01` (ocioso) |
| Versão do cartão | `CMD8` `0x1AA` | Sem "comando ilegal" + eco `0x1AA` (SD v2); "comando ilegal" = SD v1 |
| Sai do estado ocioso (até 1 s) | `CMD55` + `ACMD41` (`HCS` nos cartões v2) | `0x00` |
| Tipo de endereço | `CMD58` | Bit `CCS` do OCR: 1 = SDHC/SDXC (endereço em blocos) |
| Blocos de 512 bytes (só cartões antigos) | `CMD16` 512 | `0x00` |

Leitura de bloco: `CMD17`, espera o token `0xFE`, 512 bytes e 2 de CRC. Gravação: `CMD24`, token `0xFE`, 512 bytes, 2 de CRC, resposta `xxx00101` (aceito) e espera o cartão soltar o MISO (ocupado em 0). Todas as esperas têm limite de tempo pelo `mtime` do CLINT, então um cartão ausente ou com defeito nunca trava o boot.

**CRC.** Pela especificação, no modo SPI o cartão só confere o CRC do `CMD0` e do `CMD8`. Na prática há cartões que conferem tudo: o SanDisk Ultra microSDHC de 32 GB usado nos testes recusa o `ACMD41` sem CRC (R1 `0x08`) e os blocos gravados sem CRC (resposta `0x0B`). Por isso o bootloader manda o CRC7 certo em todos os comandos e o CRC16-CCITT em todos os blocos gravados (o CRC dos blocos lidos não é conferido). O mesmo cartão também responde `0x00` ao `CMD8`, em vez de `0x01`: o bootloader considera SD v2 qualquer resposta sem o bit de "comando ilegal".

Medido na Nexys A7 com esse cartão: inicialização + gravação de 5 KB em 65 ms; inicialização + leitura em 51 ms (a inicialização inclui 40 ms de espera da alimentação).

### O driver dos programas (`hal_sd`)

O `hal_sd` parte do código do *bootloader* e acrescenta o que um sistema de arquivos precisa:

- **Vários blocos por comando:** `CMD18` na leitura (com `CMD12` no fim) e `ACMD23` + `CMD25` na escrita. O último bloco do cartão é lido sempre com `CMD17`, porque o `CMD18` lê adiante.
- **CRC16 também nas leituras:** um bloco com o CRC errado é lido de novo, até 3 vezes.
- **Estado depois de cada comando (`CMD13`):** um erro de gravação, ou uma leitura além do que o cartão tem, vira erro em vez de dados errados. Sem isso, o erro "fora da faixa" fica guardado no cartão e faz o comando seguinte ser recusado (R1 `0x40`).
- **Capacidade** pelo registrador CSD, e um *mutex* da HAL em cada operação.

Medido no cartão do slot (`sd_test`): leitura de 841 KB/s e escrita de 786 KB/s em lotes de 32 KB.

**SPI a 25 MHz (`DIV = 1`) não funciona.** O controlador amostra o MISO de um registrador, 10 ns antes da subida do SCK. A 25 MHz, isso fica a 10 ns da descida em que o cartão muda o MISO, menos que o atraso de saída do cartão (até 14 ns) somado aos dos pinos. A leitura do CSD já chega com o CRC errado. O `hal_sd` usa 12,5 MHz (`DIV = 3`), como o *bootloader*. Para chegar aos 25 MHz, o controlador teria de amostrar o MISO mais tarde, perto da subida seguinte.

## Verificação

`make test-unit-sd_spi` usa um modelo de cartão (subordinado SPI modo 0) no testbench:

| Teste | O que confere |
| --- | --- |
| `test_reset` | Cartão desligado, CS alto, SCK em 0, MOSI em 1, `DIV = 124` |
| `test_ctrl_and_card_detect` | `PWR` e `CS` nos pinos; `CD` segue o pino de detecção |
| `test_transfer` | Um byte em cada sentido, com o período do SCK programado |
| `test_write_while_busy` | Escrita em `DATA` durante a transferência é ignorada |
| `test_random_stream` | 64 bytes aleatórios nos dois sentidos, com `DIV` de 1 a 9 |

Na placa, o `sd_test` confere o `hal_sd` no cartão do slot sem perder nada: lê o MBR, procura a capacidade real, mede a leitura de 1 MB e grava 32 KB nos últimos blocos legíveis, confere e restaura o conteúdo original.
