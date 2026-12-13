#ifndef RT100_DASHBOARD_H
#define RT100_DASHBOARD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { DASHBOARD_PACKET_SIZE = 9, DASHBOARD_TIMEOUT_MS = 24000 };
enum { BATTERY_CHARGING = 102 };

typedef struct {
    uint8_t readings[5];
    uint8_t battery_code;
    uint16_t used_tenths;
    uint32_t received_at;
    bool received;
    bool idle;
    uint16_t total_gb;
} Dashboard;

typedef struct {
    uint8_t values[5];
    bool initialized;
    uint8_t battery;
    bool idle;
    uint16_t used_tenths, total_gb;
} DashboardSurface;

typedef void (*FillRect)(void *context, unsigned x, unsigned y,
                         unsigned width, unsigned height, uint16_t rgb565);

uint8_t dashboard_crc8(const uint8_t *bytes, size_t count);
bool dashboard_receive(Dashboard *state, const uint8_t *packet,
                       size_t length, uint32_t now_ms);
void dashboard_draw(DashboardSurface *surface, const Dashboard *state, uint32_t now_ms,
                    unsigned width, unsigned height, FillRect fill, void *context);
void dashboard_draw_battery(DashboardSurface *surface, uint8_t battery, bool first_draw,
                            FillRect fill, void *context);

#endif
