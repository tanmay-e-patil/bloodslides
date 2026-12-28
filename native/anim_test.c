#include "anim.h"
#include <assert.h>

int main(void) {
    // Easing bounds and monotonicity
    assert(bs_ease_in_out(-0.5) == 0.0);
    assert(bs_ease_in_out(0.0) == 0.0);
    assert(bs_ease_in_out(1.0) == 1.0);
    assert(bs_ease_in_out(1.5) == 1.0);
    double e25 = bs_ease_in_out(0.25);
    double e50 = bs_ease_in_out(0.50);
    double e75 = bs_ease_in_out(0.75);
    assert(e25 > 0.0 && e25 < 0.25 && e25 < e50);
    assert(fabs(e50 - 0.5) < 1e-9);
    assert(e75 > e50 && e75 < 1.0);

    // Split left -> maximized full screen
    BSRect left = {0.0, 25.0, 716.0, 875.0};
    BSRect full = {0.0, 25.0, 1440.0, 875.0};
    BSRect r0 = bs_lerp_rect(left, full, 0.0);
    BSRect r50 = bs_lerp_rect(left, full, 0.5);
    BSRect r1 = bs_lerp_rect(left, full, 1.0);
    assert(bs_rect_approx_equal(r0, left, 0.001));
    assert(bs_rect_approx_equal(r1, full, 0.001));
    assert(r50.x == 0.0 && r50.y == 25.0 && r50.h == 875.0);
    assert(r50.w > left.w && r50.w < full.w);
    assert(bs_ax_frame_order(left, full) == BS_AX_ORDER_POS_THEN_SIZE);

    // Maximized full screen -> right split
    BSRect right = {724.0, 25.0, 716.0, 875.0};
    assert(bs_ax_frame_order(full, right) == BS_AX_ORDER_SIZE_THEN_POS);
    assert(bs_ax_frame_order(right, full) == BS_AX_ORDER_POS_THEN_SIZE);

    // Check both directions at common display refresh rates.
    for (int hz = 60; hz <= 120; hz += 60) {
        double progress = 0.0;
        BSRect prev = full;
        for (int i = 1; i <= hz / 2; i++) {
            progress = bs_anim_progress((double)i / hz, progress, BS_ANIM_DURATION);
            BSRect cur = bs_lerp_rect(full, right, progress);
            BSRect reverse = bs_lerp_rect(right, full, progress);
            assert(cur.x >= prev.x && cur.x - prev.x <= 107);
            assert(cur.w + cur.x == full.w);
            assert(fabs(reverse.x + cur.x - right.x) <= 1.0);
            if (i == 1) assert(cur.x <= 20);
            prev = cur;
        }
        assert(bs_rect_approx_equal(prev, right, 0));
    }
    assert(bs_anim_progress(0.15, 0.1, BS_ANIM_DURATION) < 0.21);
    assert(bs_anim_progress(BS_ANIM_DURATION + 0.060, 0.1, BS_ANIM_DURATION) == 1.0);

    // Split H right -> Split V bottom (width grows, height shrinks)
    BSRect bottom = {0.0, 466.0, 1440.0, 434.0};
    assert(bs_ax_frame_order(right, bottom) == BS_AX_ORDER_SIZE_POS_SIZE);

    for (int side = 0; side < 2; side++) {
        BSRect a = left, b = right;
        bs_fit_columns(&a, &b, side ? 0 : 700, side ? 760 : 0);
        assert((side ? b.w : a.w) == (side ? 760 : 700));
        assert(a.x == 0 && b.x + b.w == 1440 && b.x - a.w == 8);
    }
    BSRect a = left, b = right;
    bs_fit_columns(&a, &b, 1400, 0);
    assert(a.w == left.w && b.x == right.x);
    bs_fit_columns(&a, &bottom, 700, 0);
    assert(a.w == left.w && bottom.w == full.w);

    // Near parking corner detection
    BSRect parked = {1438.0, 898.0, 716.0, 875.0};
    assert(bs_is_near_parking(parked, 1438.0, 898.0));
    assert(!bs_is_near_parking(right, 1438.0, 898.0));
    assert(!bs_is_near_parking(full, 1438.0, 898.0));

    // Menu-bar clamping on full-bleed targets should not trigger no-op animations
    BSRect fb_target = {0.0, 0.0, 1512.0, 982.0};
    BSRect fb_clamped = {0.0, 33.0, 1512.0, 949.0};
    BSRect adjusted = bs_clamp_target_to_menubar(fb_clamped, fb_target, 33.0, 1.5);
    assert(bs_rect_approx_equal(fb_clamped, adjusted, 1.5));

    // Top vertical tile shifted below menu bar keeps its height
    BSRect vtop_target = {0.0, 0.0, 1512.0, 489.0};
    BSRect vtop_clamped = {0.0, 33.0, 1512.0, 489.0};
    BSRect vtop_adj = bs_clamp_target_to_menubar(vtop_clamped, vtop_target, 33.0, 1.5);
    assert(bs_rect_approx_equal(vtop_clamped, vtop_adj, 1.5));

    // Manually moved window should still animate back to target
    BSRect moved = {200.0, 200.0, 800.0, 600.0};
    BSRect moved_adj = bs_clamp_target_to_menubar(moved, fb_target, 33.0, 1.5);
    assert(!bs_rect_approx_equal(moved, moved_adj, 1.5));

    return 0;
}
