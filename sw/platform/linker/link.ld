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
        *(.text*)
    } > ram :text

    .rodata : {
        *(.rodata*)
    } > ram :text

    .data : {
        *(.data*)
        *(.sdata*)
    } > ram :data

    /* Zerada pelo start.s (__bss_start..__bss_end, alinhados em palavras) */
    .bss : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss*)
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > ram :data

    /* Define um símbolo no final da RAM. O topo da pilha começará aqui. */
    _stack_start = ORIGIN(ram) + LENGTH(ram);
}
