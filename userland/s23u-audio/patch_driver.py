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
open(dst, "w").write(s)
