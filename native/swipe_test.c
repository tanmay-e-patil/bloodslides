#include "swipe.h"
#include <assert.h>

static int sample(BSSwipe *s, int count, float x, float y, double time) {
    BSContact contacts[4] = {0};
    for (int i = 0; i < count; i++)
        contacts[i] = (BSContact){.identifier = i, .state = 4, .x = x, .y = y};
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
    // Shorter, slower, slightly diagonal swipe.
    assert(sample(&s, 3, .58, .56, 1) == 207);

    s = (BSSwipe){0};
    assert(!sample(&s, 3, .5, .5, 0));
    assert(!sample(&s, 2, .46, .5, .04));
    assert(sample(&s, 3, .42, .5, .08) == 206);
    assert(!sample(&s, 2, .4, .5, .09));
    assert(!sample(&s, 3, .3, .5, .1));

    s = (BSSwipe){0};
    assert(!sample(&s, 3, .5, .5, 0));
    assert(!sample(&s, 2, .45, .5, .05));
    assert(!sample(&s, 3, .3, .5, .3));
    assert(sample(&s, 3, .2, .5, .4) == 206);

    s = (BSSwipe){0};
    assert(!sample(&s, 3, .5, .5, 0));
    assert(!sample(&s, 3, .8, .5, 1.3));
    BSContact changed[] = {
        {.identifier = 3, .state = 3, .x = .1, .y = .5},
        {.identifier = 0, .state = 4, .x = .8, .y = .5},
        {.identifier = 1, .state = 4, .x = .8, .y = .5},
    };
    assert(!bs_swipe_frame(&s, changed, 3, 1.35));
    changed[1].x = changed[2].x = .7;
    assert(bs_swipe_frame(&s, changed, 3, 1.4) == 206);
}
