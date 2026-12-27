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
    int identifier;
    float x, y;
} BSPoint;

typedef struct {
    bool tracking, blocked, partial;
    BSPoint origin[3];
    double started, last_three;
} BSSwipe;

static inline int bs_swipe_frame(BSSwipe *s, const BSContact *contacts, int count, double now) {
    int fingers = 0;
    BSPoint points[3];
    for (int i = 0; i < count; i++) {
        // Only count touching contacts, excluding proximity and lift-off.
        const BSContact *c = &contacts[i];
        if (c->state != 3 && c->state != 4) continue;
        if (fingers == 3) {
            // Keep four-finger Spaces gestures separate through lift-off.
            s->blocked = true;
            return 0;
        }
        points[fingers++] = (BSPoint){c->identifier, c->x, c->y};
    }
    if (!fingers) {
        *s = (BSSwipe){0};
        return 0;
    }
    if (s->blocked) return 0;
    if (fingers != 3) {
        s->partial = true;
        return 0;
    }

    // Bridge brief contact loss. After a longer pause start from here.
    if (!s->tracking || (s->partial && now - s->last_three > 0.12) || now - s->started > 1.2) {
        *s = (BSSwipe){.tracking = true, .started = now, .last_three = now};
        for (int i = 0; i < 3; i++) s->origin[i] = points[i];
        return 0;
    }
    s->partial = false;
    s->last_three = now;

    // Require two fingers to agree. A replacement finger can shift the
    // centroid substantially even when the other two haven't moved.
    int left = 0, right = 0, vertical = 0;
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            if (points[i].identifier != s->origin[j].identifier) continue;
            float dx = points[i].x - s->origin[j].x;
            float dy = points[i].y - s->origin[j].y;
            if (fabsf(dy) >= 0.10f && fabsf(dy) > fabsf(dx)) vertical++;
            if (fabsf(dx) >= 0.075f && fabsf(dx) >= 1.25f * fabsf(dy)) {
                if (dx < 0) left++;
                else right++;
            }
            break;
        }
    }
    if (vertical >= 2) s->blocked = true;
    if (s->blocked || (left < 2 && right < 2)) return 0;
    s->blocked = true;
    return left >= 2 ? 206 : 207;
}
