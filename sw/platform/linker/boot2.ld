/*
 * boot2.ld - Estágio 2 do boot (sw/platform/boot2/boot2.c), inteiro no último 1 MB da DDR2: código, dados, .bss
 * e pilha. O link_ddr2.ld das aplicações deixa essa faixa livre, e a RAM fica toda para o programa que o
 * estágio 2 carrega. O estágio 1 (Boot ROM) o carrega dos blocos fixos do cartão como uma imagem segmentada.
 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
  ddr (rwx) : ORIGIN = 0xC7F00000, LENGTH = 1M
}

PHDRS
{
  text PT_LOAD FLAGS(5);
  data PT_LOAD FLAGS(6);
}

SECTIONS
{
    __boot2_inicio = ORIGIN(ddr);

    .text : {
        KEEP(*(.text.start))
        *(.text*) *(.fast.text*)
    } > ddr :text

    .rodata : {
        *(.rodata*) *(.srodata*)
    } > ddr :text

    .data : {
        *(.data*) *(.big.data*) *(.fast.data*)
        *(.sdata*)
    } > ddr :data

    .bss : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss*)
        *(.bss*)   /* inclui as das macros de mem_attrs.h: .bss..fast, .bss..big e .bss..dma */
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > ddr :data

    __bss2_start = __bss_end;
    __bss2_end   = __bss_end;

    _stack_start = ORIGIN(ddr) + LENGTH(ddr);
}
