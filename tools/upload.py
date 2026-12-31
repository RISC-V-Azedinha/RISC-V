import serial
import struct
import sys
import time
import os
import argparse
from datetime import datetime

# ==============================================================================
# CONFIGURAÇÕES PADRÃO
# ==============================================================================
DEFAULT_PORT      = "COM6" if os.name == "nt" else "/dev/ttyUSB0"
DEFAULT_BAUD      = 921600
DEFAULT_FILENAME  = "app.bin"

# ==============================================================================
# UTILITÁRIOS DE LOG E CORES
# ==============================================================================
class Log:
    RESET   = "\033[0m"
    RED     = "\033[91m"
    GREEN   = "\033[92m"
    YELLOW  = "\033[93m"
    BLUE    = "\033[94m"
    CYAN    = "\033[96m"
    GREY    = "\033[90m"

    @staticmethod
    def _timestamp():
        return datetime.now().strftime("%H:%M:%S")

    @staticmethod
    def info(msg):
        print(f"{Log.GREY}[{Log._timestamp()}] {Log.BLUE}INFO  {Log.RESET} {msg}")

    @staticmethod
    def success(msg):
        print(f"{Log.GREY}[{Log._timestamp()}] {Log.GREEN}OK    {Log.RESET} {msg}")

    @staticmethod
    def warn(msg):
        print(f"{Log.GREY}[{Log._timestamp()}] {Log.YELLOW}WARN  {Log.RESET} {msg}")

    @staticmethod
    def error(msg):
        print(f"{Log.GREY}[{Log._timestamp()}] {Log.RED}ERROR {Log.RESET} {msg}")
    
    @staticmethod
    def raw(msg):
        print(msg)

# ==============================================================================
# ABSTRAÇÃO DE TECLADO (CROSS-PLATFORM)
# ==============================================================================
if os.name == 'nt':
    import msvcrt
    
    def kb_hit():
        return msvcrt.kbhit()
    
    def get_char():
        return msvcrt.getch()
        
    class TerminalContext:
        def __enter__(self): return self
        def __exit__(self, exc_type, exc_val, exc_tb): pass

else:
    import tty
    import termios
    import select
    
    def kb_hit():
        if not sys.stdin.isatty():          # chamado por outra ferramenta (PlatformIO, CI): sem teclado
            return False
        dr, dw, de = select.select([sys.stdin], [], [], 0)
        return dr != []
    
    def get_char():
        return sys.stdin.read(1).encode('utf-8')

    class TerminalContext:
        def __enter__(self):
            self.fd = sys.stdin.fileno()
            self.old_settings = None
            if not sys.stdin.isatty():
                return self
            self.old_settings = termios.tcgetattr(self.fd)
            try:
                tty.setcbreak(self.fd) 
            except termios.error:
                pass
            return self
        def __exit__(self, exc_type, exc_val, exc_tb):
            if self.old_settings is None:
                return
            try:
                termios.tcsetattr(self.fd, termios.TCSADRAIN, self.old_settings)
            except termios.error:
                pass

# ==============================================================================
# LÓGICA DO PROTOCOLO
# ==============================================================================

def identifica(ser):
    """Com o depurador no controle e o núcleo parado, lê o sysid pela porta de dados: em 0x1000_6000 (v3.0+) ou
    em 0xB000_0000 (v2.3 a v2.5). Retorna o texto da identificação, ou None num bitstream sem o sysid (erro de
    barramento ou, antes da v2.1, nenhuma resposta ao comando READ_MEM)."""
    for endereco in (0x10006000, 0xB0000000):
        ser.reset_input_buffer()
        ser.write(b'\x13' + endereco.to_bytes(4, 'little') + (6).to_bytes(2, 'little'))
        antigo, ser.timeout = ser.timeout, 0.3
        try:
            d = ser.read(25)
        finally:
            ser.timeout = antigo
        if len(d) != 25 or d[24] != 0:
            continue
        ident, versao, clk, _, nucleo, build = (int.from_bytes(d[i:i + 4], 'little') for i in range(0, 24, 4))
        if ident == 0x44455A41:
            break
    else:
        return None
    nome = {1: "monociclo", 2: "multiciclo", 3: "pipeline"}.get(nucleo, f"núcleo {nucleo}")
    return f"SoC v{versao >> 16}.{(versao >> 8) & 0xFF}.{versao & 0xFF} ({nome}, {clk // 1000000} MHz, build {build:08x})"


