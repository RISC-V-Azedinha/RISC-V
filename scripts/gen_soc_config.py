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

REGION_BITS = 28            # o espaço é dividido em 16 regiões de 2^28 bytes (256 MB), pelo nibble superior
APB_WINDOW = 4096           # janela padrão de um periférico no APB
MIN_WINDOW = 4096
PLIC_SOURCES = 32           # fontes da PLIC (0 = nenhuma)
PMA_ATTRS = ('exec', 'cacheable', 'idempotent')   # atributos de região (PMA)


class ConfigError(Exception):
    pass


# =================================================================================================
# Leitura e validação
# =================================================================================================

BOARDS = ('nexys4', 'nexys_a7')


def apply_profile(cfg, name):
    """Aplica um perfil de síntese ao dicionário lido do YAML (antes da validação)."""
    profiles = cfg.get('profiles') or {}
    if name not in profiles:
        raise ConfigError(f"perfil '{name}' não existe (perfis: {', '.join(profiles) or 'nenhum'})")
    p = profiles[name] or {}
    if 'board' in p and p['board'] not in BOARDS:
        raise ConfigError(f"perfil {name}: placa '{p['board']}' desconhecida ({', '.join(BOARDS)})")
    en = p.get('enabled')
    if en is None:
        return p
    names = {s.get('name') for s in cfg['subordinates']}
    if en != 'all':
        if not isinstance(en, list) or not set(en) <= names:
            raise ConfigError(f"perfil {name}: 'enabled' precisa ser 'all' ou uma lista de subordinados")
    for s in cfg['subordinates']:
        s['enabled'] = en == 'all' or s.get('required', False) or s.get('name') in en
    return p


