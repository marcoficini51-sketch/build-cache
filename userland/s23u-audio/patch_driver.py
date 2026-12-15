# Applies OneiOS's patch_audio_driver (tools/oneios-tool/.../build_ikernel_guest.rs) to iDroid 9d2171f's
# idroid_audio.c (the version with the DigitalMic input). Only the WriteMix anchor moved (it is indented now).
import sys
src, dst = sys.argv[1], sys.argv[2]
upstream = "--upstream" in sys.argv  # only the diagnosis events, none of OneiOS's speaker/clock patches
s = open(src).read()
def rep(old, new, what, always=False):
    global s
    if always == "skip" or (upstream and always is False): return
    assert s.count(old) == 1, f"{what}: {s.count(old)} matches"
    s = s.replace(old, new)
rep("static int gSpeaker = -1;", """static bool speaker_record(int fd, const void *data, size_t size) {
  if (!data || !size || fd < 0) return false;
  ssize_t n = write(fd, data, size);
  if (n < 0 && errno == EINTR) n = write(fd, data, size);
  return n == (ssize_t)size;
}
static int gSpeaker = -1;""", "speaker descriptor")
rep("if (gSpeaker >= 0) write(gSpeaker, format, sizeof format);",
    "if (gSpeaker >= 0 && !speaker_record(gSpeaker, format, sizeof format)) { close(gSpeaker); gSpeaker = -1; }", "speaker IDAU")
rep("    write(gSpeaker, mainBuffer, (size_t)frames * kBytesPerFrame);",
    "    speaker_record(gSpeaker, mainBuffer, (size_t)frames * kBytesPerFrame);", "speaker WriteMix")
rep("f->mBitsPerChannel == own->mBitsPerChannel;", """f->mBitsPerChannel == own->mBitsPerChannel &&
                  (object != kObjStream || (f->mBytesPerFrame == own->mBytesPerFrame &&
                                            f->mFramesPerPacket == own->mFramesPerPacket &&
                                            f->mBytesPerPacket == own->mBytesPerPacket));""", "speaker packed PCM stride")
rep("static Float64 gHostTicksPerFrame;", """static Float64 gHostTicksPerFrame;
static UInt64 gClockSeed[kDeviceCount];        // guarded by gLock
static UInt64 gStoppedHostTime[kDeviceCount];  // final client's stop, guarded by gLock""", "audio clock state")
rep("gAnchorHostTime[i] = mach_absolute_time();", "gAnchorHostTime[i] = mach_absolute_time();\n    ++gClockSeed[i];", "audio clock start")
rep("if (gIOClients[i]) --gIOClients[i];", "if (gIOClients[i] && --gIOClients[i] == 0) gStoppedHostTime[i] = mach_absolute_time();", "audio clock stop")
rep("UInt64 now = mach_absolute_time();", "UInt64 now = gIOClients[i] ? mach_absolute_time() : gStoppedHostTime[i];", "audio clock observation")
rep("*outSeed = 1;", "*outSeed = gClockSeed[i];", "audio clock seed")
# S23U diagnosis: events go to the bridge on the demand FIFO as letters (R read data, E read empty/failed,
# S/T input IO start/stop, s/t speaker IO start/stop).
rep("""      write(gDemand, "R", 1);
      read(gMic, mainBuffer, size);""", """      ssize_t got = read(gMic, mainBuffer, size);
      write(gDemand, got > 0 ? "R" : "E", 1);""", "mic read event", "skip" if "--clean" in sys.argv else True)
rep("""  UInt32 n = gIOClients[i];
  pthread_mutex_unlock(&gLock);
  os_log(gLog, "device %u: IO started""", """  UInt32 n = gIOClients[i];
  pthread_mutex_unlock(&gLock);
  if (gDemand >= 0) write(gDemand, i == kInput ? "S" : "s", 1);
  os_log(gLog, "device %u: IO started""", "start event", "skip" if "--clean" in sys.argv else True)
rep("""  UInt32 n = gIOClients[i];
  pthread_mutex_unlock(&gLock);
  os_log(gLog, "device %u: IO stopped""", """  UInt32 n = gIOClients[i];
  pthread_mutex_unlock(&gLock);
  if (gDemand >= 0) write(gDemand, i == kInput ? "T" : "t", 1);
  os_log(gLog, "device %u: IO stopped""", "stop event", "skip" if "--clean" in sys.argv else True)
READ_DONE = """      write(gDemand, got > 0 ? "R" : "E", 1);""" if "--clean" not in sys.argv else """      write(gDemand, "R", 1);
      read(gMic, mainBuffer, size);"""
