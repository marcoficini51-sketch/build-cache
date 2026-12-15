// Siri's voice, Gemini's brain: when Siri comes up, record the question with the working microphone
// (AVAudioRecorder, the path Voice Memos' capture device does not need), send the audio to Gemini, speak the answer.
// Log: /var/mobile/s23u/gemini.txt.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import "GeminiCore.h"
#include <notify.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <mach-o/dyld.h>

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

static BOOL gShown;

@interface GVoice : NSObject <AVSpeechSynthesizerDelegate>
@property(nonatomic) AVAudioRecorder *rec;
@property(nonatomic) NSTimer *timer;
@property(nonatomic) AVSpeechSynthesizer *tts;
@property(nonatomic) BOOL busy, heard;
@property(nonatomic) NSTimeInterval quietSince;
@property(nonatomic) float floorDb;
@end

static AVSpeechSynthesisVoice *bestVoice(void) {
    // Best Italian voice on the phone: a Siri voice first, then premium, enhanced, the default last.
    static AVSpeechSynthesisVoice *best;
    if (best) return best;
    NSMutableString *all = [NSMutableString string];
    NSInteger score = -1;
    for (AVSpeechSynthesisVoice *v in AVSpeechSynthesisVoice.speechVoices) {
        if (![v.language hasPrefix:@"it"]) continue;
        [all appendFormat:@" %@(%ld)", v.identifier, (long)v.quality];
        NSInteger sc = v.quality * 10 + ([v.identifier.lowercaseString containsString:@"siri"] ? 100 : 0);
        if (sc > score) { score = sc; best = v; }
    }
    glog(@"Italian voices:%@ -> %@", all, best.identifier);
    return best ?: [AVSpeechSynthesisVoice voiceWithLanguage:@"it-IT"];
}

@implementation GVoice
- (void)listen {
    if (self.busy) return;
    self.busy = YES; self.heard = NO; self.quietSince = 0; self.floorDb = 0;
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
    float p = [self.rec averagePowerForChannel:0];  // average: the peak of a quiet room sat at -12 dB
    NSTimeInterval now = self.rec.currentTime;
    // The room's own level, from the first 0.4 s (the mic is at full scale: a fixed threshold took noise for a voice).
    if (now < 0.6) return;  // Siri's start chime, heard by the mic
    if (now < 1.0) { self.floorDb = self.floorDb ? MAX(self.floorDb, p) : p; return; }
    float floor = MIN(MAX(self.floorDb, -60), -20);
    if (p > floor + 12) { self.heard = YES; self.quietSince = 0; }
    else if (self.heard && p < floor + 6 && !self.quietSince) self.quietSince = now;
    else if (p >= floor + 6) self.quietSince = 0;
    BOOL done = (self.heard && self.quietSince && now - self.quietSince > 1.0) || now > 10 || (!self.heard && now > 6);
    if (!done) return;
    [self.timer invalidate];
    [self.rec stop];
    NSData *wav = [NSData dataWithContentsOfURL:self.rec.url];
    glog(@"stop at %.1f s, heard %d, floor %.0f dB, %lu bytes", now, self.heard, self.floorDb, (unsigned long)wav.length);
    BOOL test = [NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/gemini-test"];  // unattended tests: a fixed question
    if (!self.heard && !test) { [self say:@"Non ho sentito niente."]; return; }
    void (^answered)(NSString *, NSError *) = ^(NSString *answer, NSError *err) {
        glog(@"heard: %@", GeminiCore.shared.lastQuestion); glog(@"gemini (%@): %@ %@", GeminiCore.shared.model, answer, err);
        NSString *text = answer ?: @"Non riesco a raggiungere Gemini.";
        [text writeToFile:@"/var/mobile/s23u/gemini-answer.txt" atomically:YES encoding:NSUTF8StringEncoding error:nil];
        gShown = NO;
        notify_post("com.s23u.gemini.answer");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            glog(@"speaking the answer (Siri shown %d)", gShown); [self say:text];  // Siri does not draw it yet: always speak
        });
    };
    if (test) [GeminiCore.shared ask:@"Presentati in una frase breve." history:nil completion:answered];
    else [GeminiCore.shared askAudio:wav completion:answered];
}

- (void)say:(NSString *)text {
    if (!self.tts) { self.tts = [AVSpeechSynthesizer new]; self.tts.delegate = self; }
    AVSpeechUtterance *u = [AVSpeechUtterance speechUtteranceWithString:text];
    u.voice = bestVoice();
    [self.tts speakUtterance:u];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)s didFinishSpeechUtterance:(AVSpeechUtterance *)u { self.busy = NO; }
@end


