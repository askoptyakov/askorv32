#include "firmware_mode.h"

#if ASKORV_USE_FREERTOS
#include "FreeRTOS.h"
#include "task.h"
#include "plic.h"
#if defined(CAN_PRESENT) && CAN_PRESENT
#include <stdbool.h>
extern bool askorv_freertos_plic_irq(uint32_t src) __attribute__((weak));
#endif

extern void freertos_risc_v_trap_handler(void);

/* Watch these in the debugger. The example deliberately leaves outputs untouched. */
volatile uint32_t askorv_rtos_heartbeat;
volatile uint32_t askorv_rtos_fault;
volatile uint32_t askorv_rtos_mcause;
volatile uint32_t askorv_rtos_mepc;

void askorv_freertos_panic(void)
{
    __asm volatile ("csrci mstatus, 8" ::: "memory");
    __asm volatile ("csrr %0, mcause" : "=r"(askorv_rtos_mcause));
    __asm volatile ("csrr %0, mepc" : "=r"(askorv_rtos_mepc));
    askorv_rtos_fault = 1U;
    for (;;) {
        __asm volatile ("nop");
    }
}

/* Called from the stock port after saving context. These are not __IRQ handlers. */
void freertos_risc_v_application_exception_handler(void)
{
    askorv_freertos_panic();
}

void freertos_risc_v_application_interrupt_handler(void)
{
#if defined(CAN_PRESENT) && CAN_PRESENT
    uint32_t mcause;
    __asm volatile ("csrr %0, mcause" : "=r"(mcause));
    if (mcause == UINT32_C(0x8000000b) && askorv_freertos_plic_irq != NULL) {
        uint32_t src = PLIC_Claim();
        if (src == 0) return;
        /* The opt-in handler services the peripheral before PLIC completion. */
        if (src <= PLIC_NUM_SOURCES && askorv_freertos_plic_irq(src)) {
            PLIC_Complete((PLIC_SRC_Type)src);
            return;
        }
    }
#endif
    askorv_freertos_panic();
}

void vApplicationMallocFailedHook(void)
{
    askorv_freertos_panic();
}

void vApplicationStackOverflowHook(TaskHandle_t task, char *name)
{
    (void)task;
    (void)name;
    askorv_freertos_panic();
}

/* Application code goes here. The board configurator does not replace this file. */
static void heartbeat_task(void *arg)
{
    (void)arg;
    const TickType_t ticks = pdMS_TO_TICKS(100U);
    const TickType_t period = ticks > 0 ? ticks : 1U;
    TickType_t last_wake = xTaskGetTickCount();

    for (;;) {
        ++askorv_rtos_heartbeat;
        (void)xTaskDelayUntil(&last_wake, period);
    }
}

int main(void)
{
    /* This scaffold owns the M-mode trap entry; keep peripheral IRQ sources disabled. */
    __asm volatile ("csrci mstatus, 8" ::: "memory");
    __asm volatile ("csrw mie, zero" ::: "memory");
    __asm volatile ("csrw mtvec, %0" :: "r"(freertos_risc_v_trap_handler) : "memory");

    if (xTaskCreate(heartbeat_task, "heartbeat", configMINIMAL_STACK_SIZE,
                    NULL, tskIDLE_PRIORITY + 1U, NULL) != pdPASS) {
        askorv_freertos_panic();
    }
    vTaskStartScheduler();
    askorv_freertos_panic();
}
#endif /* ASKORV_USE_FREERTOS */
