#!/usr/bin/env bash
# mayhem/build.sh — xdg-desktop-portal fuzz targets + the upstream permission-db unit test.
#
# Upstream's meson build needs glib >= 2.88, libdex >= 1.2, pipewire, wireplumber, fuse3, ... which
# the base image's Debian trixie does not ship (glib 2.84, libdex 0.10). The targets here only need
# glib/gio, so this compiles the same source lists meson uses for them
# (document-portal/meson.build `db_sources` + gvdb, shared/xdp-usb-query.c,
# desktop-portal/validate-icon.c, desktop-portal/validate-sound.c) directly, with a
# hand-written mayhem/config.h in place of meson's generated one. Outputs go to mayhem/out/
# (gitignored by mayhem/.gitignore), so the build is idempotent and survives `git clean -ffdX`.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
: "${GVDB_SRC:=/opt/toolchains/deps/gvdb-c6f2359cc1d00f16e0a0e2527fa0bc1882b8b5ab/src}"
: "${STANDALONE_FUZZ_MAIN:=/opt/mayhem/StandaloneFuzzTargetMain.c}"

cd "$SRC"
OUT="$SRC/mayhem/out"
mkdir -p "$OUT/obj-fuzz" "$OUT/obj-test"

GLIB_CFLAGS="$(pkg-config --cflags glib-2.0 gio-2.0 gdk-pixbuf-2.0 gstreamer-pbutils-1.0)"
GLIB_LIBS="$(pkg-config --libs glib-2.0 gio-2.0 gdk-pixbuf-2.0 gstreamer-pbutils-1.0)"
INCS="-I$SRC/mayhem -I$SRC -I$SRC/document-portal -I$SRC/shared -I$GVDB_SRC"

# Project sources the targets fuzz (gvdb is the wrap subproject the permission DB is read with).
LIBSRCS=(
  "$SRC/document-portal/permission-db.c"
  "$SRC/shared/xdp-usb-query.c"
  "$GVDB_SRC/gvdb/gvdb-reader.c"
  "$GVDB_SRC/gvdb/gvdb-builder.c"
)

compile_set() {  # <objdir> <cflags...>: compile LIBSRCS into objdir
  local dir="$1"; shift
  for s in "${LIBSRCS[@]}"; do
    $CC "$@" $INCS $GLIB_CFLAGS -c "$s" -o "$dir/$(basename "${s%.c}").o"
  done
}

# 1) Sanitized + instrumented project objects (fuzz build).
FUZZ_CFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link -O1"
compile_set "$OUT/obj-fuzz" $FUZZ_CFLAGS
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.c" -o "$OUT/obj-fuzz/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/obj-fuzz/standalone_main.o"

O="$OUT/obj-fuzz"
declare -A DEPS=(
  [fuzz_permission_db]="$O/permission-db.o $O/gvdb-reader.o $O/gvdb-builder.o"
  [fuzz_usb_query]="$O/xdp-usb-query.o"
)

# 2) Each harness twice: libFuzzer binary + run-once standalone reproducer.
for h in "${!DEPS[@]}"; do
  $CC $FUZZ_CFLAGS $INCS $GLIB_CFLAGS -c "$SRC/mayhem/harnesses/$h.c" -o "$O/$h.o"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$O/$h.o" ${DEPS[$h]} "$O/lsan_off.o" \
      $GLIB_LIBS -lm -o "$OUT/$h"
  $CC $SANITIZER_FLAGS $DEBUG_FLAGS "$O/standalone_main.o" "$O/$h.o" ${DEPS[$h]} "$O/lsan_off.o" \
      $GLIB_LIBS -lm -o "$OUT/$h-standalone"
done

# 2b) The two validator helpers are one-shot CLIs (a fresh process per icon/sound, which exits when
#     done), so they are file-input targets: the real xdg-desktop-portal-validate-{icon,sound}
#     executables, built as meson builds them (-D_GNU_SOURCE=1; no -DHELPER, i.e. without the bwrap
#     re-exec, as -Dsandboxed-{image,sound}-validation=disabled builds them), with AFL++ coverage
#     instrumentation + the sanitizers. Mayhemfiles: `afl: true`, `--path @@`.
: "${AFL_CC:=afl-clang-fast}"
VCFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -O1 -D_GNU_SOURCE=1 -I$SRC/mayhem -I$SRC"
AFL_QUIET=1 $AFL_CC $VCFLAGS $(pkg-config --cflags gdk-pixbuf-2.0 gio-unix-2.0) \
    "$SRC/desktop-portal/validate-icon.c" "$SRC/mayhem/lsan_off.c" \
    $(pkg-config --libs gdk-pixbuf-2.0 gio-unix-2.0) -o "$OUT/xdg-desktop-portal-validate-icon"
AFL_QUIET=1 $AFL_CC $VCFLAGS $(pkg-config --cflags gstreamer-pbutils-1.0) \
    "$SRC/desktop-portal/validate-sound.c" "$SRC/mayhem/lsan_off.c" \
    $(pkg-config --libs gstreamer-pbutils-1.0) -o "$OUT/xdg-desktop-portal-validate-sound"
