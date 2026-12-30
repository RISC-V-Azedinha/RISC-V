# Controlador de depuração

## Visão Geral

O **controlador de depuração** dá ao computador acesso ao processador sem nada no programa: nenhum código de monitor, nenhuma instrução a mais. Pela mesma UART do console, ele:

- **pausa**, **retoma** e executa **passo a passo**;
- **lê e escreve** os registradores e o PC, e **lê** os CSRs;
- **lê e escreve a memória**, com o mesmo mapa que a CPU enxerga (RAM, Boot ROM e periféricos);
- para em até **quatro *breakpoints* de *hardware***, em **dois *watchpoints*** (leitura ou escrita numa palavra da memória) e no **`ebreak`**, quando o depurador está conectado;
- **reinicia** o SoC, rodando ou parado, num endereço de boot escolhido.

Com isso, o [`gdbserver.py`](#depuracao-com-o-gdb) põe o GDB para funcionar: `load`, `break`, `next`, `print` e `info registers`, no terminal, no VS Code ou pelo `pio debug`.

A UART é **multiplexada pelo sinal RTS**: com RTS em um nível, ela fala com o SoC (o programa); no outro, com o controlador de depuração.

---

## Interface de Comunicação e Protocolo

### Multiplexação Física UART (Y-Split)

O Debug Controller utiliza uma técnica de multiplexação física baseada no sinal RTS da UART para determinar o destino dos dados:

<figure class="ax-figura" markdown>
  ![Multiplexação da UART pelo RTS](../assets/figuras/debug_mux.svg){ width="560" }
  <figcaption>Multiplexação da UART do USB pelo sinal RTS, em <code>soc_top.vhd</code>: com RTS = 0, o computador conversa com a UART do SoC; com RTS = 1, com o controlador de depuração.</figcaption>
</figure>

**Comportamento do RTS:**

- **RTS = 0 (ativo)**: O canal UART é roteado para o SoC. O Debug Controller ignora comandos recebidos.
- **RTS = 1 (repouso)**: O canal UART é roteado para o Debug Controller. O SoC fica "surdo" (recebe 1 lógico constante).

O TX segue a mesma regra, com uma exceção: enquanto a CPU está parada pelo depurador, a saída serial também vem do controlador de depuração, mesmo com RTS = 0, para que as respostas cheguem ao computador. Essa multiplexação fica no `soc_top.vhd`, fora do controlador, e custa apenas alguns multiplexadores nos pinos.

### Sequência de Handshake

Antes de qualquer operação de depuração, o host deve iniciar uma sequência de handshake para ativar o modo debug:

| Passo | Byte | Descrição |
|-------|------|-----------|
| 1 | `0xCA` | Magic byte inicial |
| 2 | `0xFE` | Confirmação protocolo |
| 3 | `0xBA` | Confirmação versão |
| 4 | `0xBE` | Ativação do modo debug |

A máquina de estados do controlador reconhece a sequência byte a byte: a cada byte esperado, avança um estado (`WAIT_FE`, `WAIT_BA`, `WAIT_BE`); qualquer byte diferente a devolve a `IDLE`. Assim, os dados comuns que o programa troca com o computador pela UART dificilmente ativam o depurador por acaso. Completada a sequência, o controlador pausa a CPU na próxima busca de instrução (ver [Pausa limpa](#estrategia-armed_wait_fetch)).

### Formato do Protocolo de Comandos

Após a ativação do modo debug, os seguintes comandos estão disponíveis:

| Opcode | Hexa | Função | Payload |
|--------|------|--------|---------|
| `CMD_RESUME` | `0x02` | Retoma execução | Nenhum |
| `CMD_STEP` | `0x03` | Executa 1 instrução | Nenhum |
| `CMD_RESET_RUN` | `0x04` | Reinicia o SoC e deixa a CPU executar | Nenhum |
| `CMD_SET_BKP` | `0x05` | Configura breakpoint | 4 bytes (endereço) |
| `CMD_CLR_BKP` | `0x06` | Remove todos os *breakpoints* | Nenhum |
| `CMD_RESET_HALT` | `0x08` | Reinicia o SoC com a CPU parada | Nenhum |
| `CMD_SET_BOOT` | `0x09` | Define o endereço de boot do próximo reinício (`0x0000_0000`, a ROM, volta ao bootloader) | 4 bytes (endereço) |
| `CMD_CLR_REGS` | `0x0A` | Zera o banco de registradores | Nenhum |
| `CMD_READ_REG` | `0x10` | Dump de registradores | Nenhum; responde 33 palavras (x0 a x31 e o PC) |
| `CMD_WRITE_REG` | `0x11` | Escreve um registrador (índice 32: o PC) | 1 byte (índice) e 4 bytes (valor); responde `00` |
| `CMD_READ_CSR` | `0x12` | Lê um CSR | 2 bytes (endereço do CSR); responde 4 bytes |
| `CMD_READ_MEM` | `0x13` | Lê *n* palavras a partir de um endereço | 4 bytes (endereço) e 2 bytes (*n*); responde 4*n* bytes e o status |
| `CMD_WRITE_MEM` | `0x14` | Escreve *n* palavras com uma máscara de bytes | 4 bytes (endereço), 2 bytes (*n*), 1 byte (máscara) e 4*n* bytes; responde o status |
| `CMD_STATUS` | `0x16` | Motivo da última parada | Nenhum; responde 1 byte (tabela abaixo) |
| `CMD_SET_EBREAK` | `0x17` | Liga (`01`) ou desliga (`00`) a parada no `ebreak` | 1 byte |
| `CMD_SET_HWBP` | `0x18` | *Breakpoint* *i* (0 a 3) num endereço | 1 byte (*i*) e 4 bytes (endereço) |
| `CMD_CLR_HWBP` | `0x19` | Remove o *breakpoint* *i* | 1 byte (*i*) |
| `CMD_SET_WATCH` | `0x1A` | *Watchpoint* *i* (0 ou 1) numa palavra | 1 byte (*i*), 1 byte (tipo: `01` escrita, `02` leitura, `03` os dois) e 4 bytes (endereço) |
| `CMD_CLR_WATCH` | `0x1B` | Remove o *watchpoint* *i* | 1 byte (*i*) |

Valores de vários bytes vão do menos para o mais significativo (*little-endian*). Os comandos de memória alinham o endereço em 4 bytes e respondem, no fim, um byte de status: `00`, ou `01` se algum acesso terminou com erro de barramento (endereço sem memória nem periférico). Um comando desconhecido é ignorado, então o `upload.py` pode mandar os comandos novos (para desfazer o que uma sessão do GDB deixou) também a um *bitstream* antigo.

| `CMD_STATUS` | Motivo da parada |
|---|---|
| `01` | Pedido do depurador (sequência mágica) |
| `02` | Passo concluído |
| `03` | *Breakpoint* de *hardware* |
| `04` | `ebreak` (o PC fica no `ebreak` + 4; o `gdbserver.py` o volta para o `ebreak`) |
| `05` | Reinício parado (`CMD_RESET_HALT`) |
| `i6` | *Watchpoint* *i* (o índice nos 4 bits de cima: `06`, `16`) |

### Máquina de Estados RX (Recepção Serial)

O controlador tem a sua própria UART, com a mesma estrutura da [UART do SoC](../perifericos/uart.md): o receptor espera o bit de início, aguarda meio período de bit para se alinhar ao centro dele, coleta os 8 bits de dado (do menos ao mais significativo) e confere o bit de parada.

---

## Controle de Execução (Halt, Resume e Step)

### Mecanismo de Pausa Não-Invasiva

O controlador pausa o processador pelo sinal `soc_en_o`, ligado à entrada `soc_en_i` do núcleo. Com `soc_en_i = 1`, a máquina de estados do núcleo avança normalmente; com `soc_en_i = 0`, ela simplesmente **não troca de estado**, e todos os registradores mantêm o valor. A pausa não altera nada no processador: ao liberar o sinal, a execução continua exatamente de onde parou.

### Estratégia ARMED_WAIT_FETCH

Parar o núcleo no meio de uma instrução deixaria o estado difícil de interpretar (um *store* pela metade, um `IR` já trocado). Por isso, depois de um comando de pausa, o controlador entra no estado `ARMED_WAIT_FETCH` e só baixa `soc_en_o` quando o núcleo sinaliza, por `is_fetch_stage_i`, que está na busca de uma nova instrução. A instrução em andamento termina, e a CPU para entre duas instruções, com o PC apontando para a próxima.

### Execução Passo a Passo (Step)

O passo a passo usa o mesmo sinal: o controlador libera a CPU (`soc_en_o = 1`), espera o núcleo **sair** da busca (estado `STEP_EXEC`) e, em seguida, espera que ele **volte** a uma busca (`STEP_FETCH`), quando pausa de novo. Entre as duas buscas, o núcleo executou exatamente uma instrução, qualquer que seja o número de ciclos que ela leve.

### Espera por interrupção (WFI)

Um núcleo parado num [`wfi`](../processador/interrupcoes.md#espera-por-interrupcao-wfi) não volta à busca até chegar uma interrupção, então a pausa e o passo a passo esperariam para sempre. Por isso, nos estados `ARMED_WAIT_FETCH`, `STEP_EXEC` e `STEP_FETCH`, o controlador ativa a saída `dbg_wake_o`, ligada à entrada `Dbg_Wake_i` da FSM do núcleo, que conta como motivo para acordar. Na prática, o `wfi` termina como um NOP: a pausa para o núcleo na instrução seguinte, e um passo sobre um `wfi` avança uma instrução, como manda a especificação de depuração do RISC-V.

### Breakpoints de hardware

Quatro comparadores olham o PC e param o núcleo antes que a instrução do endereço programado entre. A comparação é registrada, para ficar fora do caminho do `soc_en_o` (que congela a FSM do núcleo e é um dos caminhos mais longos do SoC): a busca leva pelo menos dois ciclos, porque a memória de instruções responde no ciclo seguinte ao pedido, então o PC é comparado no primeiro ciclo da busca e o núcleo congela no segundo, sem nada escrito. É o mesmo momento em que a pausa pedida pela sequência mágica congela o núcleo.

```vhdl
-- Registrado: o PC do ciclo anterior bate com algum breakpoint
for i in 0 to N_BKP-1 loop
    if r_bkp_en(i) = '1' and pc_i = r_bkp_addr(i) then v := '1'; end if;
end loop;
r_pc_match <= v;
r_fetch_q  <= is_fetch_stage_i;

-- Segundo ciclo da busca
s_bkp_match <= r_pc_match and r_fetch_q and is_fetch_stage_i and not r_bkp_bypass;
soc_en_o    <= '0' when (r_hit = '1' or s_bkp_match = '1') else r_soc_en;
```

**Saída do *breakpoint*.** Ao retomar, o PC ainda está no endereço do *breakpoint*, e a CPU pararia de novo no mesmo lugar. Por isso, `RESUME`, `STEP` e os reinícios limpam a parada e erguem um *bypass*, que desliga os comparadores até a instrução sair do estágio de busca.

### Watchpoints

Dois comparadores olham a **porta de dados do próprio núcleo** (antes do multiplexador que a empresta ao depurador, para não dispararem com os acessos dele). Quando um *load* ou *store* termina (`vld` e `rdy`) na palavra vigiada, e do tipo vigiado, o controlador marca a parada no ciclo seguinte (o acesso é registrado antes da comparação, porque o `rdy` chega tarde), e o núcleo congela na busca da instrução seguinte: o acesso já aconteceu, e o GDB mostra o valor antigo e o novo. Os comparadores ficam fora do caminho do núcleo, que só vê o `soc_en_o` registrado.

`CMD_CLR_BKP` também apaga os *watchpoints*.

### Parada no `ebreak`

Com `CMD_SET_EBREAK 01`, um `ebreak` deixa de gerar a exceção de *breakpoint*: a FSM do núcleo não escreve nada, volta à busca e avisa o controlador (`dbg_ebreak_o`), que congela o núcleo ali, como num *breakpoint* de *hardware*. É o equivalente ao bit `dcsr.ebreakm` da especificação de depuração do RISC-V, e é como o GDB põe quantos *breakpoints* quiser num programa na RAM: troca a instrução por um `ebreak` e a devolve depois. Sem o depurador conectado, o `ebreak` continua gerando a exceção (causa 3).

### Aviso de parada

Com a UART devolvida ao SoC (o programa rodando e imprimindo), o núcleo pode parar sozinho, num *breakpoint* ou num `ebreak`. O controlador espera o SoC terminar o byte que estava enviando e manda o byte `BB` ao computador, que retoma a UART (RTS), envia a sequência mágica e pergunta o motivo com `CMD_STATUS`.

---

## Injeção e Inspeção de Estado

### Registradores e PC

O banco de registradores tem uma **porta de leitura extra**, usada só pelo depurador: o controlador apresenta um endereço em `reg_addr_o` e recebe o valor em `reg_data_i`, sem interferir nas duas portas de leitura do caminho de dados. O PC é tratado como um 33º registrador (índice 32), escolhido por um multiplexador dentro do controlador.

O comando `READ_REG` (`0x10`) percorre os índices de 0 a 32 e transmite cada valor em 4 bytes: são 33 × 4 = **132 bytes**. Durante o envio, a CPU permanece parada.

Para escrever (`WRITE_REG`), o controlador usa a **porta de escrita do próprio banco**: com o núcleo parado não há *write-back*, e um multiplexador troca o `rd` e o dado da instrução pelos do depurador durante um ciclo. O PC tem uma entrada de escrita do depurador no seu registrador.

### CSRs

Os CSRs são lidos pela mesma porta das instruções `csrr`: com o núcleo parado, o depurador escreve o endereço do CSR no campo da instrução (`IR[31:20]`), que o banco de CSRs já usa como endereço, e o valor sai no ciclo seguinte. O IR é recarregado na próxima busca, e o caminho do `csrr` fica sem nenhum multiplexador a mais. Não há escrita de CSRs pelo depurador.

### Memória

O depurador **empresta a porta de dados do núcleo**. Parado no estágio de busca, o núcleo não tem nenhum acesso a dados em andamento; enquanto o controlador executa um `READ_MEM` ou `WRITE_MEM`, o `soc_top` liga a entrada de dados do roteador da CPU ao depurador, em vez do núcleo:

```vhdl
s_rt_dmem_addr <= s_dbg_mem_addr when s_dbg_mem_sel = '1' else s_cpu_dmem_addr;
-- ... o mesmo para o dado, a máscara de bytes e o vld
```

O depurador vê, assim, **o mesmo mapa de memória da CPU**, com a mesma interface (pedido estável até `rdy`, erro junto com `rdy`): a RAM pela porta direta e os periféricos pelo *crossbar* AXI4-Lite, sem um quarto gerenciador no barramento. O custo é um multiplexador de 69 bits na entrada do roteador.

A leitura de um periférico pelo depurador tem os mesmos efeitos da leitura pela CPU: ler o dado da UART, por exemplo, tira um byte da fila. Os periféricos que param junto com o núcleo (o `mtime` do CLINT, o DMA e o processador de comandos da NPU) continuam respondendo ao barramento.

---

## Diagrama de Arquitetura

<figure class="ax-figura" markdown>
  ![Arquitetura do controlador de depuração](../assets/figuras/debugger.svg){ width="680" }
  <figcaption>Caminho da depuração: o GDB fala com o <code>gdbserver.py</code>, que traduz cada pedido nos comandos do controlador pela UART. O controlador pausa e avança o núcleo, lê e escreve registradores e CSRs, compara o PC com os <em>breakpoints</em> e vigia a porta de dados (<em>watchpoints</em>). A memória e os periféricos ele acessa pela mesma porta de dados da CPU, por um multiplexador antes do roteador.</figcaption>
</figure>

---

## Limitações e Trabalhos Futuros

### Limitações Atuais

| Limitação | Descrição |
|-----------|-----------|
| **Watchpoints** | Dois, de uma palavra cada; uma variável de 8 bytes usa os dois. Os acessos do DMA e da NPU à memória não são vigiados |
| **Escrita de CSRs** | Os CSRs só podem ser lidos pelo depurador |
| **Breakpoints de hardware** | Quatro; com o programa na RAM, o GDB usa `ebreak` e não tem limite |
| **Granularidade do passo a passo** | Cada passo executa uma instrução inteira; não é possível parar entre os estágios do multiciclo |
| **Velocidade** | 921.600 baud: um `load` de 30 KB leva cerca de meio segundo |

### Custo

Na Nexys A7, o depurador para o GDB (memória, escrita de registradores, CSRs, `ebreak`, quatro *breakpoints* e dois *watchpoints*) levou o bloco do depurador de 167 para 608 LUTs e de 158 para 571 *flip-flops* (cerca de 440 LUTs e 410 *flip-flops* a mais). O SoC inteiro foi de 12.577 para 12.991 LUTs, 3,3% a mais (ver [Resultados da síntese](../desenvolvimento/resultados-sintese.md)). A temporização fecha a 100 MHz (WNS +0,118 ns); as comparações dos *breakpoints* e *watchpoints* são registradas para não entrarem no caminho que congela o núcleo.

### Possíveis Extensões

- [Especificação de depuração do RISC-V](https://github.com/riscv/riscv-debug-spec) com JTAG (pela primitiva `BSCANE2` do Artix-7), para usar o OpenOCD

---

## Depuração com o GDB

O `tools/gdbserver.py` é um servidor do GDB Remote Serial Protocol: o GDB se conecta a ele por TCP, e cada pedido vira um comando da tabela acima.

```bash
python3 tools/gdbserver.py -p /dev/ttyUSB0        # espera o GDB em localhost:3333
```

```text
$ riscv-none-elf-gdb build/fpga/bin/rtos_demo.elf
(gdb) target extended-remote :3333
(gdb) monitor reset halt          # reinicia o SoC, parado em 0x80000800 (a RAM é preservada)
(gdb) load                        # grava o programa na RAM pelo depurador
(gdb) break main
(gdb) continue
(gdb) next
(gdb) print variavel_global
(gdb) info registers
```

| Pedido do GDB | Como é atendido |
|---|---|
| `g`, `p` | `READ_REG`; os CSRs (`mstatus`, `mepc`, `mcause`…) com `READ_CSR` |
| `G`, `P` | `WRITE_REG` (registradores e PC) |
| `m`, `M`, `X` (e o `load`) | `READ_MEM` e `WRITE_MEM`; bytes soltos com a máscara de bytes |
| `Z0` (`break`) | Um `ebreak` escrito na memória; na ROM, um *breakpoint* de *hardware* |
| `Z1` (`hbreak`) | `SET_HWBP` |
| `Z2`, `Z3`, `Z4` (`watch`, `rwatch`, `awatch`) | `SET_WATCH`, um comparador por palavra |
| `c`, `s`, `vCont` | `RESUME` e `STEP`; com o programa rodando, a saída da UART dele aparece no console do GDB |
| Ctrl-C | Sequência mágica |
| `monitor reset halt` | Reinicia o SoC parado no início do programa (`0x80000800`) |

O servidor descreve os registradores ao GDB (`qXfer:features:read:target.xml`), com os nomes da ABI e os CSRs. Ao desconectar, ele apaga os *breakpoints*, desliga a parada no `ebreak` e deixa o programa rodando.

O GDB vem no compilador do PlatformIO (`riscv-none-elf-gdb`), e a [plataforma do PlatformIO](../software/platformio.md) já configura o `pio debug` e o botão de depuração do VS Code para usar o `gdbserver.py`.

---

## Referência de API (Software Host)

### Comandos do Debugger Python

Consulte `tools/debugger.py` para a implementação de referência:

```python
# Comandos disponíveis
halt()          # → 0xCAFEBABE + 0x01
resume()       # → 0x02 + RTS=1
step()         # → 0x03
reset()        # → 0x04
set_bkp(addr)  # → 0x05 + 4 bytes (endereço)
clr_bkp()      # → 0x06
get_regs()     # → 0x10 → aguarda 132 bytes
```

### Exemplo de Sessão

```
# Iniciar sessão
$ python tools/debugger.py

# Pausar CPU
(-DBG) > h
[+] CPU Interceptada (Modo DEBUG ATIVO)

# Ler registradores
(-DBG) > p
 BANCO DE REGISTRADORES (RV32I)
────────────────────────────────────────────────────────
 x00 (zero) : 0x00000000    │ x01 (ra)  : 0x00000000
 x02 (sp)   : 0x00000000    │ x03 (gp)  : 0x00000000
 ...
────────────────────────────────────────────────────────
 ► PC Atual       : 0x000000A0

# Configurar breakpoint
(-DBG) > b 0x800
[*] Hardware Breakpoint armado em 0x00000800

# Retomar execução
(-DBG) > r

# Quando breakpoint atinge, host recebe notificação 0xBB
```

---
