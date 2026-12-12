#include "dashboard.h"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdio.h>
#include <string.h>

enum { SIZE = 240 };
static uint8_t pixels[SIZE][SIZE][3];
static unsigned rectangles;
static bool check_cpu_usage_cell;

static void draw_rect(void *context, unsigned x, unsigned y,
                      unsigned width, unsigned height, uint16_t color)
{
    (void)context;
    assert(x + width <= SIZE && y + height <= SIZE);
    if (check_cpu_usage_cell) {
        assert(x >= 67 && x + width <= 136 && y >= 34 && y + height <= 55);
    }
    ++rectangles;
    for (unsigned row = y; row < y + height; ++row) {
        for (unsigned col = x; col < x + width; ++col) {
            pixels[row][col][0] = (uint8_t)((color & 31) * 255 / 31);
            pixels[row][col][1] = (uint8_t)(((color >> 5) & 63) * 255 / 63);
            pixels[row][col][2] = (uint8_t)((color >> 11) * 255 / 31);
        }
    }
}

static void write_u32(FILE *file, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i) fputc((int)((value >> (i * 8)) & 255), file);
}

static void save_preview(const char *path)
{
    FILE *file = fopen(path, "wb");
    assert(file);
    fputs("BM", file);
    write_u32(file, 54 + sizeof pixels);
    write_u32(file, 0);
    write_u32(file, 54);
    write_u32(file, 40);
    write_u32(file, SIZE);
    write_u32(file, (uint32_t)(-SIZE));
    fputc(1, file); fputc(0, file);
    fputc(24, file); fputc(0, file);
    for (unsigned i = 0; i < 6; ++i) write_u32(file, 0);
    const size_t written = fwrite(pixels, 1, sizeof pixels, file);
    const int close_status = fclose(file);
    assert(written == sizeof pixels && close_status == 0);
}

int main(int argc, char **argv)
{
    Dashboard state = {0};
    DashboardSurface surface = {0};
    if (argc == 4 && strcmp(argv[1], "--packet") == 0) {
        uint8_t input[DASHBOARD_PACKET_SIZE];
        FILE *file = fopen(argv[2], "rb");
        if (!file) return 1;
        const size_t count = fread(input, 1, sizeof input, file);
        const int trailing = fgetc(file);
        fclose(file);
        if (count != sizeof input || trailing != EOF ||
            !dashboard_receive(&state, input, count, 0)) {
            fputs("Invalid dashboard packet.\n", stderr);
            return 1;
        }
        dashboard_draw(&surface, &state, 0, SIZE, SIZE, draw_rect, NULL);
        save_preview(argv[3]);
        puts("Windows telemetry packet accepted and rendered.");
        return 0;
    }
    uint8_t sample[] = {'R', 'T', 1, 24, 58, 76, 67, 52, 0};
    assert(dashboard_crc8((const uint8_t *)"123456789", 9) == 0xf4);
    sample[8] = dashboard_crc8(sample, 8);
    const uint32_t now = UINT32_MAX - 1000;

    dashboard_draw(&surface, &state, now, SIZE, SIZE, draw_rect, NULL);
    static uint8_t blank[sizeof pixels];
    memcpy(blank, pixels, sizeof blank);
    assert(dashboard_receive(&state, sample, sizeof sample, now));
    assert(state.received && state.received_at == now);
    assert(state.readings[0] == 24 && state.readings[4] == 52);

    sample[3] = 100;
    assert(!dashboard_receive(&state, sample, sizeof sample, now + 1));
    sample[8] = dashboard_crc8(sample, 8);
    assert(!dashboard_receive(&state, sample, sizeof sample - 1, now + 1));
    sample[3] = 101;
    sample[8] = dashboard_crc8(sample, 8);
    assert(!dashboard_receive(&state, sample, sizeof sample, now + 1));
    assert(state.readings[0] == 24 && state.received_at == now);

    dashboard_draw(&surface, &state, now + 2000, SIZE, SIZE, draw_rect, NULL);
    assert(memcmp(blank, pixels, sizeof blank) != 0);
    if (argc == 2) save_preview(argv[1]);

    rectangles = 0;
    dashboard_draw(&surface, &state, now + 2100, SIZE, SIZE, draw_rect, NULL);
    assert(rectangles == 0);
    sample[3] = 100;
    sample[8] = dashboard_crc8(sample, 8);
    assert(dashboard_receive(&state, sample, sizeof sample, now + 2200));
    check_cpu_usage_cell = true;
    dashboard_draw(&surface, &state, now + 2200, SIZE, SIZE, draw_rect, NULL);
    check_cpu_usage_cell = false;
    assert(rectangles > 0);
    dashboard_draw(&surface, &state, now + 2200 + DASHBOARD_TIMEOUT_MS, SIZE, SIZE,
                   draw_rect, NULL);
    assert(memcmp(blank, pixels, sizeof blank) == 0);

    sample[3] = 100;
    sample[4] = (uint8_t)-40;
    sample[5] = 100;
    sample[6] = 125;
    sample[7] = 255;
    sample[8] = dashboard_crc8(sample, 8);
    assert(dashboard_receive(&state, sample, sizeof sample, 7000));
    DashboardSurface small = {0};
    dashboard_draw(&small, &state, 7000, 160, 120, draw_rect, NULL);
    surface.initialized = false;
    dashboard_draw(&surface, &state, 7000, SIZE, SIZE, draw_rect, NULL);

    puts("CRC, rejected packets, stale timeout, clock wrap, and metric-only redraw passed.");
    return 0;
}
