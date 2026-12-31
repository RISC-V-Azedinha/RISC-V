#!/usr/bin/env python3
"""
gdbserver.py - Servidor do GDB para o SoC RISC-V Azedinha.

Fala o GDB Remote Serial Protocol (RSP) com o GDB por TCP e traduz cada pedido para os comandos do controlador
de depuração do SoC, pela UART do console (a linha RTS escolhe entre o SoC e o depurador).

    python3 tools/gdbserver.py -p /dev/ttyUSB0            # espera o GDB em localhost:3333

    riscv-none-elf-gdb programa.elf
    (gdb) target extended-remote :3333
    (gdb) monitor reset halt
    (gdb) load
    (gdb) break main
    (gdb) continue

Com o programa rodando, a saída da UART dele aparece no console do GDB. Comandos "monitor": reset halt,
reset run, status.
"""

import argparse
import os
import select
import socket
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("Instale o pyserial: pip install pyserial")

# Comandos do controlador de depuração (rtl/soc/debug_controller.vhd) ------------------------------------------
MAGIC          = b"\xCA\xFE\xBA\xBE"
CMD_RESUME     = 0x02
CMD_STEP       = 0x03
CMD_RESET_RUN  = 0x04
CMD_CLR_BKP    = 0x06
CMD_RESET_HALT = 0x08
CMD_SET_BOOT   = 0x09
CMD_READ_REG   = 0x10
CMD_WRITE_REG  = 0x11
CMD_READ_CSR   = 0x12
CMD_READ_MEM   = 0x13
CMD_WRITE_MEM  = 0x14
CMD_STATUS     = 0x16
CMD_SET_EBREAK = 0x17
CMD_SET_HWBP   = 0x18
CMD_CLR_HWBP   = 0x19
CMD_SET_WATCH  = 0x1A
CMD_CLR_WATCH  = 0x1B
ALERTA         = 0xBB          # Enviado pelo depurador quando o núcleo para sozinho (RTS = SoC)

RSN_NONE, RSN_HALT, RSN_STEP, RSN_BKP, RSN_EBREAK, RSN_RESET, RSN_WATCH = range(7)
N_HWBP   = 4
N_WATCH  = 2
WATCH_TIPO = {b"2": 0b01, b"3": 0b10, b"4": 0b11}                 # Z2 escrita, Z3 leitura, Z4 os dois
WATCH_NOME = {0b01: "watch", 0b10: "rwatch", 0b11: "awatch"}
EBREAK   = 0x00100073
END_BOOT = 0x80000800          # Onde o bootloader põe o programa (e o reset halt começa)
MAX_PALAVRAS = 1024            # Palavras por READ_MEM/WRITE_MEM
END_SYSID = (0x10006000, 0xB0000000)   # Identificação do SoC: v3.0+ e v2.3 a v2.5 (ID, VERSION, CLK_HZ, FEATURES...)
SYSID_MAGIC = 0x44455A41       # "AZED"
NUCLEOS = {1: "monociclo", 2: "multiciclo", 3: "pipeline"}

# Registradores: x0..x31, pc (32) e os CSRs, com o número do GDB (65 + endereço do CSR)
NOMES_X = ("zero ra sp gp tp t0 t1 t2 fp s1 a0 a1 a2 a3 a4 a5 a6 a7 "
           "s2 s3 s4 s5 s6 s7 s8 s9 s10 s11 t3 t4 t5 t6").split()
CSRS = {
    "mstatus": 0x300, "misa": 0x301, "mie": 0x304, "mtvec": 0x305, "mscratch": 0x340, "mepc": 0x341,
    "mcause": 0x342, "mtval": 0x343, "mip": 0x344, "mcycle": 0xB00, "minstret": 0xB02,
    "mcycleh": 0xB80, "minstreth": 0xB82, "mhartid": 0xF14,
}
REG_CSR0 = 65


def descricao_alvo():
    regs = [f'<reg name="{n}" bitsize="32" type="{"data_ptr" if n in ("sp", "gp", "tp", "fp") else "int"}" '
            f'regnum="{i}"/>' for i, n in enumerate(NOMES_X)]
    regs.append('<reg name="pc" bitsize="32" type="code_ptr" regnum="32"/>')
    csrs = [f'<reg name="{n}" bitsize="32" regnum="{REG_CSR0 + a}" group="csr"/>' for n, a in CSRS.items()]
    return ('<?xml version="1.0"?><!DOCTYPE target SYSTEM "gdb-target.dtd"><target version="1.0">'
            '<architecture>riscv:rv32</architecture>'
            '<feature name="org.gnu.gdb.riscv.cpu">' + "".join(regs) + '</feature>'
            '<feature name="org.gnu.gdb.riscv.csr">' + "".join(csrs) + '</feature></target>')


