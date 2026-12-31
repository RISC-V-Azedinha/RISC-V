#!/usr/bin/env python3
"""
Gera, a partir de soc_config.yml, os arquivos que dependem do mapa de memória do SoC:

    rtl/soc/soc_map_pkg.vhd                 package VHDL (subordinados, decodificação, bases, IRQs, C_EN_*)
    sw/platform/bsp/soc_config.h       cabeçalho C (SOC_*_BASE, SOC_*_IRQ, SOC_HAS_*)
    sim/soc/soc_map.py                      constantes Python para os testes Cocotb
    docs/soc/memoria-dma.md                 tabela do mapa de memória, entre os marcadores

Uso:
    python3 scripts/gen_soc_config.py           # gera os arquivos
    python3 scripts/gen_soc_config.py --check   # só confere se estão em dia (CI); sai com 1 se não

Ver as regras no cabeçalho de soc_config.yml.
"""

import argparse
import os
import re
import sys

import yaml

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
CONFIG = os.path.join(ROOT, 'soc_config.yml')

OUT_VHDL = 'rtl/soc/soc_map_pkg.vhd'
OUT_C = 'sw/platform/bsp/soc_config.h'
OUT_PY = 'sim/soc/soc_map.py'
OUT_DOC = 'docs/soc/memoria-dma.md'

DOC_BEGIN = '<!-- BEGIN soc_config: gerado por scripts/gen_soc_config.py, não edite -->'
DOC_END = '<!-- END soc_config -->'

REGION_BITS = 28            # cada subordinado ocupa 2^28 bytes (256 MB), escolhido pelo nibble superior
PLIC_SOURCES = 32           # fontes da PLIC (0 = nenhuma)
PMA_ATTRS = ('exec', 'cacheable', 'idempotent')   # atributos de região (PMA)


class ConfigError(Exception):
    pass


# =================================================================================================
# Leitura e validação
# =================================================================================================

