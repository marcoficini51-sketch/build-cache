# Applies OneiOS's patch_audio_driver (tools/oneios-tool/.../build_ikernel_guest.rs) to iDroid 9d2171f's
# idroid_audio.c (the version with the DigitalMic input). Only the WriteMix anchor moved (it is indented now).
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()
def rep(old, new, what):
    global s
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
open(dst, "w").write(s)
