/* SPDX-License-Identifier: Apache-2.0 */
#ifndef ASKORV_CAN_H
#define ASKORV_CAN_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    volatile uint32_t ID, DLC, LOW, HIGH;
} CAN_Mailbox;
typedef struct {
    volatile uint32_t ID, MASK, CONFIG;
    uint32_t RESERVED;
} CAN_FilterBank;
typedef struct {
    volatile uint32_t CTRL, TIMING, IE, IP;
    volatile const uint32_t STATUS, ERR;
    uint32_t RESERVED0[2];
    CAN_Mailbox TX[3], RX[2]; /* Write RX[fifo].ID = 1 to release its head. */
    uint32_t RESERVED1[4];
    CAN_FilterBank FILTER[8];
} CAN_TypeDef;

#ifdef __cplusplus
extern "C" {
#endif

enum {
    CAN_IRQ_RX0 = 1u << 0, CAN_IRQ_RX1 = 1u << 1,
    CAN_IRQ_TX0 = 1u << 2, CAN_IRQ_TX1 = 1u << 3, CAN_IRQ_TX2 = 1u << 4,
    CAN_IRQ_OVERRUN0 = 1u << 5, CAN_IRQ_OVERRUN1 = 1u << 6,
    CAN_IRQ_BIT = 1u << 7, CAN_IRQ_STUFF = 1u << 8, CAN_IRQ_CRC = 1u << 9,
    CAN_IRQ_FORM = 1u << 10, CAN_IRQ_ACK = 1u << 11, CAN_IRQ_ARB_LOST = 1u << 12,
    CAN_IRQ_OVERLOAD = 1u << 13, CAN_IRQ_BUS_OFF = 1u << 14,
    CAN_IRQ_ALL = 0x7fffu, CAN_IRQ_W1C = 0x3ffcu
};
#define CAN_ID_EXT UINT32_C(0x40000000)
#define CAN_ID_RTR UINT32_C(0x80000000)
#define CAN_ID_BITS UINT32_C(0x1fffffff)
#define CAN_FRAME_MASK (CAN_ID_EXT | CAN_ID_RTR | CAN_ID_BITS)
#define CAN_RX_COUNT(status, fifo) (((status) >> (8u + 2u*(fifo))) & 3u)
#define CAN_TX_PENDING(status) ((status) & 7u)
#define CAN_REC(error) ((error) & 0xffu)
#define CAN_TEC(error) (((error) >> 8u) & 0x1ffu)
#define CAN_ERROR_STATE(error) (((error) >> 17u) & 3u)

typedef enum { CAN_NORMAL = 0, CAN_LISTEN_ONLY, CAN_LOOPBACK } CAN_Mode;
typedef enum { CAN_TX_INVALID = -1, CAN_TX_FULL = -2, CAN_TX_UNAVAILABLE = -3 } CAN_TxFailure;
typedef struct {
    uint32_t id; /* 11 or 29 bits, right aligned */
    uint8_t dlc;
    bool extended, remote;
    uint8_t data[8];
} CAN_Frame;

static inline uint32_t CAN_PackID(uint32_t id, bool extended, bool remote)
{
    return (id & CAN_ID_BITS) | (extended ? CAN_ID_EXT : 0u) | (remote ? CAN_ID_RTR : 0u);
}
static inline uint32_t CAN_GetIRQ(const CAN_TypeDef *can) { return can->IP; }
static inline void CAN_SetIRQMask(CAN_TypeDef *can, uint32_t mask) { can->IE = mask & CAN_IRQ_ALL; }
static inline void CAN_ClearIRQ(CAN_TypeDef *can, uint32_t mask) { can->IP = mask & CAN_IRQ_W1C; }
static inline void CAN_Start(CAN_TypeDef *can) { can->CTRL = can->CTRL | 1u; }
static inline void CAN_Stop(CAN_TypeDef *can) { can->CTRL = can->CTRL & ~UINT32_C(1); }

/* Call with controller stopped; arguments are physical TQ counts, not register encodings.
   Bitrate = SYSCLK_HZ / (prescaler * (1 + tseg1 + tseg2)). */
bool CAN_Init(CAN_TypeDef *can, CAN_Mode mode, unsigned prescaler, unsigned tseg1,
              unsigned tseg2, unsigned sjw);
bool CAN_SetFilter(CAN_TypeDef *can, unsigned bank, uint32_t id, uint32_t mask,
                   unsigned fifo, bool enable);
int CAN_TryTransmit(CAN_TypeDef *can, const CAN_Frame *frame);
bool CAN_TryReceive(CAN_TypeDef *can, unsigned fifo, CAN_Frame *frame);

#ifdef __cplusplus
}
#endif
#endif