def load_config(path):
    with open(path, encoding='utf-8') as f:
        cfg = yaml.safe_load(f)

    if not isinstance(cfg, dict) or 'subordinates' not in cfg or 'clock_hz' not in cfg:
        raise ConfigError("soc_config.yml precisa das chaves 'clock_hz' e 'subordinates'")

    clock = cfg['clock_hz']
    if not isinstance(clock, int) or clock <= 0:
        raise ConfigError("clock_hz precisa ser um inteiro positivo")

    versao = str(cfg.get('version', ''))
    m = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)', versao)
    if not m or any(int(x) > 255 for x in m.groups()):
        raise ConfigError("version precisa ser maior.menor.correção, cada parte de 0 a 255 (ex.: 2.3.0)")
    version = tuple(int(x) for x in m.groups())

    subordinates = []
    names, bases, irqs = set(), {}, {}
    for s in cfg['subordinates']:
        name = s.get('name')
        if not isinstance(name, str) or not re.fullmatch(r'[a-z][a-z0-9_]*', name):
            raise ConfigError(f"nome inválido: {name!r} (use minúsculas, dígitos e _)")
        if name in names:
            raise ConfigError(f"subordinado repetido: {name}")
        names.add(name)

        base = s.get('base')
        if not isinstance(base, int) or not 0 <= base < 2**32:
            raise ConfigError(f"{name}: base inválida")
        if base & ((1 << REGION_BITS) - 1):
            raise ConfigError(f"{name}: a base 0x{base:08X} precisa ser múltipla de 256 MB (0x10000000)")
        region = base >> REGION_BITS
        if region in bases:
            raise ConfigError(f"{name}: a região 0x{base:08X} já pertence a {bases[region]}")
        bases[region] = name

        required = bool(s.get('required', False))
        enabled = bool(s.get('enabled', True))
        if required and not enabled:
            raise ConfigError(f"{name} é obrigatório e não pode ser desabilitado")

        irq = s.get('irq')
        if irq is not None:
            if not isinstance(irq, int) or not 1 <= irq < PLIC_SOURCES:
                raise ConfigError(f"{name}: irq precisa estar entre 1 e {PLIC_SOURCES - 1}")
            if irq in irqs:
                raise ConfigError(f"{name}: a IRQ {irq} já pertence a {irqs[irq]}")
            irqs[irq] = name

        bus = s.get('bus', 'apb')
        if bus not in ('axi', 'apb', 'cpu'):
            raise ConfigError(f"{name}: bus precisa ser 'axi', 'apb' ou 'cpu'")
        if bus == 'cpu' and name != 'rom':
            raise ConfigError(f"{name}: só a ROM pode ficar fora do crossbar ('bus: cpu')")
        pma = s.get('pma', []) or []
        if not isinstance(pma, list) or any(a not in PMA_ATTRS for a in pma):
            raise ConfigError(f"{name}: pma aceita só {', '.join(PMA_ATTRS)}")
        if 'exec' in pma and bus == 'apb':
            raise ConfigError(f"{name}: região executável não pode ficar no APB (a busca usa a porta direta)")
        board = bool(s.get('board', False))
        if board and (bus != 'axi' or required):
            raise ConfigError(f"{name}: 'board: true' só vale para um subordinado AXI opcional")

        subordinates.append({
            'name': name,
            'bus': bus,
            'pma': pma,
            'description': s.get('description', ''),
            'base': base,
            'size': s.get('size'),
            'irq': irq,
            'enabled': enabled,
            'required': required,
            'board': board,
            'params': s.get('params', {}) or {},
        })

    if len(subordinates) > 32:
        raise ConfigError("no máximo 32 subordinados (um bit de FEATURES para cada)")
    for must in ('rom', 'ram', 'uart', 'clint', 'sysid'):
        if must not in names:
            raise ConfigError(f"o subordinado '{must}' é obrigatório na lista")
    for s in subordinates:
        if s['name'] == 'ram' and s['bus'] != 'axi':
            raise ConfigError("ram: precisa de 'bus: axi' (o DMA a acessa pelo crossbar)")
        if s['name'] == 'rom' and s['bus'] not in ('axi', 'cpu'):
            raise ConfigError("rom: precisa de 'bus: axi' ou 'bus: cpu'")
        if s['name'] in ('rom', 'ram') and 'exec' not in s['pma']:
            raise ConfigError(f"{s['name']}: precisa de 'pma: [exec, ...]' (as instruções vêm dela)")

    return {'clock_hz': clock, 'version': version, 'subordinates': subordinates}


def features(cfg):
    """Máscara de periféricos presentes: bit i = i-ésimo subordinado da lista, 1 se está na síntese."""
    return sum(1 << i for i, s in enumerate(cfg['subordinates']) if s['enabled'])


def board_features(cfg):
    """Bits de FEATURES que dependem da placa ("board: true"): o SoC os zera quando a placa não tem o bloco."""
    return sum(1 << i for i, s in enumerate(cfg['subordinates']) if s['enabled'] and s['board'])


def version_word(cfg):
    a, b, c = cfg['version']
    return (a << 16) | (b << 8) | c


# =================================================================================================
# Geradores
# =================================================================================================

def vhdl_name(s):
    return 'SUB_' + s['name'].upper()


