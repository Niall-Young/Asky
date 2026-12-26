#import "VoiceCaptureShim.h"

// Older AVFAudio versions raise NSException for invalid hardware formats.
// Keep the exception boundary entirely on the Objective-C side of the call.
BOOL AskyStartVoiceCapture(AVAudioEngine *engine, AVAudioNodeTapBlock tap) {
    BOOL installed = NO;
    @try {
        AVAudioInputNode *input = engine.inputNode;
        AVAudioFormat *hardware = [input inputFormatForBus:0];
        AVAudioFormat *format = [input outputFormatForBus:0];
        if (!hardware.channelCount || !format.channelCount || !(hardware.sampleRate > 0) ||
            hardware.sampleRate != format.sampleRate || format.commonFormat != AVAudioPCMFormatFloat32 ||
            format.isInterleaved) return NO;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
        if (@available(macOS 27, *)) {
            installed = [input installTapOnBus:0 bufferSize:1024 format:nil error:NULL block:tap];
            if (!installed) return NO;
        } else
#endif
        {
            [input installTapOnBus:0 bufferSize:1024 format:nil block:tap];
            installed = YES;
        }
        [engine prepare];
        if ([engine startAndReturnError:NULL]) return YES;
    } @catch (NSException *exception) {
        // Report this just like a failed engine start.
    }
    if (installed) AskyStopVoiceCapture(engine);
    return NO;
}

void AskyStopVoiceCapture(AVAudioEngine *engine) {
    @try { [engine.inputNode removeTapOnBus:0]; } @catch (NSException *exception) {}
    @try { [engine stop]; [engine reset]; } @catch (NSException *exception) {}
}