# S23U: the iPhone profile's mic has several capsules (Bottom, Front, Back) on separate channels; a 2-channel
# DigitalMic left the chosen one empty. The stream has kMicChannels channels, every one the same sound.
rep("static AudioStreamBasicDescription gSpeakerFormat;", """#define kMicChannels 4
static const AudioStreamBasicDescription kMicFormat = {
    .mSampleRate = kSampleRate,
    .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
    .mBytesPerPacket = kMicChannels * 2,
    .mFramesPerPacket = 1,
    .mBytesPerFrame = kMicChannels * 2,
    .mChannelsPerFrame = kMicChannels,
    .mBitsPerChannel = 16,
};
static AudioStreamBasicDescription gSpeakerFormat;""", "mic format", True)
rep("input ? &kStereoFormat :", "input ? &kMicFormat :", "mic format props", True)
rep("object == kObjMic ? &kStereoFormat :", "object == kObjMic ? &kMicFormat :", "mic format check", True)
rep("""    size_t size = (size_t)frames * kStereoFormat.mBytesPerFrame;
    memset(mainBuffer, 0, size);""", """    size_t size = (size_t)frames * kStereoFormat.mBytesPerFrame;  // what the FIFO carries: stereo
    memset(mainBuffer, 0, (size_t)frames * kMicFormat.mBytesPerFrame);""", "mic buffer", True)
rep(READ_DONE, READ_DONE + """
      MIC_EXTRA
      int16_t* m = (int16_t*)mainBuffer;  // stereo -> kMicChannels, from the end so nothing is overwritten unread
      for (UInt32 k = frames; k-- > 0;) {
        int16_t v = m[2 * k];
        for (int c = kMicChannels - 1; c >= 0; --c) m[k * kMicChannels + c] = v;
      }""", "mic expand", True)
tone = """      static UInt32 phase;
      int16_t* t = (int16_t*)mainBuffer;
      for (UInt32 k = 0; k < frames; ++k, ++phase) t[2 * k] = t[2 * k + 1] = (phase % 96) < 48 ? 8000 : -8000;"""
s = s.replace("      MIC_EXTRA\n", tone + "\n" if "--tone" in sys.argv else "")
# S23U, from the S25 Ultra's working mic (OneiOS staged/audio.rs, fix-mic-capture + fix-mic-volume):
# VirtualAudio (Voice Memos, Camera) drops a Mic with no input volume range and fails the recording route
# without a settable 'dsrc' multi-selector, so those apps never start the mic. Give it both.
rep("""  kObjMic, kObjInput, kObjSource
};""", """  kObjMic, kObjInput, kObjSource, kObjMicVolume
};
static const UInt32 kMicSourceIDs[4] = {'mc01', 'mc02', 'mc03', 'mc04'};
static const CFStringRef kMicSourceNames[4] = {CFSTR("Bottom"), CFSTR("Front"), CFSTR("Back"), CFSTR("Bottom 2")};
static UInt32 gMicSel[4] = {'mc01'}, gMicSelCount = 1;
static Float32 gMicVol = 1;  // shortcut: reported only, the host records at full scale""", "mic objects", True)
rep("""        case kAudioSelectorControlPropertyCurrentItem:
        case kAudioSelectorControlPropertyAvailableItems: PUT(UInt32, 1);
        case kAudioSelectorControlPropertyItemName: PUT(CFStringRef, CFSTR("Bottom"));""",
"""        case kAudioSelectorControlPropertyCurrentItem: {
          pthread_mutex_lock(&gLock);
          UInt32 sel[4], n = gMicSelCount;
          memcpy(sel, gMicSel, sizeof sel);
          pthread_mutex_unlock(&gLock);
          return put_array(sel, n, sizeof(UInt32), inSize, outSize, out);
        }
        case kAudioSelectorControlPropertyAvailableItems:
          return put_array(kMicSourceIDs, 4, sizeof(UInt32), inSize, outSize, out);
        case kAudioSelectorControlPropertyItemName: {
          UInt32 id = qualifierSize >= sizeof(UInt32) && qualifier ? *(const UInt32*)qualifier : 'mc01';
          UInt32 i = id - 'mc01';
          PUT(CFStringRef, kMicSourceNames[i < 4 ? i : 0]);
        }""", "mic sources", True)
