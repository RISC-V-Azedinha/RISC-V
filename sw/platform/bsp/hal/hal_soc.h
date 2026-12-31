#ifndef HAL_SOC_H
#define HAL_SOC_H

#include <stdint.h>
#include <stdbool.h>
#include "memory_map.h"

/*
 * Identificação do SoC (sysid): versão, relógio, núcleo, periféricos e commit do bitstream que está na placa.
 *
 * O software é compilado para uma configuração (soc_config.h: SOC_VERSION, SOC_FEATURES, SOC_HAS_*); o sysid diz
 * qual é a do bitstream. hal_soc_check() compara as duas e avisa pela UART quando não batem, o que evita horas
 * procurando um defeito que é só um bitstream antigo ou de outra configuração.
 */

/* Núcleos (registrador CORE) */
#define SOC_CORE_MONOCICLO   1u
#define SOC_CORE_MULTICICLO  2u
#define SOC_CORE_PIPELINE    3u

typedef struct {
    uint32_t version;       // maior << 16 | menor << 8 | correção
    uint32_t clk_hz;
    uint32_t features;      // bit i = i-ésimo subordinado (SOC_FEATURE_*)
    uint32_t core;          // SOC_CORE_*
    uint32_t build;         // commit do bitstream (8 dígitos hexadecimais), 0 sem build.tcl
} soc_info_t;

/* Resultado de hal_soc_check() */
typedef enum {
    SOC_CHECK_OK = 0,           // versão maior.menor igual e todos os periféricos esperados presentes
    SOC_CHECK_SEM_SYSID,        // bitstream anterior à v2.3 (sem o sysid) ou outro SoC
    SOC_CHECK_VERSAO,           // versão maior.menor diferente da do software
    SOC_CHECK_FALTA_PERIFERICO, // um periférico com SOC_HAS_* = 1 não está no bitstream
} soc_check_t;

/*
 * Lê a identificação. Retorna false (e não toca em *info) se o bitstream não tem o sysid: a leitura de um
 * endereço sem subordinado não derruba o programa, a HAL a sonda com um tratador de exceção temporário.
 */
bool hal_soc_info(soc_info_t *info);

/* Nome do núcleo ("multiciclo", ...) */
const char *hal_soc_core_name(uint32_t core);

/*
 * Compara o bitstream com a configuração do software (SOC_VERSION e SOC_FEATURES). Se `verbose`, imprime a
 * identificação e as diferenças pela UART (precisa de hal_uart_init antes). Diferença só na correção (o terceiro
 * número da versão) ou periféricos a mais no bitstream não são erro.
 */
soc_check_t hal_soc_check(bool verbose);

/*
 * O bitstream tem o bloco? `feature` é um SOC_FEATURE_* (soc_config.h). Para os blocos que dependem da placa
 * (SOC_FEATURES_BOARD, como a DDR2, que só a Nexys A7 tem), é o jeito de saber em tempo de execução. Sem o sysid,
 * responde pelo SOC_FEATURES da compilação.
 */
bool hal_soc_has(uint32_t feature);

/*
 * Espera a DDR2 ficar pronta (calibração do controlador, uns 100 µs depois de ligar), por até `timeout_ms`.
 * Retorna false se a placa não tem DDR2 ou se a calibração não terminou a tempo.
 */
bool hal_soc_ddr2_ready(uint32_t timeout_ms);

#endif /* HAL_SOC_H */
