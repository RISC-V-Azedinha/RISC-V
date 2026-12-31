/*
 * link.ld - Programa inteiro na RAM (o padrão; roda nas duas placas). Com MEM=ddr2, o makefile usa o
 * link_ddr2.ld, que divide o programa entre a RAM e a DDR2. As seções das macros de mem_attrs.h (FAST_*, BIG_DATA,
 * DMA_BUFFER) também vão para a RAM aqui, então o mesmo código liga dos dois jeitos.
 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
  /* Deixa os primeiros 2KB livres para dados do Bootloader (a RAM física vai até 0x8003FFFF) */
  ram (rwx) : ORIGIN = 0x80000800, LENGTH = 256K - 2K
}

/*
 * Segmentos com permissões separadas: código e constantes (RX) e dados (RW). Sem isso, o linker junta
 * tudo num segmento RWX e avisa. Os segmentos não recebem alinhamento extra, então o binário carregado
 * pelo bootloader continua contíguo.
 */
PHDRS
{
  text PT_LOAD FLAGS(5);   /* R-X */
  data PT_LOAD FLAGS(6);   /* RW- */
}

SECTIONS
{
    .text : {
        KEEP(*(.text.start))   /* _start (start.s) primeiro: o bootloader salta para o início do programa */
        *(.text*) *(.fast.text*)
    } > ram :text

    .rodata : {
        *(.rodata*) *(.srodata*)
    } > ram :text

    .data : {
        *(.data*) *(.big.data*) *(.fast.data*)
        *(.sdata*)
    } > ram :data

    /* Zerada pelo start.s (__bss_start..__bss_end, alinhados em palavras) */
    .bss : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss*)
        *(.bss*)   /* inclui as das macros de mem_attrs.h: .bss..fast, .bss..big e .bss..dma */
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > ram :data

    /* Sem DDR2: a segunda .bss do start.s fica vazia */
    __bss2_start = __bss_end;
    __bss2_end   = __bss_end;

    /* Define um símbolo no final da RAM. O topo da pilha começará aqui. */
    _stack_start = ORIGIN(ram) + LENGTH(ram);
}
