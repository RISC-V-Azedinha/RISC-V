#!/usr/bin/env python3
"""Gera o pacote framework-azedinha do PlatformIO a partir de sw/.

O pacote leva o que um projeto PlatformIO precisa para rodar no SoC sem este repositório: a HAL, o código de
partida, o linker script, a integração do FreeRTOS com o kernel (só os arquivos usados) e o upload.py. A
plataforma (https://github.com/RISC-V-Azedinha/PlatformIO-Azedinha) o instala pela URL do arquivo anexado à
release, então a HAL do PlatformIO é sempre a mesma do bitstream daquela versão.

Leiaute do pacote:
    package.json             nome e versão (a da release)
    config/soc_config.h      gerado do soc_config.yml; um include/soc_config.h no projeto o substitui
    bsp/                     memory_map.h, math_ops, hal/ e irq/
    startup/start.s          _start: pilha, .bss e main()
    linker/link.ld           programa em 0x80000800, carregado pelo bootloader
    linker/link_ddr2.ld      programa dividido entre a RAM e a DDR2 (Nexys A7)
    freertos/                FreeRTOSConfig.h (substituível pelo projeto), tick no CLINT e PLIC
    FreeRTOS-Kernel/         kernel, port GCC/RISC-V e heap_4
    fs/                      armazenamento no cartão: partições, chave-valor, relógio e a configuração da FatFs
    fatfs/, littlefs/        as bibliotecas dos sistemas de arquivos, com as licenças
    tools/upload.py          envio pela UART (upload_protocol = azedinha-uart)
    tools/mkimage.py         ELF -> binário ou imagem segmentada (programas com segmentos na DDR2)
    tools/gdbserver.py       servidor do GDB (pio debug)

Uso: python3 scripts/empacota_pio.py [--versao 2.1.0] [--saida build/pio]
"""

import argparse
import io
import json
import os
import subprocess
import sys
import tarfile

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SW = os.path.join(RAIZ, "sw")
KERNEL = os.path.join(SW, "third_party", "FreeRTOS-Kernel")

KERNEL_ARQUIVOS = ["tasks.c", "queue.c", "list.c", "timers.c", "event_groups.c", "stream_buffer.c",
                   "LICENSE.md", "include", "portable/GCC/RISC-V", "portable/MemMang/heap_4.c"]


def versao_git():
    """X.Y.Z da tag; fora de uma tag, X.Y.Z-dev.N+sha (N commits depois dela)."""
    d = subprocess.run(["git", "describe", "--tags", "--long", "--match", "v*"], cwd=RAIZ,
                       capture_output=True, text=True, check=True).stdout.strip()
    tag, n, sha = d.rsplit("-", 2)
    base = tag.lstrip("v")
    return base if n == "0" else f"{base}-dev.{n}+{sha[1:]}"


def arquivos(origem, destino, ignora=()):
    """(caminho no disco, caminho no pacote) de um arquivo ou de uma pasta inteira."""
    if os.path.isfile(origem):
        yield origem, destino
        return
    for pasta, subpastas, nomes in os.walk(origem):
        subpastas[:] = sorted(s for s in subpastas if s not in ("build", "__pycache__"))
        for nome in sorted(nomes):
            if nome in ignora:
                continue
            caminho = os.path.join(pasta, nome)
            yield caminho, os.path.join(destino, os.path.relpath(caminho, origem))


def conteudo():
    yield from arquivos(os.path.join(SW, "platform", "bsp"), "bsp", ignora=("soc_config.h",))
    yield os.path.join(SW, "platform", "bsp", "soc_config.h"), "config/soc_config.h"
    yield os.path.join(SW, "platform", "startup", "start.s"), "startup/start.s"
    yield os.path.join(SW, "platform", "linker", "link.ld"), "linker/link.ld"
    yield os.path.join(SW, "platform", "linker", "link_ddr2.ld"), "linker/link_ddr2.ld"
    yield from arquivos(os.path.join(SW, "platform", "freertos"), "freertos")
    for a in KERNEL_ARQUIVOS:
        yield from arquivos(os.path.join(KERNEL, a), os.path.join("FreeRTOS-Kernel", a))
    yield from arquivos(os.path.join(SW, "platform", "fs"), "fs")
    yield from arquivos(os.path.join(SW, "third_party", "fatfs"), "fatfs")
    yield from arquivos(os.path.join(SW, "third_party", "littlefs"), "littlefs")
    yield os.path.join(RAIZ, "tools", "upload.py"), "tools/upload.py"
    yield os.path.join(RAIZ, "tools", "mkimage.py"), "tools/mkimage.py"
    yield os.path.join(RAIZ, "tools", "gdbserver.py"), "tools/gdbserver.py"
    yield os.path.join(RAIZ, "soc_config.yml"), "soc_config.yml"
    yield os.path.join(RAIZ, "LICENSE"), "LICENSE"


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--versao", help="versão do pacote (padrão: a da tag mais recente do git)")
    ap.add_argument("--saida", default=os.path.join(RAIZ, "build", "pio"), help="pasta do .tar.gz")
    a = ap.parse_args()

    if not os.path.isfile(os.path.join(KERNEL, "tasks.c")):
        sys.exit("FreeRTOS ausente: rode 'git submodule update --init sw/third_party/FreeRTOS-Kernel'")

    versao = a.versao or versao_git()
    manifesto = {
        "name": "framework-azedinha",
        "version": versao,
        "description": "HAL, FreeRTOS e envio pela UART para o SoC RISC-V Azedinha",
        "keywords": ["framework", "risc-v", "freertos", "fpga"],
        "license": "MIT",
        "homepage": "https://risc-v-azedinha.github.io/RISC-V/",
        "repository": {"type": "git", "url": "https://github.com/RISC-V-Azedinha/RISC-V.git"},
    }

    os.makedirs(a.saida, exist_ok=True)
    destino = os.path.join(a.saida, f"framework-azedinha-{versao}.tar.gz")
    n = 0
    with tarfile.open(destino, "w:gz") as tar:
        dados = (json.dumps(manifesto, indent=2, ensure_ascii=False) + "\n").encode()
        info = tarfile.TarInfo("package.json")
        info.size = len(dados)
        info.mode = 0o644
        tar.addfile(info, io.BytesIO(dados))
        for origem, nome in conteudo():
            tar.add(origem, arcname=nome, recursive=False)
            n += 1
    print(f"{destino}: {n} arquivos, versão {versao}")


if __name__ == "__main__":
    main()
