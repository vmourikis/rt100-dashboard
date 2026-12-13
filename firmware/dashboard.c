#include "dashboard.h"

enum {
    CPU_USAGE, CPU_TEMP, GPU_USAGE, GPU_TEMP, RAM_USAGE,
    MISSING_PERCENT = 255, MISSING_TEMP = 128
};

static const char glyph_chars[] = "0123456789CPUGRAM%~-BTHIN^";
static const uint8_t glyphs[][7] = {
    {14,17,19,21,25,17,14}, {4,12,4,4,4,4,14},
    {14,17,1,2,4,8,31},    {30,1,1,14,1,1,30},
    {2,6,10,18,31,2,2},    {31,16,16,30,1,1,30},
    {14,16,16,30,17,17,14},{31,1,2,4,8,8,8},
    {14,17,17,14,17,17,14},{14,17,17,15,1,1,14},
    {14,17,16,16,16,17,14},{30,17,17,30,16,16,16},
    {17,17,17,17,17,17,14},{14,17,16,23,17,17,15},
    {30,17,17,30,20,18,17},{14,17,17,31,17,17,17},
    {17,27,21,21,17,17,17},{25,25,2,4,8,19,19},
    {6,9,9,6,0,0,0},      {0,0,0,31,0,0,0},
    {30,17,17,30,17,17,30}, {31,4,4,4,4,4,4},
    {17,17,17,31,17,17,17}, {14,4,4,4,4,4,14},
    {17,25,25,21,19,19,17}, {2,6,12,31,6,12,8}
};

uint8_t dashboard_crc8(const uint8_t *bytes, size_t count)
{
    uint8_t crc = 0;
    for (size_t i = 0; i < count; ++i) {
        crc ^= bytes[i];
        for (unsigned bit = 0; bit < 8; ++bit) {
            const uint8_t high_bit = crc & 0x80;
            crc = (uint8_t)(crc << 1);
            if (high_bit) crc ^= 7;
        }
    }
    return crc;
}

static bool valid_usage(uint8_t byte)
{
    return byte <= 100 || byte == MISSING_PERCENT;
}

static int decode_temperature(uint8_t byte)
{
    return byte < 128 ? byte : (int)byte - 256;
}

static bool valid_temperature(uint8_t byte)
{
    const int value = decode_temperature(byte);
    return byte == MISSING_TEMP || (value >= -40 && value <= 125);
}

bool dashboard_receive(Dashboard *state, const uint8_t *packet,
                       size_t length, uint32_t now_ms)
{
    if (length != DASHBOARD_PACKET_SIZE || packet[0] != 'R' ||
        packet[1] != 'T' || packet[2] != 1 ||
        dashboard_crc8(packet, DASHBOARD_PACKET_SIZE - 1) != packet[8]) return false;

    const uint8_t *fields = packet + 3;
    if (!valid_usage(fields[CPU_USAGE]) || !valid_temperature(fields[CPU_TEMP]) ||
        !valid_usage(fields[GPU_USAGE]) || !valid_temperature(fields[GPU_TEMP]) ||
        !valid_usage(fields[RAM_USAGE])) return false;

    for (unsigned i = 0; i < 5; ++i) state->readings[i] = fields[i];
    state->received_at = now_ms;
    state->received = true;
    return true;
}

static void draw_text(FillRect fill, void *context, unsigned x, unsigned y,
                      unsigned scale, uint16_t color, const char *text)
{
    for (; *text; ++text, x += 6 * scale) {
        unsigned glyph = 0;
        while (glyph_chars[glyph] && glyph_chars[glyph] != *text) ++glyph;
        if (!glyph_chars[glyph]) continue;
        for (unsigned row = 0; row < 7; ++row) {
            for (unsigned col = 0; col < 5; ++col) {
                if (glyphs[glyph][row] & (16u >> col)) {
                    fill(context, x + col * scale, y + row * scale, scale, scale, color);
                }
            }
        }
    }
}