def auto_reset(ser):
    Log.info("Acionando Reset de Hardware via Debug Controller...")
    
    # 1. Arma o Debugger (RTS Ativo em Baixo -> False envia 3.3V)
    ser.rts = False
    time.sleep(0.05)
    
    # 2. Envia Magic Word para assumir o controle
    ser.write(b'\xCA\xFE\xBA\xBE')
    time.sleep(0.05)
    
    # 3. Desfaz o que uma sessão do GDB tenha deixado: apaga os breakpoints e devolve o EBREAK ao programa
    #    (num bitstream sem o comando 0x17, os dois bytes são ignorados)
    ser.write(b'\x06\x17\x00')
    time.sleep(0.01)

    # 4. Configura Boot para 0x00000000 (ROM)
    ser.write(b'\x09\x00\x00\x00\x00')
    time.sleep(0.01)
    
    # CORREÇÃO CRÍTICA: Envia 0x08 (Reset Halt). Reseta e segura o processador congelado.
    ser.write(b'\x08')
    time.sleep(0.05)

    # Com o núcleo parado, diz o que está na placa (v2.3+)
    ident = identifica(ser)
    Log.info(f"Placa: {ident}" if ident else "Placa: bitstream sem identificação (anterior à v2.3)")
    
    # Limpa o buffer ANTES de soltar o processador!
    ser.reset_input_buffer()
    
    # 5. Devolve a UART para o SoC e dá "Play" instantâneo abrindo o canal do TX
    ser.rts = True
    
    Log.success("Placa resetada remotamente e em sincronia!")

def wait_for_bootloader(ser, timeout=None):
    Log.info("Aguardando sinal 'BOOT' da FPGA...")

    buffer = ""
    limite = time.time() + timeout if timeout else None
    while True:
        if limite and time.time() > limite:
            raise TimeoutError(f"a placa não respondeu em {timeout} s: confira a porta e se a FPGA está gravada com o SoC")
        if kb_hit():
            if get_char() == b'\x1b': raise KeyboardInterrupt("Abortado pelo usuário.")

        if ser.in_waiting:
            try:
                char = ser.read(1).decode('utf-8', errors='ignore')
                buffer += char
                if "BOOT" in buffer:
                    Log.success("Bootloader detectado!")
                    return
                if len(buffer) > 50: buffer = buffer[-20:] 
            except Exception:
                pass

SAVE_FLAG = 0x80000000   # Bit 31 do tamanho: o bootloader grava o programa no cartão microSD


def espera_boot2(ser, timeout=3.0):
    """Depois do [BOOT] do estágio 1, sem mandar nada: se o cartão tem o estágio 2 do boot (make boot2-sd), o
    estágio 1 o carrega em ~1 s, e ele escreve "[BOOT2]" e espera pela UART. Devolve True se ele apareceu."""
    texto = ""
    limite = time.time() + timeout
    while time.time() < limite:
        if ser.in_waiting:
            texto += ser.read(ser.in_waiting).decode('utf-8', errors='ignore')
            if "BOOT2" in texto:
                Log.success("Estágio 2 do boot detectado: o programa vai para /boot/app.img na FAT do cartão")
                return True
        else:
            time.sleep(0.01)
    return False


def conecta_para_gravar(ser, no_monitor):
    """Reseta e deixa a placa esperando um programa que será gravado no cartão: pelo estágio 2, se houver (grava
    /boot/app.img), ou pelo estágio 1 (grava nos blocos fixos). Devolve True se é o estágio 2."""
    auto_reset(ser)
    wait_for_bootloader(ser, timeout=10 if no_monitor else None)
    if espera_boot2(ser):
        return True
    Log.info("Sem o estágio 2 no cartão: o programa vai para os blocos fixos, pelo estágio 1")
    auto_reset(ser)
    wait_for_bootloader(ser, timeout=10 if no_monitor else None)
    return False