# ================================================================================================================
# Alvo: o SoC pela UART de depuração
# ================================================================================================================

class ErroAlvo(Exception):
    pass


class Alvo:
    """Os comandos do controlador de depuração. Abre a porta, ou usa uma já aberta (ser), como faz a GUI-TCC."""

    def __init__(self, porta=None, baud=921600, verbose=False, ser=None):
        self.ser = ser or serial.Serial(porta, baud, rtscts=False, dsrdtr=False, timeout=1)
        self.verbose = verbose
        self.hwbp = [None] * N_HWBP          # Endereço de cada breakpoint de hardware
        self.swbp = {}                       # Endereço -> instrução original (breakpoints com EBREAK)
        self.watch = [None] * N_WATCH        # (endereço pedido pelo GDB, tipo) de cada comparador

    # --- Baixo nível ---------------------------------------------------------------------------------------------

    def _escreve(self, dados):
        self.ser.write(bytes(dados))

    def _le(self, n):
        dados = self.ser.read(n)
        if len(dados) != n:
            raise ErroAlvo(f"o depurador não respondeu ({len(dados)} de {n} bytes)")
        return dados

    def modo_depurador(self):
        """RTS = depurador (a UART do SoC fica desligada do computador)."""
        self.ser.rts = False
        time.sleep(0.002)

    def modo_soc(self):
        """RTS = SoC: a saída do programa chega ao computador."""
        self.ser.rts = True

    def sincroniza(self):
        """Volta o depurador ao estado inicial (RTS = SoC por um instante) e para o núcleo."""
        self.modo_soc()
        time.sleep(0.01)
        self.modo_depurador()
        self.ser.reset_input_buffer()
        self.para()

    def para(self):
        """Sequência mágica. Até o núcleo parar, a saída do programa ainda chega: espera e a descarta."""
        self._escreve(MAGIC)
        self.ser.flush()
        time.sleep(0.02)
        self.ser.reset_input_buffer()

    # --- Comandos ------------------------------------------------------------------------------------------------

    def status(self):
        self._escreve([CMD_STATUS])
        return self._le(1)[0]

    def le_registradores(self):
        self._escreve([CMD_READ_REG])
        d = self._le(33 * 4)
        return [int.from_bytes(d[i:i + 4], "little") for i in range(0, 33 * 4, 4)]

    def escreve_registrador(self, n, valor):
        self._escreve([CMD_WRITE_REG, n] + list((valor & 0xFFFFFFFF).to_bytes(4, "little")))
        if self._le(1)[0] != 0:
            raise ErroAlvo("WRITE_REG falhou")

    def le_csr(self, endereco):
        self._escreve([CMD_READ_CSR, endereco & 0xFF, endereco >> 8])
        return int.from_bytes(self._le(4), "little")

    def _le_palavras(self, endereco, n):
        self._escreve([CMD_READ_MEM] + list(endereco.to_bytes(4, "little")) + list(n.to_bytes(2, "little")))
        d = self._le(4 * n + 1)
        if d[-1] != 0:
            raise ErroAlvo(f"erro de barramento lendo {endereco:#010x}")
        return d[:-1]

    def _escreve_palavras(self, endereco, dados, mascara=0xF):
        n = len(dados) // 4
        self._escreve([CMD_WRITE_MEM] + list(endereco.to_bytes(4, "little")) + list(n.to_bytes(2, "little")) +
                      [mascara] + list(dados))
        if self._le(1)[0] != 0:
            raise ErroAlvo(f"erro de barramento escrevendo {endereco:#010x}")

    def le_memoria(self, endereco, tamanho):
        ini, fim = endereco & ~3, (endereco + tamanho + 3) & ~3
        dados = bytearray()
        a = ini
        while a < fim:
            n = min(MAX_PALAVRAS, (fim - a) // 4)
            dados += self._le_palavras(a, n)
            a += 4 * n
        return bytes(dados[endereco - ini:endereco - ini + tamanho])

    def escreve_memoria(self, endereco, dados):
        dados = bytes(dados)
        while dados:
            desl = endereco & 3
            if desl or len(dados) < 4:
                # Palavra parcial: máscara de bytes
                n = min(4 - desl, len(dados))
                palavra = bytearray(4)
                palavra[desl:desl + n] = dados[:n]
                mascara = ((1 << n) - 1) << desl
                self._escreve_palavras(endereco & ~3, palavra, mascara)
            else:
                n = min(4 * MAX_PALAVRAS, len(dados) & ~3)
                self._escreve_palavras(endereco, dados[:n])
            endereco += n
            dados = dados[n:]

    def identifica(self):
        """Lê o sysid (v2.3+): dicionário com versão, núcleo, relógio, periféricos e commit, ou None se o
        bitstream não tem o sysid (a leitura dá erro de barramento)."""
        for endereco in END_SYSID:
            try:
                d = self._le_palavras(endereco, 6)
            except ErroAlvo:
                continue
            ident, versao, clk, feat, nucleo, build = (int.from_bytes(d[i:i + 4], "little") for i in range(0, 24, 4))
            if ident == SYSID_MAGIC:
                break
        else:
            return None
        return {"versao": f"{versao >> 16}.{(versao >> 8) & 0xFF}.{versao & 0xFF}",
                "nucleo": NUCLEOS.get(nucleo, f"núcleo {nucleo}"), "clk_mhz": clk // 1_000_000,
                "features": feat, "build": f"{build:08x}"}

    def passo(self):
        self._escreve([CMD_STEP])
        time.sleep(0.001)
        return self.status()

    def continua(self):
        self._escreve([CMD_RESUME])
        self.ser.flush()
        self.modo_soc()

    def reset_halt(self, endereco=END_BOOT):
        self._escreve([CMD_SET_BOOT] + list(endereco.to_bytes(4, "little")) + [CMD_RESET_HALT])
        # O botão de reset volta ao bootloader da ROM
        self._escreve([CMD_SET_BOOT, 0, 0, 0, 0])
        self.status()

    def reset_run(self):
        self._escreve([CMD_SET_BOOT, 0, 0, 0, 0, CMD_RESET_RUN])
        self.ser.flush()
        self.modo_soc()

    def ebreak(self, ligado):
        self._escreve([CMD_SET_EBREAK, 1 if ligado else 0])

    # --- Breakpoints ---------------------------------------------------------------------------------------------

    def poe_hwbp(self, endereco):
        if endereco in self.hwbp:
            return True
        if None not in self.hwbp:
            return False
        i = self.hwbp.index(None)
        self._escreve([CMD_SET_HWBP, i] + list(endereco.to_bytes(4, "little")))
        self.hwbp[i] = endereco
        return True

    def tira_hwbp(self, endereco):
        if endereco in self.hwbp:
            i = self.hwbp.index(endereco)
            self._escreve([CMD_CLR_HWBP, i])
            self.hwbp[i] = None

    def poe_swbp(self, endereco):
        """EBREAK na memória; onde não dá para escrever (ROM), usa um breakpoint de hardware."""
        if endereco in self.swbp:
            return True
        try:
            original = self.le_memoria(endereco, 4)
            self.escreve_memoria(endereco, EBREAK.to_bytes(4, "little"))
            if self.le_memoria(endereco, 4) == EBREAK.to_bytes(4, "little"):
                self.swbp[endereco] = original
                return True
            self.escreve_memoria(endereco, original)
        except ErroAlvo:
            pass
        return self.poe_hwbp(endereco)

    def tira_swbp(self, endereco):
        if endereco in self.swbp:
            self.escreve_memoria(endereco, self.swbp.pop(endereco))
        else:
            self.tira_hwbp(endereco)

    def poe_watch(self, endereco, tamanho, tipo):
        """Um comparador por palavra coberta por [endereco, endereco + tamanho)."""
        palavras = range(endereco & ~3, endereco + max(tamanho, 1), 4)
        livres = [i for i, w in enumerate(self.watch) if w is None]
        if len(palavras) > len(livres):
            return False
        for i, palavra in zip(livres, palavras):
            self._escreve([CMD_SET_WATCH, i, tipo] + list(palavra.to_bytes(4, "little")))
            self.watch[i] = (endereco, tipo)
        return True

    def tira_watch(self, endereco, tipo):
        for i, w in enumerate(self.watch):
            if w == (endereco, tipo):
                self._escreve([CMD_CLR_WATCH, i])
                self.watch[i] = None

    def limpa_breakpoints(self):
        for endereco in list(self.swbp):
            self.tira_swbp(endereco)
        self._escreve([CMD_CLR_BKP])                 # Apaga também os watchpoints
        self.hwbp = [None] * N_HWBP
        self.watch = [None] * N_WATCH


# ================================================================================================================
# Servidor RSP
# ================================================================================================================

def texto_identificacao(ident):
    if ident is None:
        return "bitstream sem identificação (anterior à v2.3)"
    return (f"SoC v{ident['versao']}, {ident['nucleo']}, {ident['clk_mhz']} MHz, build {ident['build']}, "
            f"periféricos 0x{ident['features']:08x}")


def checksum(dados):
    return sum(dados) & 0xFF


def hexa(dados):
    return bytes(dados).hex()


def le32hex(valor):
    return (valor & 0xFFFFFFFF).to_bytes(4, "little").hex()


def binario_x(dados):
    """Desfaz o escape do pacote X ('}' seguido do byte XOR 0x20)."""
    saida, i = bytearray(), 0
    while i < len(dados):
        if dados[i] == 0x7D:
            saida.append(dados[i + 1] ^ 0x20)
            i += 2
        else:
            saida.append(dados[i])
            i += 1
    return bytes(saida)


class Servidor:
    def __init__(self, alvo, verbose=False):
        self.alvo = alvo
        self.verbose = verbose
        self.sem_ack = False
        self.parada = "S05"
        self.xml = descricao_alvo().encode()

    # --- Pacotes -------------------------------------------------------------------------------------------------

    def envia(self, conteudo):
        if isinstance(conteudo, str):
            conteudo = conteudo.encode()
        if self.verbose:
            print(f"<- {conteudo[:120]!r}", file=sys.stderr)
        self.con.sendall(b"$" + conteudo + b"#" + f"{checksum(conteudo):02x}".encode())

    def recebe(self):
        """Lê um pacote; devolve None se a conexão fechar e b'\\x03' para o Ctrl-C."""
        while True:
            c = self._byte()
            if c is None:
                return None
            if c == b"\x03":
                return c
            if c == b"$":
                break
        conteudo = bytearray()
        while True:
            c = self._byte()
            if c is None:
                return None
            if c == b"#":
                break
            conteudo += c
        soma = self._byte() + self._byte()
        if not self.sem_ack:
            if int(soma, 16) == checksum(conteudo):
                self.con.sendall(b"+")
            else:
                self.con.sendall(b"-")
                return self.recebe()
        if self.verbose:
            print(f"-> {bytes(conteudo[:120])!r}", file=sys.stderr)
        return bytes(conteudo)

    def _byte(self):
        while True:
            if self.buf:
                c, self.buf = self.buf[:1], self.buf[1:]
                return c
            dados = self.con.recv(4096)
            if not dados:
                return None
            self.buf += dados

    # --- Execução ------------------------------------------------------------------------------------------------

    def motivo_parada(self, status):
        """Ajusta o PC depois de um EBREAK e monta a resposta de parada do GDB."""
        motivo, indice = status & 0x0F, status >> 4
        if motivo == RSN_WATCH and indice < N_WATCH and self.alvo.watch[indice]:
            endereco, tipo = self.alvo.watch[indice]
            return f"T05{WATCH_NOME[tipo]}:{endereco:x};"
        if motivo == RSN_EBREAK:
            pc = self.alvo.le_registradores()[32] - 4
            self.alvo.escreve_registrador(32, pc)
        if motivo == RSN_HALT:
            return "S02"            # SIGINT
        return "S05"                # SIGTRAP

    def executa(self):
        """Continua até um breakpoint, um EBREAK ou o Ctrl-C do GDB. A saída do programa vai para o GDB."""
        self.alvo.continua()
        ser = self.alvo.ser
        while True:
            # Só o socket entra no select: no Windows, ele não aceita a porta serial
            prontos, _, _ = select.select([self.con], [], [], 0.01)
            if self.con in prontos:
                dados = self.con.recv(4096)
                if not dados:
                    raise ConnectionError
                if b"\x03" in dados:
                    self.alvo.modo_depurador()
                    self.saida_programa(ser.read(ser.in_waiting))
                    self.alvo.para()
                    return self.motivo_parada(self.alvo.status())
                self.buf += dados
            if ser.in_waiting:
                saida = ser.read(ser.in_waiting)
                if ALERTA in saida:
                    antes, _, depois = saida.partition(bytes([ALERTA]))
                    self.saida_programa(antes)
                    self.alvo.modo_depurador()
                    self.alvo.para()
                    motivo = self.alvo.status()
                    if motivo & 0x0F in (RSN_BKP, RSN_EBREAK, RSN_WATCH):
                        return self.motivo_parada(motivo)
                    # Era um byte 0xBB do próprio programa: entrega e segue
                    self.saida_programa(bytes([ALERTA]) + depois)
                    self.alvo.continua()
                else:
                    self.saida_programa(saida)

    def saida_programa(self, dados):
        if dados:
            self.envia("O" + hexa(dados))

    # --- Pacotes do GDB ------------------------------------------------------------------------------------------

    def trata(self, p):
        a = self.alvo
        if p == b"?":
            return self.parada
        if p.startswith(b"qSupported"):
            return "PacketSize=4000;qXfer:features:read+;QStartNoAckMode+;vContSupported+;swbreak+;hwbreak+"
        if p == b"QStartNoAckMode":
            self.envia("OK")
            self.sem_ack = True
            return None
        if p.startswith(b"qXfer:features:read:target.xml:"):
            desl, tam = (int(x, 16) for x in p.split(b":")[-1].split(b","))
            parte = self.xml[desl:desl + tam]
            return (b"l" if desl + tam >= len(self.xml) else b"m") + parte
        if p == b"qAttached":
            return "1"
        if p == b"qfThreadInfo":
            return "m1"
        if p == b"qsThreadInfo":
            return "l"
        if p == b"qC":
            return "QC1"
        if p.startswith(b"H") or p.startswith(b"T"):
            return "OK"
        if p.startswith(b"qRcmd,"):
            return self.monitor(bytes.fromhex(p[6:].decode()).decode().strip())
        if p == b"g":
            return "".join(le32hex(v) for v in a.le_registradores())
        if p.startswith(b"G"):
            dados = bytes.fromhex(p[1:].decode())
            for i in range(1, min(33, len(dados) // 4)):
                a.escreve_registrador(i, int.from_bytes(dados[4 * i:4 * i + 4], "little"))
            return "OK"
        if p.startswith(b"p"):
            n = int(p[1:], 16)
            if n < 33:
                return le32hex(a.le_registradores()[n])
            if n - REG_CSR0 in CSRS.values():
                return le32hex(a.le_csr(n - REG_CSR0))
            return "E01"
        if p.startswith(b"P"):
            n, v = p[1:].split(b"=")
            n = int(n, 16)
            if n < 33:
                if n:
                    a.escreve_registrador(n, int.from_bytes(bytes.fromhex(v.decode()), "little"))
                return "OK"
            return "E01"
        if p.startswith(b"m"):
            end, tam = (int(x, 16) for x in p[1:].split(b","))
            return hexa(a.le_memoria(end, tam))
        if p.startswith(b"M"):
            cab, dados = p[1:].split(b":")
            end = int(cab.split(b",")[0], 16)
            a.escreve_memoria(end, bytes.fromhex(dados.decode()))
            return "OK"
        if p.startswith(b"X"):
            cab, _, dados = p[1:].partition(b":")
            end, tam = (int(x, 16) for x in cab.split(b","))
            if tam:
                a.escreve_memoria(end, binario_x(dados)[:tam])
            return "OK"
        if p.startswith(b"Z") or p.startswith(b"z"):
            tipo, end, tam = p[1:].split(b",")[:3]
            end, poe = int(end, 16), p[:1] == b"Z"
            if tipo == b"0":
                ok = a.poe_swbp(end) if poe else (a.tira_swbp(end) or True)
            elif tipo == b"1":
                ok = a.poe_hwbp(end) if poe else (a.tira_hwbp(end) or True)
            elif tipo in WATCH_TIPO:
                t = WATCH_TIPO[tipo]
                ok = a.poe_watch(end, int(tam.split(b";")[0], 16), t) if poe else (a.tira_watch(end, t) or True)
            else:
                return ""
            return "OK" if ok else "E01"
        if p == b"vCont?":
            return "vCont;c;C;s;S"
        if p.startswith(b"vCont;"):
            acao = p[6:7]
            return self.retoma(passo=acao in (b"s", b"S"))
        if p.startswith(b"c") or p.startswith(b"C"):
            return self.retoma(passo=False)
        if p.startswith(b"s") or p.startswith(b"S"):
            return self.retoma(passo=True)
        if p.startswith(b"D"):
            self.encerra()
            self.envia("OK")
            raise ConnectionError
        if p == b"k":
            self.encerra()
            raise ConnectionError
        if p.startswith(b"vKill"):
            return "OK"
        if p == b"vMustReplyEmpty":
            return ""
        return ""

    def retoma(self, passo):
        if passo:
            self.parada = self.motivo_parada(self.alvo.passo())
            if self.parada == "S02":
                self.parada = "S05"
        else:
            self.parada = self.executa()
        return self.parada

    def monitor(self, comando):
        a = self.alvo
        if comando == "init":
            return "OK"             # O roteiro do pio debug começa com "monitor init": nada a fazer
        if comando in ("reset halt", "reset init", "reset"):
            a.reset_halt()
            self.parada = "S05"
            return hexa(f"SoC reiniciado, parado em {END_BOOT:#010x}\n".encode())
        if comando == "reset run":
            a.reset_run()
            time.sleep(0.05)
            a.modo_depurador()
            a.ser.reset_input_buffer()
            a.para()
            return hexa(b"SoC reiniciado\n")
        if comando == "status":
            nomes = {RSN_NONE: "rodando", RSN_HALT: "parado (pedido)", RSN_STEP: "passo", RSN_BKP: "breakpoint",
                     RSN_EBREAK: "ebreak", RSN_RESET: "reset"}
            nomes[RSN_WATCH] = "watchpoint"
            st = a.status()
            return hexa(f"{nomes.get(st & 0x0F, '?')}; breakpoints de hardware: {a.hwbp}; "
                        f"watchpoints: {a.watch}\n".encode())
        if comando == "info":
            return hexa((texto_identificacao(a.identifica()) + "\n").encode())
        return hexa(b"comandos: reset halt, reset run, status, info\n")

    def encerra(self):
        """Desconexão: apaga os breakpoints, desliga o EBREAK e deixa o programa rodando."""
        try:
            self.alvo.limpa_breakpoints()
            self.alvo.ebreak(False)
            self.alvo.continua()
        except ErroAlvo:
            pass

    # --- Laço principal ------------------------------------------------------------------------------------------

    def atende(self, con):
        self.con, self.buf, self.sem_ack = con, b"", False
        self.alvo.sincroniza()
        try:
            motivo = self.alvo.status()
        except ErroAlvo:
            print("O SoC não respondeu: confira a porta e se o bitstream tem o depurador para o GDB (v2.1+).",
                  file=sys.stderr)
            return
        self.parada = "S05" if motivo != RSN_HALT else "S02"
        print(texto_identificacao(self.alvo.identifica()), flush=True)
        self.alvo.ebreak(True)
        try:
            while True:
                p = self.recebe()
                if p is None:
                    break
                if p == b"\x03":
                    continue
                try:
                    resposta = self.trata(p)
                except ErroAlvo as e:
                    print(f"Alvo: {e}", file=sys.stderr)
                    resposta = "E02"
                if resposta is not None:
                    self.envia(resposta)
        except ConnectionError:
            pass
        finally:
            if not con._closed:
                self.encerra()


def main():
    padrao = "COM6" if os.name == "nt" else "/dev/ttyUSB0"
    ap = argparse.ArgumentParser(description="Servidor do GDB para o SoC RISC-V Azedinha")
    ap.add_argument("-p", "--porta", default=padrao, help=f"porta serial da placa (padrão: {padrao})")
    ap.add_argument("-b", "--baud", type=int, default=921600)
    ap.add_argument("--tcp", type=int, default=3333, help="porta TCP para o GDB (padrão: 3333)")
    ap.add_argument("--uma-vez", action="store_true", help="encerra quando o GDB desconectar")
    ap.add_argument("-v", "--verbose", action="store_true", help="mostra os pacotes do GDB")
    args = ap.parse_args()

    try:
        alvo = Alvo(args.porta, args.baud, args.verbose)
    except serial.SerialException as e:
        sys.exit(f"Não abri {args.porta}: {e}")

    servidor = Servidor(alvo, args.verbose)
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", args.tcp))
    sock.listen(1)
    print(f"Esperando o GDB em localhost:{args.tcp} (placa em {args.porta})", flush=True)
    try:
        while True:
            con, _ = sock.accept()
            con.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            print("GDB conectado", flush=True)
            servidor.atende(con)
            con.close()
            print("GDB desconectado", flush=True)
            if args.uma_vez:
                break
    except KeyboardInterrupt:
        pass
    finally:
        alvo.modo_soc()
        alvo.ser.close()


if __name__ == "__main__":
    main()