static void draw_value(FillRect fill, void *context, unsigned right, unsigned y,
                       unsigned scale, int value, bool available, bool temp)
{
    char text[7];
    unsigned length = 0;
    if (!available) {
        text[length++] = '-';
        text[length++] = '-';
    } else {
        if (value < 0) { text[length++] = '-'; value = -value; }
        const unsigned magnitude = (unsigned)value;
        if (magnitude >= 100) text[length++] = (char)('0' + magnitude / 100);
        if (magnitude >= 10) text[length++] = (char)('0' + magnitude / 10 % 10);
        text[length++] = (char)('0' + magnitude % 10);
        text[length++] = temp ? '~' : '%';
        if (temp) text[length++] = 'C';
    }
    text[length] = '\0';
    draw_text(fill, context, right - (6 * length - 1) * scale, y, scale, 0xffff, text);
}

void dashboard_draw_battery(DashboardSurface *surface, uint8_t battery, bool first_draw,
                            FillRect fill, void *context)
{
    const unsigned y = 8;
    const unsigned scale = 2;
    if (first_draw) draw_text(fill, context, 12, y, scale, 0x8f56, "BAT");
    if (first_draw || surface->battery != battery) {
        fill(context, 69, y, 114, 14, 0x10e4);
        if (battery == BATTERY_CHARGING) {
            draw_text(fill, context, 69, y, scale, 0xff26, "^");
            draw_text(fill, context, 87, y, scale, 0xffff, "CHARGING");
        } else {
            draw_value(fill, context, 115, y, scale, battery, battery <= 100, false);
        }
        surface->battery = battery;
    }
}

void dashboard_draw(DashboardSurface *surface, const Dashboard *state, uint32_t now_ms,
                    unsigned width, unsigned height, FillRect fill, void *context)
{
    if (width < 160 || height < 120) return;
    const unsigned scale = width >= 240 && height >= 150 ? 3 : 2;
    const unsigned line = (height - 16) / 3;
    const unsigned margin = scale * 4;
    const unsigned temperature_right = width - margin;
    const unsigned usage_right = width * 57 / 100;
    const bool live = state->received &&
                      (uint32_t)(now_ms - state->received_at) < DASHBOARD_TIMEOUT_MS;
    const uint16_t background = 0x10e4;
    const bool first_draw = !surface->initialized;

    if (first_draw) fill(context, 0, 0, width, height, background);
    for (unsigned row = 0; row < 3; ++row) {
        static const char *const labels[] = {"CPU", "GPU", "RAM"};
        static const uint16_t label_colors[] = {0x8f56, 0x865f, 0xee93};
        const unsigned y = 8 + row * line + (line - 7 * scale) / 2;
        const unsigned usage_index = row * 2;
        const uint8_t usage = live ? state->readings[usage_index] : MISSING_PERCENT;

        if (first_draw) {
            draw_text(fill, context, margin, y, scale, label_colors[row], labels[row]);
            if (row < 2) {
                fill(context, margin, 8 + (row + 1) * line,
                     width - 2 * margin, 1, 0x3248);
            }
        }
        if (first_draw || surface->values[usage_index] != usage) {
            const unsigned slot = 23 * scale;
            fill(context, usage_right - slot, y, slot, 7 * scale, background);
            draw_value(fill, context, usage_right, y, scale, usage,
                       usage != MISSING_PERCENT, false);
            surface->values[usage_index] = usage;
        }
        if (row < 2) {
            const unsigned temp_index = usage_index + 1;
            const uint8_t temp = live ? state->readings[temp_index] : MISSING_TEMP;
            if (first_draw || surface->values[temp_index] != temp) {
                const unsigned slot = 29 * scale;
                fill(context, temperature_right - slot, y, slot, 7 * scale, background);
                draw_value(fill, context, temperature_right, y, scale,
                           decode_temperature(temp), temp != MISSING_TEMP, true);
                surface->values[temp_index] = temp;
            }
        }
    }
    surface->initialized = true;
}
