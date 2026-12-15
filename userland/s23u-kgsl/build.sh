#!/bin/bash
# Turnip with the KGSL kernel backend as an iOS arm64 dylib, cross-built on Linux (clang + ld64.lld + an iPhoneOS SDK).
# usage: build.sh SDK MESA_SRC OUT
set -euo pipefail
SDK=$1 MESA=$2 OUT=$3 HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
T=arm64-apple-ios15.0
FL="'-target', '$T', '-isysroot', '$SDK', '-I$HERE/shim', '-Wno-error=implicit-function-declaration', '-Wno-int-conversion'"
cat > "$OUT/cross.ini" <<INI
[binaries]
c = 'clang'
cpp = 'clang++'
objc = 'clang'
ar = 'llvm-ar'
strip = 'llvm-strip'
ranlib = 'llvm-ranlib'
[built-in options]
c_args = [$FL]
cpp_args = [$FL, '-stdlib=libc++']
objc_args = [$FL]
c_link_args = ['-target', '$T', '-isysroot', '$SDK', '-fuse-ld=lld', '-Wl,-undefined,dynamic_lookup']
cpp_link_args = ['-target', '$T', '-isysroot', '$SDK', '-fuse-ld=lld', '-Wl,-undefined,dynamic_lookup', '-stdlib=libc++']
[host_machine]
system = 'darwin'
subsystem = 'ios'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
INI
meson setup "$OUT/build" "$MESA" --cross-file "$OUT/cross.ini" --wrap-mode=nofallback \
  -Dgallium-drivers= -Dvulkan-drivers=freedreno -Dfreedreno-kmds=kgsl -Dplatforms= -Dglx=disabled -Degl=disabled \
  -Dgbm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled -Dxmlconfig=disabled \
  -Dtools= -Dbuild-tests=false -Dvideo-codecs= -Dvulkan-layers= -Dlibunwind=disabled -Dlmsensors=disabled \
  -Dvalgrind=disabled -Dexpat=disabled -Dzstd=disabled -Dbuildtype=release -Db_ndebug=true
ninja -k 0 -C "$OUT/build" src/freedreno/vulkan/libvulkan_freedreno.dylib
cp "$OUT/build/src/freedreno/vulkan/libvulkan_freedreno.dylib" "$OUT/"
clang -target $T -isysroot "$SDK" -fuse-ld=lld -O1 -I"$MESA/include" "$HERE/vktest.c" -o "$OUT/vktest"
llvm-nm -u "$OUT/libvulkan_freedreno.dylib" > "$OUT/undefined.txt"; wc -l < "$OUT/undefined.txt"
