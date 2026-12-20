// SPDX-License-Identifier: Apache-2.0
// askoRV32 SCOPE. Four synchronous signed 16-bit channels, eight sources.
#ifndef ASKORV32_SCOPE_H
#define ASKORV32_SCOPE_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    volatile uint32_t CMD;           // 0x00
    volatile const uint32_t STATUS;  // 0x04
    volatile uint32_t SOURCES;       // 0x08, one nibble per channel
    volatile uint32_t DIVIDER;       // 0x0c, cycles per sample
    volatile uint32_t PRE;           // 0x10, trigger index
    volatile uint32_t TRIGGER;       // 0x14, {signed level, 10'b0, ch, 1'b0, mode}
    volatile const uint32_t DEPTH;   // 0x18, samples per channel
    volatile const uint32_t START;   // 0x1c, oldest physical position after DONE
    volatile uint32_t INDEX;         // 0x20, physical position
    volatile const uint32_t LO;      // 0x24, {CH1, CH0}
    volatile const uint32_t HI;      // 0x28, {CH3, CH2}
    volatile uint32_t TAP0;          // 0x2c, board-specific CPU probe pair
    volatile uint32_t TAP1;          // 0x30
    volatile uint32_t FAULT_SW;      // 0x34, bit 0, board can OR with hardware faults
} SCOPE_TypeDef;

enum {
    SCOPE_ACTIVE = 1u, SCOPE_TRIGGERED = 2u, SCOPE_DONE = 4u,
    SCOPE_EXTERNAL = 8u, SCOPE_ROW_VALID = 16u, SCOPE_UNAVAILABLE = 32u,
    SCOPE_CMD_ARM = 1u, SCOPE_CMD_STOP = 2u, SCOPE_CMD_FORCE = 4u
};
enum {
    SCOPE_AUTO, SCOPE_RISING, SCOPE_FALLING, SCOPE_GE, SCOPE_LE, SCOPE_FAULT
};

// Invalid arguments leave the previous capture intact. Sources 0..7, CH0 in bits 3:0.
bool SCOPE_Arm(SCOPE_TypeDef *s, uint32_t sources, uint32_t divider, uint32_t pre,
               uint32_t mode, uint32_t channel, int32_t level);
void SCOPE_Stop(SCOPE_TypeDef *s);
void SCOPE_Force(SCOPE_TypeDef *s);
// Logical index 0 is the oldest sample, PRE is the trigger sample.
bool SCOPE_Read(SCOPE_TypeDef *s, uint32_t index, uint32_t *lo, uint32_t *hi);

#endif
