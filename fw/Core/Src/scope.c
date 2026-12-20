// SPDX-License-Identifier: Apache-2.0
#include "scope.h"

bool SCOPE_Arm(SCOPE_TypeDef *s, uint32_t sources, uint32_t divider, uint32_t pre,
               uint32_t mode, uint32_t channel, int32_t level)
{
    if (!s || (sources & ~0x7777u) || !divider || divider > UINT16_MAX ||
        pre >= s->DEPTH || mode > SCOPE_FAULT || channel >= 4u ||
        level < INT16_MIN || level > INT16_MAX || (s->STATUS & SCOPE_UNAVAILABLE) ||
        divider < (s->STATUS >> 16))
        return false;
    SCOPE_Stop(s);
    s->SOURCES = sources;
    s->DIVIDER = divider;
    s->PRE = pre;
    s->TRIGGER = ((uint32_t)level << 16) | (channel << 4) | mode;
    s->CMD = SCOPE_CMD_ARM;
    return true;
}

void SCOPE_Stop(SCOPE_TypeDef *s)
{
    s->CMD = SCOPE_CMD_STOP;
}

void SCOPE_Force(SCOPE_TypeDef *s)
{
    s->CMD = SCOPE_CMD_FORCE;
}

bool SCOPE_Read(SCOPE_TypeDef *s, uint32_t index, uint32_t *lo, uint32_t *hi)
{
    if (!s || !lo || !hi || !(s->STATUS & SCOPE_DONE)) return false;
    uint32_t depth = s->DEPTH;
    if (index >= depth) return false;
    s->INDEX = (s->START + index) & (depth - 1u);
    if (s->STATUS & SCOPE_EXTERNAL) {
        unsigned timeout = 512;
        while (!(s->STATUS & SCOPE_ROW_VALID))
            if (!--timeout) return false;
    }
    *lo = s->LO;
    *hi = s->HI;
    return true;
}
