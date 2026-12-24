#!/bin/bash
# Compile the drivers of the Acer Nitro ANV15-52 from the sources postinstall.py fetch has placed in $WORK. No sudo; everything is
# written under $WORK, nothing is installed or loaded. Run it through postinstall.py build, which sets the variables below from
# manifest.json and hashes what comes out.
#   bash postinstall/build.sh [stage ...]    default: every stage, in order. A stage that is done is redone: delete nothing by hand
# Only the Command Line Tools are needed (no Xcode): clang, swiftc, make, git. Rust is installed under $WORK by the translator stage.
# The recipes are the ones that built the tested binaries; they differ only in where they read and write.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
: "${WORK:?run this through postinstall.py build}"
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$WORK/src; DEPS=$WORK/deps; OBJ=$WORK/obj; OUT=$WORK/out; LOGS=$WORK/logs
NM=$SRC/nvidia-macos-driver; MKSDK=$DEPS/MacKernelSDK
# acidanthera's Lilu 1.7.2 DEBUG archive: the SDK every Lilu plugin here is compiled against. The Lilu for the EFI is the lilu stage's
LILU=$DEPS/lilu-debug/Lilu.kext; LILU_SDK=$LILU/Contents/Resources
OGKM=$DEPS/open-gpu-kernel-modules; NVGFX=$DEPS/NvGfx; PKG=$DEPS/nullmoth/pkgroot
JOBS=${JOBS:-$(sysctl -n hw.logicalcpu)}
CC=$(xcrun -f clang); CXX=$(xcrun -f clang++)
SDKROOT=$(xcrun --show-sdk-path); export SDKROOT
mkdir -p "$OBJ" "$OUT" "$LOGS"
say() { echo "== $*"; }
die() { echo "STOP: $*" >&2; exit 1; }
sha() { shasum -a 256 "$1" | cut -c1-16; }
export_tree() {   # <checkout> <folder> [paths...]: a clean copy of the pinned commit; the builds never touch the checkout
  local from=$1 to=$2; shift 2; rm -rf "${to:?}"; mkdir -p "$to"; git -C "$from" archive HEAD "$@" | tar -x -C "$to"
}
stamp() { xattr -cr "$1" 2>/dev/null || true; chmod -R u+rwX,go+rX "$1"; }

# RM and NVKMS of open-gpu-kernel-modules 620.70.06 as static archives, with the Darwin overlay of NvGfx: the part NVRM links. About 10 minutes.
component() {   # <dir under src> <archive> [make vars]
  local dir=$1 lib=$2; shift 2
  local d=$OGKM/src/$dir out=$OGKM/src/$dir/_out/Darwin_x86_64
  local cflags="-arch x86_64 -mmacosx-version-min=15.0 -mkernel -DNV_UNIX -DNV_BSD"
  local vars=( -f Makefile -f "$NVGFX/build/nvgfx/nvrm/darwin.mk" NV_VERBOSE=1 CC="$CC" CXX="$CXX" LD="$(xcrun -f ld)" AR="$(xcrun -f ar)"
    TARGET_OS=Darwin TARGET_ARCH=x86_64 NV_BUILD_USER=anv1552 NV_BUILD_HOST=anv1552 EXTRA_CFLAGS="$cflags" )
  mkdir -p "$out"
  say "$dir: make -j$JOBS, log $LOGS/$dir.log"
  ( cd "$d" && nice make "${vars[@]}" "$@" -j"$JOBS" NVGFX_LIB="$lib" nvgfx-archive ) > "$LOGS/$dir.log" 2>&1 \
    || { grep -E "error:|\*\*\*" "$LOGS/$dir.log" | head -20; die "$dir did not build"; }
  ( cd "$d" && make "${vars[@]}" "$@" -n -B nvgfx-objs 2> /dev/null ) | grep -E ' -c [^ ]+ -o ' > "$out/compile_cmds.sh"
  local n_obj n_cmd; n_obj=$( (cd "$d" && make "${vars[@]}" "$@" nvgfx-print-objs 2> /dev/null) | wc -l | tr -d ' ')
  n_cmd=$(wc -l < "$out/compile_cmds.sh" | tr -d ' ')
  [ "$n_obj" = "$n_cmd" ] || die "$dir: $n_cmd compile lines for $n_obj objects"
  say "$dir: $n_obj objects, $lib $(stat -f %z "$out/$lib") B"
}
stage_rm() {
  [ "$(git -C "$OGKM" rev-parse HEAD)" = "${OGKM_COMMIT:?}" ] || die "open-gpu-kernel-modules is not at $OGKM_COMMIT"
  # NullMoth's patches to NVIDIA's tree, kexts/NVRM/patches, go onto the files as they are at the tag, in name order and with no fuzz,
  # as its own build_rm620.sh applies them. Each one names its files from the top of the tree or from src/nvidia-modeset.
  # build_nvrm.sh links only against a tree whose .nm-patches lists exactly the patches of the commit it builds.
  local P=$NM/kexts/NVRM/patches f root ok
  git -C "$OGKM" checkout -q -- . && : > "$OGKM/.nm-patches"
  for f in $(cd "$P" && ls *.patch | LC_ALL=C sort); do
    ok=0
    for root in . src/nvidia-modeset; do
      ( cd "$OGKM/$root" && patch -p1 --fuzz=0 --dry-run < "$P/$f" ) > /dev/null 2>&1 || continue
      ( cd "$OGKM/$root" && patch -p1 --fuzz=0 --no-backup-if-mismatch < "$P/$f" ) > /dev/null || die "$f"
      ok=1; break
    done
    [ $ok = 1 ] || die "$f does not apply to open-gpu-kernel-modules with no fuzz"
    echo "$f" >> "$OGKM/.nm-patches"
  done
  find "$OGKM/src" -name '*.orig' -delete
  # Only the OS timer fix is in the RM core. The others change NVKMS, one of them a header of its interface: NVKMS is built whole
  [ -z "$(git -C "$OGKM" status --porcelain --untracked-files=no -- src/nvidia | grep -v timer/timer_ostimer.c)" ] || die "a patch changes the RM core beyond the timer fix"
  component nvidia libnvkernel.a
  rm -rf "$OGKM/src/nvidia-modeset/_out"
  # NVKMS writes the time of its build into its identity string, which NVRM carries: with the time of the archive that was
  # tested, the same sources give the same NVRM, UUID included
  component nvidia-modeset libnvkms.a SHADER_OBJS= DATE="echo ${NVKMS_DATE:?}"
  local syms; syms=$(nm "$OGKM/src/nvidia-modeset/_out/Darwin_x86_64/libnvkms.a" 2> /dev/null)
  grep -q " t _GetFlipPendingStatus$" <<< "$syms" || die "no GetFlipPendingStatus in libnvkms.a"
}
patched() {   # the tree carries exactly the patches of the fork's commit, and the RM core has its compile commands
  [ "$(LC_ALL=C sort "$OGKM/.nm-patches" 2> /dev/null | tr '\n' ' ')" = "$(cd "$NM/kexts/NVRM/patches" && ls *.patch | LC_ALL=C sort | tr '\n' ' ')" ] \
    && [ -f "$OGKM/src/nvidia/_out/Darwin_x86_64/compile_cmds.sh" ] || die "run the rm stage first"
}
# The kexts and build scripts of the NVIDIA fork, for NullMoth's own scripts. Their warning ceilings, build/warnings.txt, are upstream's,
# all 0; the fork's commits leave a few warnings, so the copy opens them
nm_tree() {   # <folder>
  export_tree "$NM" "$1" kexts build
  sed -i '' -E 's/^([a-z0-9-]+) [0-9]+$/\1 100000/' "$1/build/warnings.txt"
}

# The kext's Info.plist comes from the NullMoth package: the tree's says version 0.1.
kext_out() {   # <name> <binary>
  local name=$1 bin=$2 X=$OUT/$1.kext
  rm -rf "$X"; mkdir -p "$X/Contents/MacOS"; cp "$bin" "$X/Contents/MacOS/$name"
  cp "$PKG/Library/Extensions/$name.kext/Contents/Info.plist" "$X/Contents/Info.plist"
  stamp "$X"; say "$name $(sha "$X/Contents/MacOS/$name") $(stat -f %z "$X/Contents/MacOS/$name") B"
}

stage_nvrm() {   # NullMoth's build_nvrm.sh, against the two archives of the rm stage
  patched
  [ -f "$OGKM/src/nvidia/_out/Darwin_x86_64/libnvkernel.a" ] && [ -f "$OGKM/src/nvidia-modeset/_out/Darwin_x86_64/libnvkms.a" ] || die "run the rm stage first"
  local S=$OBJ/nvrm/src O=$OBJ/nvrm/out
  nm_tree "$S"
  ( cd "$S" && bash build/build_nvrm.sh kexts/NVRM "$OGKM" "$O" ) > "$LOGS/nvrm.log" 2>&1 || { tail -8 "$LOGS/nvrm.log"; die "NVRM"; }
  kext_out NVRM "$O/NVRM.kext/Contents/MacOS/NVRM"
}

stage_nvrmfb() {   # NullMoth's fb_build.sh: NVKMS's interface headers as the patches leave them, no RM archive
  patched
  local S=$OBJ/nvrmfb/src O=$OBJ/nvrmfb/out
  nm_tree "$S"; rm -rf "$O"
  ( cd "$S" && OGKM="$OGKM" bash build/fb_build.sh kexts "$O" ) > "$LOGS/nvrmfb.log" 2>&1 || { tail -20 "$LOGS/nvrmfb.log"; die "NVRMFB"; }
  kext_out NVRMFB "$O/NVRMFB.kext/Contents/MacOS/NVRMFB"
}

stage_nvaccel() {   # NullMoth's own script, without NM_TAHOE: its macOS 26 variant is not what was tested
  patched
  local S=$OBJ/nvaccel/src O=$OBJ/nvaccel/out
  nm_tree "$S"; rm -rf "$O"
  ( cd "$S" && unset NM_TAHOE && OGKM="$OGKM" bash build/accel_build.sh kexts/NVRM "$O" ) > "$LOGS/nvaccel.log" 2>&1 || { tail -20 "$LOGS/nvaccel.log"; die "NVAccel"; }
  kext_out NVAccel "$O/NVAccel.kext/Contents/MacOS/NVAccel"
}

stage_nvrmagdc() {   # against MacKernelSDK's headers, as the binary that ran
  local S=$OBJ/nvrmagdc/src O=$OBJ/nvrmagdc/out D
  export_tree "$NM" "$S" kexts/NVRMAGDC; rm -rf "$O"; mkdir -p "$O"; D=$S/kexts/NVRMAGDC
  ( cd "$D" && "$CXX" -arch x86_64 -fapple-kext -mkernel -nostdinc -I"$(mksdk)/Headers" -I. -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT \
    -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -fno-common -Wall -Wno-unused-parameter -Wno-inconsistent-missing-override -Wno-unused-function -O2 \
    -c nvrm-agdc.cpp -o "$O/k1.o" ) 2> "$O/cc.err" || { grep error "$O/cc.err" | head; die "NVRMAGDC compile"; }
  "$CXX" -arch x86_64 -fapple-kext -nostdlib -Xlinker -kext -lkmodc++ -lkmod -lcc_kext "$O/k1.o" -o "$O/NVRMAGDC" 2> "$O/ld.err" || { head "$O/ld.err"; die "NVRMAGDC link"; }
  kext_out NVRMAGDC "$O/NVRMAGDC"
}

epoch() { date -j -u -f '%Y-%m-%d %H:%M:%S' "$1 12:00:00" +%s; }
# Lilu plugins build against acidanthera's MacKernelSDK at one commit, exported so its checkout stays clean.
mksdk() { local to=$OBJ/MacKernelSDK; [ -d "$to/Headers" ] || { mkdir -p "$to"; git -C "$MKSDK" archive "${MKSDK_COMMIT:?}" | tar -x -C "$to"; }; echo "$to"; }

stage_nmhda() {   # injected by OpenCore, not installed in /Library
  local S=$OBJ/nmhda/src O=$OBJ/nmhda/out
  nm_tree "$S"; rm -rf "$O"; mkdir -p "$O"
  # the date goes into the kext's version: this one gives the binary that ran
  SOURCE_DATE_EPOCH=$(epoch "${NMHDA_DATE:?}") bash "$S/kexts/NMHDA/build.sh" "$LILU" "$(mksdk)" "$O" > "$LOGS/nmhda.log" 2>&1 || { tail -20 "$LOGS/nmhda.log"; die "NMHDA"; }
  rm -rf "$OUT/NMHDA.kext"; cp -R "$O/NMHDA.kext" "$OUT/NMHDA.kext"; stamp "$OUT/NMHDA.kext"
  say "NMHDA $(sha "$OUT/NMHDA.kext/Contents/MacOS/NMHDA")"
}

