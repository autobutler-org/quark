// cspell:words objc fmod
// Loaded into the app that `make test/voice` runs, and into no other (#5980).
// The app then needs no microphone, asks for none, and is silent:
//
// - What it records is a tone, put in where WebRTC hands over what it
//   recorded, so all that comes after is the app's own.
// - WebRTC runs without the machine's sound devices, on a clock of its own.
// - The microphone counts as allowed.

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#import <WebRTC/WebRTC.h>
#import <objc/runtime.h>

// Both from flutter_webrtc, which the app links.
@protocol ExternalAudioProcessingDelegate
- (void)audioProcessingInitializeWithSampleRate:(size_t)rate channels:(size_t)channels;
- (void)audioProcessingProcess:(RTCAudioBuffer *)buffer;
- (void)audioProcessingRelease;
@end

@interface NSObject (FlutterWebRTC)
+ (id)sharedInstance;
- (id)capturePostProcessingAdapter;
- (void)addProcessing:(id<ExternalAudioProcessingDelegate>)processor;
@end

@interface VoiceRoomTone : NSObject <ExternalAudioProcessingDelegate>
@end

@implementation VoiceRoomTone {
  double _step;
  double _phase;
}

- (void)audioProcessingInitializeWithSampleRate:(size_t)rate channels:(size_t)channels {
  _step = 2 * M_PI * 440 / rate;
}

- (void)audioProcessingProcess:(RTCAudioBuffer *)buffer {
  for (size_t i = 0; i < buffer.frames; i++, _phase = fmod(_phase + _step, 2 * M_PI)) {
    for (size_t channel = 0; channel < buffer.channels; channel++) {
      [buffer rawBufferForChannel:channel][i] = 8000 * sin(_phase);
    }
  }
}

- (void)audioProcessingRelease {
}
@end

static void replace(Method method, id block) {
  method_setImplementation(method, imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void hook(void) {
  replace(class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:)),
          ^AVAuthorizationStatus(id self, AVMediaType type) {
            return AVAuthorizationStatusAuthorized;
          });

  SEL create = @selector(initWithAudioDeviceModuleType:
                                 bypassVoiceProcessing:encoderFactory:decoderFactory
                                                      :audioProcessingModule:);
  Method method = class_getInstanceMethod(RTCPeerConnectionFactory.class, create);
  typedef id (*Create)(id, SEL, NSInteger, BOOL, id, id, id);
  Create original = (Create)method_getImplementation(method);
  replace(method, ^id(id self, NSInteger type, BOOL bypass, id encoder, id decoder, id processing) {
    RTCPeerConnectionFactory *factory =
        original(self, create, type, bypass, encoder, decoder, processing);
    NSInteger failed = [factory.audioDeviceModule setManualRenderingMode:YES];
    if (failed) NSLog(@"voice_room_hooks: no manual rendering: %ld", (long)failed);
    id manager = [NSClassFromString(@"AudioManager") sharedInstance];
    [[manager capturePostProcessingAdapter] addProcessing:[VoiceRoomTone new]];
    return factory;
  });
}