def gen_vhdl(cfg):
    subordinates = cfg['subordinates']
    nw = max(len(s['name']) for s in subordinates)          # largura para alinhar as constantes
    enum = ', '.join(['SUB_NONE'] + [vhdl_name(s) for s in subordinates])
    L = []
    w = L.append
    w('-' * 114)
    w('--')
    w('-- File: soc_map_pkg.vhd')
    w('--')
    w('-- ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode')
    w('-- "make soc-config".')
    w('--')
    w('-- Descrição : Mapa de memória do SoC: subordinados da interconexão, decodificação de endereços, endereços base,')
    w('--             fontes de interrupção da PLIC, habilitação de cada periférico e parâmetros.')
    w('--             Cada subordinado ocupa uma região de 256 MB, escolhida pelo nibble superior do endereço.')
    w('--')
    w('-' * 114)
    w('')
    w('library ieee;')
    w('use ieee.std_logic_1164.all;')
    w('')
    w('package soc_map_pkg is')
    w('')
    w('    -- Frequência do relógio do sistema (Hz)')
    w(f"    constant C_CLK_FREQ : integer := {cfg['clock_hz']};")
    w('')
    w('    -- Versão do SoC (maior << 16 | menor << 8 | correção) e periféricos presentes (bit i = i-ésimo subordinado)')
    w(f'    constant C_SOC_VERSION : std_logic_vector(31 downto 0) := x"{version_word(cfg):08X}";')
    w(f'    constant C_SOC_FEATURES : std_logic_vector(31 downto 0) := x"{features(cfg):08X}";')
    w('    -- Bits de FEATURES que dependem da placa ("board: true"): o soc_top os zera se a placa não tiver o bloco')
    w(f'    constant C_SOC_FEATURES_BOARD : std_logic_vector(31 downto 0) := x"{board_features(cfg):08X}";')
    w('')
    w('    -- Subordinados da interconexão (SUB_NONE = endereço não mapeado)')
    w(f'    type subordinate_t is ({enum});')
    w('')
    w('    -- Subtipo usado como índice dos arrays do barramento')
    w(f'    subtype valid_subordinate_t is subordinate_t range {vhdl_name(subordinates[0])} to {vhdl_name(subordinates[-1])};')
    w('')
    w('    -- Endereços base')
    for s in subordinates:
        w(f"    constant C_BASE_{s['name'].upper():<{nw}} : std_logic_vector(31 downto 0) := x\"{s['base']:08X}\";")
    w('')
    w('    -- Periféricos presentes na síntese (false = fora do SoC; o acesso responde com erro de decodificação). Os de')
    w('    -- "board: true" dependem também da placa (generic do soc_top).')
    for s in subordinates:
        w(f"    constant C_EN_{s['name'].upper():<{nw}} : boolean := {'true' if s['enabled'] else 'false'};")
    w('')
    w('    -- Fontes de interrupção da PLIC (0 = sem interrupção)')
    for s in subordinates:
        if s['irq'] is not None:
            w(f"    constant C_IRQ_{s['name'].upper():<{nw}} : natural := {s['irq']};")
    params = [(s, k, v) for s in subordinates for k, v in s['params'].items()]
    if params:
        w('')
        w('    -- Parâmetros dos periféricos')
        for s, k, v in params:
            w(f"    constant {'C_' + (s['name'] + '_' + k).upper():<{nw + 7}} : integer := {int(v)};")
    w('')
    axi = [s for s in subordinates if s['bus'] == 'axi']
    apb = [s for s in subordinates if s['bus'] == 'apb']
    w('    -- Subordinados do crossbar AXI4-Lite (AXS_APB = ponte para o APB; AXS_NONE = DECERR no crossbar). Os de')
    w('    -- "bus: cpu" ficam fora: só o roteador da CPU os acessa, e o crossbar responde DECERR na região deles.')
    w(f"    type axi_subordinate_t is ({', '.join(['AXS_NONE'] + ['AXS_' + s['name'].upper() for s in axi] + ['AXS_APB'])});")
    w(f"    subtype valid_axi_subordinate_t is axi_subordinate_t range AXS_{axi[0]['name'].upper()} to AXS_APB;")
    w('')
    w('    -- Subordinados do APB, atrás da ponte (APS_NONE = DECERR na ponte)')
    w(f"    type apb_subordinate_t is ({', '.join(['APS_NONE'] + ['APS_' + s['name'].upper() for s in apb])});")
    w(f"    subtype valid_apb_subordinate_t is apb_subordinate_t range APS_{apb[0]['name'].upper()} to APS_{apb[-1]['name'].upper()};")
    w('')
    w('    -- Subordinado que atende um endereço')
    w('    function decodifica(addr : std_logic_vector(31 downto 0)) return subordinate_t;')
    w('')
    w('    -- Subordinado do crossbar: regiões do APB vão à ponte; subordinado AXI desabilitado ou região livre dá AXS_NONE')
    w('    function decodifica_axi(addr : std_logic_vector(31 downto 0)) return axi_subordinate_t;')
    w('')
    w('    -- Subordinado do APB: periférico desabilitado ou região fora do APB dá APS_NONE')
    w('    function decodifica_apb(addr : std_logic_vector(31 downto 0)) return apb_subordinate_t;')
    w('')
    w('    -- Atributos de região (PMA)')
    for a, txt in (('exec', 'executável: aceita busca de instruções'), ('cacheable', 'pode ficar em cache'),
                   ('idempotent', 'leitura sem efeito colateral: pode ser repetida ou antecipada')):
        w(f"    function regiao_{a}(addr : std_logic_vector(31 downto 0)) return boolean;   -- {txt}")
    w('')
    w('end package;')
    w('')
    w('package body soc_map_pkg is')
    w('')
    w('    function decodifica(addr : std_logic_vector(31 downto 0)) return subordinate_t is')
    w('    begin')
    w('        case addr(31 downto 28) is')
    for s in sorted(subordinates, key=lambda s: s['base']):
        w(f"            when x\"{s['base'] >> REGION_BITS:X}\" => return {vhdl_name(s)};")
    w('            when others => return SUB_NONE;')
    w('        end case;')
    w('    end function;')
    w('')
    w('    function decodifica_axi(addr : std_logic_vector(31 downto 0)) return axi_subordinate_t is')
    w('    begin')
    w('        case addr(31 downto 28) is')
    for s in sorted(subordinates, key=lambda s: s['base']):
        if s['bus'] == 'apb':
            dest = 'AXS_APB'
        elif s['bus'] == 'cpu':
            continue
        elif s['enabled']:
            dest = 'AXS_' + s['name'].upper()
        else:
            continue
        w(f"            when x\"{s['base'] >> REGION_BITS:X}\" => return {dest};")
    w('            when others => return AXS_NONE;')
    w('        end case;')
    w('    end function;')
    w('')
    w('    function decodifica_apb(addr : std_logic_vector(31 downto 0)) return apb_subordinate_t is')
    w('    begin')
    w('        case addr(31 downto 28) is')
    for s in sorted(apb, key=lambda s: s['base']):
        if s['enabled']:
            w(f"            when x\"{s['base'] >> REGION_BITS:X}\" => return APS_{s['name'].upper()};")
    w('            when others => return APS_NONE;')
    w('        end case;')
    w('    end function;')
    for a in PMA_ATTRS:
        w('')
        w(f'    function regiao_{a}(addr : std_logic_vector(31 downto 0)) return boolean is')
        w('    begin')
        w('        case addr(31 downto 28) is')
        regs = [s for s in sorted(subordinates, key=lambda s: s['base']) if a in s['pma']]
        if regs:
            w(f"            when {' | '.join(chr(120) + chr(34) + format(s['base'] >> REGION_BITS, 'X') + chr(34) for s in regs)} => return true;")
        w('            when others => return false;')
        w('        end case;')
        w('    end function;')
    w('')
    w('end package body;')
    return '\n'.join(L) + '\n'


