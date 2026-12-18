/*
 *****************************************************************************************
 * @file        soc.h
 * @device      AskoRV32
 * @brief       ФАЙЛ СОЗДАН КОНФИГУРАТОРОМ ПЛИС (sw/socgen/socgen.py) из fw/boards/mpm_can/mpm_can.gwsoc - не редактируйте вручную.
 *              Частота, устройства (адреса, указатели, настройки), прерывания периферии и имена
 *              выводов GPIO собранной ПЛИС. Типы регистров - в заголовках драйверов (gpio.h, uart.h, plic.h...).
 *****************************************************************************************
 */
#ifndef __SOC_H
#define __SOC_H

/* Плата и ПЛИС */
#define SOC_BOARD						"MPM v0.0.1 CAN smoke test"
#define SOC_FPGA						"GW2A-LV18PG256C8/I7"		//GW2A-18
#define SOC_FPGA_EMBEDDED_FLASH			0		//Есть встроенная flash конфигурации

/* Ядро и память */
#define SOC_CORE_PIPELINE				1		//1 - конвейерное, 0 - однотактное
#define SOC_M_EXT						1		//Расширение M (mul/div)
#define SOC_DEBUG						1		//Отладчик JTAG
#define SOC_IMEM_BYTES					32768U
#define SOC_DMEM_BYTES					8192U

/* Частота шины периферии (clk_per), Гц: от неё считают таймер STIM, UART и mtime в CLINT */
#define SYSCLK_HZ						60000000U

/* Системные устройства процессора (cpu.sv): адреса и указатели; типы регистров - в clint.h и plic.h */
#define CLINT_BASE						(0x02000000U)
#define CLINT							((CLINT_TypeDef*) CLINT_BASE)
#define PLIC_BASE						(0x0C000000U)
#define PLIC							((PLIC_TypeDef*) PLIC_BASE)

/* Устройства. <ТИП>_PRESENT - есть ли в ПЛИС блоки типа, <ТИП>_COUNT - сколько их.
   Для каждого блока: <ИМЯ>_BASE - адрес регистров, <ИМЯ> - указатель на регистры, настройки <ИМЯ>_xxx.
   Драйверы (gpio.c, uart.c...) работают с первым блоком типа под именем типа (GPIO, UART...) */
#define GPIO_PRESENT					0
#define GPIO_COUNT						0U
#define TM1638_PRESENT					0
#define TM1638_COUNT					0U
#define STIM_PRESENT					0
#define STIM_COUNT						0U
#define UART_PRESENT					0
#define UART_COUNT						0U
#define SPIFLASH_PRESENT				0
#define SPIFLASH_COUNT					0U
#define SIFU_PRESENT					0
#define SIFU_COUNT						0U
#define ADC121_PRESENT					0
#define ADC121_COUNT					0U
#define PIREG_PRESENT					0
#define PIREG_COUNT						0U
#define CAN_PRESENT						1
#define CAN_COUNT						2U

/* CAN1 (CAN) */
#define CAN1_BASE						(0x1C000000U)
#define CAN1							((CAN_TypeDef*) CAN1_BASE)
#define CAN_BASE						CAN1_BASE		//Драйверы: первый блок типа
#define CAN								CAN1

/* CAN2 (CAN) */
#define CAN2_BASE						(0x11000000U)
#define CAN2							((CAN_TypeDef*) CAN2_BASE)

/* Прерывания периферии. Источники PLIC (векторный режим, start.S): обработчик источника S -
   PLIC_SRCS_IRQHandler; ниже - понятные имена. Локальные линии: LIn_IRQHandler, номер LIn_IRQn */
#define PLIC_NUM_SOURCES				8U
typedef enum
{
  PLIC_SRC_CAN1 = 1,		//CAN1
  PLIC_SRC_CAN2 = 2		//CAN2
} PLIC_SRC_Type;
#define PLIC_CAN1_IRQHandler			PLIC_SRC1_IRQHandler
#define PLIC_CAN2_IRQHandler			PLIC_SRC2_IRQHandler

/* Выводы GPIO: имя цепи из конфигуратора -> <ИМЯ>_PIN (номер линии) и <ИМЯ>_PORT (блок GPIO);
   цепь LED[3] даёт имя LED3. Шина (LED[0], LED[1]...) на одном блоке: <ИМЯ>_MSK, <ИМЯ>_POS, <ИМЯ>_PORT.
   Работа по имени - макросы GPIO_WRITE(LED3, GPIO_PIN_SET), GPIO_READ(...), GPIO_MODE(...) в gpio.h */
/* выводов GPIO нет */

#endif /* __SOC_H */
