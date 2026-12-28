#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <WebRTC/RTCAudioDevice.h>
#import <assert.h>
static int closed, opens;
#define AudioUnitRender(...) 0
#define AudioOutputUnitStop(...) (closed++,0)
#define AudioUnitUninitialize(...) 0
#define AudioComponentInstanceDispose(...) 0
#define AudioComponentFindNext(...) ((AudioComponent)1)
#define AudioComponentInstanceNew(c,u) (opens++,*(u)=(AudioUnit)1,0)
#define AudioUnitSetProperty(...) 0
#define AudioUnitInitialize(...) 0
#define AudioOutputUnitStart(...) 0
#define kAudioUnitSubType_RemoteIO 0
@interface Mock : NSObject
@property(copy) RTCAudioDeviceDeliverRecordedDataBlock deliverRecordedData;
@property(copy) RTCAudioDeviceGetPlayoutDataBlock getPlayoutData;
@end
@implementation Mock
- (void)dispatchSync:(dispatch_block_t)b {b();}
- (void)notifyAudioInputInterrupted {}
- (void)notifyAudioOutputInterrupted {}
- (void)notifyAudioInputParametersChange {}
- (void)notifyAudioOutputParametersChange {}
@end
// Keep the real delegate, callback and lifetime code. Never access real hardware.
@interface FixtureSession : NSObject
@property (readonly) NSString *category;
@property (readonly) double IOBufferDuration, inputLatency, outputLatency;
+ (instancetype)sharedInstance;
@end
@implementation FixtureSession
+ (instancetype)sharedInstance { return nil; }
@end
#define AVAudioSession FixtureSession
#define AVAudioSessionCategoryRecord @"record"
#include "SkydiveAudio.m"
static int sends[2];
static Mock *mock(int n) {
 Mock *d=[Mock new];
 d.deliverRecordedData=^OSStatus(AudioUnitRenderActionFlags *f,const AudioTimeStamp *t, NSInteger b,UInt32 c,const AudioBufferList *i,void *ctx,RTCAudioDeviceRenderRecordedDataBlock r){sends[n]++;return 0;};
 d.getPlayoutData=^OSStatus(AudioUnitRenderActionFlags *f,const AudioTimeStamp *t, NSInteger b,UInt32 c,AudioBufferList *o){return 0;};
 return d;
}
static void sample(SkydiveAudio *s) {
 AudioUnitRenderActionFlags flags=0;
 AudioTimeStamp t={0};
 capture((__bridge void*)s,&flags,&t,1,480,NULL);
}
int main(void) {
    @autoreleasepool {
        SkydiveAudio *audio = [SkydiveAudio new];
        [audio initializeWithDelegate:(id)mock(0)];
        [audio startRecording];
        assert(![audio attachPeer]); // No user-initiated capture yet.
        assert([audio startCapture]);
        sample(audio);
        assert(sends[0] == 1);
        [audio detachPeer];
        sample(audio);
        assert(sends[0] == 1);
        [audio terminateDevice];
        assert(![audio attachPeer]);
        [audio initializeWithDelegate:(id)mock(1)];
        [audio startRecording];
        sample(audio);
        assert(sends[1] == 0);
        assert([audio attachPeer]);
        sample(audio);
        assert(sends[0] == 1 && sends[1] == 1);
        assert(opens == 1 && closed == 0);
        [audio stopCapture];
        sample(audio);
        assert(![audio attachPeer]);
        assert(closed == 1 && sends[1] == 1);
        puts("Audio peer handoff, callback isolation and terminal Stop passed");
    }
}