# Pre-build the GStreamer plugin registry (by validating the seed once), so each fuzzing exec reads
# it read-only instead of rescanning every plugin (the Mayhemfile sets GST_REGISTRY_UPDATE=no).
GST_REGISTRY="$OUT/gst-registry.bin" "$OUT/xdg-desktop-portal-validate-sound" \
    --path "$SRC/mayhem/fuzz_validate_sound/testsuite/tone.wav" >/dev/null
test -s "$OUT/gst-registry.bin"

# 3) Upstream's own unit test (tests/test-permission-db.c + db_sources), NORMAL flags.
T="$OUT/obj-test"
(
  LIBSRCS=("$SRC/document-portal/permission-db.c" "$GVDB_SRC/gvdb/gvdb-reader.c" "$GVDB_SRC/gvdb/gvdb-builder.c")
  compile_set "$T" -O2 $COVERAGE_FLAGS
  $CC -O2 $COVERAGE_FLAGS $INCS $GLIB_CFLAGS -c "$SRC/tests/test-permission-db.c" -o "$T/test-permission-db.o"
  $CC $COVERAGE_FLAGS "$T/test-permission-db.o" "$T/permission-db.o" "$T/gvdb-reader.o" "$T/gvdb-builder.o" \
      $GLIB_LIBS -o "$OUT/test-permission-db"
)
# 4) shared/ (app-info, entitlements, xdp-utils = meson's xdp_utils_sources + sd-escape.c) needs
#    glib >= 2.88 and libdex >= 1.2: link it against the static glib/libdex/json-glib the Dockerfile
#    built under /opt/toolchains/deps (and only those — never mixed with apt glib in one binary).
: "${XDP_DEPS_PKG_CONFIG_PATH:=/opt/toolchains/deps/glib-2.88.4/lib/pkgconfig:/opt/toolchains/deps/libdex-1.2.0/lib/pkgconfig:/opt/toolchains/deps/json-glib-1.10.6/lib/pkgconfig}"
NPC() { PKG_CONFIG_PATH="$XDP_DEPS_PKG_CONFIG_PATH" pkg-config --static "$@"; }
NEW_CFLAGS="$(NPC --cflags glib-2.0 gio-2.0 gio-unix-2.0 libdex-1 json-glib-1.0 libsystemd)"
NEW_LIBS="$(NPC --libs json-glib-1.0 libdex-1 gio-unix-2.0 gio-2.0 libsystemd) -lm -pthread"
GEN="$OUT/gen"; mkdir -p "$GEN" "$OUT/obj-shared-fuzz" "$OUT/obj-shared-test"
MKENUMS="$(PKG_CONFIG_PATH="$XDP_DEPS_PKG_CONFIG_PATH" pkg-config --variable=glib_mkenums glib-2.0)"
for ext in h c; do
  "$MKENUMS" --template "$SRC/mayhem/gen/xdp-enum-types.$ext.template" "$SRC/shared/xdp-app-info-private.h" \
    > "$GEN/xdp-enum-types.$ext.tmp" && mv "$GEN/xdp-enum-types.$ext.tmp" "$GEN/xdp-enum-types.$ext"
done
SHARED_SRCS=(xdp-app-info.c xdp-app-info-flatpak.c xdp-app-info-host.c xdp-app-info-registry.c
             xdp-app-info-snap.c xdp-app-info-linyaps.c xdp-entitlements.c xdp-sealed-fd.c
             xdp-usb-query.c xdp-utils.c sd-escape.c)
SINCS="-I$SRC/mayhem -I$GEN -I$SRC/shared -I$SRC"
compile_shared() {  # <objdir> <cflags...>
  local dir="$1"; shift
  for s in "${SHARED_SRCS[@]}"; do
    $CC "$@" $SINCS $NEW_CFLAGS -c "$SRC/shared/$s" -o "$dir/${s%.c}.o"
  done
  $CC "$@" $SINCS $NEW_CFLAGS -c "$GEN/xdp-enum-types.c" -o "$dir/xdp-enum-types.o"
}
SF="$OUT/obj-shared-fuzz"
compile_shared "$SF" $FUZZ_CFLAGS
$CC $FUZZ_CFLAGS $SINCS $NEW_CFLAGS -c "$SRC/mayhem/harnesses/fuzz_app_info.c" -o "$SF/fuzz_app_info.o"
SOBJS=("$SF"/xdp-*.o "$SF"/sd-escape.o)
$CC $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$SF/fuzz_app_info.o" "${SOBJS[@]}" "$O/lsan_off.o" \
    $NEW_LIBS -o "$OUT/fuzz_app_info"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS "$O/standalone_main.o" "$SF/fuzz_app_info.o" "${SOBJS[@]}" "$O/lsan_off.o" \
    $NEW_LIBS -o "$OUT/fuzz_app_info-standalone"

# 5) Upstream's tests/test-xdp-utils.c (cgroup / unit-name / doc-path tests) + xdp_utils_sources, NORMAL flags.
ST="$OUT/obj-shared-test"
compile_shared "$ST" -O2 $COVERAGE_FLAGS
$CC -O2 $COVERAGE_FLAGS $SINCS $NEW_CFLAGS -c "$SRC/tests/test-xdp-utils.c" -o "$ST/test-xdp-utils.o"
$CC $COVERAGE_FLAGS "$ST/test-xdp-utils.o" "$ST"/xdp-*.o "$ST/sd-escape.o" $NEW_LIBS -o "$OUT/test-xdp-utils"

echo "built: $(ls "$OUT" | tr '\n' ' ')"
