#include "swipe.h"
#include <assert.h>

static int sample(BSSwipe *s, int count, float x, float y, double time) {
    BSContact contacts[4] = {0};
    for (int i = 0; i < count; i++)
        contacts[i] = (BSContact){.state = 4, .x = x, .y = y};
    return bs_swipe_frame(s, contacts, count, time);
}

int main(void) {
    BSSwipe s = {0};
    assert(!sample(&s, 2, .8, .5, 0));
    assert(!sample(&s, 3, .6, .5, .1));
    assert(!sample(&s, 3, .55, .5, .2));
    assert(sample(&s, 3, .4, .5, .3) == 206);
    assert(!sample(&s, 3, .2, .5, .4));
    assert(!sample(&s, 0, 0, 0, .5));
    assert(!sample(&s, 3, .2, .5, .6));
    assert(sample(&s, 3, .4, .5, .7) == 207);

    s = (BSSwipe){0};
    assert(!sample(&s, 3, .5, .5, 0));
    assert(!sample(&s, 3, .6, .8, .1));
    assert(!sample(&s, 3, .8, .5, .2));
    s = (BSSwipe){0};
    assert(!sample(&s, 4, .5, .5, 0));
    assert(!sample(&s, 3, .5, .5, .1));
    assert(!sample(&s, 3, .8, .5, .2));
    s = (BSSwipe){0};
    assert(!sample(&s, 3, .5, .5, 0));
    assert(!sample(&s, 3, .8, .5, 1));
}
