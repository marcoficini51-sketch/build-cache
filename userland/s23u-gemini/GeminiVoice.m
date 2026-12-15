// Siri's voice, Gemini's brain: when Siri comes up, record the question with the working microphone
// (AVAudioRecorder, the path Voice Memos' capture device does not need), send the audio to Gemini, speak the answer.
// Log: /var/mobile/s23u/gemini.txt.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import "GeminiCore.h"
#include <notify.h>

static void glog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *p = @"/var/mobile/s23u/gemini.txt";
    NSFileHandle *f = [NSFileHandle fileHandleForWritingAtPath:p];
    if (!f) { [NSFileManager.defaultManager createFileAtPath:p contents:nil attributes:nil]; f = [NSFileHandle fileHandleForWritingAtPath:p]; }
    [f seekToEndOfFile];
    [f writeData:[[NSString stringWithFormat:@"%@ %@\n", NSDate.date, line] dataUsingEncoding:NSUTF8StringEncoding]];
    [f closeFile];
}

@interface GVoice : NSObject <AVSpeechSynthesizerDelegate>
@property(nonatomic) AVAudioRecorder *rec;
@property(nonatomic) NSTimer *timer;
@property(nonatomic) AVSpeechSynthesizer *tts;
@property(nonatomic) BOOL busy, heard;
@property(nonatomic) NSTimeInterval quietSince;
@end

@implementation GVoice
- (void)listen {
    if (self.busy) return;
    self.busy = YES; self.heard = NO; self.quietSince = 0;
    AVAudioSession *s = AVAudioSession.sharedInstance;
    NSError *e = nil;
    [s setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault
           options:AVAudioSessionCategoryOptionDefaultToSpeaker error:&e];
    [s setActive:YES error:&e];
    NSURL *u = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"gemini.wav"]];
    self.rec = [[AVAudioRecorder alloc] initWithURL:u settings:@{
        AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @16000, AVNumberOfChannelsKey: @1,
        AVLinearPCMBitDepthKey: @16, AVLinearPCMIsFloatKey: @NO, AVLinearPCMIsBigEndianKey: @NO} error:&e];
    self.rec.meteringEnabled = YES;
    BOOL ok = [self.rec record];
    glog(@"listen: record %d %@", ok, e);
    if (!ok) { self.busy = NO; return; }
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { [self tick]; }];
}

- (void)tick {
    [self.rec updateMeters];
    float p = [self.rec peakPowerForChannel:0];
    NSTimeInterval now = self.rec.currentTime;
    if (p > -30) { self.heard = YES; self.quietSince = 0; }
    else if (self.heard && !self.quietSince) self.quietSince = now;
    BOOL done = (self.heard && self.quietSince && now - self.quietSince > 1.2) || now > 8 || (!self.heard && now > 5);
    if (!done) return;
    [self.timer invalidate];
    [self.rec stop];
    NSData *wav = [NSData dataWithContentsOfURL:self.rec.url];
    glog(@"stop at %.1f s, heard %d, %lu bytes", now, self.heard, (unsigned long)wav.length);
    if (!self.heard) { [self say:@"Non ho sentito niente."]; return; }
    [GeminiCore.shared askAudio:wav completion:^(NSString *answer, NSError *err) {
        glog(@"gemini: %@ %@", answer, err);
        dispatch_async(dispatch_get_main_queue(), ^{ [self say:answer ?: @"Non riesco a raggiungere Gemini."]; });
    }];
}

- (void)say:(NSString *)text {
    if (!self.tts) { self.tts = [AVSpeechSynthesizer new]; self.tts.delegate = self; }
    AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
    u.voice = [AVSpeechSynthesisVoice voiceWithLanguage:@"it-IT"];
    [self.tts speakUtterance:u];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)s didFinishSpeechUtterance:(AVSpeechUtterance *)u { self.busy = NO; }
@end

// Siri only rings the bell: its own recognizer fails and it closes within seconds, taking any recording with it.
// SpringBoard, always up and with the microphone granted, listens, asks Gemini and speaks.
__attribute__((constructor)) static void gemini_init(void) {
    NSString *proc = NSProcessInfo.processInfo.processName;
    if ([proc isEqualToString:@"Siri"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
                static NSDate *last;
                if (last && -last.timeIntervalSinceNow < 4) return;
                last = NSDate.date;
                glog(@"Siri active: asking SpringBoard to listen");
                notify_post("com.s23u.gemini.listen");
            }];
        return;
    }
    if (![proc isEqualToString:@"SpringBoard"]) return;
    static GVoice *v;
    v = [GVoice new];
    int token;
    notify_register_dispatch("com.s23u.gemini.listen", &token, dispatch_get_main_queue(), ^(int t) { [v listen]; });
    glog(@"SpringBoard ready, pid %d", getpid());
}
