// Loaded by ikernel as /var/jb/usr/lib/TweakInject.dylib. In Voice Memos, 8 s after launch, tries the recording
// path step by step and writes every result to /var/mobile/s23u/miccheck.txt (diagnosis of "records nothing").
#import <AVFAudio/AVFAudio.h>
#import <Foundation/Foundation.h>

static NSMutableString *gOut;
static void say(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    [gOut appendString:[[NSString alloc] initWithFormat:fmt arguments:ap]]; [gOut appendString:@"\n"];
    va_end(ap);
    [gOut writeToFile:@"/var/mobile/s23u/miccheck.txt" atomically:NO encoding:NSUTF8StringEncoding error:nil];
}

static void check(void) {
    AVAudioSession *s = AVAudioSession.sharedInstance;
    NSError *e = nil;
    say(@"recordPermission %ld (granted=%ld)", (long)s.recordPermission, (long)AVAudioSessionRecordPermissionGranted);
    say(@"inputAvailable %d", s.isInputAvailable);
    say(@"availableInputs %@", s.availableInputs);
    BOOL ok = [s setCategory:AVAudioSessionCategoryPlayAndRecord error:&e];
    say(@"setCategory PlayAndRecord %d %@", ok, e); e = nil;
    ok = [s setActive:YES error:&e];
    say(@"setActive %d %@", ok, e); e = nil;
    say(@"route %@", s.currentRoute);
    say(@"inputAvailable %d rate %.0f inCh %ld", s.isInputAvailable, s.sampleRate, (long)s.inputNumberOfChannels);
    NSURL *u = [NSURL fileURLWithPath:@"/var/mobile/s23u/miccheck.caf"];
    AVAudioRecorder *r = [[AVAudioRecorder alloc] initWithURL:u settings:@{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @1} error:&e];
    say(@"recorder %@ %@", r, e); e = nil;
    say(@"prepare %d", [r prepareToRecord]);
    say(@"record %d", [r record]);
    r.meteringEnabled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [r updateMeters];
        say(@"after 3 s: recording %d time %.2f peak %.1f dB", r.isRecording, r.currentTime, [r peakPowerForChannel:0]);
        [r stop];
        NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:u.path error:nil];
        say(@"file size %@", a[NSFileSize]);
    });
}

__attribute__((constructor)) static void init(void) {
    if (![NSProcessInfo.processInfo.processName isEqualToString:@"VoiceMemos"]) return;
    gOut = [NSMutableString stringWithFormat:@"# VoiceMemos pid %d\n", getpid()];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ check(); });
}
