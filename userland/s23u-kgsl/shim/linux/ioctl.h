/* Linux ioctl encoding for KGSL/sync_file/dma-heap requests built into Darwin code: Darwin's <sys/ioctl.h> swaps the
 * direction bits of _IOR/_IOW, and ikernel hands these numbers to the host kernel as they are. */
#pragma once
#include <sys/ioctl.h>
#undef _IOC
#undef _IO
#undef _IOR
#undef _IOW
#undef _IOWR
#define _IOC(dir, type, nr, size) ((unsigned long)(((dir) << 30) | ((size) << 16) | ((type) << 8) | (nr)))
#define _IO(t, n) _IOC(0u, (t), (n), 0)
#define _IOW(t, n, s) _IOC(1u, (t), (n), sizeof(s))
#define _IOR(t, n, s) _IOC(2u, (t), (n), sizeof(s))
#define _IOWR(t, n, s) _IOC(3u, (t), (n), sizeof(s))
