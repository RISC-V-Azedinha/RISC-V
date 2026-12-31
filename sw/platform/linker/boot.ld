OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY {
  rom (rx) : ORIGIN = 0x00000000, LENGTH = 8K
  ram (rwx) : ORIGIN = 0x80000000, LENGTH = 256K 
}

/* Segmentos com permissões separadas (ver link.ld): código e constantes na ROM (RX), dados na RAM (RW) */
PHDRS {
  text PT_LOAD FLAGS(5);   /* R-X */
  data PT_LOAD FLAGS(6);   /* RW- */
}

SECTIONS {

    .text : { 
        *(.text*)      /* Código do programa */
        *(.rodata*)    /* Strings e constantes (Read-Only Data) */
    } > rom :text

    .data : { *(.data*) *(.sdata*) } > ram :data

    /* Zerada pelo start.s (__bss_start..__bss_end, alinhados em palavras) */
    .bss  : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss*)
        *(.bss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > ram :data
    
    /* Sem segunda .bss (a da DDR2 nos programas com link_ddr2.ld) */
    __bss2_start = __bss_end;
    __bss2_end   = __bss_end;

    /* Stack nos 2 KB abaixo do app (0x80000800): carregar um app grande não sobrescreve a pilha */
    _stack_start = ORIGIN(ram) + 0x800;
}