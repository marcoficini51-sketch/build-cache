#!/usr/bin/env python3
"""Source edits that let Turnip's KGSL backend build and run as an iOS dylib under ikernel. usage: fixups.py MESA_SRC"""
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def edit(rel, old, new):
    p = root / rel
    s = p.read_text()
    assert s.count(old) == 1, f'{rel}: {old[:60]!r} found {s.count(old)} times'
    p.write_text(s.replace(old, new))

# Darwin has no pthread_condattr_setclock: its condition variables use the realtime clock.
edit('src/freedreno/vulkan/tu_device.cc',
     '   if (pthread_condattr_setclock(&condattr, CLOCK_MONOTONIC) != 0) {',
     '#ifdef __APPLE__\n   if (0) {\n#else\n   if (pthread_condattr_setclock(&condattr, CLOCK_MONOTONIC) != 0) {\n#endif')
# ...so the KGSL timeline wait turns its monotonic deadline into a relative wait.
edit('src/freedreno/vulkan/tu_knl_kgsl.cc',
     '''            ret = pthread_cond_timedwait(&device->timeline_cond,
                                         &device->submit_mutex, &abstime);''',
     '''#ifdef __APPLE__
            uint64_t now = os_time_get_nano();
            struct timespec rel;
            timespec_from_nsec(&rel, abs_timeout_ns > now ? abs_timeout_ns - now : 0);
            ret = pthread_cond_timedwait_relative_np(&device->timeline_cond, &device->submit_mutex, &rel);
            (void)abstime;
#else
            ret = pthread_cond_timedwait(&device->timeline_cond,
                                         &device->submit_mutex, &abstime);
#endif''')
edit('src/freedreno/vulkan/tu_knl_kgsl.cc', '#include "util/timespec.h"\n', '#include "util/timespec.h"\n#include "util/os_time.h"\n')
