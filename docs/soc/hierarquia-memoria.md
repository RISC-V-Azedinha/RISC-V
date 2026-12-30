# Projeto: hierarquia de memória e RAM em bancos

!!! info "Planejamento"
    Esta página é o plano das próximas mudanças na memória do SoC, ainda não implementadas: a RAM dividida em bancos e a memória externa (DDR2) com caches. Os pontos ainda em aberto estão no fim da página.

## Motivação

Hoje toda a memória do SoC é BRAM:

- 256 KB de RAM principal, com duas portas: a porta A é só das instruções; a porta B é dos dados, disputada pela CPU, pelo DMA e pela NPU;
- a Boot ROM;
- a memória de vídeo.

A BRAM já está com 79,6% de ocupação ([Resultados da síntese](../desenvolvimento/resultados-sintese.md)), então a memória não cresce mais dentro do FPGA.

Isso traz dois limites:

1. **Disputa pela porta B.** Uma cópia por DMA ou a leitura dos descritores da NPU para os *loads* e *stores* da CPU, e vice-versa. A leitura antecipada do pipeline, que tiraria o ciclo extra dos *loads*, também esbarrou nessa porta (veja o [roteiro do pipeline](../processador/pipeline.md#roteiro)).
2. **Capacidade.** Programas maiores, os dados da NPU e um sistema operacional como o Linux precisam de megabytes. A Nexys A7 tem 128 MB de DDR2 sem uso.

A ordem proposta é **primeiro os bancos, depois a DDR2 com caches**. Os bancos são uma mudança menor, ficam toda na BRAM e não mexem no núcleo. A DDR2 reaproveita o árbitro por banco.

Antes de tudo, uma medida de referência da disputa pela porta B:

- o `cpi_bench` com uma cópia por DMA rodando em paralelo;
- o tempo da CNN no servidor da NPU.

## RAM em bancos

- **Divisão:** os 256 KB em 4 bancos de 64 KB, entrelaçados por palavra (bits [3:2] do endereço). Assim, varreduras sequenciais da CPU, do DMA e da NPU se espalham pelos bancos, e dois gerenciadores em bancos diferentes trabalham no mesmo ciclo.
- **Porta A:** cada banco é um `dual_port_ram` próprio. A porta A continua só das instruções, com o banco escolhido pelo endereço da busca e a resposta registrada, como o roteador do núcleo já faz.
- **Porta B:** cada banco ganha um árbitro de três gerenciadores (CPU, adaptador AXI do DMA e NPU), com prioridade fixa e o mesmo *lock* do `bus_mux2` atual.
- **Adaptador AXI:** o `axil_to_bus` da RAM, no começo, continua um só e distribui os pedidos pelo endereço, para não mudar o *crossbar*. Um adaptador por banco fica para depois.
- **Pré-busca sequencial:** com o entrelaçamento por palavra, a próxima palavra está no banco seguinte. A pré-busca vira "ler o banco seguinte em paralelo", o que dá até quatro palavras por ciclo ao DMA.
- **Leitura antecipada do pipeline:** volta aqui, com a dica do endereço indo só ao banco certo, um caminho bem mais curto que o atual até as 64 BRAMs.
- **Risco:** o endereço das BRAMs passa por mais um multiplexador, o do banco, num caminho que já é crítico. Além disso, o entrelaçamento por palavra espalha cada banco pelo chip.
- **Alternativa,** se a temporização não fechar: entrelaçar por bloco (bits altos do endereço). Os *buffers* da NPU e do DMA ficam num banco, e a pilha e os dados da CPU noutro, organizados pelo `link.ld`.
- **Critérios de aceitação:**
    - banda agregada CPU + DMA medida;
    - CPI sem regressão com um gerenciador só;
    - WNS ≥ 0 a 100 MHz.

## DDR2 e caches

1. **Controlador.** O MIG do Vivado gera o controlador da DDR2 da Nexys A7: relógio de referência de 200 MHz e interface de usuário a 100 MHz, ou à metade. Ele fica ligado a uma porta AXI4 com rajadas e é testado com um programa que escreve e confere os 128 MB.
2. **Mapa.** A região `0x4000_0000` (128 MB) entra no `soc_config.yml`, não executável no começo. A BRAM continua como memória rápida, para a pilha, os vetores e o código crítico, e o *bootloader* não muda.
3. **Cache de dados.** 4 KB, mapeamento direto, linhas de 32 bytes, *write-back* com *write-allocate*. Fica entre o roteador do núcleo e a porta AXI4 da DDR, e só atende essa região; os periféricos continuam sem cache.
4. **Cache de instruções.** 4 KB, só leitura, invalidada inteira pelo `fence.i`. A região da DDR passa a ser executável, e nos acertos a busca atende o pipeline com uma instrução por ciclo.
5. **Coerência.** O DMA e a NPU acessam a DDR direto. A HAL ganha `cache_flush` e `cache_invalidate` por faixa de endereço (por um CSR próprio ou uma instrução *custom*), usadas antes e depois de cada transferência.
6. **Uso.** O *bootloader* carrega do cartão SD para a DDR programas maiores que a BRAM, e o FreeRTOS põe o *heap* na DDR.

**Medidas:**

- CPI do `cpi_bench` rodando da DDR, com e sem caches;
- taxa de acerto das caches;
- banda de cópia, pela CPU e pelo DMA;
- tempo da CNN com os pesos na DDR.

**Riscos:**

- O MIG ocupa um banco de E/S e precisa de restrições próprias no XDC.
- O domínio de relógio do MIG exige FIFOs assíncronas.
- Uma falta na cache custa 20 a 30 ciclos, então o ganho depende da taxa de acerto.
- A Nexys 4 tem outra memória externa (Cellular RAM de 16 MB), com outro controlador.

Esta etapa também é a base do [roteiro para o Linux](https://github.com/RISC-V-Azedinha/RISC-V/issues/108), que precisa de megabytes de memória.

## Pontos em aberto

- **Entrelaçamento dos bancos:** por palavra (mais banda) ou por bloco (mais simples, com temporização mais folgada)?
- **Caches:** o tamanho inicial (4 KB cada) e se a cache de instruções entra já na primeira versão.
- **Nexys 4:** entra na mesma etapa, com a Cellular RAM, ou fica só a Nexys A7?
