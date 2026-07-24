#!/bin/bash
# ==========================================================================
# build-snowleopard.sh — Cross-compile gst-plugins-bad 1.4.5 GL library +
# plugin for Mac OS X 10.6.8 (Snow Leopard) on x86_64.
#
# Produces:
#   libgstgl-1.0.0.dylib  — the GL integration library (with all patches)
#   libgstopengl.so       — the GStreamer GL plugin (glimagesink, etc.)
#
# Both binaries target LC_VERSION_MIN_MACOSX = 10.6, built against the
# 10.6 SDK. No 10.7+ symbols referenced. No runtime shim required.
#
# Source-level patches from the snowleopard-1.4.5 branch:
#   #if-guarded setWantsBestResolutionOpenGLSurface: (no runtime shim)
#   dispatch_sync inline-when-main (no deadlock in standalone callers)
#   activate nil-context sanity check (no phantom success)
#   share-result + renderer-ID diagnostic logging
#
# Plugin-specific build notes:
#   - HAVE_GRAPHENE=0 in config.h disables the gltransformation element
#     (3D transform that WebKit's video path never touches). Graphene
#     would otherwise be a hard cross-build dependency.
#   - GST_PLUGIN_LDFLAGS removes -no-undefined and adds
#     -Wl,-undefined,dynamic_lookup so GStreamer plugins resolve gst_*
#     symbols against the host process at load time, not link time.
#     Without this, libtool produces an empty 4KB stub.
#   - K&R declaration fixes (like gstglfilterglass.c) are a clang-version
#     artifact, not a 10.6 issue. Modern clang rejects implicit-int K&R
#     declarations that 1.4-era GCC accepted. More may surface in other
#     files if the full plugin set is built later — mechanical fix each time.
#
# Usage:
#   ./build-snowleopard.sh [--install-dest <path>]
#
# Prerequisites:
#   - 10.6 SDK at $LEOPARD_SDK (default: the project's SDK)
#   - GStreamer 1.4.5 devel pkg extracted at $GST_DEVEL (default: /tmp/gst-devel-extract)
#   - Homebrew autotools (autoconf, automake) + pkg-config
#   - Apple clang (/usr/bin/clang)
#   - MacPorts orc-0.4 + graphene-1.0 on the build host (for headers)
#
# The script is idempotent: re-running after source changes recompiles
# and relinks cleanly.
# ==========================================================================

set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────────
PROJECT_ROOT="/Users/macbookpro/leopard-webkit-build"
LEOPARD_SDK="${LEOPARD_SDK:-$PROJECT_ROOT/sdk/MacOSX-SDKs/MacOSX10.6.sdk}"
GST_DEVEL="${GST_DEVEL:-/tmp/gst-devel-extract}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ORC + graphene include paths from MacPorts on the build host.
# ORC headers are needed by gst-libs/gst/video's generated code.
# Graphene headers are needed even with HAVE_GRAPHENE=0 because the
# configure check sets GRAPHENE_CFLAGS unconditionally.
EXTRA_CPPFLAGS="-I/opt/local/include -I/opt/local/include/orc-0.4"

# Plugin link flags: remove -no-undefined (prevents libtool from passing
# -undefined dynamic_lookup), add it explicitly. Without this, the linker
# rejects all undefined gst_* symbols and produces an empty stub.
PLUGIN_LDFLAGS="-module -avoid-version -export-symbols-regex '^_*gst_plugin_.*' -Wl,-undefined,dynamic_lookup"

INSTALL_DEST=""
if [[ "${1:-}" == "--install-dest" ]]; then
    INSTALL_DEST="$2"
    shift 2
fi

# ── Derived paths ─────────────────────────────────────────────────────────
SDK_GL_LIBS="$LEOPARD_SDK/System/Library/Frameworks/OpenGL.framework/Versions/A/Libraries"
SDK_GL_HEADERS="$LEOPARD_SDK/System/Library/Frameworks/OpenGL.framework/Headers"
GL_INCLUDE_STUB="$GST_DEVEL/../gst145-gl-include"

