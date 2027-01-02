#!/usr/bin/env bash
# Builds OpenJDK Mobile Zero for iOS Simulator (or iOS device) as a static library XCFramework
# plus a jlink'd Java runtime directory containing the 18 modules spiders need.
#
# Patches and build parameters follow the proven recipe from lxingy3/iphone-java-runtime-probe
# (pinned openjdk/mobile commit c13417aa36f8f44755d0984b58aa735d0b41f233).
#
# Usage: scripts/ci/build_openjdk_ios.sh [iphonesimulator|iphoneos] [output-dir]
set -euo pipefail

sdk_name="${1:-iphonesimulator}"
out_dir="${2:-build/openjdk}"
project_root="$(pwd)"
mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"

mobile_commit="c13417aa36f8f44755d0984b58aa735d0b41f233"
work="${OPENJDK_WORK:-$project_root/build/openjdk-work}"
mkdir -p "$work"

for tool in javac jar autoconf make python3 xcodebuild xcrun; do
  command -v "$tool" > /dev/null || { echo "Missing build tool: $tool" >&2; exit 2; }
done
make_bin="$(command -v gmake || command -v make)"

if [[ ! -d "$work/mobile/.git" ]]; then
  git init "$work/mobile"
  git -C "$work/mobile" remote add origin https://github.com/openjdk/mobile.git
  git -C "$work/mobile" fetch --depth 1 origin "$mobile_commit"
  git -C "$work/mobile" checkout --detach FETCH_HEAD
fi
test "$(git -C "$work/mobile" rev-parse HEAD)" = "$mobile_commit"

python3 - "$work/mobile" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])

def replace_once(rel, before, after):
    path = root / rel
    text = path.read_text()
    if after in text:
        return
    if before not in text:
        raise SystemExit(f"Patch target not found in {rel}: {before[:80]!r}")
    path.write_text(text.replace(before, after, 1))

replace_once(
    "src/hotspot/share/utilities/macros.hpp",
    "#define MACOS_AARCH64_ONLY(x) MACOS_ONLY(AARCH64_ONLY(x))\n#if defined(__APPLE__) && defined(AARCH64)\n#define MACOS_AARCH64 1",
    "#define MACOS_AARCH64_ONLY(x) NOT_ZERO(MACOS_ONLY(AARCH64_ONLY(x)))\n#if defined(__APPLE__) && defined(AARCH64) && !defined(ZERO)\n#define MACOS_AARCH64 1",
)
# thread.inline.hpp has MULTIPLE `#if defined(__APPLE__) && defined(AARCH64)` blocks
# (init_wx / enable_wx / WXArmedForWrite etc.). They must ALL switch to MACOS_AARCH64
# (which macros.hpp disables for ZERO), otherwise inline definitions compile while the
# class declarations in thread.hpp are guarded out.
inline_path = root / "src/hotspot/share/runtime/thread.inline.hpp"
inline_text = inline_path.read_text()
guard = "#if defined(__APPLE__) && defined(AARCH64)"
if guard in inline_text:
    inline_path.write_text(inline_text.replace(guard, "#ifdef MACOS_AARCH64"))
os_bsd = root / "src/hotspot/os_cpu/bsd_zero/os_bsd_zero.cpp"
replace_once(
    "src/hotspot/os_cpu/bsd_zero/os_bsd_zero.cpp",
    "#if defined(AARCH64) && defined(__APPLE__)",
    "#ifdef MACOS_AARCH64",
)
text = os_bsd.read_text()
old_ctx = """address os::Posix::ucontext_get_pc(const ucontext_t* uc) {
  ShouldNotCallThis();
  return nullptr;
}

void os::Posix::ucontext_set_pc(ucontext_t * uc, address pc) {
  ShouldNotCallThis();
}"""
new_ctx = """address os::Posix::ucontext_get_pc(const ucontext_t* uc) {
#if defined(__APPLE__) && defined(AARCH64)
  return (address)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
#else
  ShouldNotCallThis();
  return nullptr;
#endif
}

void os::Posix::ucontext_set_pc(ucontext_t * uc, address pc) {
#if defined(__APPLE__) && defined(AARCH64)
  __darwin_arm_thread_state64_set_pc_fptr(uc->uc_mcontext->__ss, (void*)pc);
#else
  ShouldNotCallThis();
#endif
}"""
if old_ctx in text:
    text = text.replace(old_ctx, new_ctx, 1)
