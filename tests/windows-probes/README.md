Windows diagnostics for GameBox 0.6.0

entry.exe and d3d11.exe are original startup probes compiled from entry.c
and d3d11.c with LLVM-MinGW 20261215 UCRT x86_64. The entry probe imports
only KERNEL32 and uses a direct PE entry point. The D3D11 probe creates a
window, alternates blue and green for 12 seconds, and logs successful
Present calls, mouse-down events and the terminal HRESULT. It clears and
flushes D3D11 state, releases the graphics and window objects, logs cleanup,
then requests self-termination with its actual exit code.

Build commands:
x86_64-w64-mingw32-clang -O2 -fno-stack-protector -nostdlib -Wl,--entry,entry -Wl,--subsystem,console entry.c -lkernel32 -o payload/entry/entry.exe
x86_64-w64-mingw32-clang -O2 -static d3d11.c -ld3d11 -ldxgi -ldxguid -luser32 -o payload/d3d11/d3d11.exe

Unity probe: the unmodified 15 Puzzle 1.0.1 Windows x64 release, Unity
6000.3.5f2 Mono. This is a small open-source example with observable
mouse-click interaction. Its original license and attribution are included.
Source: https://github.com/airlanggasusanto/15-puzzle-unity/tree/3a55b6671db3585ccf86d8753f1de3ff02c72568
Release: https://github.com/airlanggasusanto/15-puzzle-unity/releases/tag/v1.0.1
SHA256: 8c06a73d9fcdb7ef445b7a6143b8e77124f402c3b6c4cceeea0d00371ab3a85a

On phone select the stethoscope button in GameBox and reopen after choosing
each test. Guest markers and exit status are recorded in Documents.
For Unity, click Play if necessary, tap a tile adjacent to the empty slot,
and use the GameBox confirmation buttons only after seeing the scene
and the tile move. Host presentation counts and human observations are
recorded separately.