def load_config(path, profile=None):
    with open(path, encoding='utf-8') as f:
        cfg = yaml.safe_load(f)
    if isinstance(cfg, dict):
        for n in (cfg.get('profiles') or {}):
            apply_profile(yaml.safe_load(yaml.safe_dump(cfg)), n)       # valida todos, numa cópia
        if profile:
            cfg['profile'] = apply_profile(cfg, profile)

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

        window = s.get('window')
        if window is None:
            if 'exec' in pma:
                window = 1 << REGION_BITS             # memória: a região inteira (os endereços se repetem nela)
            elif bus == 'apb':
                window = APB_WINDOW
            elif s.get('size') is not None:
                window = 1 << max(int(s['size']) - 1, 1).bit_length()
            else:
                raise ConfigError(f"{name}: um subordinado AXI que não é memória precisa de 'size' ou 'window'")
        if not isinstance(window, int) or window & (window - 1) or not MIN_WINDOW <= window <= 1 << REGION_BITS:
            raise ConfigError(f"{name}: a janela precisa ser uma potência de 2 entre 4 KB e 256 MB")
        if base % window:
            raise ConfigError(f"{name}: a base 0x{base:08X} precisa ser múltipla da janela (0x{window:X})")
        if s.get('size') is not None and int(s['size']) > window:
            raise ConfigError(f"{name}: o tamanho é maior que a janela")

        subordinates.append({
            'name': name,
            'window': window,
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

    ordem = sorted(subordinates, key=lambda s: s['base'])
    for a, b in zip(ordem, ordem[1:]):
        if a['base'] + a['window'] > b['base']:
            raise ConfigError(f"{b['name']}: a janela se sobrepõe à de {a['name']}")
    regioes = {}
    for s in subordinates:
        regioes.setdefault(s['base'] >> REGION_BITS, []).append(s)
    for reg, subs in regioes.items():
        if len({s['bus'] for s in subs}) > 1:
            raise ConfigError(f"região 0x{reg:X}: os subordinados precisam estar todos no mesmo barramento "
                              f"({', '.join(s['name'] for s in subs)})")
        if len(subs) > 1 and any(s['window'] == 1 << REGION_BITS for s in subs):
            raise ConfigError(f"região 0x{reg:X}: um subordinado ocupa a região inteira e não pode dividi-la")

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

    return {'clock_hz': clock, 'version': version, 'subordinates': subordinates, 'profile': cfg.get('profile')}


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
    w('--             O nibble superior do endereço escolhe a região de 256 MB. Uma memória ocupa a região inteira; os')
    w('--             periféricos ocupam janelas dentro de uma região (4 KB no APB), comparadas só nos bits acima da janela.')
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
    def caso(funcao, tipo, entradas, padrao):
        """Uma função de decodificação: case no nibble da região e, dentro de uma região dividida, uma comparação
        dos bits acima da janela de cada subordinado. entradas = [(subordinado, valor de retorno)]."""
        w(f'    function {funcao}(addr : std_logic_vector(31 downto 0)) return {tipo} is')
        w('    begin')
        w('        case addr(31 downto 28) is')
        regs = {}
        for sub, val in sorted(entradas, key=lambda e: e[0]['base']):
            regs.setdefault(sub['base'] >> REGION_BITS, []).append((sub, val))
        for reg, lista in sorted(regs.items()):
            if len(lista) == 1 and lista[0][0]['window'] == 1 << REGION_BITS:
                w(f'            when x"{reg:X}" => return {lista[0][1]};')
                continue
            w(f'            when x"{reg:X}" =>')
            for sub, val in lista:
                k = sub['window'].bit_length() - 1
                bits = format((sub['base'] >> k) & ((1 << (REGION_BITS - k)) - 1), f'0{REGION_BITS - k}b')
                w(f'                if addr(27 downto {k}) = "{bits}" then return {val}; end if;   -- {sub["name"]}')
            w(f'                return {padrao};')
        w(f'            when others => return {padrao};')
        w('        end case;')
        w('    end function;')
        w('')

    caso('decodifica', 'subordinate_t', [(s, vhdl_name(s)) for s in subordinates], 'SUB_NONE')
    # crossbar: uma região do APB vai inteira à ponte (ela decodifica as janelas); uma região AXI dividida compara
    ent = []
    regioes_apb = sorted({s['base'] >> REGION_BITS for s in apb})
    for reg in regioes_apb:
        ent.append(({'base': reg << REGION_BITS, 'window': 1 << REGION_BITS, 'name': 'APB'}, 'AXS_APB'))
    ent += [(s, 'AXS_' + s['name'].upper()) for s in axi if s['enabled']]
    caso('decodifica_axi', 'axi_subordinate_t', ent, 'AXS_NONE')
    caso('decodifica_apb', 'apb_subordinate_t', [(s, 'APS_' + s['name'].upper()) for s in apb if s['enabled']],
         'APS_NONE')
    for a in PMA_ATTRS:
        caso(f'regiao_{a}', 'boolean', [(s, 'true') for s in subordinates if a in s['pma']], 'false')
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
    w('WINDOW = {')
    for s in subordinates:
        w(f"    {s['name']!r}: 0x{s['window']:X},")
    w('}')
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
    L = ['| Base | Tamanho | Subordinado | Descrição | Barramento | Atributos | IRQ da PLIC | Na síntese |',
         '| :--- | ---: | :--- | :--- | :---: | :--- | :---: | :---: |']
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
        tam = s['size'] if s['size'] is not None else s['window']
        tam = f"{tam >> 20} MB" if tam >= 1 << 20 else f"{tam >> 10} KB"
        L.append(f"| {base} | {tam} | `{s['name']}` | {s['description']} | {bus} | {pma} | {irq} | {en} |")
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
    ap.add_argument('--perfil', help='gera o pacote VHDL e o soc_config.h de um perfil de síntese em --saida')
    ap.add_argument('--saida', help='diretório dos arquivos do perfil (padrão: build/perfil/<perfil>)')
    ap.add_argument('--placa', action='store_true', help='com --perfil: só escreve a placa do perfil (ou nada)')
    args = ap.parse_args()

    if args.perfil:
        try:
            cfg = load_config(CONFIG, args.perfil)
            if args.placa:
                print(cfg['profile'].get('board', ''))
                return 0
            out = args.saida or os.path.join(ROOT, 'build', 'perfil', args.perfil)
            os.makedirs(out, exist_ok=True)
            for nome, conteudo in ((os.path.basename(OUT_VHDL), gen_vhdl(cfg)), (os.path.basename(OUT_C), gen_c(cfg))):
                caminho = os.path.join(out, nome)
                if not os.path.exists(caminho) or open(caminho, encoding='utf-8').read() != conteudo:
                    with open(caminho, 'w', encoding='utf-8') as f:
                        f.write(conteudo)
            print(f"  perfil {args.perfil}: {out}")
            return 0
        except ConfigError as e:
            print(f"soc_config.yml: {e}", file=sys.stderr)
            return 2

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