stage_plugin() {   # NVMTLDriver: Objective-C against Mesa's Vulkan headers, with its DLSS loader in C
  local S=$OBJ/plugin/src INC=$DEPS/mesa-include/include
  [ -f "$INC/vulkan/vulkan_core.h" ] || die "no Mesa headers in $INC"
  export_tree "$NM" "$S" plugin; mkdir -p "$OUT/bundle"
  ( cd "$S/plugin" && xcrun clang -arch x86_64 -mmacosx-version-min=15.0 -bundle -fobjc-arc -O1 -DNVMTL_RELEASE=1 \
      -Wno-protocol -Wno-incomplete-implementation -Werror=unguarded-availability-new -I"$INC" -o "$OUT/bundle/NVMTLDriver" \
      NVMTLDevice.m nvmtl_dlss.c dlss/elfhost.c dlss/lnxlibc.c \
      -framework Foundation -framework Metal -framework IOSurface -framework IOKit -framework CoreFoundation -framework MetalFX -liconv ) > "$LOGS/plugin.log" 2>&1 || { grep -E ' error:|ld:|Undefined' "$LOGS/plugin.log" | head -20; die "plugin"; }
  codesign -f -s - "$OUT/bundle/NVMTLDriver" 2> /dev/null
  say "NVMTLDriver $(sha "$OUT/bundle/NVMTLDriver")"
}

rust_toolchain() {   # <version>: rustup and that toolchain under $DEPS/rust, minimal profile, no shell profile touched
  local R=$DEPS/rust
  if [ ! -x "$R/cargo/bin/rustup" ]; then
    mkdir -p "$R/dl"
    ( cd "$R/dl" && curl -sSfO https://static.rust-lang.org/rustup/dist/x86_64-apple-darwin/rustup-init \
      && echo "$(curl -sSf https://static.rust-lang.org/rustup/dist/x86_64-apple-darwin/rustup-init.sha256 | cut -d' ' -f1)  rustup-init" | shasum -a 256 -c - \
      && chmod +x rustup-init && RUSTUP_HOME=$R/rustup CARGO_HOME=$R/cargo ./rustup-init -y -q --no-modify-path --profile minimal --default-toolchain "$1" ) || die "Rust toolchain"
  fi
  [ -x "$R/rustup/toolchains/$1-x86_64-apple-darwin/bin/rustc" ] || RUSTUP_HOME=$R/rustup CARGO_HOME=$R/cargo "$R/cargo/bin/rustup" toolchain install "$1" \
    --profile minimal --no-self-update > "$LOGS/rust-$1.log" 2>&1 || die "Rust $1"
}

stage_translator() {   # libnvmtl_translate: Rust, toolchain and crates under $WORK, no shell profile touched. About 5 minutes the first time.
  local R=$DEPS/rust
  rust_toolchain "${RUST_VERSION:?}"
  export RUSTUP_HOME=$R/rustup CARGO_HOME=$R/cargo RUSTUP_TOOLCHAIN=$RUST_VERSION
  export PATH=$CARGO_HOME/bin:$PATH
  # Always this folder: wrapper depends on the crate above it, outside its workspace, so cargo puts that absolute path into the hash in every symbol, and another folder gives another file
  local B=/private/tmp/anv15-52-translator
  rm -rf "$B" || die "$B belongs to someone else: remove it"; mkdir -m 700 "$B" || die "cannot create $B"; export_tree "$NM" "$B/src" translator
  # File names end up in the library, for panics: these prefixes, which name no machine, give the same bytes wherever this folder is.
  # The linker hashes its debug map, with the paths of Rust's own libraries under $R, into the UUID before strip -S removes it: -oso_prefix
  # leaves those paths relative, so $WORK does not change the UUID
  export RUSTFLAGS="--remap-path-prefix=$B/src=/build/translator/src --remap-path-prefix=$CARGO_HOME=/build/cargo -C link-arg=-Wl,-oso_prefix,$R/ -C link-arg=-Wl,-install_name,@rpath/libnvmtl_translate.dylib"
  ( cd "$B/src/translator" && cargo build --locked --release --target x86_64-apple-darwin --manifest-path wrapper/Cargo.toml --target-dir "$B/target" ) > "$LOGS/translator.log" 2>&1 \
    || { grep -A6 '^error' "$LOGS/translator.log" | head -30; die "translator"; }
  local D=$OUT/bundle/libnvmtl_translate.dylib; mkdir -p "$OUT/bundle"
  cp "$B/target/x86_64-apple-darwin/release/libnvmtl_translate.dylib" "$D"
  strip -S "$D"; install_name_tool -id @rpath/libnvmtl_translate.dylib "$D"; codesign -f -s - "$D"
  rm -rf "$B"
  say "libnvmtl_translate $(sha "$D")"
}

# NVK, the Vulkan driver the Metal plugin runs on (libvulkan_nouveau.dylib), built from source as NullMoth builds it: the recipe of
# the fork's build/build_nvk.sh for 3.0, with nvk-event-lazy.patch after nvk-620-kernel, and NullMoth's own toolchain, the only
# one that gives their binary byte for byte: clang 22.1.8 with the libc++ 22.1.8 headers, Rust 1.97.1, glslang at one commit of
# main. LLVM publishes no x86_64 macOS build of 22, so the first run compiles LLVM and clang: about 1 h 30 at 4 jobs. All of it
# stays under $NV (about 3 GB once built, 7 GB at the peak) and is reused by the next builds, which take about 10 minutes.
# .noindex: Spotlight does not index the trees. No path of the build ends up in the library.
NV=$DEPS/nvk.noindex
NVK_RUST=1.97.1; NVK_RUSTC=8bab26f4f68e0e26f0bb7960be334d5b520ea452   # the rustc named in the panic strings of NullMoth's NVK
NVK_LLVM=22.1.8; NVK_MESA=90a959ebba9dbb36f2ea5176091c15d6ebdd0af0      # mesa-26.3.0-rc3, nvk/MESA_BASE
NVK_GLSLANG=385445a87d21d7a5c7bee2f7bef8a87850f6bf28                    # main: its SPIR-V names buffer references bref-<type>, as the package's
NVK_HDR_TOOLS=496543121ce6419f23d6fa5d7194ba66c36212d2                  # the SPIRV-Headers SPIRV-Tools v2026.4 names
NVK_HDR_TRANS=575b6512579ebde466ed3dfc04e413439d14d95d                  # and the ones SPIRV-LLVM-Translator v22.1.7 names
NVK_CHAIN="nvk-macos @FIXES nvk-620-kernel nvk-event-lazy nvk-recycle nvk-slab nvk-slabdef nvk-hubfix nvk-perf-boost-burst nvk-rated-tdp nvk-gps-maxpower nvk-metal-wsi nvk-card-select hwrt/ttu-nak hwrt/ttu-rq curves/curves hwrt/wide nvk-warnings nvk-unbound-stage nvk-diag-nofollow nvk-predload-width nvk-stream-uncached nvk-nak-late-split nvk-boost-apps"

