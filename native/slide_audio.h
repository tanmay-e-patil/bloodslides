#pragma once
#import <AVFoundation/AVFoundation.h>
#include <stdatomic.h>

// Engine state is confined to the audio queue. Mute and teardown can
// invalidate pending work while the device is still starting.
static AVAudioEngine *bs_audio_engine;
static AVAudioPlayerNode *bs_audio_player;
static AVAudioPCMBuffer *bs_slide_buffer;
static AVAudioPCMBuffer *bs_tray_buffer;
typedef NS_ENUM(NSInteger, BSSound) { BSPrewarm, BSSlide, BSTray };
static atomic_uint_fast64_t bs_audio_generation;
static atomic_bool g_slide_muted;
static uint64_t bs_idle_generation;
static int64_t bs_audio_idle_ns = 60 * NSEC_PER_SEC;

static dispatch_queue_t bs_audio_queue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.bloodslides.audio", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

// Overlap progressively softer copies as the wobble moves out across the tray.
static AVAudioPCMBuffer *bs_make_tray_sound(AVAudioPCMBuffer *slide) {
    const struct { double delay; float gain; } taps[] = {
        {0, 0.85f}, {0.054, 0.65f}, {0.132, 0.46f}, {0.213, 0.30f}
    };
    const size_t count = sizeof(taps) / sizeof(taps[0]);
    double rate = slide.format.sampleRate;
    AVAudioFrameCount frames = slide.frameLength + lround(taps[count - 1].delay * rate);
    AVAudioPCMBuffer *tray = [[AVAudioPCMBuffer alloc] initWithPCMFormat:slide.format frameCapacity:frames];
    if (!tray || !slide.floatChannelData) return slide;
    tray.frameLength = frames;
    for (AVAudioChannelCount ch = 0; ch < slide.format.channelCount; ch++) {
        float *out = tray.floatChannelData[ch];
        const float *in = slide.floatChannelData[ch];
        memset(out, 0, frames * sizeof(float));
        for (size_t t = 0; t < count; t++) {
            AVAudioFrameCount offset = lround(taps[t].delay * rate);
            for (AVAudioFrameCount i = 0; i < slide.frameLength; i++) {
                out[offset + i] += in[i] * taps[t].gain;
            }
        }
    }
    return tray;
}

static BOOL bs_load_slide_audio(void) {
    if (bs_audio_engine) return YES;
    NSBundle *bundle = NSBundle.mainBundle;
    NSURL *url = [bundle URLForResource:@"slide" withExtension:@"m4a"];
    if (!url) {
        url = [bundle URLForResource:@"slide" withExtension:@"wav"];
    }
    if (!url) {
        url = [bundle.executableURL.URLByDeletingLastPathComponent
            URLByAppendingPathComponent:@"assets/slide.wav"];
    }
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:NULL];
    if (!file || file.length <= 0) return NO;
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat
                                                           frameCapacity:(AVAudioFrameCount)file.length];
    if (![file readIntoBuffer:buffer error:NULL]) return NO;

    bs_tray_buffer = bs_make_tray_sound(buffer);
    bs_slide_buffer = buffer;
    bs_audio_engine = [AVAudioEngine new];
    bs_audio_player = [AVAudioPlayerNode new];
    bs_audio_player.volume = 0.55f;
    [bs_audio_engine attachNode:bs_audio_player];
#if defined(__MAC_27_0)
    if (@available(macOS 27.0, *)) {
        if (![bs_audio_engine connect:bs_audio_player to:bs_audio_engine.mainMixerNode format:buffer.format error:NULL]) {
            bs_audio_engine = nil;
            bs_audio_player = nil;
            bs_slide_buffer = nil;
            return NO;
        }
    }
#endif
#if __MAC_OS_X_VERSION_MIN_REQUIRED < 270000
#if defined(__MAC_27_0)
    else
#endif
    {
        [bs_audio_engine connect:bs_audio_player to:bs_audio_engine.mainMixerNode format:buffer.format];
    }
#endif
    return YES;
}

static void bs_stop_slide_audio(void) {
    atomic_fetch_add(&bs_audio_generation, 1);
    dispatch_async(bs_audio_queue(), ^{
        [bs_audio_player stop];
        [bs_audio_engine stop];
    });
}

static void bs_request_slide_audio(BSSound sound) {
    uint64_t token = atomic_load(&bs_audio_generation);
    if (atomic_load(&g_slide_muted)) return;
    dispatch_async(bs_audio_queue(), ^{
        if (token != atomic_load(&bs_audio_generation) || !bs_load_slide_audio()) return;
        if (!bs_audio_engine.running && ![bs_audio_engine startAndReturnError:NULL]) return;
        if (token != atomic_load(&bs_audio_generation)) return;

        // A prewarm never interrupts a playing slide. Each request extends
        // the idle window, including gestures that don't finish switching.
        uint64_t idle = ++bs_idle_generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, bs_audio_idle_ns), bs_audio_queue(), ^{
            if (idle != bs_idle_generation) return;
            [bs_audio_player stop];
            [bs_audio_engine stop];
        });
        if (sound == BSPrewarm) return;
        AVAudioPCMBuffer *buffer = sound == BSTray ? bs_tray_buffer : bs_slide_buffer;
        [bs_audio_player stop];
        [bs_audio_player scheduleBuffer:buffer completionHandler:nil];
#if defined(__MAC_27_0)
        if (@available(macOS 27.0, *)) {
            [bs_audio_player playAndReturnError:NULL];
        }
#endif
#if __MAC_OS_X_VERSION_MIN_REQUIRED < 270000
#if defined(__MAC_27_0)
        else
#endif
        {
            [bs_audio_player play];
        }
#endif
    });
}
