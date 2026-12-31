"""
Grava um programa no cartão microSD pelo computador, no mesmo formato que o bootloader usa
(o caminho alternativo ao `make upload SAVE=1`).

    bloco 1     cabeçalho { "RVSD", tamanho, checksum, ~"RVSD" } (little endian)
    bloco 2...  o programa

O programa é o .bin do make sw-fpga: o binário de sempre ou a imagem segmentada ("RVIM", de tools/mkimage.py,
para os programas com MEM=ddr2). Na imagem, o checksum do cabeçalho é o da tabela de segmentos (cada segmento
tem a sua soma), como o bootloader calcula.

Os blocos ficam no espaço livre entre o MBR e a primeira partição, então o cartão continua
funcionando normalmente no computador. O script confere a tabela de partições antes de gravar.

Com --formatar, prepara o cartão para o armazenamento do SoC (sw/platform/fs/fs.h), como o programa
sd_formatar faz pela placa:

    bloco 0                 MBR com duas partições (o código de boot do MBR é mantido)
    blocos 1 a 8191         área do boot (o programa acima), mantida
    partição 1, a 4 MB      FAT (mkfs.fat: FAT32 a partir de 512 MB; abaixo, FAT16 ou FAT12)
    partição 2, no fim      LittleFS (tipo 0xDA, 16 MB ou --lfs-mb), com o superbloco zerado: a placa o formata
                            na primeira montagem (fs_montar)

Uso (Linux; o dispositivo é o cartão inteiro, ex.: /dev/sdb ou /dev/mmcblk0, não uma partição):
    sudo python3 tools/sd_image.py /dev/sdX build/fpga/bin/blink.bin
    sudo python3 tools/sd_image.py /dev/sdX --erase
    sudo python3 tools/sd_image.py /dev/sdX --formatar          # APAGA o cartão a partir de 4 MB
"""

import argparse
import os
import shutil
import struct
import subprocess
import sys

BLOCK        = 512
HDR_BLOCK    = 1
SD_MAGIC     = 0x44535652                  # "RVSD"
USER_APP_MAX = 256 * 1024 - 0x800          # A RAM começa o app em 0x80000800
IMG_MAGIC    = 0x4D495652                  # "RVIM": imagem segmentada
BOOT_BLOCKS  = 8192                        # A partição 1 começa em 4 MB (fs.h: FS_BLOCOS_BOOT)
LFS_TIPO     = 0xDA                        # Tipo da partição 2 no MBR (fs.h: FS_TIPO_LFS)
LFS_BLOCO    = 4096                        # Bloco do LittleFS (fs.h: FS_LFS_BLOCO)


def checksum(data: bytes) -> int:
    """Soma com rotação, palavra a palavra (o mesmo cálculo do bootloader)."""
    data = data + bytes(-len(data) % 4)
    total = 0
    for (word,) in struct.iter_unpack('<I', data):
        total = ((((total << 1) | (total >> 31)) & 0xFFFFFFFF) + word) & 0xFFFFFFFF
    return total


def soma_cabecalho(payload: bytes) -> int:
    """Checksum do cabeçalho: o do binário inteiro, ou, na imagem segmentada, o da tabela de segmentos com a
    entrada (o bootloader remonta a imagem a partir da memória e calcula assim)."""
    if len(payload) < 12 or struct.unpack_from('<I', payload)[0] != IMG_MAGIC:
        return checksum(payload)
    entry, nseg = struct.unpack_from('<2I', payload, 4)
    tabela, pos = b'', 12
    for _ in range(nseg):
        addr, size, soma = struct.unpack_from('<3I', payload, pos)
        tabela += struct.pack('<3I', addr, size, soma)
        pos += 12 + size
    if pos != len(payload):
        sys.exit('Erro: imagem segmentada com tamanho inconsistente.')
    return checksum(tabela) ^ entry


def free_blocks(mbr: bytes) -> int:
    """Blocos antes da primeira partição (o espaço que o bootloader pode usar)."""
    if mbr[0] in (0xEB, 0xE9):
        return 0                            # FAT direto no bloco 0, sem tabela de partições
    if mbr[510:512] != b'\x55\xAA':
        return 1 << 32                      # Sem tabela de partições: cartão livre
    starts = []
    for i in range(4):
        entry = mbr[0x1BE + 16 * i: 0x1BE + 16 * (i + 1)]
        if entry[4] != 0:
            starts.append(struct.unpack_from('<I', entry, 8)[0])
    return min(starts, default=1 << 32)


def tamanho(dev) -> int:
    """Tamanho do cartão (ou do arquivo de imagem), em blocos."""
    dev.seek(0, os.SEEK_END)
    return dev.tell() // BLOCK