nvk_unpack() {   # <archive in dl> <folder under $NV/src>: unpacked once
  local to=$NV/src/$2
  [ -d "$to" ] && return 0
  [ -f "$WORK/dl/$1" ] || die "$WORK/dl/$1 is missing: run fetch"
  rm -rf "$to.part"; mkdir -p "$to.part"; tar -xf "$WORK/dl/$1" -C "$to.part" && mv "$to.part" "$to" || die "cannot unpack $1"
}
nvk_cmake() {   # <name> <source> <prefix> [cmake arguments]: one tool of the toolchain, Release, with the cmake and ninja of the venv
  local n=$1 s=$2 p=$3 b=$NV/build/$1; shift 3
  rm -rf "$b"; mkdir -p "$b"; say "NVK toolchain: $n, log $LOGS/nvk-$n.log"
  { cmake -S "$s" -B "$b" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$p" -DPython3_EXECUTABLE="$NV/py/bin/python3" "$@" \
      && cmake --build "$b" --parallel "$JOBS" && cmake --install "$b"; } > "$LOGS/nvk-$n.log" 2>&1 \
    || { grep -E -A3 'error:|FAILED|CMake Error' "$LOGS/nvk-$n.log" | head -20; die "NVK toolchain: $n"; }
  rm -rf "$b"
}
nvk_jobs() {   # ninja and rustc's codegen threads share a GNU make jobserver of $JOBS tokens: ninja ignores one when given -j
  local fifo=$NV/jobserver.fifo rc=0 i
  rm -f "$fifo"; mkfifo "$fifo"; exec 9<>"$fifo"
  for ((i = 1; i < JOBS; i++)); do printf '+' >&9; done
  MAKEFLAGS="-j$JOBS --jobserver-auth=fifo:$fifo" "$@" || rc=$?
  exec 9>&-; rm -f "$fifo"; return $rc
}

nvk_toolchain() {   # each tool is built once, and checked every time
  mkdir -p "$NV/src" "$NV/build"
  # Python 3.12 (Mesa 26.3 wants 3.10 or newer, macOS has 3.9) and the Python packages of the build, by hash
  if [ ! -x "$NV/python/bin/python3" ]; then
    nvk_unpack "cpython-3.12.16+20261026-x86_64-apple-darwin-install_only.tar.gz" python && mv "$NV/src/python/python" "$NV/python" && rmdir "$NV/src/python"
  fi
  if [ "$("$NV/py/bin/meson" --version 2>/dev/null)" != 1.12.1 ]; then
    rm -rf "$NV/py"; "$NV/python/bin/python3" -m venv "$NV/py"
    "$NV/py/bin/python" -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r "$HERE/nvk-requirements.txt" > "$LOGS/nvk-python.log" 2>&1 \
      || { tail -5 "$LOGS/nvk-python.log"; die "the Python packages of the NVK build"; }
  fi
  rust_toolchain "$NVK_RUST"
  [ "$(rustc -vV | sed -n 's/^commit-hash: //p')" = "$NVK_RUSTC" ] || die "rustc is not $NVK_RUST"
  # Mesa takes bindgen 0.71.1 or newer, except 0.72.0, 0.73.0 and 0.73.1; cbindgen 0.28 or newer. Their crates come from their Cargo.lock
  if [ "$(bindgen --version 2>/dev/null)" != "bindgen 0.73.2" ] || [ "$(cbindgen --version 2>/dev/null)" != "cbindgen 0.29.4" ]; then
    say "NVK toolchain: bindgen and cbindgen, log $LOGS/nvk-bindgen.log"
    CARGO_BUILD_JOBS=$JOBS cargo install --locked --root "$NV/cargo" bindgen-cli@0.73.2 cbindgen@0.29.4 > "$LOGS/nvk-bindgen.log" 2>&1 || die "bindgen and cbindgen"
  fi
  if [ "$(cat "$NV/glslang/COMMIT" 2>/dev/null)" != "$NVK_GLSLANG" ]; then
    nvk_unpack glslang-385445a8.tar.gz glslang
    grep -q '"bref-"' "$NV/src/glslang/glslang-$NVK_GLSLANG/glslang/MachineIndependent/SymbolTable.cpp" || die "this glslang does not name buffer references"
    nvk_cmake glslang "$NV/src/glslang/glslang-$NVK_GLSLANG" "$NV/glslang" -DENABLE_OPT=OFF -DGLSLANG_TESTS=OFF -DBUILD_SHARED_LIBS=OFF \
      -DENABLE_GLSLANG_BINARIES=ON -DGLSLANG_ENABLE_INSTALL=ON
    echo "$NVK_GLSLANG" > "$NV/glslang/COMMIT"
  fi
  if [ ! -f "$NV/spirv-tools/lib/pkgconfig/SPIRV-Tools.pc" ]; then
    nvk_unpack SPIRV-Tools-v2026.4.tar.gz spirv-tools; nvk_unpack SPIRV-Headers-49654312.tar.gz spirv-headers-tools
    grep -q "$NVK_HDR_TOOLS" "$NV/src/spirv-tools/SPIRV-Tools-2026.4/DEPS" || die "SPIRV-Tools wants other SPIRV-Headers"
    nvk_cmake spirv-tools "$NV/src/spirv-tools/SPIRV-Tools-2026.4" "$NV/spirv-tools" -DSPIRV_SKIP_TESTS=ON -DSPIRV_WERROR=OFF -DBUILD_SHARED_LIBS=OFF \
      -DSPIRV-Headers_SOURCE_DIR="$NV/src/spirv-headers-tools/SPIRV-Headers-$NVK_HDR_TOOLS"
  fi
  # LLVM and clang only, X86 only (mesa_clc initializes every target it has), shared libLLVM, RTTI on, as in Homebrew's
  if [ "$("$NV/llvm/bin/llvm-config" --version 2>/dev/null)" != "$NVK_LLVM" ]; then
    nvk_unpack llvm-project-22.1.8.src.tar.xz llvm
    nvk_cmake llvm "$NV/src/llvm/llvm-project-22.1.8.src/llvm" "$NV/llvm" \
      -DLLVM_ENABLE_PROJECTS=clang -DLLVM_TARGETS_TO_BUILD=X86 -DLLVM_BUILD_LLVM_DYLIB=ON -DLLVM_LINK_LLVM_DYLIB=ON -DCLANG_LINK_CLANG_DYLIB=ON \
      -DLLVM_ENABLE_RTTI=ON -DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF \
      -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_Z3_SOLVER=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF -DLLVM_ENABLE_BINDINGS=OFF \
      -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_DOCS=OFF \
      -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF -DLLVM_PARALLEL_LINK_JOBS=1
  fi
  # The package's C++ symbols carry libc++'s ABI tag nqe220108: the headers of libc++ 22.1.8 beside clang, not the SDK's (nqe210106).
  # Headers only: the library still links the system's /usr/lib/libc++.1.dylib
  if [ ! -f "$NV/llvm/include/c++/v1/__config_site" ]; then
    nvk_unpack llvm-project-22.1.8.src.tar.xz llvm
    rm -rf "$NV/build/libcxx"; say "NVK toolchain: libc++ headers, log $LOGS/nvk-libcxx.log"
    { cmake -S "$NV/src/llvm/llvm-project-22.1.8.src/runtimes" -B "$NV/build/libcxx" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$NV/llvm" \
        -DLLVM_ENABLE_RUNTIMES="libcxx;libcxxabi" -DCMAKE_C_COMPILER="$NV/llvm/bin/clang" -DCMAKE_CXX_COMPILER="$NV/llvm/bin/clang++" \
        -DLIBCXXABI_USE_LLVM_UNWINDER=OFF -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXX_INCLUDE_BENCHMARKS=OFF -DLIBCXXABI_INCLUDE_TESTS=OFF \
        -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_DOCS=OFF -DPython3_EXECUTABLE="$NV/py/bin/python3" \
      && ninja -C "$NV/build/libcxx" -j"$JOBS" install-cxx-headers install-cxxabi-headers; } > "$LOGS/nvk-libcxx.log" 2>&1 || die "libc++ headers"
    rm -rf "$NV/build/libcxx"
  fi
  local t; t=$(mktemp -d)
  printf '#include <unordered_map>\nint f(int k) { std::unordered_map<int, int> m; m[k] = 1; return (int)m.size(); }\n' > "$t/t.cpp"
  "$NV/llvm/bin/clang++" -arch x86_64 -mmacosx-version-min=15.0 -O2 -std=c++17 -c "$t/t.cpp" -o "$t/t.o" || die "clang $NVK_LLVM cannot compile C++"
  [ "$(nm "$t/t.o" | grep -o 'B9[a-z]*[0-9]*' | sort -u | tr -d '\n')" = B9nqe220108 ] || die "the libc++ headers beside clang are not 22.1.8"
  rm -r "$t"
  if [ ! -f "$NV/spirv-llvm-translator/lib/pkgconfig/LLVMSPIRVLib.pc" ]; then
    nvk_unpack SPIRV-LLVM-Translator-v22.1.7.tar.gz spirv-llvm-translator; nvk_unpack SPIRV-Headers-575b6512.tar.gz spirv-headers-translator
    grep -q "$NVK_HDR_TRANS" "$NV/src/spirv-llvm-translator/SPIRV-LLVM-Translator-22.1.7/spirv-headers-tag.conf" || die "the translator wants other SPIRV-Headers"
    nvk_cmake spirv-llvm-translator "$NV/src/spirv-llvm-translator/SPIRV-LLVM-Translator-22.1.7" "$NV/spirv-llvm-translator" \
      -DLLVM_DIR="$NV/llvm/lib/cmake/llvm" -DLLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR="$NV/src/spirv-headers-translator/SPIRV-Headers-$NVK_HDR_TRANS" \
      -DLLVM_SPIRV_INCLUDE_TESTS=OFF -DBUILD_SHARED_LIBS=OFF
  fi
  rm -rf "$NV/src/llvm" "$NV/build"   # 2.3 GB of LLVM sources: unpacked again only if LLVM or its headers have to be built again
}

stage_nvk() { (   # in a subshell: the toolchain of NVK stays out of the stages after it
  export RUSTUP_HOME=$DEPS/rust/rustup CARGO_HOME=$NV/cargo-home RUSTUP_TOOLCHAIN=$NVK_RUST LIBCLANG_PATH=$NV/llvm/lib
  export PATH=$DEPS/rust/rustup/toolchains/$NVK_RUST-x86_64-apple-darwin/bin:$NV/py/bin:$NV/cargo/bin:$NV/glslang/bin:/usr/bin:/bin:/usr/sbin:/sbin
  unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR CC CXX OBJC CFLAGS CXXFLAGS LDFLAGS RUSTFLAGS
  nvk_toolchain
  for t in meson ninja pkg-config glslangValidator bindgen cbindgen rustc python3; do command -v $t > /dev/null || die "NVK: no $t"; done
  local O=$OBJ/nvk.noindex P S B H X f p o w
  rm -rf "$O"; mkdir -p "$O" "$OUT/nvmtl"
  export_tree "$NM" "$O/series" nvk build/build_nvk.sh build/gen_nvk_rust_crates.py licenses/nvk-rust-crates.txt
  P=$O/series/nvk
  [ "$(cat "$P/MESA_BASE")" = "${NVK_MESA:0:8}" ] || die "nvk/MESA_BASE is not ${NVK_MESA:0:8}"
  grep -q 'nvk-predload-width nvk-stream-uncached nvk-nak-late-split nvk-boost-apps" ;;' "$O/series/build/build_nvk.sh" || die "build_nvk.sh has another chain: this stage follows the one it knew"
  # Mesa as git archive gives it: no .git, so no git sha in the binary
  S=$O/mesa; mkdir -p "$S"; tar -xzf "$WORK/dl/mesa-$NVK_MESA.tar.gz" -C "$S" --strip-components 1
  [ "$(cat "$S/VERSION")" = 26.3.0-rc3 ] && [ ! -e "$S/.git" ] || die "not the Mesa tree of nvk/MESA_BASE"
  # the headers of the 610 open kernel modules, with the 620 change of nvos.h
  mkdir -p "$O/ogkm"; tar -xzf "$WORK/dl/open-gpu-kernel-modules-610.57.04-e4a5faa2.tar.gz" -C "$O/ogkm" --strip-components 1
  grep -q 'NVIDIA_VERSION = 610.57.04' "$O/ogkm/version.mk" || die "open-gpu-kernel-modules is not 610.57.04"
  patch -p1 -s --no-backup-if-mismatch -d "$O/ogkm" < "$P/ogkm-nvos-620.patch" && patch -p1 -s --no-backup-if-mismatch -d "$O/ogkm" < "$P/ogkm-warnings.patch" || die "ogkm patches"
  # NullMoth's chain for 3.0, and nvk-event-lazy after nvk-620-kernel, on whose tree it was made: none needs fuzz
  : > "$LOGS/nvk-patches.log"
  for p in $NVK_CHAIN; do
    f=$P/$p.patch; [ "$p" = @FIXES ] && f=$P/nvk-fixes-after-def16.patch
    o=$(patch -p1 --verbose --no-backup-if-mismatch -F0 -d "$S" < "$f" 2>&1) || { echo "$o" | tail -5; die "$f does not apply"; }
    echo "$o" >> "$LOGS/nvk-patches.log"; ! grep -q -i fuzz <<< "$o" || die "$f applies only with fuzz"
  done
  cp "$P/hwrt/nvk_hwrt.h" "$P/hwrt/nvk_hwrt_layout.h" "$P/curves/nvk_curve.h" "$S/src/nouveau/vulkan/"
  cp "$P/hwrt/encode_wide.comp" "$P/hwrt/encode_wide_body.h" "$S/src/nouveau/vulkan/bvh/"
  cp "$P/curves/curve_math.h" "$S/src/nouveau/vulkan/nvk_curve_math.h"
  sed 's/#include "curve_math.h"/#include "nvk_curve_math.h"/' "$P/curves/curve_nir.h" > "$S/src/nouveau/vulkan/nvk_curve_nir.h"
  ln -s "$O/ogkm" "$S/src/nouveau/vulkan/nvkmd/nvrm/open-gpu-kernel-modules"
  # four commits of Mesa main for NAK, NVK's shader compiler, on SM120 (the RTX 50 series), after NullMoth's chain, as Mesa published
  # them with their authors: the latency generator change they need first, a missing scoreboard for uniform Ldcg, the ready cycle of
  # the prepass scheduler and the imma/hmma latencies. Last, the fork's lock around the table of CPU mappings of NVK's NVRM back
  # end, which two threads working on two memory objects could change at the same time: it belongs to no chain of build_nvk.sh
  for f in "$HERE"/nvk-mesa/*.patch "$P/nvk-mappings-lock.patch"; do
    o=$(patch -p1 --verbose --no-backup-if-mismatch -F0 -d "$S" < "$f" 2>&1) || { echo "$o" | tail -5; die "$f does not apply"; }
    echo "$o" >> "$LOGS/nvk-patches.log"; ! grep -q -i fuzz <<< "$o" || die "$f applies only with fuzz"
  done
  python3 -I "$P/dlss/patch_dlss_cache.py" "$S" > /dev/null || die "patch_dlss_cache.py"
  [ -z "$(find "$S" -name '*.orig' -o -name '*.rej')" ] || die "patch left .orig or .rej files"
  # mesa_clc and vtn_bindgen2 precompile NVK's internal CL shaders: from this same tree, built by Apple's clang (meson's cc for native
  # builds) against LLVM 22.1.8 and its translator
  say "NVK: mesa_clc, log $LOGS/nvk-clc.log"
  printf "[binaries]\nllvm-config = '%s'\n" "$NV/llvm/bin/llvm-config" > "$O/clc-native.ini"
  H=$O/host; mkdir -p "$H/bin"
  { PKG_CONFIG_PATH=$NV/spirv-llvm-translator/lib/pkgconfig:$NV/spirv-tools/lib/pkgconfig meson setup "$O/clc-native" "$S" --native-file "$O/clc-native.ini" \
      -Dbuildtype=release -Dprefix="$H" -Dllvm=enabled -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dvulkan-drivers= -Dgallium-drivers= -Dplatforms= \
      -Degl=disabled -Dgbm=disabled -Dgles1=disabled -Dgles2=disabled -Dglx=disabled -Dopengl=false \
    && nvk_jobs ninja -C "$O/clc-native" src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2; } > "$LOGS/nvk-clc.log" 2>&1 \
    || { grep -E -A3 'error:|FAILED|ERROR' "$LOGS/nvk-clc.log" | head -20; die "mesa_clc"; }
  cp "$O/clc-native/src/compiler/clc/mesa_clc" "$O/clc-native/src/compiler/spirv/vtn_bindgen2" "$H/bin/"
  export PATH=$H/bin:$NV/llvm/bin:$PATH
  [ "$(command -v clang)" = "$NV/llvm/bin/clang" ] || die "clang on PATH is not LLVM $NVK_LLVM"
  X=$O/x86_64-nvk.ini
  cat > "$X" <<EOT
[binaries]
c = ['clang', '-arch', 'x86_64', '-mmacosx-version-min=15.0']
cpp = ['clang++', '-arch', 'x86_64', '-mmacosx-version-min=15.0']
objc = ['clang', '-arch', 'x86_64', '-mmacosx-version-min=15.0']
rust = ['rustc', '--target', 'x86_64-apple-darwin']
ar = 'ar'
strip = 'strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'darwin'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
[properties]
pkg_config_libdir = '/lib/pkgconfig'
bindgen_clang_arguments = ['--target=x86_64-apple-darwin', '-mmacosx-version-min=15.0']
EOT
  # The Rust crates of NAK: meson fetches them by the hashes of Mesa's .wrap files; a copy kept beside the toolchain serves the next builds
  mkdir -p "$NV/packagecache" "$S/subprojects/packagecache"; cp "$NV"/packagecache/* "$S/subprojects/packagecache/" 2> /dev/null || true
  # The build folder inside the tree, as in build_nvk.sh: Rust and some C paths are recorded relative to it. -oso_prefix keeps the
  # paths of the objects, which the linker hashes into LC_UUID, relative to it too
  B=$S/build
  say "NVK: meson and ninja, logs $LOGS/nvk-setup.log and $LOGS/nvk.log; about 10 minutes"
  meson setup "$B" "$S" --cross-file="$X" -Dbuildtype=release -Db_ndebug=true -Dvulkan-drivers=nouveau -Dgallium-drivers= -Dplatforms=macos \
    -Degl=disabled -Dglx=disabled -Dglvnd=disabled -Dllvm=disabled -Dmesa-clc=system -Dshared-glapi=disabled \
    -Dvulkan-layers= -Dtools= -Dbuild-tests=false -Dexpat=disabled -Dzstd=disabled -Dlibunwind=disabled \
    -Dlmsensors=disabled -Dvalgrind=disabled -Dxlib-lease=disabled -Dgallium-rusticl=false -Dspirv-tools=disabled \
    "-Dc_args=-ffile-prefix-map=$S=/src -ffile-prefix-map=$HOME=/build" "-Dcpp_args=-ffile-prefix-map=$S=/src -ffile-prefix-map=$HOME=/build" \
    "-Drust_args=--remap-path-prefix=$S=/src --remap-path-prefix=$HOME=/build" \
    "-Dc_link_args=-Wl,-oso_prefix,$B -Wl,-no_warn_duplicate_libraries" "-Dcpp_link_args=-Wl,-oso_prefix,$B -Wl,-no_warn_duplicate_libraries" \
    > "$LOGS/nvk-setup.log" 2>&1 || { tail -20 "$LOGS/nvk-setup.log"; die "NVK: meson setup"; }
  cp "$S"/subprojects/packagecache/* "$NV/packagecache/"
  nvk_jobs ninja -C "$B" src/nouveau/vulkan/libvulkan_nouveau.dylib > "$LOGS/nvk.log" 2>&1 \
    || { grep -E -A3 'error(\[E[0-9]+\])?:|^FAILED' "$LOGS/nvk.log" | head -30; die "NVK"; }
  w=$(grep -c 'warning:' "$LOGS/nvk.log" || true)
  [ "$w" -le "$(cat "$P/WARNINGS" 2> /dev/null || echo 0)" ] || { grep 'warning:' "$LOGS/nvk.log" | head; die "NVK: $w warnings, more than nvk/WARNINGS allows"; }
  python3 -I "$O/series/build/gen_nvk_rust_crates.py" "$S/subprojects/packagecache" "$O/nvk-rust-crates.txt"
  cmp -s "$O/nvk-rust-crates.txt" "$O/series/licenses/nvk-rust-crates.txt" || die "NVK: the Rust crates are not the set whose licences the fork lists"
  f=$B/src/nouveau/vulkan/libvulkan_nouveau.dylib
  o=$(nm -m "$f" | grep '(undefined)' | grep -v weak | grep 'dynamically looked up' || true)
  [ -z "$o" ] || { echo "$o" | head; die "NVK: unresolved strong references, WindowServer would not load it"; }
  cp "$f" "$O/libvulkan_nouveau.dylib"; strip -S "$O/libvulkan_nouveau.dylib"
  # then without its 2964 flat weak binds, which dyld searches in vain in every process that opens Metal, and signed ad hoc under the
  # identifier the linker gives it, as NullMoth's package is
  python3 -I "$HERE/drop_flat_weak_binds.py" "$O/libvulkan_nouveau.dylib" "$OUT/nvmtl/libvulkan_nouveau.dylib" > "$LOGS/nvk-binds.log" || die "NVK: the weak binds"
  p=libvulkan_nouveau-55554944$(otool -l "$O/libvulkan_nouveau.dylib" | awk '/ uuid /{print $2; exit}' | tr -d - | tr A-F a-f)
  codesign -f -s - --identifier "$p" "$OUT/nvmtl/libvulkan_nouveau.dylib" 2> /dev/null && codesign -v "$OUT/nvmtl/libvulkan_nouveau.dylib" || die "NVK signature"
  chmod 755 "$OUT/nvmtl/libvulkan_nouveau.dylib"
  rm -rf "$S/build" "$O/clc-native"
  say "NVK $(sha "$OUT/nvmtl/libvulkan_nouveau.dylib"), $(cat "$LOGS/nvk-binds.log")"
) }

stage_dlss() {   # DLSS 4: the two tools NullMoth's dlss_fetch.sh runs on this Mac, built by NullMoth's own script, with that script beside them.
  # No file of NVIDIA's here: install has dlss_fetch.sh download them, checked against the hashes pinned inside it
  local S=$OBJ/dlss/src O=$OBJ/dlss/out
  export_tree "$NM" "$S" build/build_dlss_cache.sh dlss package/dlss_fetch.sh; rm -rf "$O"
  bash "$S/build/build_dlss_cache.sh" "$O" > "$LOGS/dlss.log" 2>&1 || { tail -20 "$LOGS/dlss.log"; die "DLSS tools"; }
  rm -rf "$OUT/dlss-pkg"; cp -R "$O" "$OUT/dlss-pkg"; stamp "$OUT/dlss-pkg"
  say "DLSS: dlss_cache $(sha "$OUT/dlss-pkg/dlss/dlss_cache"), nm_unzstd $(sha "$OUT/dlss-pkg/dlss/nm_unzstd"), dlss_fetch.sh $(sha "$OUT/dlss-pkg/dlss_fetch.sh")"
}

stage_nvenc() {   # libnvencvt: the decoders for H.264, HEVC, VP9 and AV1 on the RTX 5050, with the frames untiled on the RTX that decoded them
  local F=$SRC/nvenc K=$DEPS/open-gpu-kernel-modules-610 D=$DEPS/open-gpu-doc S=$DEPS/webkit-spi W=$OBJ/nvenc
  export_tree "$F" "$W" src vt; mkdir -p "$OUT/bundle" "$W/o"; : > "$LOGS/nvenc.log"
  # one object at a time, with fixed names: clang's own temporary names make the linker order differ at every build. The order is the
  # fork's build.sh: vt/nvencvt.c, its C and Objective-C parts (the Metal untile, with ARC), then src
  local f objs=() arc
  for f in "$W/vt/nvencvt.c" "$W"/vt/nvencvt_*.c "$W"/vt/nvencvt_*.m "$W"/src/*.c; do
    [ -f "$f" ] || continue
    objs+=("$W/o/$(basename "${f%.*}").o"); arc=(); [ "${f##*.}" = m ] && arc=(-fobjc-arc)
    xcrun clang -O2 -Wall ${arc[@]+"${arc[@]}"} -DNVENC_VERSION="\"${NVENC_VERSION:?}\"" -I "$W/src" -I "$S" -I "$K/src/common/sdk/nvidia/inc" -I "$K/src/nvidia/arch/nvalloc/unix/include" -I "$D/classes/video" \
      -c "$f" -o "${objs[${#objs[@]}-1]}" >> "$LOGS/nvenc.log" 2>&1 || { grep 'error:' "$LOGS/nvenc.log" | head; die "nvenc"; }
  done
  # the internal name, by default the output path, decides where the linker puts things: a fixed one gives the same file on every machine
  xcrun clang -dynamiclib -Wl,-install_name,/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/libnvdec_h264.dylib -o "$OUT/bundle/libnvencvt.dylib" "${objs[@]}" \
    -framework IOKit -framework CoreFoundation -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework Accelerate -framework IOSurface \
    -framework Metal -framework Foundation >> "$LOGS/nvenc.log" 2>&1 \
    || { grep 'error:' "$LOGS/nvenc.log" | head; die "nvenc link"; }
  codesign -f -s - "$OUT/bundle/libnvencvt.dylib" 2> /dev/null
  say "libnvencvt $(sha "$OUT/bundle/libnvencvt.dylib")"
}

stage_latsof() {   # internal microphone. The firmware is embedded at link time and is downloaded, never in a repository
  local W=$OBJ/latsof FW=$DEPS/sof/sof-rpl.ri
  export_tree "$SRC/LatSOF-Audio" "$W"; cp "$FW" "$W/kext/LatSOFAudio/Firmware/sof-rpl.ri"
  SOURCE_DATE_EPOCH=1790000000 make -C "$W/kext" > "$LOGS/latsof.log" 2>&1 || { tail -30 "$LOGS/latsof.log"; die "LatSOF"; }
  rm -rf "$OUT/LatSOFAudio.kext"; cp -R "$W/kext/LatSOFAudio.kext" "$OUT/LatSOFAudio.kext"; stamp "$OUT/LatSOFAudio.kext"
  say "LatSOFAudio $(sha "$OUT/LatSOFAudio.kext/Contents/MacOS/LatSOFAudio")"
}

stage_nitrosense() {   # NitroEC for the EFI; nitrod, nitroctl and the app for the system
  local W=$OBJ/nitrosense
  export_tree "$SRC/NitroSense-macOS" "$W"
  make -C "$W" kext cli daemon app OPEN_GPU="$OGKM" > "$LOGS/nitrosense.log" 2>&1 || { tail -30 "$LOGS/nitrosense.log"; die "NitroSense"; }
  rm -rf "$OUT/NitroEC.kext" "$OUT/nitrosense"; mkdir -p "$OUT/nitrosense"
  cp -R "$W/build/NitroEC.kext" "$OUT/NitroEC.kext"; stamp "$OUT/NitroEC.kext"
  cp "$W/build/nitrod" "$W/build/nitroctl" "$OUT/nitrosense/"; cp -R "$W/build/NitroSense.app" "$OUT/nitrosense/NitroSense.app"
  say "NitroEC $(sha "$OUT/NitroEC.kext/Contents/MacOS/NitroEC"), nitrod $(sha "$OUT/nitrosense/nitrod"), app $(sha "$OUT/nitrosense/NitroSense.app/Contents/MacOS/NitroSense")"
}

stage_smcnvidiagpu() {   # has to match the NVRM above: it is given that binary, and the two go together
  local W=$OBJ/smcnvidiagpu NVRM=$OUT/NVRM.kext/Contents/MacOS/NVRM
  [ -f "$NVRM" ] || die "run the nvrm stage first"
  export_tree "$SRC/SMCNvidiaGPU" "$W"
  MODE=release NVRM=$NVRM VSMCDIR="$DEPS/VirtualSMC" LILUDIR="$LILU_SDK" MACKERNELSDK="$(mksdk)" bash "$W/kext/build.sh" "$W/out" > "$LOGS/smcnvidiagpu.log" 2>&1 \
    || { tail -30 "$LOGS/smcnvidiagpu.log"; die "SMCNvidiaGPU"; }
  rm -rf "$OUT/SMCNvidiaGPU.kext"; cp -R "$W/out/SMCNvidiaGPU.kext" "$OUT/SMCNvidiaGPU.kext"; stamp "$OUT/SMCNvidiaGPU.kext"
  say "SMCNvidiaGPU $(sha "$OUT/SMCNvidiaGPU.kext/Contents/MacOS/SMCNvidiaGPU")"
}

stage_lilu() {   # Lilu 1.7.3 RELEASE from the fork: acidanthera's tag and one commit, which gives the trampolines 16 KiB instead of 4. Every function a
  # plugin routes with a wrapper takes its trampoline from one pool that all plugins share; with WhateverXe, IDispHDA and IntelHybridCores
  # together the 4096 bytes run out, and the plugin that asks last keeps its functions unrouted with no error.
  # The recipe is the Lilu target of Lilu.xcodeproj, Release configuration, written for clang and ld: the 39 sources in the order of its
  # Sources phase, which is also the link order, after the kmod_info file Xcode generates; C++ with -fapple-kext and C without, as
  # acidanthera's binaries show (their C leaf functions use the red zone); -O3 with LTO, symbols hidden, -g, dead strip, then the two
  # strips of the Archive phase
  local S=$OBJ/lilu/src O=$OBJ/lilu/out K f o exe defs incs other maps base cflags cxxflags aflags cmd sources objs
  export_tree "$SRC/Lilu" "$S"; rm -rf "$O"; mkdir -p "$O"; K=$(mksdk)
  [ "$(shasum -a 256 "$S/Lilu.xcodeproj/project.pbxproj" | cut -c1-64)" = 8ba17837c899f8be8abac416111efa8d2c623d1bdbe3cf8a9784aae571c495e3 ] \
    || die "Lilu.xcodeproj is not the one of 1.7.2, which this stage follows: read it again before building another Lilu"
  sources=(Lilu/Sources/kern_policy.cpp capstone/arch/X86/X86DisassemblerDecoder.c Lilu/Sources/kern_patcher.cpp
    Lilu/Sources/kern_rtc.cpp capstone/arch/X86/X86Disassembler.c Lilu/Sources/kern_ubsan.c Lilu/Sources/kern_start.cpp
    Lilu/Sources/kern_disasm.cpp Lilu/Sources/kern_memmem.cpp Lilu/Sources/kern_efi.cpp Lilu/Sources/kern_api.cpp
    Lilu/Sources/kern_devinfo.cpp capstone/MCInst.c Lilu/Sources/kern_qsort.cpp capstone/arch/X86/X86Module.c
    capstone/MCRegisterInfo.c Lilu/Sources/kern_nvram.cpp capstone/arch/X86/X86ATTInstPrinter.c hde/hde64.c
    capstone/arch/X86/X86IntelInstPrinter.c Lilu/Sources/kern_efi_trampoline_i386.s capstone/cs.c
    Lilu/Sources/kern_compression.cpp capstone/MCInstrDesc.c Lilu/Sources/kern_user.cpp hde/hde32.c
    Lilu/Sources/kern_efi_trampoline_x86_64.s Lilu/Sources/kern_cpu.cpp Lilu/Sources/kern_util.cpp Lilu/Sources/kern_mach.cpp
    Lilu/Sources/kern_file.cpp umm_malloc/umm_malloc.c capstone/SStream.c lzvn/lzvn.c capstone/arch/X86/X86Mapping.c
    Lilu/Sources/kern_iokit.cpp Lilu/Sources/kern_crypto.cpp capstone/utils.c sha256/sha256.c)
  defs=(-DCAPSTONE_HAS_X86=1 -DCAPSTONE_HAS_OSXKERNEL=1 -DCAPSTONE_DIET=1 -DCAPSTONE_X86_REDUCE=1 -DCAPSTONE_STATIC=1 -DUMM_BEST_FIT=1
    -DUMM_MALLOC_CFG_HEAP_SIZE=0x10000 -DMODULE_VERSION=1.7.3 -DPRODUCT_NAME=Lilu -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT)
  # Xcode's header maps find "kern_efi.hpp", "sha256.h" and <umm_malloc.h> outside the search folders: here the first three entries do
  incs=(-iquote "$S/Lilu/Headers" -iquote "$S/sha256" -I"$S/umm_malloc" -I"$S/capstone/include" -I"$S/lzvn" -I"$S/Lilu" -I"$K/Headers")
  other=(-mmmx -msse -msse2 -msse3 -mfpmath=sse -mssse3 -ftree-vectorize -fno-non-call-exceptions -fno-builtin -fno-asynchronous-unwind-tables
    -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-register -Wno-unknown-pragmas -Wno-unknown-warning-option -Wno-ossharedptr-misuse
    -Wno-vla -Werror -Wno-stdlibcxx-not-found)
  # The linker hashes the debug map, with the paths of sources and objects, into the UUID before strip removes it: these paths, which
  # name no machine, and -oso_prefix below give the same file wherever $WORK is. Nothing else in the executable carries a path
  maps=(-fdebug-compilation-dir=. -ffile-prefix-map="$S"=/Lilu -ffile-prefix-map="$K"=/MacKernelSDK -ffile-prefix-map="$O"=/obj)
  # -fwrapv-pointer is not Xcode's: without it the clang of the Command Line Tools drops the check "invalid symbol/string tables point
  # behind symbol table" of MachInfo::solveSymbol at -O3, which the clang of Xcode 16.4 keeps (the string is in acidanthera's RELEASE)
  base=(-target x86_64-apple-macos10.6 -nostdinc -fpascal-strings -fasm-blocks -fstrict-aliasing -fno-common -O3 -funroll-loops -flto -g
    -fvisibility=hidden -fwrapv-pointer "${defs[@]}" "${incs[@]}")
  cflags=(-x c -std=c11 "${base[@]}" "${other[@]}" "${maps[@]}")
  cxxflags=(-x c++ -std=c++1y -fno-exceptions -fno-rtti -fapple-kext "${base[@]}" "${other[@]}" "${maps[@]}")
  aflags=(-x assembler-with-cpp -target x86_64-apple-macos10.6 -nostdinc "${defs[@]}" "${incs[@]}" -g "${maps[@]}")
  # Lilu writes the date of its build into its version: with the date of acidanthera's 1.7.2 archives it says what theirs says
  local SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(epoch "${LILU_DATE:?}"); export SOURCE_DATE_EPOCH
  cat > "$O/Lilu_info.c" <<'EOC'
#include <mach/mach_types.h>

extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__private_extern__ kern_return_t Lilu_kern_start(kmod_info_t *ki, void *data);
__private_extern__ kern_return_t Lilu_kern_stop(kmod_info_t *ki, void *data);

__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(as.vit9696.Lilu, "1.7.3", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = Lilu_kern_start;
__private_extern__ kmod_stop_func_t *_antimain = Lilu_kern_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__ ;
EOC
  : > "$LOGS/lilu.log"; objs=("$O/Lilu_info.o")
  ( cd "$S" && "$CC" "${cflags[@]}" -c "$O/Lilu_info.c" -o "$O/Lilu_info.o" ) >> "$LOGS/lilu.log" 2>&1 || { tail -20 "$LOGS/lilu.log"; die "Lilu: kmod_info"; }
  for f in "${sources[@]}"; do
    o=$O/$(basename "${f%.*}").o; objs+=("$o")
    case $f in *.cpp) cmd=("$CXX" "${cxxflags[@]}") ;; *.c) cmd=("$CC" "${cflags[@]}") ;; *) cmd=("$CC" "${aflags[@]}") ;; esac
    ( cd "$S" && "${cmd[@]}" -c "$S/$f" -o "$o" ) >> "$LOGS/lilu.log" 2>&1 || { grep -B2 -A6 ' error:' "$LOGS/lilu.log" | head -30; die "Lilu: $f"; }
  done
  exe=$O/Lilu.kext/Contents/MacOS/Lilu; mkdir -p "$O/Lilu.kext/Contents/MacOS"
  # ZERO_AR_DATE: no times of the objects in the debug map, which the UUID hashes too
  ( cd "$S" && ZERO_AR_DATE=1 "$CXX" -target x86_64-apple-macos10.6 -nostdlib -static -Xlinker -kext -Xlinker -no_adhoc_codesign -L"$S/Lilu/Library" \
      -L"$K/Library/universal" -flto -dead_strip -Xlinker -object_path_lto -Xlinker "$O/lilu-lto.o" -Xlinker -oso_prefix -Xlinker "$O/" \
      "${objs[@]}" -lkmodc++ -lkmod -lcc_kext -o "$exe" ) >> "$LOGS/lilu.log" 2>&1 || { tail -20 "$LOGS/lilu.log"; die "Lilu link"; }
  ! nm -ap "$exe" | grep -E ' (SO|OSO) ' | grep -q -F "$WORK" || die "Lilu: the build folder is in the debug map"
  strip -S "$exe"; strip -x -T "$exe" 2> /dev/null || strip -x "$exe"
  nm "$exe" | grep -q ' _kmod_info$' || die "Lilu has no kmod_info"
  ! nm -u "$exe" | grep -E -q 'chkstk_darwin|_chk$|_objc_|___cxa_atexit|___gxx_personality' || die "Lilu imports what a kext cannot"
  # Info.plist as Xcode writes it: the tree's, with its build variables replaced and the platform and minimum system Xcode adds. No
  # Resources: the SDK goes only into a DEBUG bundle, and the plugins here are compiled against the one of acidanthera's DEBUG archive
  python3 -I - "$S/Lilu/Info.plist" "$O/Lilu.kext/Contents/Info.plist" <<'PY' || die "the Info.plist of Lilu"
import plistlib, sys
s = open(sys.argv[1], encoding='utf-8').read()
for k, v in {'$(EXECUTABLE_NAME)': 'Lilu', '$(PRODUCT_BUNDLE_IDENTIFIER)': 'as.vit9696.Lilu', '$(PRODUCT_NAME:rfc1034identifier)': 'Lilu',
             '$(PRODUCT_NAME)': 'Lilu', '$(MODULE_VERSION)': '1.7.3'}.items():
    s = s.replace(k, v)
assert '$(' not in s, 'a build variable is left in Info.plist'
info = plistlib.loads(s.encode('utf-8'))
info['CFBundleSupportedPlatforms'] = ['MacOSX']
info['LSMinimumSystemVersion'] = '10.6'
open(sys.argv[2], 'wb').write(plistlib.dumps(info))
PY
  rm -rf "$OUT/Lilu.kext"; cp -R "$O/Lilu.kext" "$OUT/Lilu.kext"; stamp "$OUT/Lilu.kext"
  say "Lilu $(sha "$OUT/Lilu.kext/Contents/MacOS/Lilu") $(strings -a "$exe" | grep -E -m1 '^(DBG|REL)-[0-9]{3}-')"
}

stage_whateverxe() {   # the RELEASE build, as the one that runs: its tools/build.py with --release, -O2 and without the DEBUG logs
  local W=$OBJ/whateverxe/src O=$OBJ/whateverxe/out
  export_tree "$SRC/WhateverXe" "$W"; rm -rf "$O"; mkdir -p "$O"
  ( cd "$W" && SOURCE_DATE_EPOCH=$(epoch "${WHATEVERXE_DATE:?}") python3 tools/build.py --release --sdk "$(mksdk)" --lilu "$LILU" --output "$O" ) > "$LOGS/whateverxe.log" 2>&1 || { grep -E 'error' "$LOGS/whateverxe.log" | head -20; die "WhateverXe"; }
  ( cd "$W" && python3 tools/test.py ) > "$LOGS/whateverxe-test.log" 2>&1 || { tail -5 "$LOGS/whateverxe-test.log"; die "WhateverXe tests"; }
  rm -rf "$OUT/WhateverXe.kext"; cp -R "$O/WhateverXe.kext" "$OUT/WhateverXe.kext"; stamp "$OUT/WhateverXe.kext"
  say "WhateverXe $(sha "$OUT/WhateverXe.kext/Contents/MacOS/WhateverXe"); $(tail -1 "$LOGS/whateverxe-test.log" | cut -c1-80)"
}

stage_hybridpm() {   # its own script, reproducible: on with -hpm in boot-args
  local W=$OBJ/hybridpm
  export_tree "$SRC/HybridPM" "$W"
  LILU_ZIP="$DEPS/lilu-debug.zip" bash "$W/build.sh" > "$LOGS/hybridpm.log" 2>&1 || { tail -20 "$LOGS/hybridpm.log"; die "HybridPM"; }
  rm -rf "$OUT/HybridPM.kext"; cp -R "$W/build/out/HybridPM.kext" "$OUT/HybridPM.kext"; stamp "$OUT/HybridPM.kext"
  say "HybridPM $(sha "$OUT/HybridPM.kext/Contents/MacOS/HybridPM")"
}

stage_hybridcores() {   # IntelHybridCores of rodgod-rr: background work on the E-cores, the two performance levels in hw.perflevel, the core types
  # in Activity Monitor. A Lilu plugin injected by OpenCore, in place of CpuTopologyRebuild, with hcmode=4 in the boot-args. The commands of
  # its own build.sh, with the Lilu SDK and MacKernelSDK above. That script compiles in a temporary folder and leaves the debug map in the
  # kext, so the folder and the hour go into the file: here the paths are relative and the objects carry no time
  local W=$OBJ/hybridcores/src O=$OBJ/hybridcores/out NAME=IntelHybridCores BID=io.github.rodgod-rr.IntelHybridCores K VER FLAGS CXXFLAGS X
  export_tree "$SRC/IntelHybridCores" "$W" Info.plist src; K=$(mksdk)
  rm -rf "$O"; mkdir -p "$O/obj" "$O/$NAME.kext/Contents/MacOS"; X=$O/$NAME.kext/Contents/MacOS/$NAME
  VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$W/Info.plist")
  # the date goes into the kext's version: this one gives the version of the binary that ran
  local SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(epoch "${INTELHYBRIDCORES_DATE:?}"); export SOURCE_DATE_EPOCH
  FLAGS=(-arch x86_64 -mkernel -nostdinc -fno-builtin -fno-common -fno-stack-protector -mmacosx-version-min=13.0 -mmmx -msse -msse2
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -DPRODUCT_NAME=$NAME -DMODULE_VERSION=$VER -isystem "$K/Headers" -I"$LILU_SDK" -O2 -g
    -fdebug-compilation-dir=. -ffile-prefix-map="$W"=/IntelHybridCores -ffile-prefix-map="$K"=/MacKernelSDK -ffile-prefix-map="$LILU_SDK"=/Lilu
    -ffile-prefix-map="$O/obj"=.)
  CXXFLAGS=(-std=gnu++17 -nostdinc++ -fno-exceptions -fno-rtti -fapple-kext -Wall -Wno-deprecated-declarations -Wno-unused-parameter)
  cat > "$O/obj/info.c" <<EOC
#include <mach/mach_types.h>
#include <mach/kmod.h>
extern kern_return_t ${NAME}_kern_start(kmod_info_t *ki, void *data);
extern kern_return_t ${NAME}_kern_stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL($BID, "$VER", ${NAME}_kern_start, ${NAME}_kern_stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
EOC
  ( cd "$O/obj" && "$CC" "${FLAGS[@]}" -c info.c -o info.o &&
    "$CXX" "${FLAGS[@]}" "${CXXFLAGS[@]}" -c "$W/src/IntelHybridCores.cpp" -o hc.o &&
    "$CXX" "${FLAGS[@]}" "${CXXFLAGS[@]}" -c "$LILU_SDK/Library/plugin_start.cpp" -o plugin_start.o &&
    ZERO_AR_DATE=1 "$CXX" -arch x86_64 -mkernel -nostdlib -static -Xlinker -kext -Xlinker -export_dynamic -Xlinker -oso_prefix -Xlinker "$O/obj/" \
      -mmacosx-version-min=13.0 info.o hc.o plugin_start.o "$K/Library/x86_64/libkmod.a" -lcc_kext -o "$X" ) > "$LOGS/hybridcores.log" 2>&1 \
    || { tail -20 "$LOGS/hybridcores.log"; die "IntelHybridCores"; }
  cp "$W/Info.plist" "$O/$NAME.kext/Contents/Info.plist"
  nm "$X" | grep -q ' _kmod_info$' || die "IntelHybridCores has no kmod_info"
  ! nm -ap "$X" | grep -E ' (SO|OSO) ' | grep -q -F "$WORK" || die "IntelHybridCores: the build folder is in the debug map"
  stamp "$O/$NAME.kext"; codesign -f -s - "$O/$NAME.kext" 2> /dev/null && codesign --verify "$O/$NAME.kext" || die "IntelHybridCores signature"
  rm -rf "${OUT:?}/$NAME.kext"; cp -R "$O/$NAME.kext" "$OUT/$NAME.kext"
  say "IntelHybridCores $(sha "$OUT/$NAME.kext/Contents/MacOS/$NAME")"
}

stage_applealc() {   # AppleALC 1.9.8 with ALC245 layouts 66 and 67. The steps follow AppleALC.xcodeproj, Release configuration
  local B=$OBJ/applealc VER=1.9.8 SDK=$LILU_SDK K S; export_tree "$SRC/AppleALC" "$B/AppleALC"; K=$(mksdk)/Headers; S=$B/AppleALC/AppleALC
  local SOURCE_DATE_EPOCH=1790544554; export SOURCE_DATE_EPOCH   # fixes Lilu's kextVersion (__DATE__/__TIME__); local, so the stages after this one do not get it
  rm -rf "$B/bin" "$B/obj" "$B/out"; mkdir -p "$B/bin" "$B/obj" "$B/out/AppleALC.kext/Contents/MacOS"
  xcrun clang++ -std=c++14 -fobjc-arc -O2 -w "$B/AppleALC/ResourceConverter/main.mm" -framework Foundation -framework Cocoa -o "$B/bin/ResourceConverter"
  PROJECT_DIR="$B/AppleALC" TARGET_BUILD_DIR="$B/bin" bash -e "$B/AppleALC/ResourceConverter/generate.sh" > "$LOGS/applealc-generate.log" 2>&1 || { tail -20 "$LOGS/applealc-generate.log"; die "AppleALC resources"; }
  local FLAGS=(-arch x86_64 -mmacosx-version-min=10.6 -std=c++14 -mkernel -fapple-kext -nostdinc -I"$K" -I"$SDK" -I"$S" -I"$S/ALCUserClient" -I"$S/ALCUserClientProvider"
    -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -DMODULE_VERSION=$VER -DPRODUCT_NAME=AppleALC -DHAVE_ANALOG_AUDIO=1
    -O3 -flto -fvisibility=hidden -fno-rtti -fno-exceptions -fno-common -mmmx -msse -msse2 -msse3 -mfpmath=sse -mssse3 -ftree-vectorize -fno-non-call-exceptions -fno-builtin -fno-asynchronous-unwind-tables
    -Wno-unknown-warning-option -Wno-ossharedptr-misuse -Wno-vla -Wno-stdlibcxx-not-found -Wno-deprecated-declarations)
  local f
  for f in "$S/kern_alc.cpp" "$S/ALCUserClientProvider/ALCUserClientProvider.cpp" "$S/ALCUserClient/ALCUserClient.cpp" "$SDK/Library/plugin_start.cpp" "$S/kern_start.cpp" "$S/kern_resources.cpp"; do
    xcrun clang++ "${FLAGS[@]}" -c "$f" -o "$B/obj/$(basename "${f%.cpp}").o" 2>> "$LOGS/applealc.log" || { tail -20 "$LOGS/applealc.log"; die "AppleALC compile"; }
  done
  cat > "$B/obj/AppleALC_info.c" <<EOF
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__private_extern__ kern_return_t AppleALC_kern_start(kmod_info_t *ki, void *data);
__private_extern__ kern_return_t AppleALC_kern_stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(as.vit9696.AppleALC, "$VER", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = AppleALC_kern_start;
__private_extern__ kmod_stop_func_t *_antimain = AppleALC_kern_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__ ;
EOF
  xcrun clang -arch x86_64 -mmacosx-version-min=10.6 -mkernel -nostdinc -I"$K" -DKERNEL -DKERNEL_PRIVATE -O3 -flto -fvisibility=hidden -c "$B/obj/AppleALC_info.c" -o "$B/obj/AppleALC_info.o"
  local BIN=$B/out/AppleALC.kext/Contents/MacOS/AppleALC
  xcrun clang++ -arch x86_64 -mmacosx-version-min=10.6 -mkernel -fapple-kext -nostdlib -flto -Xlinker -kext -Xlinker -dead_strip -static -L"$(dirname "$K")/Library/universal" \
    "$B"/obj/{kern_alc,ALCUserClientProvider,ALCUserClient,plugin_start,kern_start,kern_resources,AppleALC_info}.o -lkmodc++ -lkmod -lcc_kext -o "$BIN"
  strip -S "$BIN"; strip -x -T "$BIN" 2>/dev/null || strip -x "$BIN"
  python3 -I - "$B/AppleALC" "$B/out/AppleALC.kext/Contents/Info.plist" $VER <<'PY'
import plistlib, sys
tree, out, ver = sys.argv[1:]
t = open(f'{tree}/AppleALC/AppleALC-Info.plist').read()
for k, v in {'EXECUTABLE_NAME': 'AppleALC', 'PRODUCT_BUNDLE_IDENTIFIER': 'as.vit9696.AppleALC', 'PRODUCT_NAME:rfc1034identifier': 'AppleALC',
             'PRODUCT_NAME': 'AppleALC', 'MODULE_VERSION': ver}.items():
    t = t.replace(f'$({k})', v)
assert '$(' not in t
info = plistlib.loads(t.encode())
pc = plistlib.load(open(f'{tree}/Resources/PinConfigs.kext/Contents/Info.plist', 'rb'))
info['IOKitPersonalities']['as.vit9696.AppleALC'] = pc['IOKitPersonalities']['as.vit9696.AppleALC']
info['CFBundleSupportedPlatforms'] = ['MacOSX']; info['LSMinimumSystemVersion'] = '10.6'
plistlib.dump(info, open(out, 'wb'))
PY
  rm -rf "$OUT/AppleALC.kext"; cp -R "$B/out/AppleALC.kext" "$OUT/AppleALC.kext"; stamp "$OUT/AppleALC.kext"
  say "AppleALC $(sha "$OUT/AppleALC.kext/Contents/MacOS/AppleALC")"
}

stage_idisphda() {   # the Intel display codec, for audio over USB-C: from the AppleALC fork, with its own build.sh, which first runs its table tests
  local W=$OBJ/idisphda O=$OBJ/idisphda/out
  export_tree "$SRC/AppleALC" "$W" IDispHDA; rm -rf "${O:?}"
  SOURCE_DATE_EPOCH=$(epoch "${IDISPHDA_DATE:?}") bash "$W/IDispHDA/build.sh" "$LILU" "$(mksdk)" "$O" > "$LOGS/idisphda.log" 2>&1 || { tail -20 "$LOGS/idisphda.log"; die "IDispHDA"; }
  rm -rf "${OUT:?}/IDispHDA.kext"; cp -R "$O/IDispHDA.kext" "$OUT/IDispHDA.kext"; stamp "$OUT/IDispHDA.kext"
  say "IDispHDA $(sha "$OUT/IDispHDA.kext/Contents/MacOS/IDispHDA")"
}

stage_mtkwlan() {   # the original MT7920 Wi-Fi card: AirportMtkWlan, Release as tested (-O1, as its Xcode project and build-macos.sh have it), with
  # the flags of the fork's build-macos.sh and without Xcode
  local F=$OBJ/mtkwlan/src O=$OBJ/mtkwlan/out NAME=AirportMtkWlan BID=com.flxxxxddd.AirportMtkWlan
  export_tree "$SRC/SimpleMtkWlan" "$F"; rm -rf "${F:?}/MacKernelSDK"; cp -R "$(mksdk)" "$F/MacKernelSDK"
  # the firmware comes from linux-firmware, downloaded with its hash by fetch: MediaTek's licence keeps it out of Git and out of this repository
  python3 -I "$F/tools/gen-mt7920-fw.py" --from "$DEPS/mt7920" > "$LOGS/mtkwlan.log" 2>&1 || { tail -5 "$LOGS/mtkwlan.log"; die "MT7920 firmware"; }
  local COMMIT VERSION HDR KMOD SOURCES=() INCS FLAGS OBJECTS=() f o d AWDL=AirportMtkWlan/awdl/MtkAwdlInterface.cpp AWDL_DEFINE=()
  # AWDL, for AirDrop: one more file, compiled on its own with its own layouts of Apple's classes, and the define that builds the rest of
  # it into the driver. It stays off unless -mtkawdl is in the boot-args
  [ -f "$F/$AWDL" ] && AWDL_DEFINE=(-DMTK_AWDL)
  COMMIT=${MTK_GIT_COMMIT:-$(git -C "$SRC/SimpleMtkWlan" rev-parse --short=7 HEAD)}
  VERSION=$(sed -n 's/.*MODULE_VERSION = \([0-9.]*\);.*/\1/p' "$F/SimpleMtkWlan.xcodeproj/project.pbxproj" | head -1)
  HDR=$F/MacKernelSDK/Headers; KMOD=$F/MacKernelSDK/Library/x86_64/libkmod.a
  while IFS= read -r f; do SOURCES+=("$f"); done < <(cd "$F" && ls \
    include/FwBinary.cpp include/HAL/MtkHalService.cpp mtk80211/compat.cpp mtk80211/zutil.c \
    mtk80211/openbsd/crypto/*.c mtk80211/openbsd/net80211/*.c mtk80211/openbsd/net80211/*.cpp \
    mtk80211/openbsd/sys/arp.c mtk80211/openbsd/sys/_ifq.cpp mtk80211/openbsd/sys/_mbuf.cpp mtk80211/openbsd/sys/_task.cpp \
    SimpleMtkWlan/hal_mwx/MtkMwx.cpp SimpleMtkWlan/MtkLog.cpp AirportMtkWlan/*.cpp AirportMtkWlan/WCL/*.cpp)
  [ "${#SOURCES[@]}" -gt 30 ] || die "AirportMtkWlan: ${#SOURCES[@]} sources"
  INCS=(-I "$HDR"); for d in mtk80211/openbsd mtk80211 include; do INCS+=(-isystem "$F/$d"); done
  while IFS= read -r d; do INCS+=(-I "$d"); done < <(find "$F/SimpleMtkWlan" "$F/include" "$F/mtk80211" -type d)
  INCS+=(-I "$F/AirportMtkWlan")
  FLAGS=(-target x86_64-apple-macos10.12 -x c++ -std=gnu++14 -mkernel -fapple-kext -fno-rtti -fno-exceptions -fno-builtin -fno-common -nostdlib
    -fno-use-cxa-atexit -fno-asynchronous-unwind-tables -DKERNEL -DIEEE80211_STA_ONLY -D__PRIVATE_SPI__
    -DAIRPORT -DAIRPORT_WCL -D__IO80211_TARGET=__MAC_26_0 -DIO80211FAMILY_V2 ${AWDL_DEFINE[@]+"${AWDL_DEFINE[@]}"}
    "-DSMTW_VERSION=\"$VERSION\"" "-DGIT_COMMIT=\"$COMMIT\"" "-DITLWM_VERSION=\"$VERSION\"" -include "$F/SimpleMtkWlan/PrivateSPI.pch"
    -Wno-deprecated-register -Wno-everything -Werror=return-type -O1)
  rm -rf "${O:?}"; mkdir -p "$O/obj" "$O/$NAME.kext/Contents/MacOS"; : > "$LOGS/mtkwlan.log"
  for f in "${SOURCES[@]}"; do
    o=$O/obj/$(echo "$f" | tr '/' '_').o; OBJECTS+=("$o")
    "$CXX" "${FLAGS[@]}" "${INCS[@]}" -c "$F/$f" -o "$o" >> "$LOGS/mtkwlan.log" 2>&1 || { tail -20 "$LOGS/mtkwlan.log"; die "AirportMtkWlan: $f"; }
  done
  if [ -f "$F/$AWDL" ]; then
    o=$O/obj/MtkAwdlInterface.o; OBJECTS+=("$o")
    "$CXX" -target x86_64-apple-macos10.12 -x c++ -std=c++17 -mkernel -fapple-kext -fno-rtti -fno-exceptions -fno-builtin -fno-common -nostdlib \
      -fno-use-cxa-atexit -fno-asynchronous-unwind-tables -DKERNEL -O1 -I "$HDR" -Wno-everything -Werror=return-type \
      -c "$F/$AWDL" -o "$o" >> "$LOGS/mtkwlan.log" 2>&1 || { tail -20 "$LOGS/mtkwlan.log"; die "AirportMtkWlan: $AWDL"; }
  fi
  cat > "$O/obj/kmod_info.c" <<KMOD
#include <mach/kmod.h>
extern kern_return_t _start(kmod_info_t *, void *);
extern kern_return_t _stop(kmod_info_t *, void *);
__attribute__((visibility("default"))) kmod_start_func_t *_realmain = 0;
__attribute__((visibility("default"))) kmod_stop_func_t *_antimain = 0;
__attribute__((visibility("default"))) kmod_info_t kmod_info = {
	0, KMOD_INFO_VERSION, -1U, "$BID", "$VERSION", -1, 0, 0, 0, 0, _start, _stop,
};
KMOD
  "$CC" -target x86_64-apple-macos10.12 -mkernel -fno-builtin -fno-common -nostdlib -DKERNEL -I "$HDR" -c "$O/obj/kmod_info.c" -o "$O/obj/kmod_info.o"
  OBJECTS+=("$O/obj/kmod_info.o")
  "$(xcrun -f ld)" -arch x86_64 -kext -static -macos_version_min 10.12 -undefined dynamic_lookup -o "$O/$NAME.kext/Contents/MacOS/$NAME" "${OBJECTS[@]}" "$KMOD" >> "$LOGS/mtkwlan.log" 2>&1 \
    || { tail -20 "$LOGS/mtkwlan.log"; die "AirportMtkWlan link"; }
  python3 -I - "$F/AirportMtkWlan/WCL/Info.plist" "$O/$NAME.kext/Contents/Info.plist" "$VERSION" "$NAME" "$BID" <<'PYPLIST'
import sys
src, dst, ver, name, bid = sys.argv[1:6]
s = open(src).read()
for k, v in {"$(DEVELOPMENT_LANGUAGE)": "en", "$(EXECUTABLE_NAME)": name, "$(PRODUCT_BUNDLE_IDENTIFIER)": bid, "$(PRODUCT_NAME)": name,
             "$(PRODUCT_BUNDLE_PACKAGE_TYPE)": "KEXT", "$(MODULE_VERSION)": ver, "$(CURRENT_PROJECT_VERSION)": ver}.items():
    s = s.replace(k, v)
assert "$(" not in s, "a build variable is left in Info.plist"
open(dst, "w").write(s)
PYPLIST
  rm -rf "${OUT:?}/AirportMtkWlan.kext"; cp -R "$O/$NAME.kext" "$OUT/AirportMtkWlan.kext"; stamp "$OUT/AirportMtkWlan.kext"
  say "AirportMtkWlan $(sha "$OUT/AirportMtkWlan.kext/Contents/MacOS/AirportMtkWlan")"
}

stage_mtkbt() {   # the MT7920's Bluetooth: the firmware loader of v1.1.0, and the patcher with USB buffers prepared read only. Both RELEASE, -Os:
  # the Release configuration of their Xcode project sets no optimization level, and Xcode's own is -Os. The Info.plists of the v1.1.0 DEBUG
  # release; the loader's gets a copy of its USB personality for 13D3:3606 with this laptop's card, 13D3:3622: the driver still checks
  # chip, firmware and flavour itself. The firmware the loader uploads is in the fork's tree, as upstream ships it
  local B=$OBJ/mtkbt ZIP=$DEPS/mtkbt/SimpleMtkBtFw-1.1.0-DEBUG.zip NAME BID VERSION=1.1.0 K FLAGS f objs=()
  export_tree "$SRC/SimpleMtkBtFw" "$B/src" SimpleMtkBtFw SimpleMtkBtPatcher; K=$(mksdk)
  # the date goes into Lilu's kextVersion in the patcher: this one gives the binary that runs
  local SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(epoch "${MTKBT_DATE:?}"); export SOURCE_DATE_EPOCH
  rm -rf "${B:?}/obj" "$B/SimpleMtkBtFw.kext" "$B/SimpleMtkBtPatcher.kext"; mkdir -p "$B/obj/fw" "$B/SimpleMtkBtFw.kext/Contents/MacOS" "$B/SimpleMtkBtPatcher.kext/Contents/MacOS"
  : > "$LOGS/mtkbt.log"
  FLAGS=(-target x86_64-apple-macos10.12 -x c++ -std=gnu++14 -mkernel -fapple-kext -fno-rtti -fno-exceptions -fno-builtin -fno-common -nostdlib
    -fno-use-cxa-atexit -fno-asynchronous-unwind-tables -Os -DKERNEL -I "$K/Headers" -Wno-deprecated-register -Werror=return-type)
  # the loader: every source compiled as C++, as its Xcode target says
  NAME=SimpleMtkBtFw; BID=com.laobamac.SimpleMtkBtFw
  for f in BtMtk.cpp FwBinary.cpp SimpleMtkBtFw.cpp USBDeviceController.cpp zutil.c; do
    objs+=("$B/obj/fw/${f%.*}.o")
    "$CXX" "${FLAGS[@]}" -I "$B/src/SimpleMtkBtFw" -c "$B/src/SimpleMtkBtFw/$f" -o "${objs[${#objs[@]}-1]}" >> "$LOGS/mtkbt.log" 2>&1 \
      || { tail -20 "$LOGS/mtkbt.log"; die "SimpleMtkBtFw: $f"; }
  done
  cat > "$B/obj/fw/kmod_info.c" <<KMOD
#include <mach/kmod.h>
extern kern_return_t _start(kmod_info_t *, void *);
extern kern_return_t _stop(kmod_info_t *, void *);
__attribute__((visibility("default"))) kmod_start_func_t *_realmain = 0;
__attribute__((visibility("default"))) kmod_stop_func_t *_antimain = 0;
__attribute__((visibility("default"))) kmod_info_t kmod_info = {
	0, KMOD_INFO_VERSION, -1U, "$BID", "$VERSION", -1, 0, 0, 0, 0, _start, _stop,
};
KMOD
  { "$CC" -target x86_64-apple-macos10.12 -mkernel -fno-builtin -fno-common -nostdlib -DKERNEL -I "$K/Headers" -c "$B/obj/fw/kmod_info.c" -o "$B/obj/fw/kmod_info.o" &&
    "$(xcrun -f ld)" -arch x86_64 -kext -static -macos_version_min 10.12 -undefined dynamic_lookup -o "$B/$NAME.kext/Contents/MacOS/$NAME" \
      "${objs[@]}" "$B/obj/fw/kmod_info.o" "$K/Library/x86_64/libkmod.a"; } >> "$LOGS/mtkbt.log" 2>&1 || { tail -20 "$LOGS/mtkbt.log"; die "SimpleMtkBtFw link"; }
  python3 -I - "$ZIP" "$B/$NAME.kext/Contents/Info.plist" <<'PY' || die "the Info.plist of SimpleMtkBtFw 1.1.0"
import plistlib, sys, zipfile
info = plistlib.loads(zipfile.ZipFile(sys.argv[1]).read('SimpleMtkBtFw.kext/Contents/Info.plist'))
usb = info['IOKitPersonalities']
card = dict(usb['SimpleMtkBtFw_MT7921_13d3_3606'])
assert card['IOProviderClass'] == 'IOUSBHostDevice', 'not a USB personality'
card.update(idVendor=0x13d3, idProduct=0x3622)
usb['SimpleMtkBtFw_ANV15_13d3_3622'] = card
open(sys.argv[2], 'wb').write(plistlib.dumps(info, sort_keys=False))
PY
  # the patcher, a Lilu plugin
  NAME=SimpleMtkBtPatcher; BID=com.laobamac.SimpleMtkBtPatcher
  FLAGS+=(-DMODULE_VERSION=$VERSION -DPRODUCT_NAME=$NAME -I "$LILU_SDK" -I "$B/src/SimpleMtkBtPatcher")
  cat > "$B/obj/kmod_info.c" <<KMOD
#include <mach/kmod.h>
extern kern_return_t _start(kmod_info_t *, void *);
extern kern_return_t _stop(kmod_info_t *, void *);
extern kern_return_t ${NAME}_kern_start(kmod_info_t *, void *);
extern kern_return_t ${NAME}_kern_stop(kmod_info_t *, void *);
__attribute__((visibility("default"))) kmod_start_func_t *_realmain = ${NAME}_kern_start;
__attribute__((visibility("default"))) kmod_stop_func_t *_antimain = ${NAME}_kern_stop;
__attribute__((visibility("default"))) kmod_info_t kmod_info = {
	0, KMOD_INFO_VERSION, -1U, "$BID", "$VERSION", -1, 0, 0, 0, 0, _start, _stop,
};
KMOD
  { "$CXX" "${FLAGS[@]}" -c "$B/src/SimpleMtkBtPatcher/SimpleMtkBtPatcher.cpp" -o "$B/obj/patcher.o" &&
    "$CXX" "${FLAGS[@]}" -c "$LILU_SDK/Library/plugin_start.cpp" -o "$B/obj/plugin_start.o" &&
    "$CC" -target x86_64-apple-macos10.12 -mkernel -fno-builtin -fno-common -nostdlib -DKERNEL -I "$K/Headers" -c "$B/obj/kmod_info.c" -o "$B/obj/kmod_info.o" &&
    "$(xcrun -f ld)" -arch x86_64 -kext -static -macos_version_min 10.12 -undefined dynamic_lookup -o "$B/$NAME.kext/Contents/MacOS/$NAME" \
      "$B/obj/patcher.o" "$B/obj/plugin_start.o" "$B/obj/kmod_info.o" "$K/Library/x86_64/libkmod.a"; } >> "$LOGS/mtkbt.log" 2>&1 \
    || { tail -20 "$LOGS/mtkbt.log"; die "SimpleMtkBtPatcher"; }
  unzip -p "$ZIP" "$NAME.kext/Contents/Info.plist" > "$B/$NAME.kext/Contents/Info.plist" || die "the Info.plist of SimpleMtkBtPatcher 1.1.0"
  for NAME in SimpleMtkBtFw SimpleMtkBtPatcher; do
    xcrun otool -hv "$B/$NAME.kext/Contents/MacOS/$NAME" | grep -q KEXTBUNDLE || die "$NAME is not a kext"
    rm -rf "${OUT:?}/$NAME.kext"; cp -R "$B/$NAME.kext" "$OUT/$NAME.kext"; stamp "$OUT/$NAME.kext"
  done
  say "SimpleMtkBtFw $(sha "$OUT/SimpleMtkBtFw.kext/Contents/MacOS/SimpleMtkBtFw"), SimpleMtkBtPatcher $(sha "$OUT/SimpleMtkBtPatcher.kext/Contents/MacOS/SimpleMtkBtPatcher")"
}

stage_btleadv() {   # BTLEAdvFixup of ForbiddenItlwm: Bluetooth LE advertising, so AirDrop finds this Mac, on with -mtkawdl as AWDL is. A Lilu plugin
  # injected by OpenCore; the flags of the fork's tools/build_btleadv.py, with the Lilu and MacKernelSDK above. Its objects carry debug
  # information, whose paths and times the linker hashes into the UUID: relative paths and no times, so every build gives the same file
  local W=$OBJ/btleadv/src O=$OBJ/btleadv/out NAME=BTLEAdvFixup VERSION=0.9.14 IDENT=com.retropineaple.BTLEAdvFixup K FLAGS EXE
  export_tree "$SRC/ForbiddenItlwm" "$W" BTLEAdvFixup; K=$(mksdk)
  # the date goes into Lilu's kextVersion: this one gives the version of the binary that ran
  local SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(epoch "${BTLEADV_DATE:?}"); export SOURCE_DATE_EPOCH
  rm -rf "$O"; mkdir -p "$O/obj" "$O/$NAME.kext/Contents/MacOS"; EXE=$O/$NAME.kext/Contents/MacOS/$NAME
  FLAGS=(-arch x86_64 -std=c++17 -O2 -g -fapple-kext -fno-exceptions -fno-rtti -fno-stack-protector -fno-builtin
    -fno-asynchronous-unwind-tables -mno-red-zone -nostdinc -DKERNEL -DKERNEL_PRIVATE -D__APPLE__ -D__MACH__
    -I"$K/Headers" -I"$LILU_SDK" -I"$W/BTLEAdvFixup" -mmacosx-version-min=10.6 -DAPPLE_KEXT_ASSERTIONS=1
    -DDRIVER_PRIVATE -DAPPLE -DNeXT -fno-common -fasm-blocks -mmmx -msse -msse2 -msse3 -mssse3 -mfpmath=sse
    -ftree-vectorize -fno-non-call-exceptions -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
    -Wno-vla -Wno-ossharedptr-misuse -fdebug-compilation-dir=. -ffile-prefix-map="$W"=/ForbiddenItlwm
    -ffile-prefix-map="$K"=/MacKernelSDK -ffile-prefix-map="$LILU_SDK"=/Lilu -DPRODUCT_NAME=$NAME -DMODULE_VERSION=$VERSION)
  { "$CXX" "${FLAGS[@]}" -c "$W/BTLEAdvFixup/kern_start.cpp" -o "$O/obj/kern_start.o" &&
    "$CXX" "${FLAGS[@]}" -c "$LILU_SDK/Library/plugin_start.cpp" -o "$O/obj/plugin_start.o" &&
    ZERO_AR_DATE=1 "$(xcrun -f ld)" -arch x86_64 -kext -undefined dynamic_lookup -no_fixup_chains -macos_version_min 10.6 -oso_prefix "$O/" -o "$EXE" \
      "$O/obj/kern_start.o" "$O/obj/plugin_start.o" "$K/Library/x86_64/libkmod.a" && strip -S "$EXE"; } > "$LOGS/btleadv.log" 2>&1 \
    || { tail -20 "$LOGS/btleadv.log"; die "BTLEAdvFixup"; }
  python3 -I - "$O/$NAME.kext/Contents/Info.plist" "$NAME" "$VERSION" "$IDENT" <<'PY'
import plistlib, sys
path, name, ver, ident = sys.argv[1:5]
libs = {x: '10.0.0' for x in ['com.apple.kpi.bsd', 'com.apple.kpi.dsep', 'com.apple.kpi.iokit', 'com.apple.kpi.libkern', 'com.apple.kpi.mach', 'com.apple.kpi.unsupported']}
libs['as.vit9696.Lilu'] = '1.4.7'
info = dict(CFBundleIdentifier=ident, CFBundleExecutable=name, CFBundleName=name, CFBundlePackageType='KEXT', CFBundleVersion=ver,
            CFBundleShortVersionString=ver, OSBundleCompatibleVersion=ver, OSBundleRequired='Root', OSBundleLibraries=libs,
            IOKitPersonalities={ident: dict(CFBundleIdentifier=ident, IOClass=name, IOMatchCategory=name, IOProviderClass='IOResources', IOResourceMatch='IOKit')})
open(path, 'wb').write(plistlib.dumps(info))
PY
  nm "$EXE" | grep -q " _kmod_info$" || die "BTLEAdvFixup has no kmod_info"
  rm -rf "$OUT/$NAME.kext"; cp -R "$O/$NAME.kext" "$OUT/$NAME.kext"; stamp "$OUT/$NAME.kext"
  say "BTLEAdvFixup $(sha "$EXE")"
}


stage_usbkeeper() {   # USBDiskKeeper: the USB disk OpenCore starts from stays attached when its port drops it at wake. A Lilu plugin injected by OpenCore; its own build.sh, given the Lilu and MacKernelSDK above, downloads nothing
  local W=$OBJ/usbkeeper/src O=$OBJ/usbkeeper/out
  export_tree "$SRC/USBKeeper" "$W"; rm -rf "$O"
  # the time of the commit goes into the kext's version, as when its build.sh runs in a checkout
  SOURCE_DATE_EPOCH=$(git -C "$SRC/USBKeeper" log -1 --format=%ct HEAD) MKSDK="$MKSDK" LILU_ZIP="$DEPS/lilu-debug.zip" \
    bash "$W/build.sh" Release "$O" > "$LOGS/usbkeeper.log" 2>&1 || { tail -20 "$LOGS/usbkeeper.log"; die "USBDiskKeeper"; }
  rm -rf "$OUT/USBDiskKeeper.kext"; cp -R "$O/USBDiskKeeper.kext" "$OUT/USBDiskKeeper.kext"; stamp "$OUT/USBDiskKeeper.kext"
  say "USBDiskKeeper $(sha "$OUT/USBDiskKeeper.kext/Contents/MacOS/USBDiskKeeper")"
}

stage_s0ixstandby() {   # S0ixStandby of labrouss (BSD-3-Clause): Deep Idle standby calls and Alder/Raptor Lake defaults.
  # Commands from its Makefile, with the MacKernelSDK above and the commit time as SOURCE_DATE_EPOCH so every build gives the same binary
  local W=$OBJ/s0ixstandby/src O=$OBJ/s0ixstandby/out NAME=S0ixStandby BID=com.labrouss.S0ixStandby VER RES KMODCXX CCKEXT ARCH COMMON OBJS=() c K
  export_tree "$SRC/S0ixStandby" "$W"; rm -rf "$O"; mkdir -p "$O"
  local SOURCE_DATE_EPOCH; SOURCE_DATE_EPOCH=$(git -C "$SRC/S0ixStandby" log -1 --format=%ct HEAD); export SOURCE_DATE_EPOCH
  VER=$(cat "$W/VERSION")
  RES=$("$CC" -print-resource-dir)
  KMODCXX=$SDKROOT/usr/lib/libkmodc++.a; CCKEXT=$RES/lib/darwin/libclang_rt.cc_kext.a
  [ -r "$KMODCXX" ] && [ -r "$CCKEXT" ] || die "S0ixStandby: missing $KMODCXX or $CCKEXT"
  ARCH=(-arch x86_64 -mmacosx-version-min=10.13)
  COMMON=("${ARCH[@]}" -mkernel -nostdinc -fno-builtin -fno-common -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
    -I"$MKSDK/Headers" -Wall -Wextra -Wno-unused-parameter -Os -ffile-prefix-map="$W"=.)
  : > "$LOGS/s0ixstandby.log"
  (
    cd "$O"
    for c in S0ixStandby S0ixGPU S0ixPci S0ixEcFilter S0ixLpss S0ixTpm S0ixSata S0ixPme; do
      [ -f "$W/S0ixStandby/$c.cpp" ] || continue
      "$CXX" "${COMMON[@]}" -std=gnu++17 -fapple-kext -fno-rtti -fno-exceptions -c "$W/S0ixStandby/$c.cpp" -o "$c.o" >> "$LOGS/s0ixstandby.log" 2>&1 \
        || { tail -20 "$LOGS/s0ixstandby.log"; die "S0ixStandby: $c.cpp"; }
      OBJS+=("$c.o")
    done
    "$CC" "${COMMON[@]}" -std=gnu11 -DKEXT_BUNDLE_ID=$BID -DKEXT_VERSION="\"$VER\"" -c "$W/S0ixStandby/kmod_info.c" -o kmod_info.o >> "$LOGS/s0ixstandby.log" 2>&1 \
      || { tail -20 "$LOGS/s0ixstandby.log"; die "S0ixStandby: kmod_info.c"; }
    K=$NAME.kext; mkdir -p "$K/Contents/MacOS"
    "$CXX" "${OBJS[@]}" kmod_info.o "${ARCH[@]}" -mkernel -nostdlib -Xlinker -kext -Xlinker -export_dynamic \
      "$MKSDK/Library/x86_64/libkmod.a" "$KMODCXX" "$CCKEXT" -o "$K/Contents/MacOS/$NAME" >> "$LOGS/s0ixstandby.log" 2>&1 \
      || { tail -20 "$LOGS/s0ixstandby.log"; die "S0ixStandby link"; }
    strip -x "$K/Contents/MacOS/$NAME"
    sed "s/__VERSION__/$VER/g" "$W/S0ixStandby/Info.plist" > "$K/Contents/Info.plist"
    plutil -lint "$K/Contents/Info.plist" > /dev/null
  )
  xcrun otool -hv "$O/$NAME.kext/Contents/MacOS/$NAME" | grep -q KEXTBUNDLE || die "S0ixStandby is not a kext"
  rm -rf "${OUT:?}/$NAME.kext"; cp -R "$O/$NAME.kext" "$OUT/$NAME.kext"; stamp "$OUT/$NAME.kext"
  say "S0ixStandby $(sha "$OUT/$NAME.kext/Contents/MacOS/$NAME")"
}

stage_rtl8111() {   # RealtekRTL8111 2.4.2 from the fork (GPL-2.0): S5 Wake on LAN (Magic Packet only, clean PME_Status, D0/PLL/PHY restore after disable(), warm-reboot wolCapable).
  local W=$OBJ/rtl8111/src O=$OBJ/rtl8111/out NAME=RealtekRTL8111 BID=com.insanelymac.RealtekRTL8111 VER=2.4.2 K RES KMODCXX CCKEXT ARCH COMMON OBJS=() f
  export_tree "$SRC/RTL8111_driver_for_OS_X" "$W"; rm -rf "$O"; mkdir -p "$O"
  K=$(mksdk)
  RES=$("$CC" -print-resource-dir)
  KMODCXX=$SDKROOT/usr/lib/libkmodc++.a; CCKEXT=$RES/lib/darwin/libclang_rt.cc_kext.a
  [ -r "$KMODCXX" ] && [ -r "$CCKEXT" ] || die "RealtekRTL8111: missing $KMODCXX or $CCKEXT"
  ARCH=(-arch x86_64 -mmacosx-version-min=10.14)
  COMMON=("${ARCH[@]}" -mkernel -nostdinc -fno-builtin -fno-common -fno-stack-protector -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
    -I"$K/Headers" -I"$W/RealtekRTL8111" -I"$W/RealtekRTL8111/Apple Headers" -Os -ffile-prefix-map="$W"=.)
  : > "$LOGS/rtl8111.log"
  (
    cd "$O"
    for f in RealtekRTL8111 RealtekRTL8111Hardware RealtekRTL8111Linux-804704; do
      "$CXX" "${COMMON[@]}" -std=gnu++98 -fapple-kext -fno-rtti -fno-exceptions -include "$W/RealtekRTL8111/RealtekRTL8111-V2-Prefix.pch" \
        -Wno-deprecated-declarations -Wno-unused-function -Wno-unused-variable -c "$W/RealtekRTL8111/$f.cpp" -o "$f.o" >> "$LOGS/rtl8111.log" 2>&1 \
        || { tail -20 "$LOGS/rtl8111.log"; die "RealtekRTL8111: $f.cpp"; }
      OBJS+=("$f.o")
    done
    cat > kmod_info.c <<EOC
#include <mach/mach_types.h>
extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL($BID, "$VER", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = 0;
__private_extern__ kmod_stop_func_t *_antimain = 0;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
EOC
    "$CC" "${COMMON[@]}" -c kmod_info.c -o kmod_info.o >> "$LOGS/rtl8111.log" 2>&1 || { tail -20 "$LOGS/rtl8111.log"; die "RealtekRTL8111: kmod_info"; }
    mkdir -p "$NAME.kext/Contents/MacOS"
    ZERO_AR_DATE=1 "$CXX" "${OBJS[@]}" kmod_info.o "${ARCH[@]}" -mkernel -nostdlib -Xlinker -kext -Xlinker -export_dynamic -Xlinker -oso_prefix -Xlinker "$O/" \
      "$K/Library/x86_64/libkmod.a" "$KMODCXX" "$CCKEXT" -o "$NAME.kext/Contents/MacOS/$NAME" >> "$LOGS/rtl8111.log" 2>&1 \
      || { tail -20 "$LOGS/rtl8111.log"; die "RealtekRTL8111 link"; }
    strip -S "$NAME.kext/Contents/MacOS/$NAME"
    python3 -I - "$W/RealtekRTL8111/RealtekRTL8111-Info.plist" "$NAME.kext/Contents/Info.plist" "$NAME" "$VER" <<'PY'
import sys
src, dst, name, ver = sys.argv[1:5]
s = open(src, encoding='utf-8').read()
for k, v in {
    '${EXECUTABLE_NAME}': name,
    '${PRODUCT_NAME:rfc1034identifier}': name,
    '${PRODUCT_NAME}': name,
    '$(MARKETING_VERSION)': ver,
    '$(CURRENT_PROJECT_VERSION)': ver,
    '$MODULE_VERSION': ver,
}.items():
    s = s.replace(k, v)
assert '$(' not in s and '${' not in s and '$MODULE' not in s, 'unexpanded variable in RealtekRTL8111 Info.plist'
open(dst, 'w', encoding='utf-8').write(s)
PY
    plutil -lint "$NAME.kext/Contents/Info.plist" > /dev/null
  )
  xcrun otool -hv "$O/$NAME.kext/Contents/MacOS/$NAME" | grep -q KEXTBUNDLE || die "RealtekRTL8111 is not a kext"
  rm -rf "${OUT:?}/$NAME.kext"; cp -R "$O/$NAME.kext" "$OUT/$NAME.kext"; stamp "$OUT/$NAME.kext"
  say "RealtekRTL8111 $(sha "$OUT/$NAME.kext/Contents/MacOS/$NAME")"
}

stage_s5lanwake() {   # S5LanWake (MIT, in-repo): Lilu plugin that re-enables GPE 0x42 (RP07 LAN_WAKE#) and clears PCIEXP_WAKE_DIS on S5 power-off after AppleACPIPlatform disables all GPEs.
  local S=$HERE/S5LanWake O=$OBJ/s5lanwake/out NAME=S5LanWake VER=1.0.0 K EXE FLAGS
  K=$(mksdk)
  rm -rf "$O"; mkdir -p "$O/obj" "$O/$NAME.kext/Contents/MacOS"; EXE=$O/$NAME.kext/Contents/MacOS/$NAME
  FLAGS=(-arch x86_64 -mmacosx-version-min=10.13 -O2 -fno-builtin -fno-common -fno-stack-protector -fno-asynchronous-unwind-tables -mno-red-zone
    -nostdinc -DKERNEL -DKERNEL_PRIVATE -D__APPLE__ -D__MACH__ -DDRIVER_PRIVATE -DAPPLE -DNeXT -DPRODUCT_NAME=$NAME -DMODULE_VERSION=$VER
    -I"$K/Headers" -I"$LILU_SDK" -ffile-prefix-map="$S"=/S5LanWake -ffile-prefix-map="$K"=/MacKernelSDK -ffile-prefix-map="$LILU_SDK"=/Lilu)
  : > "$LOGS/s5lanwake.log"
  {
    "$CXX" "${FLAGS[@]}" -std=c++17 -fapple-kext -fno-exceptions -fno-rtti -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
      -c "$S/S5LanWake.cpp" -o "$O/obj/S5LanWake.o" &&
    "$CXX" "${FLAGS[@]}" -std=c++17 -fapple-kext -fno-exceptions -fno-rtti -Wno-unused-parameter -Wno-deprecated-declarations \
      -c "$LILU_SDK/Library/plugin_start.cpp" -o "$O/obj/plugin_start.o" &&
    "$CC" "${FLAGS[@]}" -c "$S/kmod_info.c" -o "$O/obj/kmod_info.o" &&
    ZERO_AR_DATE=1 "$(xcrun -f ld)" -arch x86_64 -kext -undefined dynamic_lookup -no_fixup_chains -macos_version_min 10.13 -oso_prefix "$O/" -o "$EXE" \
      "$O/obj/S5LanWake.o" "$O/obj/plugin_start.o" "$O/obj/kmod_info.o" "$K/Library/x86_64/libkmod.a" &&
    strip -S "$EXE";
  } >> "$LOGS/s5lanwake.log" 2>&1 || { tail -20 "$LOGS/s5lanwake.log"; die "S5LanWake"; }
  cp "$S/Info.plist" "$O/$NAME.kext/Contents/Info.plist"
  plutil -lint "$O/$NAME.kext/Contents/Info.plist" > /dev/null
  nm "$EXE" | grep -q " _kmod_info$" || die "S5LanWake has no kmod_info"
  xcrun otool -hv "$EXE" | grep -q KEXTBUNDLE || die "S5LanWake is not a kext"
  rm -rf "${OUT:?}/$NAME.kext"; cp -R "$O/$NAME.kext" "$OUT/$NAME.kext"; stamp "$OUT/$NAME.kext"
  say "S5LanWake $(sha "$OUT/$NAME.kext/Contents/MacOS/$NAME")"
}

ALL="rm nvrm nvrmfb nvaccel nvrmagdc nmhda plugin translator nvk dlss nvenc latsof nitrosense smcnvidiagpu lilu whateverxe hybridpm hybridcores applealc idisphda mtkwlan mtkbt btleadv usbkeeper s0ixstandby rtl8111 s5lanwake"
[ $# -gt 0 ] || set -- $ALL
for s in "$@"; do
  case " $ALL " in *" $s "*) ;; *) die "no stage $s; stages: $ALL" ;; esac
  say "stage $s"; "stage_$s"
done
