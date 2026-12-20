// SPDX-License-Identifier: Apache-2.0
// Host-side MMIO layout, validation and chronological readout checks.
#include "scope.h"
#include <assert.h>
#include <stddef.h>
#include <stdio.h>

_Static_assert(offsetof(SCOPE_TypeDef, CMD) == 0x00, "CMD offset");
_Static_assert(offsetof(SCOPE_TypeDef, STATUS) == 0x04, "STATUS offset");
_Static_assert(offsetof(SCOPE_TypeDef, SOURCES) == 0x08, "SOURCES offset");
_Static_assert(offsetof(SCOPE_TypeDef, DIVIDER) == 0x0c, "DIVIDER offset");
_Static_assert(offsetof(SCOPE_TypeDef, PRE) == 0x10, "PRE offset");
_Static_assert(offsetof(SCOPE_TypeDef, TRIGGER) == 0x14, "TRIGGER offset");
_Static_assert(offsetof(SCOPE_TypeDef, DEPTH) == 0x18, "DEPTH offset");
_Static_assert(offsetof(SCOPE_TypeDef, START) == 0x1c, "START offset");
_Static_assert(offsetof(SCOPE_TypeDef, INDEX) == 0x20, "INDEX offset");
_Static_assert(offsetof(SCOPE_TypeDef, LO) == 0x24, "LO offset");
_Static_assert(offsetof(SCOPE_TypeDef, HI) == 0x28, "HI offset");
_Static_assert(offsetof(SCOPE_TypeDef, TAP0) == 0x2c, "TAP0 offset");
_Static_assert(offsetof(SCOPE_TypeDef, TAP1) == 0x30, "TAP1 offset");
_Static_assert(offsetof(SCOPE_TypeDef, FAULT_SW) == 0x34, "FAULT_SW offset");

int main(void)
{
    SCOPE_TypeDef s = {.DEPTH = 1024, .INDEX = 88};
    assert(!SCOPE_Arm(&s, 0x8012, 1, 0, 0, 0, 0));
    assert(!SCOPE_Arm(&s, 0x10000, 1, 0, 0, 0, 0));
    assert(!SCOPE_Arm(&s, 0, 0, 0, 0, 0, 0));
    assert(!SCOPE_Arm(&s, 0, 65536, 0, 0, 0, 0));
    assert(!SCOPE_Arm(&s, 0, 1, 1024, 0, 0, 0));
    assert(!SCOPE_Arm(&s, 0, 1, 0, 6, 0, 0));
    assert(!SCOPE_Arm(&s, 0, 1, 0, 0, 4, 0));
    assert(!SCOPE_Arm(&s, 0, 1, 0, 0, 0, -32769));
    assert(!SCOPE_Arm(&s, 0, 1, 0, 0, 0, 32768));
    assert(s.CMD == 0 && s.DIVIDER == 0 && s.INDEX == 88);
    assert(SCOPE_Arm(&s, 0x7654, 65535, 1023, SCOPE_FALLING, 3, -32768));
    assert(s.CMD == 1 && s.PRE == 1023 && s.DIVIDER == 65535);
    assert(s.SOURCES == 0x7654 && s.TRIGGER == 0x80000032);
    assert(SCOPE_Arm(&s, 0x3210, 1, 0, SCOPE_FAULT, 0, 32767));
    assert(s.TRIGGER == 0x7fff0005);
    SCOPE_Force(&s);
    assert(s.CMD == 4);
    SCOPE_Stop(&s);
    assert(s.CMD == 2);

    uint32_t lo = 1, hi = 2;
    assert(!SCOPE_Read(&s, 0, &lo, &hi));
    assert(s.INDEX == 88 && lo == 1 && hi == 2);
    SCOPE_TypeDef frozen = {.STATUS = 6, .DEPTH = 1024, .START = 1017,
                            .LO = 0xfffe0001, .HI = 0x80007fff};
    assert(!SCOPE_Read(&frozen, 1024, &lo, &hi));
    assert(!SCOPE_Read(&frozen, 1, NULL, &hi));
    assert(frozen.INDEX == 0 && lo == 1 && hi == 2);
    for (uint32_t i = 0; i < 1024; ++i) {
        assert(SCOPE_Read(&frozen, i, &lo, &hi));
        assert(frozen.INDEX == (1017 + i) % 1024);
        assert(lo == 0xfffe0001 && hi == 0x80007fff);
    }
    SCOPE_TypeDef ext = {.STATUS = SCOPE_EXTERNAL | (160u << 16), .DEPTH = 32768};
    assert(!SCOPE_Arm(&ext, 0x3210, 159, 0, 0, 0, 0));
    assert(SCOPE_Arm(&ext, 0x3210, 160, 32767, 0, 0, 0));
    SCOPE_TypeDef failed = {.STATUS = SCOPE_EXTERNAL | SCOPE_UNAVAILABLE, .DEPTH = 1024};
    assert(!SCOPE_Arm(&failed, 0x3210, 180, 0, 0, 0, 0));
    SCOPE_TypeDef waiting = {.STATUS = SCOPE_DONE | SCOPE_EXTERNAL, .DEPTH = 32768};
    assert(!SCOPE_Read(&waiting, 0, &lo, &hi));
    SCOPE_TypeDef valid = {.STATUS = SCOPE_DONE | SCOPE_EXTERNAL | SCOPE_ROW_VALID,
                           .DEPTH = 32768, .START = 32767, .LO = 23, .HI = 47};
    assert(SCOPE_Read(&valid, 2, &lo, &hi) && valid.INDEX == 1 && lo == 23 && hi == 47);
    puts("SCOPE driver passed");
    return 0;
}