CLANG_FLAGS="-arch x86_64 -mmacosx-version-min=10.6 -isysroot $LEOPARD_SDK"
AR_FLAGS="AR=/usr/bin/ar RANLIB=/usr/bin/ranlib"

echo "========================================================="
echo "  gst-plugins-bad 1.4.5 → Snow Leopard (10.6) x86_64"
echo "========================================================="
echo "  SDK:          $LEOPARD_SDK"
echo "  GStreamer dev: $GST_DEVEL"
echo "  Source tree:   $SCRIPT_DIR"
echo ""

# ── Step 1: Rewrite .pc + .la prefixes ────────────────────────────────────
OLD_PREFIX="/Library/Frameworks/GStreamer.framework/Versions/1.0"

echo "[1/9] Rewriting .pc prefixes..."
for pc in "$GST_DEVEL"/lib/pkgconfig/*.pc; do
    sed -i '' "s|${OLD_PREFIX}|${GST_DEVEL}|g" "$pc"
done
echo "      rewrote $(ls "$GST_DEVEL"/lib/pkgconfig/*.pc | wc -l | tr -d ' ') .pc files"

echo "[2/9] Rewriting .la prefixes..."
for la in "$GST_DEVEL"/lib/*.la; do
    sed -i '' "s|${OLD_PREFIX}|${GST_DEVEL}|g" "$la"
done
echo "      rewrote $(ls "$GST_DEVEL"/lib/*.la | wc -l | tr -d ' ') .la files"

# ── Step 2: GL/ header symlinks ───────────────────────────────────────────
echo "[3/9] Creating GL/ header symlinks..."
mkdir -p "$GL_INCLUDE_STUB/GL"
for hdr in gl.h glu.h glext.h; do
    [[ -f "$SDK_GL_HEADERS/$hdr" ]] && ln -sf "$SDK_GL_HEADERS/$hdr" "$GL_INCLUDE_STUB/GL/$hdr"
done
echo "      symlinks at $GL_INCLUDE_STUB/GL/"

# ── Step 3: Generate configure ────────────────────────────────────────────
echo "[4/9] Configure..."
if [[ ! -f "$SCRIPT_DIR/configure" ]]; then
    (cd "$SCRIPT_DIR" && NOCONFIGURE=1 ./autogen.sh)
fi

# ── Step 4: Run configure ─────────────────────────────────────────────────
export PKG_CONFIG_PATH="$GST_DEVEL/lib/pkgconfig"

CFLAGS_VAL="-I$GL_INCLUDE_STUB -I$GST_DEVEL/include -I$GST_DEVEL/include/glib-2.0 -I$GST_DEVEL/lib/glib-2.0/include -I$GST_DEVEL/include/gstreamer-1.0 $CLANG_FLAGS"
LDFLAGS_VAL="-L$SDK_GL_LIBS -L$GST_DEVEL/lib"

(cd "$SCRIPT_DIR" && \
    CC="clang $CLANG_FLAGS" \
    CXX="clang++ $CLANG_FLAGS" \
    OBJC="clang $CLANG_FLAGS" \
    OBJCFLAGS="$CLANG_FLAGS" \
    LDFLAGS="$LDFLAGS_VAL" \
    CFLAGS="$CFLAGS_VAL" \
    ./configure \
        --host=x86_64-apple-darwin10 \
        --prefix="${INSTALL_DEST:-/tmp/gst145-install}" \
        --disable-gtk-doc \
        --disable-introspection \
        --disable-examples \
        --enable-opengl \
        --disable-glx \
        --disable-egl \
        --disable-wayland \
        --disable-x11 \
        --x-includes=no \
        --x-libraries=no \
)

# ── Step 5: Disable graphene in config.h ──────────────────────────────────
# Graphene is a hard cross-build dependency we don't have for x86_64.
# The gltransformation element (the only graphene user) is guarded by
# #if HAVE_GRAPHENE in both the registration and the source file.
echo "[5/9] Disabling graphene (HAVE_GRAPHENE=0)..."
sed -i '' 's/HAVE_GRAPHENE 1/HAVE_GRAPHENE 0/' "$SCRIPT_DIR/config.h"

# ── Step 6: Build GL library ──────────────────────────────────────────────
echo "[6/9] Building libgstgl..."
(cd "$SCRIPT_DIR" && make -C gst-libs/gst/gl $AR_FLAGS)

# Fix install name
DYLIB="$SCRIPT_DIR/gst-libs/gst/gl/.libs/libgstgl-1.0.0.dylib"
FRAMEWORK_LIB="/Library/Frameworks/GStreamer.framework/Versions/1.0/lib/libgstgl-1.0.0.dylib"
install_name_tool -id "$FRAMEWORK_LIB" "$DYLIB"
echo "      libgstgl: $(file "$DYLIB" | cut -d: -f2)"

# ── Step 7: Build gst-libs dependencies for the plugin ────────────────────
# The plugin links against libgstbadbase + libgstbadvideo from gst-libs.
# These need the ORC include path for generated code in gst/video/.
echo "[7/9] Building gst-libs (base + video)..."
(cd "$SCRIPT_DIR" && make -C gst-libs CPPFLAGS="$EXTRA_CPPFLAGS" $AR_FLAGS)

# ── Step 8: Build GL plugin ───────────────────────────────────────────────
# GST_PLUGIN_LDFLAGS: remove -no-undefined (default in the Makefile prevents
# libtool from applying -undefined dynamic_lookup), add it explicitly.
# This is the flag that makes the bundle non-empty.
echo "[8/9] Building libgstopengl plugin..."
(cd "$SCRIPT_DIR" && make -C ext/gl \
    GST_PLUGIN_LDFLAGS="$PLUGIN_LDFLAGS" \
    CPPFLAGS="$EXTRA_CPPFLAGS" \
    $AR_FLAGS)

PLUGIN="$SCRIPT_DIR/ext/gl/.libs/libgstopengl.so"

if [[ ! -f "$PLUGIN" ]]; then
    echo "ERROR: $PLUGIN not found — plugin build failed"
    exit 1
fi

# Verify the plugin has real content (not an empty stub)
PLUGIN_SIZE=$(stat -f%z "$PLUGIN")
if [[ "$PLUGIN_SIZE" -lt 10000 ]]; then
    echo "ERROR: plugin is only ${PLUGIN_SIZE} bytes — likely an empty stub"
    echo "       check GST_PLUGIN_LDFLAGS includes -Wl,-undefined,dynamic_lookup"
    exit 1
fi
echo "      libgstopengl: $(file "$PLUGIN" | cut -d: -f2) (${PLUGIN_SIZE} bytes)"

# ── Step 9: Summary + deploy instructions ─────────────────────────────────
echo ""
echo "[9/9] Build complete — both artifacts ready"
echo ""
otool -l "$DYLIB" | grep -A3 "LC_VERSION_MIN_MACOSX" | head -4
echo ""
otool -l "$PLUGIN" | grep -A3 "LC_VERSION_MIN_MACOSX" | head -4
echo ""

if [[ -n "$INSTALL_DEST" ]]; then
    echo "Copying to $INSTALL_DEST..."
    mkdir -p "$INSTALL_DEST"
    cp "$DYLIB" "$INSTALL_DEST/"
    cp "$PLUGIN" "$INSTALL_DEST/"
    echo "  $INSTALL_DEST/libgstgl-1.0.0.dylib"
    echo "  $INSTALL_DEST/libgstopengl.so"
fi

echo ""
echo "Deploy to mini:"
echo "  # Library:"
echo "  scp $DYLIB macmini:/tmp/libgstgl.dylib.new"
echo "  ssh macmini 'sudo cp /tmp/libgstgl.dylib.new \\"
echo "    /Library/Frameworks/GStreamer.framework/Versions/1.0/lib/libgstgl-1.0.0.dylib'"
echo "  # Plugin:"
echo "  scp $PLUGIN macmini:/tmp/libgstopengl.so.new"
echo "  ssh macmini 'sudo cp /tmp/libgstopengl.so.new \\"
echo "    /Library/Frameworks/GStreamer.framework/Versions/1.0/lib/gstreamer-1.0/libgstopengl.so'"
