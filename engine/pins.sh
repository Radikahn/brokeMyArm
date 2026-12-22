# Versions and checksums of everything the engine build downloads.
# Wine and DXMT are not here: their source is in third_party/.

WINE_VERSION=12.0-rc3
DXMT_VERSION=0.81

# Compilers
MINGW_VERSION=20261215
MINGW_URL=https://github.com/mstorsjo/llvm-mingw/releases/download/$MINGW_VERSION/llvm-mingw-$MINGW_VERSION-ucrt-macos-universal.tar.xz
MINGW_SHA=b4351e7d29b9b0a706802a29e9006b0c617e06608d8d781d521d463c783bf46c

# DXMT needs exactly LLVM 15, as x86_64 static libraries.
LLVM_VERSION=15.0.7
LLVM_URL=https://github.com/llvm/llvm-project/releases/download/llvmorg-$LLVM_VERSION/llvm-$LLVM_VERSION.src.tar.xz
LLVM_SHA=4ad8b2cc8003c86d0078d15d987d84e3a739f24aae9033865c027abae93ee7a4
LLVM_CMAKE_URL=https://github.com/llvm/llvm-project/releases/download/llvmorg-$LLVM_VERSION/cmake-$LLVM_VERSION.src.tar.xz
LLVM_CMAKE_SHA=8986f29b634fdaa9862eedda78513969fe9788301c9f2d938f4c10a3e7a3e7ea

# Libraries Wine uses, built from source
GMP_VERSION=6.3.0
GMP_URL=https://ftp.gnu.org/gnu/gmp/gmp-$GMP_VERSION.tar.xz
GMP_SHA=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898

NETTLE_VERSION=3.10.2
NETTLE_URL=https://ftp.gnu.org/gnu/nettle/nettle-$NETTLE_VERSION.tar.gz
NETTLE_SHA=fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5

TASN1_VERSION=4.21.0
TASN1_URL=https://ftp.gnu.org/gnu/libtasn1/libtasn1-$TASN1_VERSION.tar.gz
TASN1_SHA=1d8a444a223cc5464240777346e125de51d8e6abf0b8bac742ac84609167dc87

GNUTLS_VERSION=3.8.14
GNUTLS_URL=https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-$GNUTLS_VERSION.tar.xz
GNUTLS_SHA=7e2d258071f5db9620aa7ff34259331d004f7beafa3eb18560cfaf60acfbf02a

FREETYPE_VERSION=2.15.0
FREETYPE_URL=https://downloads.sourceforge.net/project/freetype/freetype2/$FREETYPE_VERSION/freetype-$FREETYPE_VERSION.tar.xz
FREETYPE_SHA=93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5

SDL_VERSION=2.32.10
SDL_URL=https://github.com/libsdl-org/SDL/releases/download/release-$SDL_VERSION/SDL2-$SDL_VERSION.tar.gz
SDL_SHA=5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165

# Libraries Wine uses, as official binaries from their own projects
MOLTENVK_VERSION=1.4.2
MOLTENVK_URL=https://github.com/KhronosGroup/MoltenVK/releases/download/v$MOLTENVK_VERSION/MoltenVK-macos.tar
MOLTENVK_SHA=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e

GSTREAMER_VERSION=1.28.10
GSTREAMER_URL=https://gstreamer.freedesktop.org/data/pkg/osx/$GSTREAMER_VERSION/gstreamer-1.0-$GSTREAMER_VERSION-universal.pkg
GSTREAMER_SHA=aefcfc170d13fdefc88823bfd0705da5e6cf7d9e99fd4c6f97145777aa3a67b9
GSTREAMER_DEVEL_URL=https://gstreamer.freedesktop.org/data/pkg/osx/$GSTREAMER_VERSION/gstreamer-1.0-devel-$GSTREAMER_VERSION-universal.pkg
GSTREAMER_DEVEL_SHA=1ba986f922cf2c939b4cf43492f683cb787c4aa8ef52b43b6239c6f6dc5c6a40

INOTIFY_VERSION=20240724
INOTIFY_URL=https://github.com/libinotify-kqueue/libinotify-kqueue/releases/download/$INOTIFY_VERSION/libinotify-$INOTIFY_VERSION.tar.gz
INOTIFY_SHA=5cc3fb7af407b17b7daa871cc98bb882716c4b5c296fadfb66bfe86c37cc599c

# .NET and HTML support for Windows programs. The versions must match
# MONO_VERSION and GECKO_VERSION in third_party/wine/dlls/appwiz.cpl/addons.c.
MONO_VERSION=11.3.0
MONO_URL=https://dl.winehq.org/wine/wine-mono/$MONO_VERSION/wine-mono-$MONO_VERSION-x86.tar.xz
MONO_SHA=54a1b0111c3fe4b785eae688af94d27e64995707ad648b6fee8000381b80d298

GECKO_VERSION=2.47.4
GECKO_X86_URL=https://dl.winehq.org/wine/wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86.tar.xz
GECKO_X86_SHA=2cfc8d5c948602e21eff8a78613e1826f2d033df9672cace87fed56e8310afb6
GECKO_X64_URL=https://dl.winehq.org/wine/wine-gecko/$GECKO_VERSION/wine-gecko-$GECKO_VERSION-x86_64.tar.xz
GECKO_X64_SHA=fd88fc7e537d058d7a8abf0c1ebc90c574892a466de86706a26d254710a82814

# Apple's Metal compiler, which DXMT needs for its built-in shaders. xcodebuild
# downloads it, so it is pinned by build number and the hash of its disk image.
METAL_BUILD=27C47
METAL_SHA=013a6802befb40365dc2469928bf2c35d9dab90321f3393035368d01d466d2db
