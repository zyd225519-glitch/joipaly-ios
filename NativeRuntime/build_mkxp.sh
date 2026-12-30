#!/bin/bash
# Build RGSS with private engine/dependency symbols and the shared SDL host.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/mkxp_runtime"
mkdir -p "$root/cache" "$root/engine" "$root/angle"
download() {
    local url="$1" file="$2" digest="$3"
    if ! echo "$digest  $file" | shasum -a 256 -c >/dev/null 2>&1; then
        curl -fL --retry 4 -o "$file" "$url"
    fi
    echo "$digest  $file" | shasum -a 256 -c
}
download "https://github.com/mateo-m/mkxp-z-apple-mobile/releases/download/v42/mkxp-z-ios.tar.gz" \
    "$root/cache/engine.tar.gz" d00ba27bf0500402dc557676a6c203923b7bb138b76ff4555e2b305dfe7b17a8
download "https://github.com/mateo-m/empo-deps/releases/download/angle-2026-11-19/angle-apple-prebuilt.tar.gz" \
    "$root/cache/angle.tar.gz" 89077b8af161d026da2400f91459d16aac4789db5b69bf5b515104dc4c765460
tar -xzf "$root/cache/engine.tar.gz" -C "$root/engine"
tar -xzf "$root/cache/angle.tar.gz" -C "$root/angle"
grep -Fx 'rgss_mask=7' "$root/engine/MANIFEST"
grep -Fx 'commit=2e5aef4a7e6b5f6cf139b52071322e5ee64edae3' "$root/engine/MANIFEST"
# Limit the exported names to the host API and SDL's native app entry.
cat > "$root/exports.txt" <<'SYMBOLS'
_SDL_main
_mkxp_run_app
_mkxp_setGamePath
_mkxp_setSetting
_mkxp_setConfigOverlayJSON
_mkxp_setUserDataDirectory
_mkxp_setLauncherIdentity
_mkxp_setDebugLogPath
_mkxp_injectKeyEvent
_mkxp_pushTextInput
_mkxp_requestTerminate
_mkxp_setErrorMessageCallback
_mkxp_setInfoMessageCallback
_mkxp_signalErrorDismissed
_mkxp_signalInfoDismissed
SYMBOLS
for sdk in iphoneos iphonesimulator; do
    fw="$root/$sdk/MkxpCore.framework"
    mkdir -p "$fw"
    target="arm64-apple-ios17.0"
    if [ "$sdk" = iphonesimulator ]; then target="$target-simulator"; fi
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    xcrun --sdk "$sdk" clang -target "$target" -isysroot "$sysroot" \
        -c "$PWD/NativeRuntime/MkxpSDLBridge.c" -o "$root/$sdk/mkxp-sdl-bridge.o"
    (
        cd "$root/engine/$sdk"
        # LINK is a fixed, checksum-verified release file from the upstream engine.
        flags=$(tr '\n' ' ' < ../LINK | sed 's/ -lSDL2 / /g')
        # shellcheck disable=SC2086
        xcrun --sdk "$sdk" clang++ -dynamiclib -target "$target" -isysroot "$sysroot" \
          -install_name @rpath/MkxpCore.framework/MkxpCore \
          -Wl,-exported_symbols_list,"$root/exports.txt" \
          -F"$root/$sdk" -framework SDLHost -rpath @loader_path/.. \
          -L"$root/angle/$sdk/lib" "$root/$sdk/mkxp-sdl-bridge.o" $flags \
          -o "$fw/MkxpCore"
    )
    cp -R "$root/engine/assets" "$fw/Assets.bundle"
    cp -R "$root/engine/$sdk/ruby-stdlib" "$fw/Ruby"
    cp "$root/engine/licenses.json" "$root/engine/MANIFEST" "$fw/"
    python3 - "$fw/Info.plist" "$sdk" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as f:
    plistlib.dump({"CFBundleIdentifier":"com.gb.gamebox.mkxpcore","CFBundleExecutable":"MkxpCore",
                   "CFBundleName":"MkxpCore","CFBundlePackageType":"FMWK","CFBundleVersion":"42",
                   "CFBundleShortVersionString":"42","MinimumOSVersion":"17.0",
                   "CFBundleSupportedPlatforms":["iPhoneOS" if sys.argv[2]=="iphoneos" else "iPhoneSimulator"]},f)
PY
done
xcodebuild -create-xcframework -framework "$root/iphoneos/MkxpCore.framework" \
    -framework "$root/iphonesimulator/MkxpCore.framework" -output "$root/MkxpCore.xcframework"
