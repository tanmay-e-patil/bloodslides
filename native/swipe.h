#pragma once

#include <math.h>
#include <stdbool.h>

// MultitouchSupport contact frame ABI on Apple Silicon.
typedef struct {
    int frame;
    double timestamp;
    int identifier, state, finger, hand;
    float x, y, vx, vy;
    float size;
    int unused;
    float angle, major, minor;
    float absolute[4];
    int reserved[2];
    float density;
} BSContact;

_Static_assert(sizeof(BSContact) == 96, "Unexpected contact stride");

typedef struct {
    bool tracking, blocked;
    float x, y;
    double started;
} BSSwipe;

static inline int bs_swipe_frame(BSSwipe *s, const BSContact *contacts, int count, double now) {
    int fingers = 0;
    float x = 0, y = 0;
    for (int i = 0; i < count; i++) {
        // Only count touching contacts, excluding proximity and lift-off.
        if (contacts[i].state != 3 && contacts[i].state != 4) continue;
        fingers++;
        x += contacts[i].x;
        y += contacts[i].y;
    }
    if (!fingers) {
        *s = (BSSwipe){0};
        return 0;
    }
    // A fourth finger or a partial lift cancels until all fingers lift.
    if (fingers > 3 || (s->tracking && fingers != 3)) s->blocked = true;
    if (s->blocked || fingers != 3) return 0;
    x /= 3;
    y /= 3;
    if (!s->tracking) {
        *s = (BSSwipe){.tracking = true, .x = x, .y = y, .started = now};
        return 0;
    }
    float dx = x - s->x, dy = y - s->y;
    if (now - s->started > 0.65 || fabsf(dy) > 0.10f) s->blocked = true;
    if (s->blocked || fabsf(dx) < 0.12f || fabsf(dx) < 1.6f * fabsf(dy)) return 0;
    s->blocked = true;
    return dx < 0 ? 206 : 207;
}
