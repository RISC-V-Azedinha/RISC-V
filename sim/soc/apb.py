"""
Gerenciador APB para os testes unitários dos periféricos.

Conduz as duas fases do protocolo, como a ponte axil_to_apb_bridge:
- SETUP: PSEL = 1, PENABLE = 0, endereço e dado estáveis;
- ACCESS: PENABLE = 1, até o periférico responder PREADY = 1.

Os sinais seguem os nomes das portas planas dos periféricos (psel_i, penable_i, pwrite_i, paddr_i,
pwdata_i, prdata_o, pready_o, pslverr_o). As funções devem ser chamadas logo após uma borda de subida;
ocioso() põe o barramento em repouso (use-a antes do reset).
"""

from cocotb.triggers import RisingEdge, ReadOnly


class ApbManager:

    def __init__(self, dut, clk=None):
        self.dut = dut
        self.clk = clk if clk is not None else dut.clk_i
        self.ciclos = 0          # Ciclos da última transação (SETUP + ACCESS): 2 sem estados de espera
        self.erro = 0            # PSLVERR da última transação

    def ocioso(self):
        self.dut.psel_i.value = 0
        self.dut.penable_i.value = 0
        self.dut.pwrite_i.value = 0

    async def _transacao(self, addr, write, data=0):
        d = self.dut
        d.paddr_i.value = addr
        d.pwrite_i.value = 1 if write else 0
        d.pwdata_i.value = data if write else 0
        d.psel_i.value = 1
        d.penable_i.value = 0
        await RisingEdge(self.clk)                       # Fim do SETUP
        d.penable_i.value = 1
        self.ciclos = 1
        while True:
            self.ciclos += 1
            await ReadOnly()
            if int(d.pready_o.value) == 1:
                lido = 0 if write else int(d.prdata_o.value)
                self.erro = int(d.pslverr_o.value)
                break
            await RisingEdge(self.clk)                   # Estado de espera
        await RisingEdge(self.clk)                       # Fim do ACCESS
        self.ocioso()
        return lido

    async def write(self, addr, data):
        await self._transacao(addr, True, data)

    async def read(self, addr):
        return await self._transacao(addr, False)
