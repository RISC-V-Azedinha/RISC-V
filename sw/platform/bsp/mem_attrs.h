/*
 * mem_attrs.h - Onde fica um objeto ou função, para quem quiser mudar a escolha do linker.
 *
 * Com MEM=ddr2 (link_ddr2.ld), o código, as constantes e os dados grandes vão para a DDR2, e o que importa para
 * o tempo real (traps, núcleo do FreeRTOS, dados pequenos, heap do FreeRTOS) fica na RAM. As macros mudam isso
 * caso a caso. Com MEM=ram (link.ld), tudo fica na RAM, e as macros não mudam nada: o mesmo código liga dos dois
 * jeitos.
 *
 *   FAST_CODE    função na RAM (um laço quente, uma rotina de interrupção)
 *   FAST_DATA    variável na RAM (zerada no início, se não tiver valor inicial)
 *   BIG_DATA     variável na DDR2, mesmo pequena
 *   DMA_BUFFER   buffer na RAM, alinhado a 16 bytes, para o DMA e a NPU lerem com latência fixa
 */
#ifndef MEM_ATTRS_H
#define MEM_ATTRS_H

#define FAST_CODE   __attribute__((section(".fast.text"), noinline))
#define FAST_DATA   __attribute__((section(".bss..fast")))
#define BIG_DATA    __attribute__((section(".bss..big")))
#define DMA_BUFFER  __attribute__((section(".bss..dma"), aligned(16)))

/* Variáveis com valor inicial: FAST_DATA e BIG_DATA servem para as zeradas; estas, para as inicializadas */
#define FAST_DATA_INIT  __attribute__((section(".fast.data")))
#define BIG_DATA_INIT   __attribute__((section(".big.data")))

#endif /* MEM_ATTRS_H */
