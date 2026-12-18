/* SPDX-License-Identifier: Apache-2.0
 * MPM SRAM/JTAG diagnostic: internal CAN loopback only, no power-stage I/O.
 */
/* The default Eclipse source tree also includes this directory. */
#ifdef ASKORV_MPM_CAN_SMOKE
#include "can.h"
#include "plic.h"

volatile uint32_t can_smoke_result;
volatile uint32_t can_smoke_irq_hits[2];
volatile uint32_t can_smoke_seen[2];

static void irq_can(CAN_TypeDef *dev, unsigned index)
{
    uint32_t flags = CAN_GetIRQ(dev);
    CAN_Frame frame;
    if (CAN_TryReceive(dev, index, &frame)) {
        if (frame.id == 0x123u+index && frame.dlc == 2 &&
            frame.data[0] == 0x12u && frame.data[1] == 0xA5u &&
            !frame.extended && !frame.remote)
            can_smoke_seen[index] = 1u;
        else
            can_smoke_seen[index] = 0xffu;
    }
    CAN_ClearIRQ(dev, flags);
    ++can_smoke_irq_hits[index];
}
__IRQ void PLIC_CAN1_IRQHandler(void)
{
    irq_can(CAN1, 0);
    PLIC_Complete(PLIC_SRC_CAN1);
}
__IRQ void PLIC_CAN2_IRQHandler(void)
{
    irq_can(CAN2, 1);
    PLIC_Complete(PLIC_SRC_CAN2);
}
int main(void)
{
    CAN_Frame frame = {0};
    can_smoke_result = 0x43414e01u;
    /* 60 MHz / (10 * (1 + 9 + 2)) = 500 kbit/s, sample at 10/12. */
    if (SYSCLK_HZ != 60000000u ||
        !CAN_Init(CAN1, CAN_LOOPBACK, 10, 9, 2, 1) ||
        !CAN_Init(CAN2, CAN_LOOPBACK, 10, 9, 2, 1) ||
        !CAN_SetFilter(CAN1, 0, 0x123u, CAN_ID_EXT|0x7ffu, 0, true) ||
        !CAN_SetFilter(CAN2, 0, 0x124u, CAN_ID_EXT|0x7ffu, 1, true))
        return 1;
    PLIC_Init();
    PLIC_SetPriority(PLIC_SRC_CAN1, 1);
    PLIC_SetPriority(PLIC_SRC_CAN2, 1);
    PLIC_Enable(PLIC_SRC_CAN1);
    PLIC_Enable(PLIC_SRC_CAN2);
    CAN_SetIRQMask(CAN1, CAN_IRQ_RX0 | CAN_IRQ_TX0);
    CAN_SetIRQMask(CAN2, CAN_IRQ_RX1 | CAN_IRQ_TX0);
    CAN_Start(CAN1);
    CAN_Start(CAN2);
    IRQ_Enable(MEI_IRQn);
    __enable_irq();
    frame.id = 0x123u;
    frame.dlc = 2;
    frame.data[0] = 0x12u;
    frame.data[1] = 0xA5u;
    if (CAN_TryTransmit(CAN1, &frame) != 0) return 2;
    ++frame.id;
    if (CAN_TryTransmit(CAN2, &frame) != 0) return 3;
    for (volatile unsigned t=0; t<100000u; ++t) {
        if (can_smoke_seen[0] == 1u && can_smoke_seen[1] == 1u &&
            can_smoke_irq_hits[0] && can_smoke_irq_hits[1] &&
            !CAN_TX_PENDING(CAN1->STATUS) && !CAN_TX_PENDING(CAN2->STATUS)) {
            can_smoke_result = 0x43414e00u;
            return 0;
        }
    }
    can_smoke_result = 0x43414effu;
    return 4;
}
#endif /* ASKORV_MPM_CAN_SMOKE */
