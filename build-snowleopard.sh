#!/bin/bash
# ==========================================================================
# build-snowleopard.sh — Cross-compile gst-plugins-bad 1.4.5 GL library
# for Mac OS X 10.6.8 (Snow Leopard) on x86_64.
#
# Produces libgstgl-1.0.0.dylib with:
#   - LC_VERSION_MIN_MACOSX = 10.6 (deployment target)
#   - Built against the 10.6 SDK (no 10.7+ symbols referenced)
#   - Source-level patches from the snowleopard-1.4.5 branch:
#       #if-guarded setWantsBestResolutionOpenGLSurface: (no runtime shim)
#       dispatch_sync inline-when-main (no deadlock in standalone callers)
#       activate nil-context sanity check (no phantom success)
#       share-result + renderer-ID diagnostic logging
#
# Usage:
#   ./build-snowleopard.sh [--install-dest <path>]
#
# Prerequisites:
#   - 10.6 SDK at $LEOPARD_SDK (default: the project's SDK)
#   - GStreamer 1.4.5 devel pkg extracted at $GST_DEVEL (default: /tmp/gst-devel-extract)
#   - Homebrew autotools (autoconf, automake) + pkg-config
#   - Apple clang (/usr/bin/clang)
#
# The script is idempotent: re-running after changes to the Cocoa source
# will recompile and relink cleanly.
# ==========================================================================

set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────────
PROJECT_ROOT="/Users/macbookpro/leopard-webkit-build"
LEOPARD_SDK="${LEOPARD_SDK:-$PROJECT_ROOT/sdk/MacOSX-SDKs/MacOSX10.6.sdk}"
GST_DEVEL="${GST_DEVEL:-/tmp/gst-devel-extract}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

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

echo "========================================================="
echo "  gst-plugins-bad 1.4.5 → Snow Leopard (10.6) x86_64"
echo "========================================================="
echo "  SDK:          $LEOPARD_SDK"
echo "  GStreamer dev: $GST_DEVEL"
echo "  Source tree:   $SCRIPT_DIR"
echo ""

# ── Step 1: Prepare GStreamer devel extract ───────────────────────────────
# The .pc and .la files from the universal pkg reference
# /Library/Frameworks/GStreamer.framework/Versions/1.0 which doesn't
# exist on the build host. Rewrite prefixes to point at the local extract.

OLD_PREFIX="/Library/Frameworks/GStreamer.framework/Versions/1.0"

echo "[1/6] Rewriting .pc prefixes..."
for pc in "$GST_DEVEL"/lib/pkgconfig/*.pc; do
    sed -i '' "s|${OLD_PREFIX}|${GST_DEVEL}|g" "$pc"
done
echo "      rewrote $(ls "$GST_DEVEL"/lib/pkgconfig/*.pc | wc -l | tr -d ' ') .pc files"

echo "[2/6] Rewriting .la prefixes..."
for la in "$GST_DEVEL"/lib/*.la; do
    sed -i '' "s|${OLD_PREFIX}|${GST_DEVEL}|g" "$la"
done
echo "      rewrote $(ls "$GST_DEVEL"/lib/*.la | wc -l | tr -d ' ') .la files"

# ── Step 2: Create GL/ header symlinks ────────────────────────────────────
# autotools checks for GL/gl.h (Linux/X11 path). On macOS the headers
# are at OpenGL/gl.h inside the framework. Create a GL/ directory with
# symlinks so the X11-style include path resolves.

echo "[3/6] Creating GL/ header symlinks..."
mkdir -p "$GL_INCLUDE_STUB/GL"
for hdr in gl.h glu.h glext.h; do
    if [[ -f "$SDK_GL_HEADERS/$hdr" ]]; then
        ln -sf "$SDK_GL_HEADERS/$hdr" "$GL_INCLUDE_STUB/GL/$hdr"
    fi
done
echo "      symlinks at $GL_INCLUDE_STUB/GL/"

# ── Step 3: Generate configure if needed ──────────────────────────────────
echo "[4/6] Configure..."
if [[ ! -f "$SCRIPT_DIR/configure" ]]; then
    echo "      running autogen.sh..."
    (cd "$SCRIPT_DIR" && NOCONFIGURE=1 ./autogen.sh)
fi

# ── Step 4: Run configure with cross-compile flags ────────────────────────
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

# ── Step 5: Build the GL library ──────────────────────────────────────────
# Use Apple's ar/ranlib explicitly. Homebrew's binutils ar creates
# archives with different member alignment that macOS's linker rejects
# with "64-bit mach-o member not 8-byte aligned".

echo "[5/6] Building libgstgl..."
(cd "$SCRIPT_DIR" && make -C gst-libs/gst/gl AR=/usr/bin/ar RANLIB=/usr/bin/ranlib)

# ── Step 6: Fix install name + verify ─────────────────────────────────────
DYLIB="$SCRIPT_DIR/gst-libs/gst/gl/.libs/libgstgl-1.0.0.dylib"

if [[ ! -f "$DYLIB" ]]; then
    echo "ERROR: $DYLIB not found — build failed"
    exit 1
fi

echo "[6/6] Fixing install name..."
# The install name defaults to the --prefix path. Set it to the framework
# path so the dylib drops into /Library/Frameworks/GStreamer.framework on
# the target machine without install_name_tool surgery.
FRAMEWORK_LIB="/Library/Frameworks/GStreamer.framework/Versions/1.0/lib/libgstgl-1.0.0.dylib"
install_name_tool -id "$FRAMEWORK_LIB" "$DYLIB"

echo ""
echo "=== Build complete ==="
echo "  Output:   $DYLIB"
echo "  Install name: $FRAMEWORK_LIB"
echo ""
otool -l "$DYLIB" | grep -A3 "LC_VERSION_MIN_MACOSX"
echo ""
file "$DYLIB"
echo ""

if [[ -n "$INSTALL_DEST" ]]; then
    echo "Copying to $INSTALL_DEST..."
    mkdir -p "$INSTALL_DEST"
    cp "$DYLIB" "$INSTALL_DEST/"
    echo "  Installed: $INSTALL_DEST/libgstgl-1.0.0.dylib"
fi

echo ""
echo "To deploy to the mini:"
echo "  scp $DYLIB macmini:/tmp/libgstgl-1.0.0.dylib.patched"
echo "  ssh macmini 'sudo cp /tmp/libgstgl-1.0.0.dylib.patched \\"
echo "    /Library/Frameworks/GStreamer.framework/Versions/1.0/lib/libgstgl-1.0.0.dylib'"
