/* CDT compiles this unit; the vendor tree is excluded from source discovery. */
#include "firmware_mode.h"
#if ASKORV_USE_FREERTOS
    .globl __askorv_freertos
    .set __askorv_freertos, 1
#include "../../third_party/FreeRTOS-Kernel/portable/GCC/RISC-V/portASM.S"
#endif
