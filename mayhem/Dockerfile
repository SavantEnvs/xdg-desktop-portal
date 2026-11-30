# syntax=docker/dockerfile:1.7
#
# Commit-image Dockerfile (SMALL form, PREFERRED) — builds ON TOP of the org C/C++ base
# image (ghcr.io/savantenvs/base). The base already provides debian + clang/llvm +
# libFuzzer/afl++ + the identities + the build-contract ENV, so this only adds the
# per-commit build (built on top of the prebuilt base, rather than building the toolchain in-image).
#
# Build (from the repo root):
#   DOCKER_BUILDKIT=1 docker build -f mayhem/Dockerfile \
#       --build-arg COMMIT=$(git rev-parse HEAD) \
#       [--build-arg SOURCE_DATE_EPOCH=$(date +%s)] \
#       -t mytag .

# The org base, pinned to a fixed DATE-tagged base (YYYYMMDD; shared by all integrations
# minted against it). Use the current dated tag; pin by digest in production: ...base@sha256:<digest>.
FROM ghcr.io/savantenvs/base:20261023

ARG COMMIT
ARG REPO_URL
# SOURCE_DATE_EPOCH stays an ARG (available to build.sh); do NOT bake it as an ENV — an
# empty value breaks clang ("must be a non-negative decimal integer") both here and for
# any in-image rebuild. build.sh unsets it when empty.
ARG SOURCE_DATE_EPOCH

# Sanitizer override: the base exports SANITIZER_FLAGS (ASan+UBSan, halting) as the default.
# To change it for a build (e.g. ASan-only, or add MSan): --build-arg SANITIZER_FLAGS="...".
# Declare it WITHOUT a default (no '='): an undefaulted ARG lets the base ENV flow through to
# build.sh when not passed, and an explicit --build-arg overrides it. (An empty default — `=` —
# would instead shadow the base ENV and silently wipe the sanitizers.)
ARG SANITIZER_FLAGS
# Coverage (optional, off by default): instrument the TEST build to measure how much of the project
# the suite exercises — --build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping".
# Empty by default (no effect on the normal oracle build); build.sh appends it to the test build only.
ARG COVERAGE_FLAGS=
# Build parallelism (optional). build.sh falls back to nproc when unset: --build-arg MAYHEM_JOBS=8
ARG MAYHEM_JOBS=

# If mayhem/build.sh needs EXTRA apt packages, install them as root before the build
# (re-pin to SOURCE_DATE_EPOCH first for reproducibility — repro-sources-list.sh ships
# in the base):
#   USER root
#   RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
#       apt-get update && apt-get install -yq --no-install-recommends <pkgs> \
#    && rm -rf /var/lib/apt/lists/*
#   USER mayhem

# Anything the upstream build would download, or a library apt lacks or ships at the wrong version, is
# built once from pinned source into a static prefix under /opt/toolchains/deps/<name>-<version>/
# (root-owned, world-readable, no .so); build.sh just points at it, e.g. via PKG_CONFIG_PATH
# (SPEC §6.2 item 19). The source stays in $d/src and the build runs out of tree with -gdwarf-3, so
# backtraces show /opt/toolchains/deps/... paths and the harness binary stays DWARF <= 3. Example:
#   USER root
#   ARG JANSSON_VER=2.14.1
#   ARG JANSSON_SHA256=<sha256 of the tarball>
#   RUN d=/opt/toolchains/deps/jansson-${JANSSON_VER} && mkdir -p "$d/src" /tmp/dep-build \
#    && curl -fsSL -o /tmp/dep.tgz \
#         https://github.com/akheron/jansson/releases/download/v${JANSSON_VER}/jansson-${JANSSON_VER}.tar.gz \
#    && echo "${JANSSON_SHA256}  /tmp/dep.tgz" | sha256sum -c - \
#    && tar -xzf /tmp/dep.tgz --strip-components=1 -C "$d/src" && cd /tmp/dep-build \
#    && "$d/src/configure" --prefix="$d" --disable-shared --enable-static CFLAGS="-O2 -g -gdwarf-3" \
#    && make -j"$(nproc)" install \
#    && cd / && rm -rf /tmp/dep-build /tmp/dep.tgz && chmod -R a+rX "$d"
#   USER mayhem

