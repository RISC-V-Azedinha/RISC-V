"""
Gera o arquivo que o bootloader carrega, a partir do ELF do programa.

  - Programa só na RAM (o caso de sempre): o binário contíguo, igual ao do `objcopy -O binary`, carregado pelo
    bootloader em 0x80000800.
  - Programa com segmentos fora da RAM (código ou constantes na DDR2, em 0xC0000000): a imagem segmentada, que o
    bootloader reconhece pela palavra "RVIM" no começo e grava segmento a segmento, cada um no seu endereço:

        "RVIM"   entrada   número de segmentos                      (palavras de 32 bits, little endian)
        para cada segmento:  endereço   tamanho   soma   dados      (tamanho múltiplo de 4)

    A soma é a do bootloader (soma com rotação, palavra a palavra). Um binário contíguo das duas regiões teria
    1 GB de zeros entre elas.

Os segmentos são os PT_LOAD do ELF com conteúdo no arquivo; as partes sem conteúdo (.bss) são zeradas pelo
start.s. O protocolo da UART e o formato no cartão são os mesmos para os dois tipos de arquivo.

Com --segmentada, a saída é sempre a imagem segmentada, mesmo para um programa só na RAM: é o formato do
/boot/app.img que o estágio 2 do boot (boot2) carrega da FAT do cartão, conferindo a soma de cada segmento.

Uso:
    python3 tools/mkimage.py app.elf app.bin
    python3 tools/mkimage.py --segmentada app.elf app.img
"""

import struct
import sys

IMG_MAGIC = 0x4D495652          # "RVIM"
RAM_BASE = 0x80000000
RAM_SIZE = 256 * 1024
APP_BASE = RAM_BASE + 0x800
MAX_SEG = 8                     # IMG_MAX_SEG do bootloader

PT_LOAD = 1


def checksum(data: bytes) -> int:
    """Soma com rotação, palavra a palavra (o mesmo cálculo do bootloader)."""
    data = data + bytes(-len(data) % 4)
    total = 0
    for (word,) in struct.iter_unpack('<I', data):
        total = ((((total << 1) | (total >> 31)) & 0xFFFFFFFF) + word) & 0xFFFFFFFF
    return total


def segmentos(elf: bytes):
    """Entrada e lista de (endereço, dados) dos PT_LOAD com conteúdo, em ordem de endereço."""
    if elf[:4] != b'\x7fELF' or elf[4] != 1 or elf[5] != 1:
        sys.exit('mkimage: não é um ELF de 32 bits little endian')
    entry, phoff = struct.unpack_from('<II', elf, 0x18)
    phentsize, phnum = struct.unpack_from('<HH', elf, 0x2A)
    segs = []
    for i in range(phnum):
        p_type, p_offset, _vaddr, p_paddr, p_filesz, _memsz, _flags, _align = \
            struct.unpack_from('<8I', elf, phoff + i * phentsize)
        if p_type == PT_LOAD and p_filesz:
            segs.append((p_paddr, elf[p_offset:p_offset + p_filesz]))
    segs.sort()
    return entry, segs


def na_ram(addr: int, size: int) -> bool:
    return APP_BASE <= addr and addr + size <= RAM_BASE + RAM_SIZE


def binario(segs) -> bytes:
    """Binário contíguo a partir de 0x80000800 (os vãos entre segmentos viram zeros, como no objcopy)."""
    if segs[0][0] != APP_BASE:
        sys.exit(f'mkimage: o programa só na RAM tem de começar em {APP_BASE:#x} (começa em {segs[0][0]:#x})')
    out = bytearray()
    for addr, data in segs:
        out += bytes(addr - APP_BASE - len(out))
        out += data
    return bytes(out)


def imagem(entry: int, segs) -> bytes:
    if len(segs) > MAX_SEG:
        sys.exit(f'mkimage: {len(segs)} segmentos; o bootloader aceita até {MAX_SEG}')
    out = struct.pack('<3I', IMG_MAGIC, entry, len(segs))
    for addr, data in segs:
        if addr % 4:
            sys.exit(f'mkimage: segmento em {addr:#x} não está alinhado em 4 bytes')
        data = data + bytes(-len(data) % 4)
        out += struct.pack('<3I', addr, len(data), checksum(data)) + data
    return out


def main():
    args = sys.argv[1:]
    forca = '--segmentada' in args
    args = [a for a in args if a != '--segmentada']
    if len(args) != 2:
        sys.exit(__doc__)
    with open(args[0], 'rb') as f:
        entry, segs = segmentos(f.read())
    if not segs:
        sys.exit('mkimage: o ELF não tem segmentos para carregar')

    if not forca and all(na_ram(a, len(d)) for a, d in segs):
        out, tipo = binario(segs), 'binário'
    else:
        out, tipo = imagem(entry, segs), 'imagem segmentada'
    with open(args[1], 'wb') as f:
        f.write(out)

    print(f'mkimage: {args[1]}: {tipo}, {len(out)} bytes')
    for addr, data in segs:
        print(f'    {addr:#010x}  {len(data):>9} bytes')


if __name__ == '__main__':
    main()
