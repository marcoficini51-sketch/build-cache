// GeminiCore: Google's Gemini API (generateContent) from an iOS process, for the Siri model-delegation provider.
// The API key is the user's, read from KeyPath on the phone; it is never part of any build.
#import <Foundation/Foundation.h>

#define GEMINI_KEY_PATH @"/private/var/mobile/Library/Preferences/com.s23u.gemini.key"
#define GEMINI_DEFAULT_MODEL @"gemini-3.5-flash"
#define GEMINI_FALLBACK_MODEL @"gemini-3.5-flash-lite"

@interface GeminiCore : NSObject
@property(nonatomic, copy) NSString *lastQuestion;  // what Gemini heard, for the screen
@property(nonatomic, copy) NSString *model;
@property(nonatomic, copy) NSString *systemPrompt;
+ (instancetype)shared;
- (nullable NSString *)apiKey;
// One turn: history is [{role: user|model, text}], prompt the new user message. Completion on a background queue.
- (void)ask:(NSString *)prompt
    history:(nullable NSArray<NSDictionary<NSString *, NSString *> *> *)history
 completion:(void (^)(NSString *_Nullable answer, NSError *_Nullable error))completion;
// One spoken turn: the user's recorded voice (audio/wav) is the question.
- (void)askAudio:(NSData *)wav completion:(void (^)(NSString *_Nullable answer, NSError *_Nullable error))completion;
@end