# Build deps. Upstream's meson build wants glib >= 2.88 + libdex >= 1.2 (+ pipewire, wireplumber,
# fuse3, ...); trixie ships glib 2.84 and libdex 0.10. build.sh therefore compiles the fuzzed
# source lists directly: permission-db / usb-query / validate-icon against apt glib (gdk-pixbuf is
# an apt library linked to it), and shared/ (app-info, entitlements, xdp-utils) against static
# glib 2.88 + libdex 1.2 + json-glib built below from pinned tarballs (SPEC §6.2 item 19).
USER root
RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
    apt-get update && apt-get install -yq --no-install-recommends libglib2.0-dev libgdk-pixbuf-2.0-dev \
      libgdk-pixbuf2.0-bin librsvg2-common pkg-config \
      libgstreamer-plugins-base1.0-dev gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
      meson ninja-build libffi-dev libpcre2-dev zlib1g-dev libsystemd-dev python3-packaging xz-utils \
 && rm -rf /var/lib/apt/lists/*
# gvdb: the meson wrap subproject (subprojects/gvdb.wrap), fetched at the wrap's pinned revision so
# the build is offline (SPEC §6.2 item 19). It is the GVDB file reader the permission-db target
# parses, so build.sh compiles it from this src/ with the fuzz flags.
ARG GVDB_REV=c6f2359cc1d00f16e0a0e2527fa0bc1882b8b5ab
RUN d=/opt/toolchains/deps/gvdb-${GVDB_REV}/src && mkdir -p "$d" \
 && git -C "$d" init -q && git -C "$d" fetch -q --depth 1 https://gitlab.gnome.org/GNOME/gvdb.git "$GVDB_REV" \
 && git -C "$d" checkout -q FETCH_HEAD && test "$(git -C "$d" rev-parse HEAD)" = "$GVDB_REV" \
 && rm -rf "$d/.git" && chmod -R a+rX /opt/toolchains/deps
ARG GLIB_VER=2.88.4
ARG GLIB_SHA256=25fd169f3b2f91fe2391ad297883ce0fcf30c69fc789ffd1c9672d1332b1c5a8
ARG LIBDEX_VER=1.2.0
ARG LIBDEX_SHA256=69f5b244c21f6402831c3ab8af85a01772f72fb118677388436f12f32bfb06d9
ARG JSONGLIB_VER=1.10.6
ARG JSONGLIB_SHA256=77f4bcbf9339528f166b8073458693f0a20b77b7059dbc2db61746a1928b0293
RUN set -e; P=/opt/toolchains/deps; \
    dep() { name=$1 ver=$2 sum=$3 url=$4; shift 4; d=$P/$name-$ver; mkdir -p "$d/src" /tmp/b-$name; \
      curl -fsSL -o /tmp/$name.tar.xz "$url"; echo "$sum  /tmp/$name.tar.xz" | sha256sum -c -; \
      tar -xf /tmp/$name.tar.xz --strip-components=1 -C "$d/src"; \
      PKG_CONFIG_PATH=$P/glib-$GLIB_VER/lib/pkgconfig:$P/libdex-$LIBDEX_VER/lib/pkgconfig CFLAGS="-O1 -g -gdwarf-3" \
        meson setup /tmp/b-$name "$d/src" --prefix="$d" --libdir=lib --default-library=static --buildtype=plain "$@"; \
      ninja -C /tmp/b-$name install; rm -rf /tmp/b-$name /tmp/$name.tar.xz; }; \
    dep glib $GLIB_VER $GLIB_SHA256 https://download.gnome.org/sources/glib/2.88/glib-$GLIB_VER.tar.xz \
      -Dtests=false -Dintrospection=disabled -Dlibmount=disabled -Dselinux=disabled -Dxattr=false -Dnls=disabled \
      -Dman-pages=disabled -Ddocumentation=false -Dsysprof=disabled -Dglib_debug=disabled; \
    dep libdex $LIBDEX_VER $LIBDEX_SHA256 https://download.gnome.org/sources/libdex/1.2/libdex-$LIBDEX_VER.tar.xz \
      -Dtests=false -Dexamples=false -Ddocs=false -Dintrospection=disabled -Dvapi=false -Dsysprof=false -Dliburing=disabled; \
    dep json-glib $JSONGLIB_VER $JSONGLIB_SHA256 https://download.gnome.org/sources/json-glib/1.10/json-glib-$JSONGLIB_VER.tar.xz \
      -Dtests=false -Dintrospection=disabled -Dgtk_doc=disabled -Dman=false -Dnls=disabled; \
    find $P -name '*.so*' -delete; chmod -R a+rX $P
ENV XDP_DEPS_PKG_CONFIG_PATH=/opt/toolchains/deps/glib-2.88.4/lib/pkgconfig:/opt/toolchains/deps/libdex-1.2.0/lib/pkgconfig:/opt/toolchains/deps/json-glib-1.10.6/lib/pkgconfig
ENV GVDB_SRC=/opt/toolchains/deps/gvdb-c6f2359cc1d00f16e0a0e2527fa0bc1882b8b5ab/src
USER mayhem

# Source enters from the build CONTEXT (the CI checkout): the FULL repo (incl. .git
# history) is copied to /mayhem as `mayhem`; build.sh builds in place.
USER mayhem
WORKDIR /mayhem
COPY --chown=2000:2000 . /mayhem

# Anything a Dockerfile step materializes into the tree (downloaded fixtures, generated headers,
# vendored deps) MUST be committed or (re)created by build.sh: rlenv's patch grader runs
# `git clean -ffdX` before every graded build, so a gitignored, untracked file is gone by then and
# every honest patch scores zero (SPEC §6.2 item 16; verify-repo.sh checks it).
#
# OPTIONAL compile-cache pre-fill (SPEC §6.2 item 18). Bases minted with /opt/mayhem/ccache/prefill
# run the build under rlenv's pinned ccache, so the patch grader's first (otherwise cold) rebuild is
# warm — this is what keeps large C/C++ targets inside the build time limit. Older bases fall back to
# the plain build; a missing or stale pre-fill only costs a cold cache. Never enable ccache in
# build.sh or via ENV/PATH, and keep the compiler resolving by name (CC=clang) or nothing is cached.
RUN if [ -x /opt/mayhem/ccache/prefill ]; then /opt/mayhem/ccache/prefill bash mayhem/build.sh; \
    else bash mayhem/build.sh; fi

# Run the project's functional tests at build time IF the repo ships them (mayhem/test.sh is
# optional — omit it only when the repo has no tests meaningful for RL). A failing suite fails the
# image build, so the commit image is guaranteed to build AND pass its own tests.
RUN if [ -f mayhem/test.sh ]; then bash mayhem/test.sh; else echo "no mayhem/test.sh — repo ships no functional tests"; fi

LABEL org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.revision="${COMMIT}" \
      rlenv.tier="commit" \
      rlenv.source_date_epoch="${SOURCE_DATE_EPOCH}" \
      rlenv.user="mayhem"

USER mayhem
WORKDIR /mayhem
