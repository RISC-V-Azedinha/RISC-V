/*
 * freertos_libc.c - memset e memcpy para o kernel do FreeRTOS.
 *
 * Os programas da FPGA são ligados sem a libc (-nostdlib), e o kernel usa as duas funções (cópia de itens
 * nas filas e preenchimento das pilhas). O makefile compila com -fno-tree-loop-distribute-patterns, que
 * impede o GCC de transformar estes laços em chamadas recursivas a memset/memcpy.
 */

#include <stddef.h>
#include <stdint.h>

void *memset(void *dest, int c, size_t n) {
    uint8_t *d = (uint8_t *)dest;
    uint32_t v = (uint8_t)c * 0x01010101u;

    while (n && ((uintptr_t)d & 3u)) { *d++ = (uint8_t)c; n--; }
    for (; n >= 4; n -= 4, d += 4) *(uint32_t *)d = v;          /* palavras alinhadas */
    while (n--) *d++ = (uint8_t)c;
    return dest;
}

void *memcpy(void *dest, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dest;
    const uint8_t *s = (const uint8_t *)src;

    if ((((uintptr_t)d | (uintptr_t)s) & 3u) == 0) {               /* os dois alinhados: copia palavras */
        for (; n >= 4; n -= 4, d += 4, s += 4) *(uint32_t *)d = *(const uint32_t *)s;
    }
    while (n--) *d++ = *s++;
    return dest;
}
