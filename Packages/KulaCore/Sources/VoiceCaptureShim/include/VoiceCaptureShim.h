#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN
/// The default device can disappear between checking its format and installing the tap.
BOOL AskyStartVoiceCapture(AVAudioEngine *engine, AVAudioNodeTapBlock tap);
void AskyStopVoiceCapture(AVAudioEngine *engine);
NS_ASSUME_NONNULL_END