def formatar(dev, caminho: str, lfs_mb: int):
    """MBR com as duas partições, FAT pelo mkfs.fat e o superbloco do LittleFS zerado."""
    mkfs = shutil.which('mkfs.fat') or shutil.which('mkfs.vfat') or '/usr/sbin/mkfs.fat'
    if not os.path.exists(mkfs):
        sys.exit('Erro: mkfs.fat não encontrado (pacote dosfstools).')
    total = tamanho(dev)
    n_lfs = lfs_mb << 11
    i2 = (total - n_lfs) // BOOT_BLOCKS * BOOT_BLOCKS          # Partição 2 alinhada em 4 MB
    n_fat = i2 - BOOT_BLOCKS
    if n_fat < 4 << 11:
        sys.exit(f'Erro: o cartão tem {total >> 11} MB; não cabem a área do boot, a FAT e {lfs_mb} MB de LittleFS.')
    fat32 = n_fat >= 512 << 11

    dev.seek(0)
    mbr = bytearray(dev.read(BLOCK))
    mbr[0x1BE:0x1FE] = bytes(64)
    for k, (tipo, ini, n) in enumerate(((0x0C if fat32 else 0x06, BOOT_BLOCKS, n_fat), (LFS_TIPO, i2, total - i2))):
        e = 0x1BE + 16 * k
        mbr[e + 1:e + 4] = b'\xFE\xFF\xFF'                    # CHS inválido: só o LBA vale
        mbr[e + 4] = tipo
        mbr[e + 5:e + 8] = b'\xFE\xFF\xFF'
        mbr[e + 8:e + 16] = struct.pack('<2I', ini, n)
    mbr[510:512] = b'\x55\xAA'
    dev.seek(0)
    dev.write(bytes(mbr))
    dev.seek(i2 * BLOCK)                                        # Superbloco do LittleFS em branco
    dev.write(bytes(2 * LFS_BLOCO))
    dev.flush()
    os.fsync(dev.fileno())

    cmd = [mkfs] + (['-F', '32'] if fat32 else []) + ['-n', 'AZEDINHA', '--offset', str(BOOT_BLOCKS),
                                                       caminho, str(n_fat // 2)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f'Erro no mkfs.fat: {r.stderr.strip()}')

    # Abaixo de 512 MB, o mkfs.fat escolhe entre FAT12 e FAT16; o tipo da partição segue a escolha
    dev.seek(BOOT_BLOCKS * BLOCK)
    boot = dev.read(BLOCK)
    tipo = 'FAT32' if fat32 else boot[0x36:0x3B].decode(errors='replace')
    if not fat32:
        dev.seek(0x1BE + 4)
        dev.write(bytes([0x01 if tipo == 'FAT12' else 0x06]))
        dev.flush()
        os.fsync(dev.fileno())
    print(f'{caminho}: {tipo} de {n_fat >> 11} MB e LittleFS de {(total - i2) >> 11} MB '
          f'(formatado pela placa na primeira montagem).')


def main():
    parser = argparse.ArgumentParser(description='Grava um programa no cartão microSD para o bootloader do SoC')
    parser.add_argument('device', help='Cartão inteiro (ex.: /dev/sdb) ou um arquivo de imagem')
    parser.add_argument('binary', nargs='?', help='Programa (.bin) gerado pelo make sw-fpga')
    parser.add_argument('--erase', action='store_true', help='Apaga o programa do cartão')
    parser.add_argument('--formatar', action='store_true',
                        help='APAGA o cartão a partir de 4 MB e cria a FAT e o LittleFS (fs.h)')
    parser.add_argument('--lfs-mb', type=int, default=16, help='Tamanho do LittleFS com --formatar (padrão: 16)')
    args = parser.parse_args()

    if args.formatar:
        with open(args.device, 'r+b') as dev:
            formatar(dev, args.device, args.lfs_mb)
        if not args.binary:
            return
    if not args.erase and not args.binary:
        parser.error('informe o programa (.bin), --erase ou --formatar')

    payload = b''
    if not args.erase:
        with open(args.binary, 'rb') as f:
            payload = f.read()
        imagem = len(payload) >= 4 and struct.unpack_from('<I', payload)[0] == IMG_MAGIC
        if len(payload) == 0 or (not imagem and len(payload) > USER_APP_MAX):
            sys.exit(f'Erro: o programa tem {len(payload)} bytes (máximo {USER_APP_MAX}).')

    with open(args.device, 'r+b') as dev:
        mbr = dev.read(BLOCK)
        if len(mbr) < BLOCK:
            sys.exit('Erro: não foi possível ler o bloco 0 do cartão.')

        blocks = -(-len(payload) // BLOCK)
        limit = free_blocks(mbr)
        if HDR_BLOCK + 1 + blocks > limit:
            sys.exit(f'Erro: só há {max(limit - HDR_BLOCK - 1, 0)} blocos livres antes da primeira partição; '
                     f'o programa precisa de {blocks}.')

        # Invalida o cabeçalho, grava o programa e só então o cabeçalho novo
        dev.seek(HDR_BLOCK * BLOCK)
        dev.write(bytes(BLOCK))
        if args.erase:
            print('Programa apagado do cartão.')
            return

        dev.seek((HDR_BLOCK + 1) * BLOCK)
        dev.write(payload + bytes(blocks * BLOCK - len(payload)))
        header = struct.pack('<4I', SD_MAGIC, len(payload), soma_cabecalho(payload), ~SD_MAGIC & 0xFFFFFFFF)
        dev.seek(HDR_BLOCK * BLOCK)
        dev.write(header + bytes(BLOCK - len(header)))
        dev.flush()
        os.fsync(dev.fileno())

    print(f'{args.binary}: {len(payload)} bytes gravados nos blocos {HDR_BLOCK}..{HDR_BLOCK + blocks} do cartão.')


if __name__ == '__main__':
    main()