# Make crash reporting non-fatal on Zero/BSD (otherwise hs_err writing itself crashes).
text = text.replace(
    "void os::print_context(outputStream* st, const void* context) {\n  ShouldNotCallThis();\n}",
    "void os::print_context(outputStream* st, const void* context) {\n  if (!context) return;\n  const ucontext_t* uc = (const ucontext_t*)context;\n  st->print_cr(\"pc=0x%016x lr=0x%016x sp=0x%016x fp=0x%016x\", (address)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss), (address)uc->uc_mcontext->__ss.__lr, (address)uc->uc_mcontext->__ss.__sp, (address)uc->uc_mcontext->__ss.__fp);\n}",
)
text = text.replace(
    "void os::print_register_info(outputStream *st, const void *context, int& continuation) {\n  ShouldNotCallThis();\n}",
    "void os::print_register_info(outputStream *st, const void *context, int& continuation) {\n  continuation = 0;\n}",
)
# Provide frame/bcp accessors so error reporting's stack walker can read native frames via print_context.
text = text.replace(
    "frame os::fetch_frame_from_context(const void* ucVoid) {\n  ShouldNotCallThis();\n  return frame();\n}",
    "frame os::fetch_frame_from_context(const void* ucVoid) {\n  return frame();\n}",
)
text = text.replace(
    "intptr_t* os::fetch_bcp_from_context(const void* ucVoid) {\n  ShouldNotCallThis();\n  return nullptr;\n}",
    "intptr_t* os::fetch_bcp_from_context(const void* ucVoid) {\n  return nullptr;\n}",
)
os_bsd.write_text(text)
replace_once(
    "src/hotspot/os/bsd/os_bsd.cpp",
    "#endif\n    Arguments::set_java_home(buf);",
    "#endif\n#ifdef __IOS__\n    const char* ios_java_home = ::getenv(\"JAVA_HOME\");\n    Arguments::set_java_home((ios_java_home != nullptr && *ios_java_home) ? ios_java_home : buf);\n#else\n    Arguments::set_java_home(buf);\n#endif",
)
replace_once(
    "src/hotspot/share/memory/memoryReserver.cpp",
    "                                 ExecMem,\n                                 mtCode);",
    "#if defined(__IOS__) && defined(ZERO)\n                                 !ExecMem,\n#else\n                                 ExecMem,\n#endif\n                                 mtCode);",
)
print("Patches applied")
PY

if [[ "$sdk_name" == "iphonesimulator" ]]; then
  ffi_file="libffi-ios-sim.zip"
  ffi_sha="701b522e3eff0263f18d4a9e487f0a7ac30050fb2af20e86b6849daa14f5781f"
  target_conf="iossim-aarch64-zero-release"
  extra_flags=( '--with-extra-cflags=-target arm64-apple-ios-simulator -mios-simulator-version-min=18.5' '--with-extra-cxxflags=-target arm64-apple-ios-simulator -mios-simulator-version-min=18.5' )
else
  ffi_file="libffi-ios.zip"
  ffi_sha="4f39fd1d53fbd69d1bdbd915413077d130daa3f6792d1b3a03a690a9cbd4dea3"
  target_conf="ios-aarch64-zero-release"
  extra_flags=()
fi

curl -fsSL --retry 3 -o "$work/$ffi_file" \
  "https://github.com/openjdk-mobile/ios-tools/releases/download/libffi-build/$ffi_file"
actual_sha="$(shasum -a 256 "$work/$ffi_file" | cut -d' ' -f1)"
[[ "$actual_sha" == "$ffi_sha" ]] || { echo "libffi checksum mismatch: $actual_sha" >&2; exit 3; }
mkdir -p "$work/support"
python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$work/$ffi_file" "$work/support"
if [[ ! -f "$work/support/libffi.a" ]]; then
  found="$(find "$work/support" -name libffi.a | head -n 1)"
  if [[ -z "$found" ]]; then echo "libffi.a not found in $ffi_file" >&2; exit 3; fi
  cp "$found" "$work/support/libffi.a"
fi
# ffi.h lives at include/ffi/ffi.h and includes <ffi_arm64.h>, so the include search path is include/ffi.
if [[ -f "$work/support/include/ffi/ffi.h" ]]; then
  ffi_include_dir="$work/support/include/ffi"
elif [[ -f "$work/support/include/ffi.h" ]]; then
  ffi_include_dir="$work/support/include"
else
  ffi_include_dir="$(dirname "$(find "$work/support" -name ffi.h | head -n 1)")"
fi
echo "libffi include dir: $ffi_include_dir"

sdk_root="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
mac_sdk_root="$(xcrun --sdk macosx --show-sdk-path)"
cd "$work/mobile"
version_options=( --with-version-opt=mouse --with-vendor-name=Mouse )

host_jdk="$work/mobile/build/macos-aarch64-server-release/images/jdk"
if [[ ! -x "$host_jdk/bin/jlink" ]]; then
  bash configure --with-conf-name=macos-aarch64-server-release --disable-warnings-as-errors \
    --with-jvm-variants=server --with-sysroot="$mac_sdk_root" "${version_options[@]}"
  "$make_bin" CONF=macos-aarch64-server-release images
fi

