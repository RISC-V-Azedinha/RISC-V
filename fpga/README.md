# 💻 Síntese em FPGA

Fluxo do Vivado para gravar o SoC na placa, selecionada com `BOARD=` no makefile:

| Placa | `BOARD` | FPGA | DDR2 |
|---|---|---|---|
| Digilent **Nexys A7-100T** | `nexys_a7` (padrão) | XC7A100T-1CSG324 | 128 MB em `0xC000_0000` |
| Digilent **Nexys 4** | `nexys4` | XC7A100T-1CSG324 | não tem (a região `0xC` responde com erro) |

```bash
make fpga-build   # bitstream e imagem da flash em build/fpga/nexys_a7/bitstream/
make fpga-prog    # programa pelo JTAG
make fpga-flash   # grava na flash (FLASH_PART=... troca a memória)
```

> A Nexys A7-50T não é suportada: o SoC usa ~108 blocos de BRAM, e o XC7A50T tem 75.

## Conteúdo

- `constraints/`
    - `common.xdc`: relógio, tensão de configuração, Quad-SPI e exceções de temporização, comuns às placas.
    - `nexys4.xdc` e `nexys_a7.xdc`: pinagem de cada placa.
    - `ddr2.xdc`: relógios da DDR2 (só nas placas com DDR2; os pinos vêm do MIG).
- `ip/ddr2_mig.prj`: configuração do controlador DDR2 da Xilinx (MIG) para a Nexys A7.
- `scripts/`: TCL da síntese (`build.tcl`), dos IPs da DDR2 (`ip_ddr2.tcl`), da programação (`program.tcl`, `flash.tcl`) e a tabela de placas (`board.tcl`, que diz qual tem DDR2).

O topo de cada placa fica em [`rtl/fpga/`](../rtl/fpga/): `nexys4_top` (só o SoC) e `nexys_a7_top` (o SoC, o MIG e o conversor de relógio).

O software que roda no SoC está em [`sw/`](../sw/), e as ferramentas do computador (envio de programas, cartão SD, depurador, *benchmarks*), em [`tools/`](../tools/).
