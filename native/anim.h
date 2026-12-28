#pragma once

#include <math.h>
#include <stdbool.h>

typedef struct {
    double x;
    double y;
    double w;
    double h;
} BSRect;

typedef enum {
    BS_AX_ORDER_POS_THEN_SIZE = 0,
    BS_AX_ORDER_SIZE_THEN_POS = 1,
    BS_AX_ORDER_SIZE_POS_SIZE = 2,
} BSAxOrder;

static const double BS_ANIM_DURATION = 0.17;

// Catch up gradually after a missed refresh. Allow at most 60 ms of
// extra time so a consistently slow client cannot drag out the split.
static inline double bs_anim_progress(double elapsed, double previous, double duration) {
    if (elapsed >= duration + 0.060) return 1.0;
    return fmin(1.0, fmax(previous, fmin(elapsed / duration, previous + 0.105)));
}

static inline double bs_ease_in_out(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return t * t * (3.0 - 2.0 * t);
}

static inline BSRect bs_lerp_rect(BSRect from, BSRect to, double progress) {
    if (progress <= 0.0) return from;
    if (progress >= 1.0) return to;
    double e = bs_ease_in_out(progress);
    BSRect out;
    out.x = round(from.x + (to.x - from.x) * e);
    out.y = round(from.y + (to.y - from.y) * e);
    out.w = round(from.w + (to.w - from.w) * e);
    out.h = round(from.h + (to.h - from.h) * e);
    if (out.w < 1.0) out.w = 1.0;
    if (out.h < 1.0) out.h = 1.0;
    return out;
}

static inline bool bs_rect_approx_equal(BSRect a, BSRect b, double eps) {
    return fabs(a.x - b.x) <= eps &&
           fabs(a.y - b.y) <= eps &&
           fabs(a.w - b.w) <= eps &&
           fabs(a.h - b.h) <= eps;
}

static inline bool bs_is_near_parking(BSRect cur, double px, double py) {
    return cur.x >= px - 60.0 && cur.y >= py - 60.0;
}

// Choose AX attribute application order so macOS never clamps position or size
// against screen edges mid-animation (e.g., right-half expanding to full screen).
static inline BSAxOrder bs_ax_frame_order(BSRect prev, BSRect next) {
    bool grows = (next.w > prev.w + 0.5) || (next.h > prev.h + 0.5);
    bool shrinks = (next.w < prev.w - 0.5) || (next.h < prev.h - 0.5);
    if (grows && shrinks) return BS_AX_ORDER_SIZE_POS_SIZE;
    if (shrinks) return BS_AX_ORDER_SIZE_THEN_POS;
    return BS_AX_ORDER_POS_THEN_SIZE;
}

// Shift only the shared boundary. Keep both outer edges and the gap.
static inline void bs_fit_columns(BSRect *left, BSRect *right, double fixed_left, double fixed_right) {
    if (left->y != right->y || left->x + left->w > right->x) return;
    if ((fixed_left > 0) == (fixed_right > 0)) return;
    double delta = fixed_left > 0 ? fixed_left - left->w : right->w - fixed_right;
    if (left->w + delta < 100 || right->w - delta < 100) return;
    left->w += delta;
    right->x += delta;
    right->w -= delta;
}

// macOS clamps standard windows below the menu bar even when full_bleed targets y < top.
// Preserve the accepted clamped bounds so already-placed tiles don't trigger no-op animations.
static inline BSRect bs_clamp_target_to_menubar(BSRect cur, BSRect target, double top, double eps) {
    if (target.y < top && fabs(cur.y - top) <= eps) {
        if (fabs((cur.y + cur.h) - (target.y + target.h)) <= eps) {
            target.h -= top - target.y;
            target.y = top;
        } else if (fabs(cur.h - target.h) <= eps) {
            target.y = top;
        }
    }
    return target;
}
