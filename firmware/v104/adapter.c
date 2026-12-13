#include "../dashboard.h"

/* Addresses are for the unmodified V104 display application only. Its file
 * offsets at and above 0x10000 are loaded at 0x01000200 plus the offset. */
typedef void (*StockFill)(unsigned, unsigned, unsigned, unsigned, uint16_t);
static void lcd_fill(void *context, unsigned x, unsigned y,
                     unsigned width, unsigned height, uint16_t rgb565)
{
    (void)context;
    ((StockFill)(uintptr_t)0x0101070d)(x, y, width, height, rgb565);
}

void v104_draw_frame(DashboardSurface *surface, const Dashboard *state,
                     uint32_t millis, uint8_t battery)
{
    const bool first_draw = !surface->initialized;
    dashboard_draw(surface, state, millis, 240, 240, lcd_fill, 0);
    dashboard_draw_battery(surface, battery, first_draw, lcd_fill, 0);
    const bool idle = state->idle && state->received &&
                      millis - state->received_at < DASHBOARD_TIMEOUT_MS;
    if (surface->idle != idle) {
        static const uint8_t leaf[] = {
            0x03, 0x1f, 0x7d, 0x7b, 0xf7, 0xef, 0x5e, 0x80
        };
        if (idle) {
            for (unsigned y = 0; y < 8; ++y)
                for (unsigned x = 0; x < 8; ++x)
                    if (leaf[y] & (128u >> x))
                        lcd_fill(0, 212 + x * 2, 7 + y * 2, 2, 2, 0x7f4e);
        } else {
            lcd_fill(0, 212, 7, 16, 16, 0x10e4);
        }
        surface->idle = idle;
    }
}

/* This is the seven-byte payload seen by the display before the stock clock
 * handler performs BCD conversion: little-endian year, month/day/h/m/s.
 * The keyboard's host-side clock command uses big-endian year. */
bool v104_receive_clock(Dashboard *state, const uint8_t fields[7], uint32_t millis)
{
    const unsigned year = (unsigned)fields[0] | ((unsigned)fields[1] << 8);
    if (year < 7000 || year > 9999 ||
        fields[2] < 1 || fields[2] > 12 || fields[3] < 1 || fields[3] > 28 ||
        fields[4] > 23 || fields[5] > 59 || fields[6] > 59) return false;

    const unsigned thermal = (year - 7000) * 12 + fields[2] - 1;
    const bool idle = fields[3] > 14;
    const unsigned day = fields[3] - (idle ? 14u : 0u);
    const unsigned usage = (((day - 1u) * 24 + fields[4]) * 60 + fields[5]) * 60 + fields[6];
    if (thermal >= 167u * 167 || usage >= 102u * 102 * 102) return false;

    const unsigned cpu_temp = thermal / 167;
    const unsigned gpu_temp = thermal % 167;
    const unsigned cpu_load = usage / (102 * 102);
    const unsigned gpu_load = usage / 102 % 102;
    const unsigned ram_load = usage % 102;
    uint8_t packet[DASHBOARD_PACKET_SIZE] = {
        'R', 'T', 1,
        cpu_load == 101 ? 255 : (uint8_t)cpu_load,
        cpu_temp == 166 ? 128 : (uint8_t)((int)cpu_temp - 40),
        gpu_load == 101 ? 255 : (uint8_t)gpu_load,
        gpu_temp == 166 ? 128 : (uint8_t)((int)gpu_temp - 40),
        ram_load == 101 ? 255 : (uint8_t)ram_load,
        0
    };
    packet[8] = dashboard_crc8(packet, 8);
    if (!dashboard_receive(state, packet, sizeof packet, millis)) return false;
    state->idle = idle;
    return true;
}