def gen_c(cfg):
    subordinates = cfg['subordinates']
    cw = max(len(s['name']) for s in subordinates) + 12      # largura para alinhar os valores
    L = []
    w = L.append
    w('/*')
    w(' * soc_config.h')
    w(' *')
    w(' * ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode')
    w(' * "make soc-config".')
    w(' *')
    w(' * Mapa de memória, fontes de interrupção da PLIC e periféricos presentes no bitstream.')
    w(' * SOC_HAS_<X> = 0 indica um periférico fora da síntese: o endereço continua reservado, e um acesso a ele')
    w(' * gera exceção de acesso (load/store access fault).')
    w(' */')
    w('')
    w('#ifndef SOC_CONFIG_H')
    w('#define SOC_CONFIG_H')
    w('')
    w(f"#define SOC_CLK_HZ          {cfg['clock_hz']}u")
    a, b, c = cfg['version']
    w('')
    w('/* Versão do SoC para a qual o software é compilado (o sysid da placa diz a do bitstream) */')
    w(f"#define SOC_VERSION_MAJOR   {a}")
    w(f"#define SOC_VERSION_MINOR   {b}")
    w(f"#define SOC_VERSION_PATCH   {c}")
    w(f"#define SOC_VERSION         0x{version_word(cfg):06X}u")
    w('')
    w('/* Endereços base */')
    for s in subordinates:
        w(f"#define SOC_{s['name'].upper() + '_BASE':<{cw}}0x{s['base']:08X}u")
    w('')
    w('/* Tamanhos das memórias (bytes) */')
    for s in subordinates:
        if s['size'] is not None:
            w(f"#define SOC_{s['name'].upper() + '_SIZE':<{cw}}{int(s['size'])}u")
    w('')
    w('/* Periféricos presentes (1) ou fora da síntese (0). Os de SOC_FEATURES_BOARD dependem também da placa:')
    w(' * confira com hal_soc_has() (bit do FEATURES no sysid) antes de usá-los. */')
    for s in subordinates:
        w(f"#define SOC_HAS_{s['name'].upper():<{cw - 4}}{1 if s['enabled'] else 0}")
    w('')
    w('/* Bits do registrador FEATURES do sysid (um por subordinado) e a máscara desta configuração */')
    for i, s in enumerate(subordinates):
        w(f"#define SOC_FEATURE_{s['name'].upper():<{cw - 8}}(1u << {i})")
    w(f"#define SOC_FEATURES        0x{features(cfg):08X}u")
    w(f"#define SOC_FEATURES_BOARD  0x{board_features(cfg):08X}u   /* dependem da placa (ex.: DDR2 só na Nexys A7) */")
    w(f"#define SOC_FEATURE_COUNT   {len(subordinates)}")
    w('#define SOC_FEATURE_NAMES   { ' + ', '.join(f'"{s["name"]}"' for s in subordinates) + ' }')
    w('')
    w('/* Fontes de interrupção da PLIC */')
    for s in subordinates:
        if s['irq'] is not None:
            w(f"#define SOC_{s['name'].upper() + '_IRQ':<{cw}}{s['irq']}")
    params = [(s, k, v) for s in subordinates for k, v in s['params'].items()]
    if params:
        w('')
        w('/* Parâmetros dos periféricos */')
        for s, k, v in params:
            w(f"#define SOC_{(s['name'] + '_' + k).upper():<{cw}}{int(v)}u")
    w('')
    w('#endif /* SOC_CONFIG_H */')
    return '\n'.join(L) + '\n'


