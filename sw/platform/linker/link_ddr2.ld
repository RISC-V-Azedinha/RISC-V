/*
 * link_ddr2.ld - Programa dividido entre a RAM (BRAM, rápida e de latência fixa) e a DDR2 (128 MB, com cache).
 * Só para a placa com DDR2 (Nexys A7): make sw-fpga SW=<programa> MEM=ddr2. O arquivo gerado é uma imagem
 * segmentada (tools/mkimage.py), que o bootloader grava segmento a segmento.
 *
 * A divisão é automática; quem programa só muda a escolha com as macros de mem_attrs.h:
 *
 *   RAM                                                   DDR2
 *   _start e os tratadores de trap e de interrupção       o resto do código (.text)
 *   o núcleo do FreeRTOS (funções x*, v*, pv*, prv*...)   as constantes (.rodata), como os pesos de uma rede
 *   os dados pequenos (.sdata/.sbss, até 64 bytes)        os dados e as variáveis grandes (.data, .bss)
 *   os dados do kernel, o heap do FreeRTOS (ucHeap) e as pilhas das interrupções e do main
 *   FAST_CODE, FAST_DATA e DMA_BUFFER                     BIG_DATA
 *
 * O núcleo do FreeRTOS é reconhecido pelos nomes das funções e variáveis (o makefile compila com
 * -ffunction-sections e -fdata-sections, e cada uma tem a sua seção, .text.<nome> ou .bss.<nome>), seguindo a
 * convenção de nomes do kernel. Algo do programa com um nome desses (vTarefa, xFila) também vai para a RAM, o que
 * não faz mal.
 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 256K - 2K
  ddr (rwx) : ORIGIN = 0xC0000000, LENGTH = 127M     /* o último 1 MB fica para o estágio 2 do boot (#119) */
}

PHDRS
{
  fast_text PT_LOAD FLAGS(5);   /* R-X */
  fast_data PT_LOAD FLAGS(6);   /* RW- */
  text      PT_LOAD FLAGS(5);
  data      PT_LOAD FLAGS(6);
}

SECTIONS
{
    /* ------------------------------------------------------------------------------------------- RAM */
    .fast_text : {
        KEEP(*(.text.start))   /* _start primeiro: o bootloader salta para a entrada do ELF */
        *(.text.freertos_risc_v_*)
        *(.text.irq_* .text.hal_irq_* .text.freertos_*)
        *(.text.isr*) *(.fast.text*)
        *(.text.x* .text.v* .text.pv* .text.ux* .text.ul* .text.prv*)
    } > ram :fast_text

    .fast_data : {
        . = ALIGN(4);
        *(.sdata*) *(.srodata*) *(.fast.data*)
        *(.data.x* .data.px* .data.ux* .data.ul*)
    } > ram :fast_data

    /* Zerada pelo start.s (__bss_start..__bss_end) */
    .fast_bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss*) *(.bss..fast*) *(.bss..dma*)
        /* Dados do kernel (-fdata-sections): listas, ucHeap do heap_4, xISRStack e as pilhas das tarefas do kernel */
        *(.bss.x* .bss.px* .bss.ux* .bss.ul* .bss.uc*)
        . = ALIGN(4);
        __bss_end = .;
    } > ram

    _stack_start = ORIGIN(ram) + LENGTH(ram);

    /* ------------------------------------------------------------------------------------------ DDR2 */
    .text : {
        *(.text*)
    } > ddr :text

    .rodata : {
        *(.rodata*)
    } > ddr :text

    .data : {
        . = ALIGN(4);
        *(.data*) *(.big.data*)
    } > ddr :data

    /* Também zerada pelo start.s (__bss2_start..__bss2_end) */
    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss2_start = .;
        *(.bss*) *(COMMON)        /* inclui a .bss..big (BIG_DATA) */
        . = ALIGN(4);
        __bss2_end = .;
    } > ddr

    /* O que sobra da DDR2, para o programa (um alocador próprio, por exemplo) */
    __ddr_livre_inicio = ALIGN(16);
    __ddr_livre_fim    = ORIGIN(ddr) + LENGTH(ddr);
}
