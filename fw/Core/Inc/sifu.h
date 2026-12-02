#ifndef __SIFU_H
#define __SIFU_H

#include "periphery.h"

/* Регистры СИФУ. Используются младшие 16 бит, старшие при чтении равны нулю. */
typedef struct
{
  __I  uint32_t STATUS;             //0x00
  __I  uint32_t PERIOD;             //0x04
  __IO uint32_t CONTROL;            //0x08
  __IO uint32_t SAW_DIVIDER;        //0x0C
  __IO uint32_t ALPHA;              //0x10
  __IO uint32_t PULSE_LENGTH;       //0x14
  __IO uint32_t RC_COMPENSATION;    //0x18
} SIFU_TypeDef;

#define SIFU_CONTROL_WORK_EN          (1U << 0)
#define SIFU_CONTROL_SINC_SOURCE      (1U << 1)
#define SIFU_STATUS_GRID              (1U << 0)
#define SIFU_STATUS_FAULT             (1U << 1)
#define SIFU_STATUS_GRID_SIM_PRESENT  (1U << 2)
#define SIFU_STATUS_NSB_POS           3U
#define SIFU_STATUS_NSB_MSK           (0x3FU << SIFU_STATUS_NSB_POS) // AB, BA, BC, CB, CA, AC (0 = active)
#define SIFU_PERIOD_MSK               0xFFFFU

#define SIFU_ALPHA_MAX_TICKS   2669U
#define SIFU_ALPHA_MAX_DEG10   1200U

#if SIFU_CONNECTED
void SIFU_Init(void);
uint32_t SIFU_GridFreq100(void);
uint32_t SIFU_Deg10ToTicks(uint32_t angle);
uint32_t SIFU_TicksToDeg10(uint32_t ticks);

static inline void SIFU_Disable(void) { SIFU->CONTROL &= ~SIFU_CONTROL_WORK_EN; }
static inline void SIFU_Enable(void) { SIFU->CONTROL |= SIFU_CONTROL_WORK_EN; }
static inline uint32_t SIFU_Enabled(void) { return SIFU->CONTROL & SIFU_CONTROL_WORK_EN; }
static inline uint32_t SIFU_GridPresent(void) { return SIFU->STATUS & SIFU_STATUS_GRID; }
static inline uint32_t SIFU_Fault(void) { return SIFU->STATUS & SIFU_STATUS_FAULT; }
static inline uint32_t SIFU_GridSimulatorPresent(void) { return SIFU->STATUS & SIFU_STATUS_GRID_SIM_PRESENT; }

static inline void SIFU_SelectGridSimulator(uint32_t selected)
{
    if (selected) SIFU->CONTROL |= SIFU_CONTROL_SINC_SOURCE;
    else SIFU->CONTROL &= ~SIFU_CONTROL_SINC_SOURCE;
}

static inline void SIFU_SetAlpha(uint32_t ticks)
{
    SIFU->ALPHA = (ticks > SIFU_ALPHA_MAX_TICKS) ? SIFU_ALPHA_MAX_TICKS : ticks;
}
#endif

#endif /* __SIFU_H */
