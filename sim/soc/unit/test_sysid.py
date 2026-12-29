"""
Teste unitário do sysid: cada registrador de identificação lê o valor da configuração, as posições livres leem 0
e uma escrita responde com erro (PSLVERR). O sysid é combinacional: o teste aplica o endereço e lê as saídas.
"""
import os
import re
from pathlib import Path

import cocotb
from cocotb.triggers import Timer

from sim.soc import soc_map

ID, VERSION, CLK_HZ, FEATURES, CORE, BUILD = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14


def core_id():
    """C_CORE_ID do pacote do núcleo compilado (o makefile exporta PKG_ARCH: pipeline, multi_cycle, ...)"""
    raiz = Path(__file__).resolve().parents[3]
    pkg = raiz / "rtl" / "core" / os.environ.get("PKG_ARCH", "pipeline") / "pkg" / "riscv_uarch_pkg.vhd"
    return int(re.search(r"C_CORE_ID\s*:\s*natural\s*:=\s*(\d+)", pkg.read_text(encoding="utf-8")).group(1))


async def le(dut, addr):
    dut.psel_i.value = 1
    dut.penable_i.value = 1
    dut.pwrite_i.value = 0
    dut.paddr_i.value = addr
    await Timer(1, unit="ns")
    assert int(dut.pready_o.value) == 1, "o sysid não tem estados de espera"
    assert int(dut.pslverr_o.value) == 0, f"leitura de 0x{addr:02X} com erro"
    return int(dut.prdata_o.value)


@cocotb.test()
async def test_registradores(dut):
    """ID, versão, relógio, periféricos, núcleo e commit"""
    dut.pwdata_i.value = 0
    esperado = {
        ID: 0x44455A41,                      # "AZED" na ordem da memória
        VERSION: soc_map.VERSION_WORD,
        CLK_HZ: soc_map.CLK_HZ,
        FEATURES: soc_map.FEATURES,
        CORE: core_id(),                     # C_CORE_ID do pacote do núcleo (3 no pipeline)
        BUILD: 0,                            # sem commit fora do build.tcl
    }
    for addr, valor in esperado.items():
        lido = await le(dut, addr)
        assert lido == valor, f"0x{addr:02X}: 0x{lido:08X}, esperado 0x{valor:08X}"
        dut._log.info(f"0x{addr:02X} = 0x{lido:08X}")
    assert (await le(dut, ID)).to_bytes(4, "little") == b"AZED"


@cocotb.test()
async def test_livres_e_escrita(dut):
    """Posições livres leem 0; escrever responde com PSLVERR"""
    dut.pwdata_i.value = 0xDEADBEEF
    for addr in (0x18, 0x1C):
        assert await le(dut, addr) == 0, f"0x{addr:02X} deveria ler 0"
    dut.pwrite_i.value = 1
    dut.paddr_i.value = VERSION
    await Timer(1, unit="ns")
    assert int(dut.pslverr_o.value) == 1, "escrita sem erro"
    assert int(dut.prdata_o.value) == soc_map.VERSION_WORD, "a escrita mudou o registrador"
    dut.psel_i.value = 0
    await Timer(1, unit="ns")
    assert int(dut.pslverr_o.value) == 0, "PSLVERR fora de uma transação"