def gen_py(cfg):
    subordinates = cfg['subordinates']
    L = []
    w = L.append
    w('"""')
    w('soc_map.py')
    w('')
    w('ARQUIVO GERADO por scripts/gen_soc_config.py a partir de soc_config.yml. NÃO EDITE: mude o YAML e rode')
    w('"make soc-config".')
    w('')
    w('Mapa de memória e interrupções do SoC para os testes Cocotb.')
    w('"""')
    w('')
    w(f"CLK_HZ = {cfg['clock_hz']}")
    w(f"VERSION = {cfg['version']!r}")
    w(f"VERSION_WORD = 0x{version_word(cfg):06X}")
    w(f"FEATURES = 0x{features(cfg):08X}")
    w(f"FEATURES_BOARD = 0x{board_features(cfg):08X}")
    w('')
    for s in subordinates:
        w(f"{s['name'].upper() + '_BASE':<{len(max(subordinates, key=lambda x: len(x['name']))['name']) + 6}}= 0x{s['base']:08X}")
    w('')
    for s in subordinates:
        if s['irq'] is not None:
            w(f"{s['name'].upper() + '_IRQ':<{len(max(subordinates, key=lambda x: len(x['name']))['name']) + 6}}= {s['irq']}")
    w('')
    w('ENABLED = {')
    for s in subordinates:
        w(f"    {s['name']!r}: {s['enabled']},")
    w('}')
    w('')
    w('BUS = {')
    for s in subordinates:
        w(f"    {s['name']!r}: {s['bus']!r},")
    w('}')
    w('')
    w('PMA = {')
    for s in subordinates:
        w(f"    {s['name']!r}: {tuple(s['pma'])!r},")
    w('}')
    return '\n'.join(L) + '\n'


