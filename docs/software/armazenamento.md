# Armazenamento no cartão microSD

O cartão microSD faz o papel da *flash* de um microcontrolador: guarda arquivos que o computador também lê e dados que sobrevivem ao reinício. São duas partições, cada uma com um sistema de arquivos:

| Partição | Sistema de arquivos | Para quê |
|---|---|---|
| 1 | **FAT** ([FatFs](https://elm-chan.org/fsw/ff/) R0.16) | Arquivos trocados com o computador: dados, *logs* em CSV, o programa do boot (`/boot/app.img`, carregado pelo [estágio 2](boot.md#boot-em-dois-estagios-programa-na-fat-do-cartao)) |
| 2 | **LittleFS** ([littlefs](https://github.com/littlefs-project/littlefs) v2.11.3) | Configurações e dados que não podem se corromper numa queda de energia |

**Por que dois:** o computador só lê a FAT, mas uma escrita interrompida pode corromper a FAT. O LittleFS copia os metadados antes de alterá-los (*copy-on-write*), e uma escrita interrompida deixa o arquivo como estava ou como ficaria, nunca pela metade. Os dados que precisam sobreviver ficam nele.

## Organização do cartão

| Faixa | Conteúdo | Visível no computador |
|---|---|---|
| bloco 0 | MBR (tabela de partições) | — |
| blocos 1 a 8191 (4 MB) | área do boot, em blocos fixos: o programa ou o estágio 2 do boot, gravados pelo *bootloader* ([Cartão microSD](../perifericos/sd.md#formato-no-cartao)) | não |
| partição 1, a partir de 4 MB | FAT32 (FAT16 ou FAT12 em cartões pequenos) | sim |
| partição 2, no fim (16 MB) | LittleFS, tipo `0xDA` no MBR, blocos lógicos de 4 KB | não |

### Preparar o cartão

As duas formas apagam o cartão a partir de 4 MB e mantêm a área do boot:

```bash
make upload SW=sd_formatar        # pela placa: pede para digitar FORMATAR no monitor serial
sudo python3 tools/sd_image.py /dev/sdX --formatar     # pelo computador, com o cartão num leitor
```

O `sd_image.py` cria a tabela e a FAT (pelo `mkfs.fat`) e deixa o LittleFS em branco; a placa o formata na primeira montagem. Os dois caminhos foram conferidos um contra o outro: a placa monta a imagem feita no computador, e o `fsck.fat` aceita a feita pela placa.

**Cartões falsificados.** Há cartões que anunciam mais memória do que têm (o registrador CSD mente). O usado nos testes anuncia 32 GB e só lê ~250 MB: acima disso, o cartão responde "fora da faixa". O `hal_sd` confere o estado do cartão (`CMD13`) depois de cada leitura e escrita, então um acesso além do que existe vira erro, e não dados errados. A formatação pela placa usa só o que o cartão lê de verdade (`fs_capacidade_real`).

## Pilha de *software*

| Camada | Arquivo | O que faz |
|---|---|---|
| Aplicação | o programa | API da FatFs (`f_open`, `f_printf`...), do LittleFS e do chave-valor |
| Chave-valor e relógio | `sw/platform/fs/kv.c`, `relogio.c` | `kv_set`/`kv_get` e a hora guardada no LittleFS |
| Partições | `sw/platform/fs/fs.c`, `diskio.c` | MBR, montagem e formatação, ligação da FatFs e do LittleFS ao disco |
| Sistemas de arquivos | `sw/third_party/fatfs/`, `littlefs/` | as bibliotecas, sem modificações, com as licenças (BSD de 1 e de 3 cláusulas) |
| Dispositivo de blocos | `sw/platform/bsp/hal/hal_sd.c` | blocos de 512 bytes, vários por comando (`CMD18`, `CMD25`), com CRC |
| *Hardware* | `rtl/perips/sd/sd_spi.vhd` | o controlador SPI do cartão |

O `makefile` liga a FatFs, o LittleFS e o `sw/platform/fs/` a um programa que inclui `fs.h`, `fs_exemplo.h`, `kv.h`, `relogio.h`, `ff.h` ou `lfs.h`. Os outros programas não mudam. Também liga a libc (picolibc) e a libgcc, para as poucas funções que as bibliotecas usam (`strlen`, `__clzsi2`, divisão de 64 bits).

### Concorrência

A FatFs e o LittleFS dividem o mesmo SPI. Três *mutexes* da HAL (`hal_os`) cuidam disso:

- **FatFs:** `FF_FS_REENTRANT`, um *mutex* por volume;
- **LittleFS:** `LFS_THREADSAFE`, com os ganchos de `lock` e `unlock`;
- **`hal_sd`:** cada comando ao cartão.

Com o FreeRTOS, são *mutexes* do *kernel*; sem ele, não fazem nada. O `rtos_sd` confere isso: duas tarefas usam a FAT e o LittleFS ao mesmo tempo, intercaladas, e no fim o CSV e o contador estão completos.

### Configuração

| Item | Valor |
|---|---|
| FatFs | nomes longos em UTF-8 (buffer na pilha: ~0,5 KB por chamada), `f_printf` e `f_gets`, `f_mkfs`, página de código 850, até 4 arquivos abertos |
| LittleFS | blocos de 4 KB, leitura e escrita de 512 bytes, `block_cycles` 500, sem `malloc`, sem mensagens |
| Pilha das tarefas | 4 KB para quem usa a FAT: o `FIL` tem o próprio setor (512 bytes), e o nome longo vai na pilha |
| SPI | 12,5 MHz. A 25 MHz, o controlador amostra o MISO antes de o cartão mudá-lo, e as leituras chegam com o CRC errado |

## API

### Partições (`fs.h`)

```c
#include "fs.h"

int r = fs_montar();                      // FS_OK, FS_SEM_CARTAO, FS_SEM_FORMATO, FS_ERRO_FAT, FS_ERRO_LFS
FIL f;
f_open(&f, "/log.csv", FA_WRITE | FA_OPEN_APPEND);   // FAT: a API da FatFs
f_printf(&f, "%d,%d\n", amostra, valor);
f_close(&f);

fs_lfs_arq_t a;                           // LittleFS: o arquivo leva o próprio buffer (sem malloc)
fs_lfs_abrir(&a, "/config", LFS_O_RDWR | LFS_O_CREAT);
lfs_file_write(&fs_lfs, &a.arq, dados, n);
lfs_file_close(&fs_lfs, &a.arq);
```

`fs_formatar(mb)` cria as partições (LittleFS de `mb` MB), e `fs_usar(fs_disco_ram(base, blocos))` troca o cartão por um disco na memória: os testes usam um disco na DDR2, acessado só pelo DMA. O DMA não aloca linhas na *cache* da DDR2, então as escritas vão direto à memória e sobrevivem a um reset da CPU, como as de um cartão a uma queda de energia.

### Chave-valor (`kv.h`)

Equivale ao NVS do ESP32. Cada chave é um arquivo em `/kv/` no LittleFS. `kv_set` grava o valor num arquivo novo e o renomeia por cima do antigo, então uma queda de energia deixa o valor antigo ou o novo.

```c
uint32_t n = kv_get_u32("inicios", 0) + 1;
kv_set_u32("inicios", n);
kv_set("nome", "placa", 5);
int t = kv_get("nome", buf, sizeof buf);  // tamanho, ou KV_NAO_EXISTE
```

### Relógio (`relogio.h`)

A placa não tem relógio com bateria. O relógio por software conta pelo `mtime` do CLINT a partir de uma hora acertada (pela UART, por exemplo). `relogio_salvar` guarda a hora no LittleFS, e `relogio_iniciar` a recupera depois de um reinício, atrasada pelo tempo em que a placa ficou desligada. A FatFs usa esse relógio na data dos arquivos.

## Exemplos

| Programa | O que mostra |
|---|---|
| `sd_formatar` | Prepara o cartão (pede confirmação) |
| `sd_arquivos` | Acrescenta linhas a `/log.csv`, lista a raiz e mostra `/LEIAME.TXT` criado no computador |
| `sd_kv` | Conta os inícios da placa e guarda um nome digitado pela UART |
| `sd_relogio` | Acerta a hora pela UART, mostra e recupera depois do reset |
| `rtos_sd` | FAT e LittleFS em duas tarefas do FreeRTOS |

Todos rodam sem cartão, num disco na DDR2, com `make upload SW=<programa> APP_DEFS=-DDISCO_RAM` (só na Nexys A7).

## Verificação e medidas

Na Nexys A7, com o cartão do slot (só leitura, ou escrita com o conteúdo restaurado) e com o disco na DDR2:

| Teste | O que confere | Resultado |
|---|---|---|
| `sd_test` | `hal_sd` no cartão: inicialização, MBR, capacidade real, leitura de 1 MB, escrita de 32 KB em vários blocos e em um, conteúdo restaurado | leitura 841 KB/s, escrita 786 KB/s |
| `fs_test` | FAT (arquivo de 64 KB, CSV, data, listagem), LittleFS, chave-valor, a virada do ano no relógio e a remontagem | FAT 6,0 MB/s na escrita e 6,7 MB/s na leitura, LittleFS 1,25 MB/s (disco na DDR2) |
| `fs_test` + computador | a partição FAT baixada pela UART: `fsck.fat` sem erros, conteúdo e data conferidos; um arquivo gravado no computador e lido pela placa | os dois sentidos |
| `lfs_queda_test` | 24 resets da CPU em momentos aleatórios, no meio das escritas | nenhuma perda: tudo o que foi anunciado como gravado continuou lá, e o chave-valor nunca ficou pela metade |
| `rtos_sd` | duas tarefas usando a FAT e o LittleFS ao mesmo tempo | 40 linhas e 40 gravações, intercaladas |

No cartão, a velocidade é a do SPI a 12,5 MHz com a CPU movendo cada byte e conferindo o CRC: um programa de 1 MB carrega em ~1,2 s. As evoluções possíveis são as do [plano](../soc/hierarquia-memoria.md#pilha-de-software): FIFO e DMA no controlador do cartão, amostragem do MISO no meio do bit (para os 25 MHz) ou um controlador SD nativo de 4 bits.
