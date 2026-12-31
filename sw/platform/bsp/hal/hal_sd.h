#ifndef HAL_SD_H
#define HAL_SD_H

#include <stdint.h>

/*
 * Cartão microSD como dispositivo de blocos de 512 bytes, pelo controlador SPI do SoC (sd_spi).
 *
 *   - Cartões SD v1, SDHC e SDXC; o endereço é sempre em blocos (o driver converte nos cartões antigos).
 *   - Vários blocos por comando: CMD18 na leitura e CMD25 na escrita.
 *   - CRC7 em todos os comandos e CRC16 em todos os blocos, nos dois sentidos: há cartões que recusam
 *     comandos e blocos sem CRC, e o das leituras protege contra erros no SPI. Um bloco lido com o CRC errado
 *     é lido de novo (até 3 vezes).
 *   - Depois de cada leitura e escrita, o estado do cartão (CMD13) é conferido: um erro de gravação, ou uma
 *     leitura além do que o cartão tem de verdade (há cartões que anunciam mais do que têm), vira HAL_SD_ERRO
 *     em vez de dados errados.
 *   - Um mutex da HAL (hal_os) protege o cartão: os sistemas de arquivos (FatFs e LittleFS) dividem o mesmo
 *     SPI. Sem RTOS, o mutex não faz nada.
 *
 * As funções esperam o cartão girando (sem interrupção): uma leitura de um bloco leva ~0,3 ms, e uma escrita,
 * de 1 a 5 ms, quase todos com o cartão gravando.
 */

#define HAL_SD_BLOCO        512u

#define HAL_SD_OK           0
#define HAL_SD_SEM_CARTAO  (-1)     /* Slot vazio, ou o cartão não respondeu à inicialização */
#define HAL_SD_ERRO        (-2)     /* Comando recusado, tempo esgotado ou CRC errado depois das tentativas */
#define HAL_SD_FORA        (-3)     /* Bloco além do fim do cartão */

/* Liga e inicializa o cartão (400 kHz na inicialização, depois 12,5 MHz). Pode ser chamada de novo, por exemplo
 * depois de trocar o cartão. */
int hal_sd_init(void);

/* 1 se há um cartão no slot (pino de detecção), sem precisar inicializá-lo. */
int hal_sd_presente(void);

/* 1 depois de um hal_sd_init bem-sucedido. */
int hal_sd_pronto(void);

/* Tamanho do cartão, em blocos de 512 bytes (do registrador CSD); 0 antes da inicialização. */
uint32_t hal_sd_blocos(void);

/* Lê ou escreve n blocos a partir do bloco 'bloco'. O buffer não precisa ser alinhado. */
int hal_sd_ler(uint32_t bloco, void *dst, uint32_t n);
int hal_sd_escrever(uint32_t bloco, const void *src, uint32_t n);

/* Trava o cartão para uma sequência de operações (as funções acima já travam cada uma). Recursivo. */
void hal_sd_lock(void);
void hal_sd_unlock(void);

/* Divisor do SCK depois da inicialização: f = SOC_CLK_HZ / (2 (div + 1)). O padrão é 3 (12,5 MHz): com 1
 * (25 MHz), o controlador amostra o MISO antes de o cartão mudá-lo, e as leituras falham. */
void hal_sd_set_div(uint32_t div);

#endif /* HAL_SD_H */