rep("""    case kObjInput:
    case kObjActuator:
#endif""", """    case kObjMicVolume:
      switch (a->mSelector) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioLevelControlClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioVolumeControlClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kObjInput);
        case kAudioObjectPropertyOwnedObjects: return put_array(stream, 0, sizeof(AudioObjectID), inSize, outSize, out);
        case kAudioControlPropertyScope: PUT(UInt32, kAudioObjectPropertyScopeInput);
        case kAudioControlPropertyElement: PUT(UInt32, kAudioObjectPropertyElementMain);
        case kAudioLevelControlPropertyScalarValue: PUT(Float32, gMicVol);
        case kAudioLevelControlPropertyDecibelValue: PUT(Float32, -64 * (1 - gMicVol));  // linear -64..0 dB
        case kAudioLevelControlPropertyDecibelRange: {
          static const AudioValueRange kRange = {-64, 0};
          PUT(AudioValueRange, kRange);
        }
        case kAudioLevelControlPropertyConvertScalarToDecibels: {
          *outSize = sizeof(Float32);
          if (out) {
            if (inSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
            *(Float32*)out = -64 * (1 - *(const Float32*)out);
          }
          return kAudioHardwareNoError;
        }
        case kAudioLevelControlPropertyConvertDecibelsToScalar: {
          *outSize = sizeof(Float32);
          if (out) {
            if (inSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
            *(Float32*)out = 1 + *(const Float32*)out / 64;
          }
          return kAudioHardwareNoError;
        }
      }
      break;
    case kObjInput:
    case kObjActuator:
#endif""", "mic volume object", True)
rep("""            static const AudioObjectID children[] = {kObjMic, kObjSource};
            return put_array(children, present ? 2 : 0,""", """            static const AudioObjectID children[] = {kObjMic, kObjSource, kObjMicVolume};
            return put_array(children, present ? 3 : 0,""", "mic children", True)
rep("""          static const AudioObjectID source = kObjSource;
          return put_array(&source, input && present, sizeof(AudioObjectID), inSize, outSize, out);""",
"""          static const AudioObjectID controls[] = {kObjSource, kObjMicVolume};
          return put_array(controls, input && present ? 2 : 0, sizeof(AudioObjectID), inSize, outSize, out);""", "mic controls", True)
rep("""  if ((object == kObjInput || object == kObjMic) && !mic_available()) return false;""",
"""  if ((object == kObjInput || object == kObjMic) && !mic_available()) return false;
  if (object == kObjSource) return selector == kAudioSelectorControlPropertyCurrentItem;
  if (object == kObjMicVolume)
    return selector == kAudioLevelControlPropertyScalarValue || selector == kAudioLevelControlPropertyDecibelValue;""", "mic settable", True)
rep("""    case kAudioStreamPropertyIsActive:
      return kAudioHardwareNoError;
""", """    case kAudioStreamPropertyIsActive:
      return kAudioHardwareNoError;
#if !IDROID_AUDIO_MAC
    case kAudioSelectorControlPropertyCurrentItem: {  // every source is the one Android mic: accept any set
      UInt32 n = inDataSize / sizeof(UInt32);
      if (n < 1 || n > 4) return kAudioHardwareBadPropertySizeError;
      pthread_mutex_lock(&gLock);
      memcpy(gMicSel, inData, n * sizeof(UInt32));
      gMicSelCount = n;
      pthread_mutex_unlock(&gLock);
      if (gHost) gHost->PropertiesChanged(gHost, kObjSource, 1, address);
      return kAudioHardwareNoError;
    }
    case kAudioLevelControlPropertyScalarValue:
    case kAudioLevelControlPropertyDecibelValue: {
      if (inDataSize != sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
      Float32 v = *(const Float32*)inData;
      if (address->mSelector == kAudioLevelControlPropertyDecibelValue) v = 1 + v / 64;
      gMicVol = v < 0 ? 0 : v > 1 ? 1 : v;
      static const AudioObjectPropertyAddress addrs[2] = {
          {kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
          {kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain}};
      if (gHost) gHost->PropertiesChanged(gHost, kObjMicVolume, 2, addrs);
      return kAudioHardwareNoError;
    }
#endif
""", "mic set", True)
# S23U: the hosted (S25 Ultra) devices get a clock domain from IOAudioFamily; here every device shares one clock.
rep("""        case kAudioDevicePropertyZeroTimeStampPeriod: PUT(UInt32, kPeriodFrames);""",
"""        case kAudioDevicePropertyZeroTimeStampPeriod: PUT(UInt32, kPeriodFrames);
#if !IDROID_AUDIO_MAC
        case kAudioDevicePropertyClockIsStable: PUT(UInt32, 1);
#endif""", "clock stable", True)
rep("""        case kAudioDevicePropertyClockDomain: PUT(UInt32, 0);""", """        case kAudioDevicePropertyClockDomain: PUT(UInt32, 1);""", "clock domain", True)
open(dst, "w").write(s)