// In Siri: AFUISiriSession is the AFConnection's delegate. Apple's servers are unreachable, so keep the session
// open on their failure and deliver Gemini's answer as the server would, an SAUIAddViews with an utterance view:
// Siri shows it and speaks it with its own voice.
static id gSession, gConn;
static void (*oFail)(id, SEL, id, id, id);
static void hFail(id s, SEL c, id conn, id err, id cls) { gSession = s; gConn = conn; glog(@"Siri request failed (kept open): %@ %@", cls, err); }
static void (*oCmd)(id, SEL, id, id, id);
static void hCmd(id s, SEL c, id conn, id cmd, id done) { gSession = s; gConn = conn; glog(@"Siri command %@", [cmd class]); oCmd(s, c, conn, cmd, done); }
static id (*oAlloc)(id, SEL, struct _NSZone *);
static id hAlloc(id cls, SEL c, struct _NSZone *z) { id o = oAlloc(cls, c, z); gSession = o; glog(@"Siri session made in %@", NSProcessInfo.processInfo.processName); return o; }
static id sessionConn(void) {
    if (gConn) return gConn;
    for (NSString *k in @[@"_connection", @"connection", @"_assistantConnection"]) {
        @try { id c = [gSession valueForKey:k]; if (c) { glog(@"Siri connection via %@", k); return c; } } @catch (id e) {}
    }
    return nil;
}
static void siriShow(void) {
    gConn = sessionConn();
    NSString *text = [NSString stringWithContentsOfFile:@"/var/mobile/s23u/gemini-answer.txt" encoding:NSUTF8StringEncoding error:nil];
    if (!text.length || !gSession) { glog(@"Siri show: no %@", gSession ? @"text" : @"session"); return; }
    id view = [NSClassFromString(@"SAUIAssistantUtteranceView") new];
    ((void (*)(id, SEL, id))objc_msgSend)(view, @selector(setText:), text);
    ((void (*)(id, SEL, id))objc_msgSend)(view, @selector(setSpeakableText:), text);
    ((void (*)(id, SEL, id))objc_msgSend)(view, @selector(setDialogIdentifier:), @"Gemini#answer");
    ((void (*)(id, SEL, id))objc_msgSend)(view, @selector(setAceId:), NSUUID.UUID.UUIDString);
    id add = [NSClassFromString(@"SAUIAddViews") new];
    ((void (*)(id, SEL, id))objc_msgSend)(add, @selector(setViews:), @[view]);
    ((void (*)(id, SEL, id))objc_msgSend)(add, @selector(setDialogPhase:), @"Completion");
    ((void (*)(id, SEL, id))objc_msgSend)(add, @selector(setAceId:), NSUUID.UUID.UUIDString);
    glog(@"Siri show: delivering %lu chars", (unsigned long)text.length);
    oCmd(gSession, @selector(assistantConnection:receivedCommand:completion:), gConn, add, nil);
    notify_post("com.s23u.gemini.shown");
}
static void siriHooks(void) {
    static BOOL done;
    Class k = NSClassFromString(@"AFUISiriSession");
    if (done || !k) return;
    done = YES;
    Method m1 = class_getInstanceMethod(k, @selector(assistantConnection:requestFailedWithError:requestClass:));
    Method m2 = class_getInstanceMethod(k, @selector(assistantConnection:receivedCommand:completion:));
    if (m1) oFail = (void *)method_setImplementation(m1, (IMP)hFail);
    if (m2) oCmd = (void *)method_setImplementation(m2, (IMP)hCmd);
    Method ma = class_getClassMethod(k, @selector(allocWithZone:));
    if (ma) { oAlloc = (void *)method_getImplementation(ma);
        class_addMethod(object_getClass(k), @selector(allocWithZone:), (IMP)hAlloc, method_getTypeEncoding(ma)) ||
            (oAlloc = (void *)method_setImplementation(ma, (IMP)hAlloc)); }
    glog(@"Siri hooks in %@: fail %d cmd %d", NSProcessInfo.processInfo.processName, m1 != NULL, m2 != NULL);
    int token;
    notify_register_dispatch("com.s23u.gemini.answer", &token, dispatch_get_main_queue(), ^(int t) { siriShow(); });
}
static void imageAdded(const struct mach_header *mh, intptr_t slide) { siriHooks(); }


// Live view for unattended tests: while /var/mobile/s23u/screen-on exists, SpringBoard writes the screen, a third
// of its size, to /var/mobile/s23u/screen.jpg every 2 s (no Photos, nothing kept).
extern UIImage *_UICreateScreenUIImage(void);
static void screenLoop(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if ([NSFileManager.defaultManager fileExistsAtPath:@"/var/mobile/s23u/screen-on"]) {
            UIImage *img = _UICreateScreenUIImage();
            CGSize sz = CGSizeMake(img.size.width / 3, img.size.height / 3);
            UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
            UIImage *small = [r imageWithActions:^(UIGraphicsImageRendererContext *c) { [img drawInRect:CGRectMake(0, 0, sz.width, sz.height)]; }];
            [UIImageJPEGRepresentation(small, 0.6) writeToFile:@"/var/mobile/s23u/screen.jpg" atomically:YES];
        }
        screenLoop();
    });
}

// Siri only rings the bell: its own recognizer fails and it closes within seconds, taking any recording with it.
// SpringBoard, always up and with the microphone granted, listens, asks Gemini and speaks.
__attribute__((constructor)) static void gemini_init(void) {
    NSString *proc = NSProcessInfo.processInfo.processName;
    if ([proc isEqualToString:@"Siri"]) {
        _dyld_register_func_for_add_image(imageAdded);  // hook AFUISiriSession the moment AssistantUI is there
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
    int token2;
    notify_register_dispatch("com.s23u.gemini.shown", &token2, dispatch_get_main_queue(), ^(int t) { gShown = YES; });
    _dyld_register_func_for_add_image(imageAdded);  // Siri's presentation (AFUISiriSession) may live here
    glog(@"SpringBoard ready, pid %d", getpid());
}