bash configure --with-conf-name="$target_conf" \
  --openjdk-target=aarch64-macos-ios --with-jvm-variants=zero \
  "${version_options[@]}" --disable-warnings-as-errors ${extra_flags[@]+"${extra_flags[@]}"} \
  --with-build-jdk="$host_jdk" \
  --with-sysroot="$sdk_root" --with-libffi-include="$ffi_include_dir" \
  --with-libffi-lib="$work/support" --with-cups-include="$mac_sdk_root/usr/include" || {
    echo "=== Target configure failed; dumping config.log tail ==="
    tail -n 120 "build/$target_conf/config.log" 2>/dev/null || true
    exit 1
  }

"$make_bin" CONF="$target_conf" \
  hotspot-zero-static-libs java.base-static-libs \
  java.management-static-libs jdk.management-static-libs \
  java.base-gendata java.base-copy \
  java.logging-java java.management-java java.naming-java java.security.sasl-java \
  java.sql-java java.transaction.xa-java java.xml-java jdk.management-java jdk.unsupported-java jdk.zipfs-java \
  java.desktop-java java.datatransfer-java java.prefs-java java.scripting-java java.rmi-java \
  java.instrument-java java.security.jgss-java

export DEVICE_ROOT="$work/mobile/build/$target_conf" HOST_JDK="$host_jdk" OUT_DIR="$out_dir"
python3 - <<'PY'
import os, pathlib, shutil, subprocess

device = pathlib.Path(os.environ["DEVICE_ROOT"])
host = pathlib.Path(os.environ["HOST_JDK"])
out = pathlib.Path(os.environ["OUT_DIR"])
work = pathlib.Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "mouse-openjdk"
modules = [
    "java.base", "java.logging", "java.management", "java.naming", "java.security.sasl",
    "java.sql", "java.transaction.xa", "java.xml", "jdk.management", "jdk.unsupported", "jdk.zipfs",
    "java.desktop", "java.datatransfer", "java.prefs", "java.scripting", "java.rmi", "java.instrument",
    "java.security.jgss",
]
jmods = work / "ios-jmods"
jmods.mkdir(parents=True, exist_ok=True)
for module in modules:
    classes = device / "jdk/modules" / module
    args = [str(host / "bin/jmod"), "create", "--target-platform", "ios-aarch64", "--class-path", str(classes)]
    conf = device / "support/modules_conf" / module
    if conf.is_dir():
        args += ["--config", str(conf)]
    libs = device / "support/modules_libs" / module
    if libs.is_dir():
        staging = work / "module-data" / module
        for source in libs.rglob("*"):
            if source.is_file() and source.suffix not in {".so", ".dylib", ".a", ".dll", ".pdb", ".debuginfo"}:
                target = staging / source.relative_to(libs)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, target)
        if staging.is_dir():
            args += ["--libs", str(staging)]
    notices = [device / "support/modules_legal/common", device / "support/modules_legal" / module]
    notice_dirs = [p for p in notices if p.is_dir()]
    if notice_dirs:
        args += ["--legal-notices", os.pathsep.join(str(p) for p in notice_dirs)]
    subprocess.run(args + [str(jmods / (module + ".jmod"))], check=True)

image = out / "runtime"
if image.exists():
    shutil.rmtree(image)
subprocess.run([
    str(host / "bin/jlink"), "--module-path", str(jmods), "--add-modules", ",".join(modules),
    "--strip-debug", "--no-header-files", "--no-man-pages", "--output", str(image),
], check=True)
print("Runtime image size (MB):", sum(f.stat().st_size for f in image.rglob("*") if f.is_file()) // (1024 * 1024))
PY

# Package EVERY static native library produced for the target into one fat archive so symbols
# referenced by java.base classes are not missed. Compatible with macOS default bash 3.2 (no mapfile).
rm -f "$out_dir/libOpenJDK.a"
find "$DEVICE_ROOT" -path "*/static/lib*.a" -type f | LC_ALL=C sort > "$out_dir/static-libraries.txt"
echo "$work/support/libffi.a" >> "$out_dir/static-libraries.txt"
echo "Packaging $(wc -l < "$out_dir/static-libraries.txt") static libraries into libOpenJDK.a"
python3 - "$out_dir/static-libraries.txt" "$out_dir/libOpenJDK.a" <<'PY'
import pathlib, subprocess, sys
paths = [line.strip() for line in pathlib.Path(sys.argv[1]).read_text().splitlines() if line.strip()]
out = sys.argv[2]
subprocess.run(["libtool", "-static", "-o", out, *paths], check=True)
PY
mkdir -p "$out_dir/include"
cp "$DEVICE_ROOT"/jdk/include/*.h "$out_dir/include/"
cp "$DEVICE_ROOT"/jdk/include/ios/*.h "$out_dir/include/"
rm -rf "$out_dir/OpenJDK.xcframework"
xcodebuild -create-xcframework -library "$out_dir/libOpenJDK.a" -headers "$out_dir/include" -output "$out_dir/OpenJDK.xcframework"
echo "Built OpenJDK.xcframework at $out_dir"
