#ifndef ASKORV_FREERTOS_CONFIG_H
#define ASKORV_FREERTOS_CONFIG_H

#include <stdint.h>
#include "firmware_mode.h"
#include "soc.h"
#include "clint.h"

/* CLINT increments at SYSCLK_HZ. The stock port rounds cycles per tick down. */
#define configCPU_CLOCK_HZ                   MTIME_HZ
#define configTICK_RATE_HZ                   ASKORV_RTOS_TICK_HZ
#define configMTIME_BASE_ADDRESS             (CLINT_BASE + 0xBFF8UL)
#define configMTIMECMP_BASE_ADDRESS          (CLINT_BASE + 0x4000UL)
#if (configTICK_RATE_HZ < 1) || (configTICK_RATE_HZ > 10000)
#error "FreeRTOS tick frequency must be within 1..10000 Hz"
#endif

#define configUSE_PREEMPTION                 1
#define configUSE_TIME_SLICING               0
#define configIDLE_SHOULD_YIELD              0
#define configMAX_PRIORITIES                 4
#define configMINIMAL_STACK_SIZE             128  /* 32-bit words */
#define configMAX_TASK_NAME_LEN              12
#define configUSE_16_BIT_TICKS               0
#define configUSE_IDLE_HOOK                  0
#define configUSE_TICK_HOOK                  0
#define configUSE_TIMERS                     0
#define configUSE_MUTEXES                    1
#define configUSE_CO_ROUTINES                0
#define configUSE_TASK_NOTIFICATIONS         1
#define configSUPPORT_STATIC_ALLOCATION      0
#define configSUPPORT_DYNAMIC_ALLOCATION     1
#define configTOTAL_HEAP_SIZE                (3 * 1024)
#define configUSE_PORT_OPTIMISED_TASK_SELECTION 1
#define configCHECK_FOR_STACK_OVERFLOW       2
#define configUSE_MALLOC_FAILED_HOOK         1

#define INCLUDE_vTaskDelay                   1
#define INCLUDE_xTaskDelayUntil              1
#define INCLUDE_vTaskSuspend                 1
#define INCLUDE_uxTaskGetStackHighWaterMark   1

/* The port reuses the 2 KiB startup stack for interrupts after scheduler entry. */
void askorv_freertos_panic(void) __attribute__((noreturn));
#define configASSERT(condition) do { if (!(condition)) askorv_freertos_panic(); } while (0)

#endif
