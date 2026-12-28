// Compile in the project root so the standalone executable can find assets/.
// clang -fobjc-arc -framework AVFoundation -framework Foundation -framework QuartzCore native/slide_audio_test.m -o slide_audio_test
#import "slide_audio.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        dispatch_queue_t queue = bs_audio_queue();
        dispatch_sync(queue, ^{
            assert(bs_load_slide_audio());
            assert(bs_tray_buffer.frameLength > bs_slide_buffer.frameLength);
            assert([bs_tray_buffer.format isEqual:bs_slide_buffer.format]);
            bs_audio_engine.mainMixerNode.outputVolume = 0;
        });

        assert(bs_audio_idle_ns == 60 * NSEC_PER_SEC);
        bs_request_slide_audio(BSPrewarm);
        dispatch_sync(queue, ^{
            assert(bs_audio_engine.running);
            assert(!bs_audio_player.playing);
        });

        // Simulate a stalled device. The caller must return before we release it.
        dispatch_semaphore_t gate = dispatch_semaphore_create(0);
        dispatch_async(queue, ^{
            assert(dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);
        });
        bs_request_slide_audio(BSSlide);
        [NSThread sleepForTimeInterval:0.15];
        dispatch_semaphore_signal(gate);
        dispatch_sync(queue, ^{
            assert(bs_audio_engine.running);
            assert(bs_audio_player.playing);
        });

        dispatch_async(queue, ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
        bs_request_slide_audio(BSSlide);
        bs_request_slide_audio(BSSlide);
        dispatch_semaphore_signal(gate);
        dispatch_sync(queue, ^{ assert(bs_audio_player.playing); });

        dispatch_async(queue, ^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); });
        bs_request_slide_audio(BSSlide);
        g_slide_muted = YES;
        bs_stop_slide_audio();
        bs_request_slide_audio(BSTray);
        dispatch_semaphore_signal(gate);
        dispatch_sync(queue, ^{
            assert(!bs_audio_engine.running);
            assert(!bs_audio_player.playing);
        });

        bs_request_slide_audio(BSPrewarm);
        dispatch_sync(queue, ^{
            assert(!bs_audio_engine.running);
            bs_audio_idle_ns = NSEC_PER_SEC;
        });
        g_slide_muted = NO;
        bs_request_slide_audio(BSPrewarm);
        dispatch_sync(queue, ^{ assert(bs_audio_engine.running); });
        [NSThread sleepForTimeInterval:0.6];
        bs_request_slide_audio(BSTray);
        dispatch_sync(queue, ^{ assert(bs_audio_player.playing); });
        [NSThread sleepForTimeInterval:0.6];
        dispatch_sync(queue, ^{ assert(bs_audio_engine.running); });
        [NSThread sleepForTimeInterval:0.6];
        dispatch_sync(queue, ^{ assert(!bs_audio_engine.running); });
    }
}
