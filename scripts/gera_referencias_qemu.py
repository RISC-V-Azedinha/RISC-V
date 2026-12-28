#!/usr/bin/env python3
"""
Gera as assinaturas de referência da suíte de conformidade (sim/compliance) executando cada teste no
QEMU (qemu-system-riscv32, máquina "virt"), um modelo da ISA independente do RTL deste projeto.

Para cada teste de rv32i_m/<EXT>/src/:
  1. compila com o mesmo ambiente do alvo da suíte (env/, target/, mesmo linker em 0x8000_0000);
  2. executa no QEMU por um instante (o teste termina num laço infinito, depois de escrever a assinatura);
  3. salva a região begin_signature..end_signature pelo monitor do QEMU (pmemsave);
  4. grava references/<teste>.reference_output no formato da suíte: 4 palavras por linha, da mais
     significativa para a menos significativa (o mesmo que o teste do processor_top produz).

Uso (a partir da raiz do repositório):
    python3 scripts/gera_referencias_qemu.py M            # gera as referências do conjunto M
    python3 scripts/gera_referencias_qemu.py I --check    # confere as referências existentes do I

Com --check, nada é gravado: o script compara o resultado do QEMU com as referências do repositório.
Use-o para validar o método antes de confiar nele para um conjunto novo.
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
SUITE = os.path.join(ROOT, 'sim', 'compliance')

# Arquitetura usada para compilar cada conjunto (o I não usa instruções da extensão M)
MARCH = {'I': 'rv32i', 'M': 'rv32im', 'Zifencei': 'rv32i_zifencei', 'privilege': 'rv32i_zicsr'}


def compila(src, elf, march):
    cmd = ['riscv64-unknown-elf-gcc', f'-march={march}', '-mabi=ilp32', '-static', '-mcmodel=medany',
           '-fvisibility=hidden', '-nostdlib', '-nostartfiles',
           f'-I{SUITE}/env', f'-I{SUITE}/target', f'-T{SUITE}/target/compliance.ld',
           '-DXLEN=32', '-DTEST_CASE_1=1', src, '-o', elf]
    subprocess.run(cmd, check=True)


def simbolo(elf, nome):
    out = subprocess.run(['riscv64-unknown-elf-nm', elf], check=True, capture_output=True, text=True).stdout
    for linha in out.splitlines():
        partes = linha.split()
        if len(partes) == 3 and partes[2] == nome:
            return int(partes[0], 16)
    raise RuntimeError(f'{elf}: símbolo {nome} não encontrado')


def executa(elf, inicio, fim, tmp, espera):
    """Executa o ELF no QEMU, para a máquina e salva a assinatura pelo monitor (na entrada padrão)."""
    dump = os.path.join(tmp, 'sig.bin')
    if os.path.exists(dump):
        os.remove(dump)
    proc = subprocess.Popen(['qemu-system-riscv32', '-machine', 'virt', '-bios', 'none', '-kernel', elf,
                             '-display', 'none', '-serial', 'null', '-monitor', 'stdio'],
                            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        time.sleep(espera)                                   # o teste termina num laço infinito
        comandos = f'stop\npmemsave {inicio:#x} {fim - inicio} "{dump}"\nquit\n'
        proc.communicate(comandos.encode(), timeout=10)
    finally:
        if proc.poll() is None:
            proc.kill()
    with open(dump, 'rb') as f:
        dados = f.read()
    palavras = [int.from_bytes(dados[i:i + 4], 'little') for i in range(0, len(dados), 4)]
    linhas = []
    for i in range(0, len(palavras), 4):
        w = (palavras[i:i + 4] + [0, 0, 0, 0])[:4]
        linhas.append(f'{w[3]:08x}{w[2]:08x}{w[1]:08x}{w[0]:08x}')
    return '\n'.join(linhas) + '\n'


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('ext', help='conjunto de rv32i_m/ (ex.: I, M)')
    ap.add_argument('--check', action='store_true', help='só compara com as referências existentes')
    ap.add_argument('--espera', type=float, default=0.5, help='tempo de execução no QEMU, em segundos')
    a = ap.parse_args()

    if not shutil.which('qemu-system-riscv32'):
        sys.exit('qemu-system-riscv32 não encontrado (pacote qemu-system-misc)')
    march = MARCH.get(a.ext, 'rv32i')
    src_dir = os.path.join(SUITE, 'rv32i_m', a.ext, 'src')
    ref_dir = os.path.join(SUITE, 'references')
    testes = sorted(f[:-2] for f in os.listdir(src_dir) if f.endswith('.S'))

    falhas = 0
    with tempfile.TemporaryDirectory() as tmp:
        for t in testes:
            elf = os.path.join(tmp, t + '.elf')
            compila(os.path.join(src_dir, t + '.S'), elf, march)
            assinatura = executa(elf, simbolo(elf, 'begin_signature'), simbolo(elf, 'end_signature'), tmp, a.espera)
            ref = os.path.join(ref_dir, t + '.reference_output')
            if a.check:
                atual = open(ref).read() if os.path.exists(ref) else None
                ok = atual == assinatura
                falhas += not ok
                print(f"  {t:<24} {'igual' if ok else 'DIFERENTE' if atual else 'sem referência'}")
            else:
                with open(ref, 'w') as f:
                    f.write(assinatura)
                print(f'  {t:<24} gerado ({assinatura.count(chr(10))} linhas)')
    if a.check:
        print(f'{len(testes) - falhas}/{len(testes)} iguais')
        return 1 if falhas else 0
    return 0


if __name__ == '__main__':
    sys.exit(main())
