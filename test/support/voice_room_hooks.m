// cspell:words objc fmod memset nsec instancetype gettime
// Loaded into the app that `make test/voice` runs, and into no other (#5980).
// The app then needs no microphone or camera, asks for none, and is silent:
//
// - What it records is a tone, put in where WebRTC hands over what it
//   recorded, so all that comes after is the app's own.
// - WebRTC runs without the machine's sound devices, on a clock of its own.
// - Its cameras are two that don't exist, which see a bar moving over a color
//   (#5845). The Mac's own are never looked for.
// - The microphone and the camera count as allowed.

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

@interface VoiceRoomFrameRate : NSObject
@property(readonly) Float64 minFrameRate, maxFrameRate;
@end

@implementation VoiceRoomFrameRate
- (Float64)minFrameRate {
  return 1;
}
- (Float64)maxFrameRate {
  return 30;
}
@end

// Stands in for an AVCaptureDevice and for its one AVCaptureDeviceFormat, with
// what flutter_webrtc asks of them.
@interface VoiceRoomCamera : NSObject
@property(readonly) NSString *uniqueID, *localizedName, *positionString;
@property(readonly) AVCaptureDevicePosition position;
@property(readonly) CMFormatDescriptionRef formatDescription;
@property(readonly) NSArray *videoSupportedFrameRateRanges;
@property CMTime activeVideoMinFrameDuration, activeVideoMaxFrameDuration;
@end

@implementation VoiceRoomCamera
- (instancetype)initWithNumber:(int)number {
  if ((self = [super init])) {
    _uniqueID = [NSString stringWithFormat:@"voice-room-camera-%d", number];
    _localizedName = [NSString stringWithFormat:@"Test camera %d", number];
    _positionString = @"unspecified";
    _videoSupportedFrameRateRanges = @[ [VoiceRoomFrameRate new] ];
    CMVideoFormatDescriptionCreate(NULL, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1280, 720,
                                   NULL, &_formatDescription);
  }
  return self;
}
- (BOOL)lockForConfiguration:(NSError **)error {
  return YES;
}
- (void)unlockForConfiguration {
}
@end

static RTCVideoFrame *picture(int number) {
  RTCMutableI420Buffer *buffer = [[RTCMutableI420Buffer alloc] initWithWidth:1280 height:720];
  memset(buffer.mutableDataY, 90, buffer.strideY * buffer.height);
  memset(buffer.mutableDataU, number * 3 % 256, buffer.strideU * buffer.chromaHeight);
  memset(buffer.mutableDataV, 200, buffer.strideV * buffer.chromaHeight);
  for (int y = 200; y < 500; y++) {
    memset(buffer.mutableDataY + y * buffer.strideY + number * 20 % 1180, 235, 100);
  }
  return [[RTCVideoFrame alloc] initWithBuffer:buffer
                                      rotation:RTCVideoRotation_0
                                   timeStampNs:clock_gettime_nsec_np(CLOCK_UPTIME_RAW)];
}

static void replace(Method method, id block) {
  method_setImplementation(method, imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void hook(void) {
  replace(class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:)),
          ^AVAuthorizationStatus(id self, AVMediaType type) {
            return AVAuthorizationStatusAuthorized;
          });

  replace(class_getClassMethod(AVCaptureDevice.class, @selector(requestAccessForMediaType:
                                                                      completionHandler:)),
          ^(id self, AVMediaType type, void (^done)(BOOL)) {
            done(YES);
          });

  NSArray *cameras =
      @[ [[VoiceRoomCamera alloc] initWithNumber:1], [[VoiceRoomCamera alloc] initWithNumber:2] ];
  Class capturer = RTCCameraVideoCapturer.class;
  replace(class_getClassMethod(capturer, @selector(captureDevices)), ^(id self) {
    return cameras;
  });
  replace(class_getInstanceMethod(NSClassFromString(@"FlutterWebRTCPlugin"),
                                  NSSelectorFromString(@"captureDevices")),
          ^(id self) {
            return cameras;
          });
  replace(class_getClassMethod(capturer, @selector(supportedFormatsForDevice:)),
          ^(id self, id device) {
            return @[ device ];
          });
  static char filming;
  replace(class_getInstanceMethod(capturer, @selector(startCaptureWithDevice:
                                                                      format:fps:completionHandler:)),
          ^(RTCCameraVideoCapturer *self, id device, id format, NSInteger fps, void (^done)(NSError *)) {
            dispatch_source_t timer = dispatch_source_create(
                DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
            dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20, 0);
            __weak RTCCameraVideoCapturer *weak = self;
            __block int number = 0;
            dispatch_source_set_event_handler(timer, ^{
              RTCCameraVideoCapturer *strong = weak;
              if (strong) [strong.delegate capturer:strong didCaptureVideoFrame:picture(number++)];
            });
            objc_setAssociatedObject(self, &filming, timer, OBJC_ASSOCIATION_RETAIN);
            dispatch_resume(timer);
            if (done) done(nil);
          });
  replace(class_getInstanceMethod(capturer, @selector(stopCaptureWithCompletionHandler:)),
          ^(RTCCameraVideoCapturer *self, void (^done)(void)) {
            dispatch_source_t timer = objc_getAssociatedObject(self, &filming);
            if (timer) dispatch_source_cancel(timer);
            objc_setAssociatedObject(self, &filming, nil, OBJC_ASSOCIATION_RETAIN);
            if (done) done();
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
