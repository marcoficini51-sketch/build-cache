// geminitest "question": asks Gemini through GeminiCore from an iOS process (ikernel) and prints the answer.
#import "GeminiCore.h"
int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *q = argc > 1 ? @(argv[1]) : @"Ciao! Rispondi in una frase: chi sei?";
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block int rc = 1;
        NSDate *t = [NSDate date];
        [GeminiCore.shared ask:q history:nil completion:^(NSString *answer, NSError *error) {
            if (answer) { printf("gemini (%.1f s): %s\n", -t.timeIntervalSinceNow, answer.UTF8String); rc = 0; }
            else printf("gemini: error: %s\n", error.localizedDescription.UTF8String);
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_SEC));
        return rc;
    }
}
