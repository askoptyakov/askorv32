/* SPDX-License-Identifier: Apache-2.0 */
#include "can.h"

_Static_assert(offsetof(CAN_TypeDef, TX) == 0x20, "CAN TX layout");
_Static_assert(offsetof(CAN_TypeDef, RX) == 0x50, "CAN RX layout");
_Static_assert(offsetof(CAN_TypeDef, FILTER) == 0x80, "CAN filter layout");
_Static_assert(sizeof(CAN_TypeDef) == 0x100, "CAN window size");

bool CAN_Init(CAN_TypeDef *can, CAN_Mode mode, unsigned prescaler, unsigned tseg1,
              unsigned tseg2, unsigned sjw)
{
    if (!can || (can->CTRL & 1u) || (unsigned)mode > CAN_LOOPBACK || !prescaler ||
        prescaler > 256u || tseg1 < 2u || tseg1 > 16u || !tseg2 || tseg2 > 8u ||
        !sjw || sjw > 4u || sjw > tseg2) return false;
    can->CTRL = (uint32_t)mode << 1u;
    can->TIMING = (prescaler - 1u) | ((tseg1 - 1u) << 8u) |
                  ((tseg2 - 1u) << 12u) | ((sjw - 1u) << 15u);
    can->IE = 0;
    for (unsigned i=0; i<8u; ++i) can->FILTER[i].CONFIG = 0;
    return true;
}

bool CAN_SetFilter(CAN_TypeDef *can, unsigned bank, uint32_t id, uint32_t mask,
                   unsigned fifo, bool enable)
{
    if (!can || (can->CTRL & 1u) || bank >= 8u || fifo >= 2u ||
        ((id | mask) & ~CAN_FRAME_MASK)) return false;
    can->FILTER[bank].ID = id;
    can->FILTER[bank].MASK = mask;
    can->FILTER[bank].CONFIG = (fifo << 1u) | (unsigned)enable;
    return true;
}

int CAN_TryTransmit(CAN_TypeDef *can, const CAN_Frame *frame)
{
    if (!can || !frame || frame->dlc > 8u ||
        frame->id > (frame->extended ? CAN_ID_BITS : 0x7ffu)) return CAN_TX_INVALID;
    const uint32_t ctrl = can->CTRL;
    if (!(ctrl & 1u) || ((ctrl >> 1u) & 3u) == CAN_LISTEN_ONLY ||
        CAN_ERROR_STATE(can->ERR) >= 2u) return CAN_TX_UNAVAILABLE;
    const uint32_t pending = CAN_TX_PENDING(can->STATUS);
    for (unsigned i=0; i<3u; ++i) {
        if (pending & (1u << i)) continue;
        uint32_t low = 0, high = 0;
        if (!frame->remote) {
            for (unsigned j=0; j<frame->dlc; ++j) {
                if (j < 4u) low |= (uint32_t)frame->data[j] << (8u*j);
                else high |= (uint32_t)frame->data[j] << (8u*(j-4u));
            }
        }
        CAN_ClearIRQ(can, CAN_IRQ_TX0 << i);
        can->TX[i].ID = CAN_PackID(frame->id, frame->extended, frame->remote);
        can->TX[i].DLC = frame->dlc;
        can->TX[i].LOW = low;
        can->TX[i].HIGH = high;
        can->TX[i].DLC = 1u << 7u;
        return (int)i;
    }
    return CAN_TX_FULL;
}

bool CAN_TryReceive(CAN_TypeDef *can, unsigned fifo, CAN_Frame *frame)
{
    if (!can || !frame || fifo >= 2u || !CAN_RX_COUNT(can->STATUS, fifo)) return false;
    const uint32_t id = can->RX[fifo].ID;
    const uint32_t n = can->RX[fifo].DLC & 15u;
    const uint32_t low = can->RX[fifo].LOW, high = can->RX[fifo].HIGH;
    frame->extended = (id & CAN_ID_EXT) != 0;
    frame->remote = (id & CAN_ID_RTR) != 0;
    frame->id = id & (frame->extended ? CAN_ID_BITS : 0x7ffu);
    frame->dlc = (uint8_t)(n > 8u ? 8u : n);
    for (unsigned j=0; j<8u; ++j) {
        const uint32_t word = j < 4u ? low : high;
        frame->data[j] = frame->remote || j >= frame->dlc ? 0u : (uint8_t)(word >> (8u*(j & 3u)));
    }
    can->RX[fifo].ID = 1u;
    return true;
}
