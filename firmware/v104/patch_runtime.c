#include "../dashboard.h"

bool v104_receive_clock(Dashboard *state, const uint8_t fields[7], uint32_t millis);
void v104_draw_frame(DashboardSurface *surface, const Dashboard *state,
                     uint32_t millis, uint8_t battery);

typedef struct {
    Dashboard latest;
    DashboardSurface screen;
    uint32_t ticks;
    uint8_t battery;
    bool battery_received;
} DisplayRuntime;

/* The patch extends the stock application's adjacent zero-initialized RAM
 * range by 32 bytes. Stock driver buffers and the stack stay in place. */
static DisplayRuntime *const runtime = (DisplayRuntime *)0x0002bbac;
_Static_assert(sizeof(DisplayRuntime) <= 32, "Display state must fit in the reserved RAM");

bool v104_capture(const uint8_t fields[7])
{
    const unsigned year = (unsigned)fields[0] | ((unsigned)fields[1] << 8);
    if (year >= 9500 && year <= 9500 + BATTERY_CHARGING &&
        fields[2] == 1 && fields[3] == 1 &&
        fields[4] == 0 && fields[5] == 0 && fields[6] == 0) {
        runtime->battery = year == 9601 ? 255 : (uint8_t)(year - 9500);
        runtime->battery_received = true;
        return true;
    }
    return v104_receive_clock(&runtime->latest, fields, runtime->ticks);
}

void v104_tick(void)
{
    Dashboard snapshot;
    unsigned interrupt_mask;
    __asm__ volatile ("mrs %0, primask\n\tcpsid i" : "=r"(interrupt_mask) :: "memory");
    const uint32_t now = ++runtime->ticks;
    for (unsigned i = 0; i < 5; ++i) snapshot.readings[i] = runtime->latest.readings[i];
    snapshot.received_at = runtime->latest.received_at;
    snapshot.received = runtime->latest.received;
    snapshot.idle = runtime->latest.idle;
    const uint8_t battery = runtime->battery_received ? runtime->battery : 255;
    __asm__ volatile ("msr primask, %0" :: "r"(interrupt_mask) : "memory");
    v104_draw_frame(&runtime->screen, &snapshot, now, battery);
}
