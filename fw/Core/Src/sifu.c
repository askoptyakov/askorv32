#include "sifu.h"

#if SIFU_CONNECTED
#define SIFU_DIVIDER   ((SYSCLK_HZ + 400000U) / 800000U - 1U)
#define SIFU_SAW_HZ    (SYSCLK_HZ / (2U * (SIFU_DIVIDER + 1U)))

static uint32_t saw_hz(void)
{
    uint32_t divider = SIFU->SAW_DIVIDER;
    return SYSCLK_HZ / (2U * (divider + 1U));
}

static uint32_t grid_period(void)
{
    return SIFU->PERIOD & SIFU_PERIOD_MSK;
}

static uint32_t saw_period(void)
{
    uint32_t period = grid_period();
    return period ? period : (saw_hz() + 25U) / 50U;
}

void SIFU_Init(void)
{
    SIFU->CONTROL = 0U;
    SIFU->SAW_DIVIDER = SIFU_DIVIDER;
    SIFU->RC_COMPENSATION = (SIFU_SAW_HZ * 8U + 5000U) / 10000U; //800 мкс
    SIFU->PULSE_LENGTH = (SIFU_SAW_HZ * 3U + 5000U) / 10000U - 1U; //300 мкс, границы включены
    SIFU_SetAlpha(SIFU_Deg10ToTicks(SIFU_ALPHA_MAX_DEG10));
}

uint32_t SIFU_GridFreq100(void)
{
    uint32_t period = grid_period();
    return period ? (100U * saw_hz() + period / 2U) / period : 0U;
}

uint32_t SIFU_Deg10ToTicks(uint32_t angle)
{
    return (angle * saw_period() + 1800U) / 3600U;
}

uint32_t SIFU_TicksToDeg10(uint32_t ticks)
{
    uint32_t period = saw_period();
    return (ticks * 3600U + period / 2U) / period;
}
#endif