def gen_doc_table(cfg):
    L = ['| Base | Subordinado | Descrição | Barramento | Atributos | IRQ da PLIC | Na síntese |',
         '| :--- | :--- | :--- | :---: | :--- | :---: | :---: |']
    for s in sorted(cfg['subordinates'], key=lambda s: s['base']):
        base = f"`0x{s['base'] >> 16:04X}_{s['base'] & 0xFFFF:04X}`"
        irq = str(s['irq']) if s['irq'] is not None else '—'
        if s['required']:
            en = 'sempre'
        elif s['enabled'] and s['board']:
            en = 'se a placa tiver'
        else:
            en = 'sim' if s['enabled'] else 'não'
        bus = {'axi': 'AXI4-Lite', 'apb': 'APB', 'cpu': 'CPU (direto)'}[s['bus']]
        pma = ', '.join(s['pma']) if s['pma'] else '—'
        L.append(f"| {base} | `{s['name']}` | {s['description']} | {bus} | {pma} | {irq} | {en} |")
    return '\n'.join(L)


def render_doc(cfg, current):
    if DOC_BEGIN not in current or DOC_END not in current:
        raise ConfigError(f"{OUT_DOC}: marcadores da tabela não encontrados")
    head, rest = current.split(DOC_BEGIN, 1)
    _, tail = rest.split(DOC_END, 1)
    return head + DOC_BEGIN + '\n' + gen_doc_table(cfg) + '\n' + DOC_END + tail


# =================================================================================================

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--check', action='store_true', help='não escreve; falha se algum arquivo estiver desatualizado')
    args = ap.parse_args()

    try:
        cfg = load_config(CONFIG)
        with open(os.path.join(ROOT, OUT_DOC), encoding='utf-8') as f:
            doc = f.read()
        outputs = {
            OUT_VHDL: gen_vhdl(cfg),
            OUT_C: gen_c(cfg),
            OUT_PY: gen_py(cfg),
            OUT_DOC: render_doc(cfg, doc),
        }
    except ConfigError as e:
        print(f"soc_config.yml: {e}", file=sys.stderr)
        return 2

    stale = []
    for rel, content in outputs.items():
        path = os.path.join(ROOT, rel)
        old = open(path, encoding='utf-8').read() if os.path.exists(path) else None
        if old == content:
            continue
        stale.append(rel)
        if not args.check:
            with open(path, 'w', encoding='utf-8') as f:
                f.write(content)

    if args.check:
        if stale:
            print("Arquivos desatualizados em relação a soc_config.yml (rode 'make soc-config'):", file=sys.stderr)
            for rel in stale:
                print(f"  {rel}", file=sys.stderr)
            return 1
        print("soc_config: arquivos gerados em dia.")
    else:
        for rel in stale:
            print(f"  gerado: {rel}")
        if not stale:
            print("soc_config: nada a fazer.")
    return 0


if __name__ == '__main__':
    sys.exit(main())
