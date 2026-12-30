#!/bin/bash
# Share SDL between the two native cores to avoid duplicate UIKit classes.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/mkxp_runtime"
mkdir -p "$root"
for sdk in iphoneos iphonesimulator; do
    fw="$root/$sdk/SDLHost.framework"
    mkdir -p "$fw"
    target=arm64-apple-ios15.0
    mode=release
    if [ "$sdk" = iphonesimulator ]; then target="$target-simulator"; mode=debug; fi
    angle=$(python3 - "$PWD/renpy_runtime/Frameworks/MetalANGLE.xcframework" "$sdk" <<'PY'
import pathlib,plistlib,sys
p=pathlib.Path(sys.argv[1]); simulator=sys.argv[2]=="iphonesimulator"
for lib in plistlib.loads((p/"Info.plist").read_bytes())["AvailableLibraries"]:
    if lib["SupportedPlatform"]=="ios" and (lib.get("SupportedPlatformVariant")=="simulator")==simulator and "arm64" in lib["SupportedArchitectures"]:
        print(p/lib["LibraryIdentifier"]); break
else: raise SystemExit("MetalANGLE SDK slice missing")
PY
)
    # The SDK's SDL includes Ren'Py's ANGLE compatibility changes.
    xcrun --sdk "$sdk" clang++ -dynamiclib -target "$target" \
        -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -install_name @rpath/SDLHost.framework/SDLHost \
        -Wl,-force_load,"$PWD/renpy_runtime/prebuilt/$mode/libSDL2.a" \
        -F"$angle" -framework MetalANGLE -framework Foundation -framework UIKit \
        -framework CoreGraphics -framework CoreServices -framework CoreVideo \
        -framework CoreAudio -framework AudioToolbox -framework AVFoundation \
        -framework Metal -framework QuartzCore -framework GameController \
        -framework CoreMotion -framework ImageIO -framework IOSurface \
        -weak_framework CoreBluetooth -weak_framework CoreHaptics -weak_framework OpenGLES \
        -liconv -lz -o "$fw/SDLHost"
    python3 - "$fw/Info.plist" "$sdk" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as f:
    plistlib.dump({"CFBundleIdentifier":"com.gb.gamebox.sdlhost","CFBundleExecutable":"SDLHost",
                   "CFBundleName":"SDLHost","CFBundlePackageType":"FMWK","CFBundleVersion":"1",
                   "CFBundleShortVersionString":"1.0","MinimumOSVersion":"15.0",
                   "CFBundleSupportedPlatforms":["iPhoneOS" if sys.argv[2]=="iphoneos" else "iPhoneSimulator"]},f)
PY
done
xcodebuild -create-xcframework -framework "$root/iphoneos/SDLHost.framework" \
  -framework "$root/iphonesimulator/SDLHost.framework" -output "$root/SDLHost.xcframework"