def perform_handshake(ser, file_size, save=False):
    time.sleep(0.1) 
    ser.reset_input_buffer()

    # O Bootloader recebe a Magic Word (RTS já está True aqui)
    Log.info("Enviando Magic Word para o Bootloader (0xCAFEBABE)...")
    ser.write(b'\xCA\xFE\xBA\xBE')
    
    start_time = time.time()
    ack = b''
    while time.time() - start_time < 2.0:
        if ser.in_waiting:
            ack = ser.read(1)
            break
    
    if ack != b'!':
        raise Exception(f"Sem resposta do Bootloader. Recebido: {ack}")
    
    Log.info(f"Enviando tamanho do arquivo: {file_size} bytes" + (" (com gravação no cartão SD)" if save else ""))
    ser.write(struct.pack('<I', file_size | (SAVE_FLAG if save else 0)))
    time.sleep(0.05)

def upload_file(ser, filename):
    file_size = os.path.getsize(filename)
    CHUNK_SIZE = 64 
    
    Log.info(f"Iniciando upload de '{filename}' ({file_size} bytes)...\n")
    
    with open(filename, "rb") as f:
        payload = f.read()
        total_sent = 0
        BAR_WIDTH = 40 
        
        sys.stdout.write(f"\r{Log.CYAN}Progresso: [{' ' * BAR_WIDTH}] 0%{Log.RESET}")
        sys.stdout.flush()
        
        for i in range(0, len(payload), CHUNK_SIZE):
            if kb_hit() and get_char() == b'\x1b': 
                print("\n") 
                raise KeyboardInterrupt("Cancelado durante upload.")
            
            chunk = payload[i : i + CHUNK_SIZE]
            ser.write(chunk)
            ser.flush()
            total_sent += len(chunk)
            
            percent = min(100, int((total_sent / file_size) * 100))
            filled_len = int(BAR_WIDTH * total_sent // file_size)
            bar = '=' * filled_len + ' ' * (BAR_WIDTH - filled_len)
            
            sys.stdout.write(f"\r{Log.CYAN}Progresso: [{bar}] {percent}%{Log.RESET}")
            sys.stdout.flush()
            
            time.sleep(0.002) 
            
        print("\n")
    
    Log.success("Upload concluído. Aguardando verificação...")
    wait_confirmation(ser)

def wait_confirmation(ser):
    """Espera o '>' do bootloader, mostrando as mensagens dele no caminho (ex.: "SD: gravado")."""
    line = ""
    while True:
        if ser.in_waiting:
            c = ser.read(1).decode('utf-8', errors='ignore')
            if c == '.' and (not line.strip() or line.endswith(('.', ' '))): continue  # Progresso; o de "app.img" fica
            if c == '>':
                Log.success("FPGA confirmou!")
                break
            # Mensagens do bootloader antes do '>' (ex.: "SD: gravado")
            if c in '\r\n':
                if line.strip():
                    (Log.warn if ("erro" in line or "sem " in line) else Log.success)(line.strip())
                line = ""
            else:
                line += c

def serial_monitor(ser):
    print("\n" + "="*60)
    print(f"{Log.YELLOW}   MONITOR SERIAL ATIVO (Tx/Rx) {Log.RESET}")
    print(f"{Log.GREY}   - Digite para enviar.")
    print(f"   - [ESC] ou [Ctrl+C] para sair.{Log.RESET}")
    print("="*60 + "\n")

    try:
        while True:
            if ser.in_waiting:
                data = ser.read(ser.in_waiting)
                try:
                    text = data.decode('utf-8', errors='replace')
                    sys.stdout.write(text)
                    sys.stdout.flush()
                except:
                    pass

            if kb_hit():
                char_bytes = get_char()
                
                if char_bytes == b'\x1b' or char_bytes == b'\x03': 
                    print(f"\n{Log.YELLOW}Encerrando monitor.{Log.RESET}")
                    break
                
                if char_bytes == b'\r':
                    char_bytes = b'\r\n' 
                    sys.stdout.write('\n') 
                else:
                    pass

                ser.write(char_bytes)
                sys.stdout.flush()

            time.sleep(0.005)

    except KeyboardInterrupt:
        print(f"\n{Log.YELLOW}Encerrando monitor.{Log.RESET}")

# ==============================================
# MAIN
# ==============================================
def main():
    parser = argparse.ArgumentParser(description='FPGA Uploader & Serial Monitor')
    parser.add_argument('-p', '--port', default=DEFAULT_PORT, help=f'Porta Serial (Padrão: {DEFAULT_PORT})')
    parser.add_argument('-b', '--baud', type=int, default=DEFAULT_BAUD, help=f'Baud Rate (Padrão: {DEFAULT_BAUD})')
    parser.add_argument('-f', '--file', default=DEFAULT_FILENAME, help=f'Arquivo Binário (Padrão: {DEFAULT_FILENAME})')
    parser.add_argument('-s', '--save', action='store_true',
                        help='Grava também o programa no cartão microSD (a placa passa a iniciar com ele)')
    parser.add_argument('--no-monitor', action='store_true',
                        help='Termina depois do envio, sem abrir o monitor serial (usado pelo PlatformIO)')
    parser.add_argument('--erase-sd', action='store_true',
                        help='Apaga o programa gravado no cartão microSD (a placa volta a esperar pela UART)')
    parser.add_argument('--save-boot', action='store_true',
                        help='Grava nos blocos fixos do cartão, pelo estágio 1, mesmo com o estágio 2 '
                             '(é assim que o estágio 2 é instalado: make boot2-sd)')
    parser.add_argument('--erase-boot', action='store_true',
                        help='Apaga os blocos fixos do cartão, pelo estágio 1 (remove o estágio 2 do boot)')
    args = parser.parse_args()
    apagar = args.erase_sd or args.erase_boot

    if not apagar and not os.path.exists(args.file):
        Log.error(f"Arquivo '{args.file}' não encontrado.")
        sys.exit(1)

    Log.raw(f"\n{Log.CYAN}--- FPGA LOADER  ----------------------------------------------------------------{Log.RESET}\n")
    Log.info(f"Porta: {args.port} | Baud: {args.baud} | Arq: {args.file}")

    codigo = 0
    with TerminalContext():
        ser = None
        try:
            ser = serial.Serial(args.port, args.baud, rtscts=False, dsrdtr=False, timeout=2)
            ser.rts = True 
            
            # Executa a nova sincronia de reset. Para gravar ou apagar no cartão (sem --save-boot/--erase-boot),
            # o estágio 2 do boot, se existir, tem a vez: o programa vai para /boot/app.img
            if (args.save or args.erase_sd) and not (args.save_boot or args.erase_boot):
                conecta_para_gravar(ser, args.no_monitor)
            else:
                auto_reset(ser)
                wait_for_bootloader(ser, timeout=10 if args.no_monitor else None)
            
            if apagar:
                perform_handshake(ser, 0, True)
                wait_confirmation(ser)
                Log.info("A placa continua no bootloader, esperando um programa pela UART.")
                return

            file_size = os.path.getsize(args.file)
            perform_handshake(ser, file_size, args.save or args.save_boot)
            upload_file(ser, args.file)
            if args.no_monitor:
                Log.success("Programa enviado; a placa já o está executando.")
                return
            serial_monitor(ser)

        except serial.SerialException as e:
            Log.error(f"Erro de conexão serial: {e}")
            if os.name != 'nt':
                Log.info("Dica Linux/WSL: Verifique permissões (sudo chmod 666 /dev/ttySx)")
            codigo = 1
        except KeyboardInterrupt:
            print("\n")
            Log.warn("Operação cancelada pelo usuário.")
            codigo = 130
        except Exception as e:
            Log.error(f"Ocorreu um erro: {e}")
            codigo = 1
        finally:
            if ser and ser.is_open:
                ser.close()
                Log.info("Conexão fechada.")
    sys.exit(codigo)

if __name__ == "__main__":
    main()