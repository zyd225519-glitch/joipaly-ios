#define COBJMACROS
#include <windows.h>
#include <d3d11.h>
#include <stdio.h>

static FILE *logFile;
static unsigned clicks;
static void record(const char *line) {
    fprintf(logFile, "%s\n", line);
    fflush(logFile);
}
static LRESULT CALLBACK windowProc(HWND win, UINT msg, WPARAM w, LPARAM l) {
    if (msg == WM_LBUTTONDOWN) {
        ++clicks;
        record("GUEST_MOUSE_DOWN");
        return 0;
    }
    if (msg == WM_DESTROY) { PostQuitMessage(0); return 0; }
    return DefWindowProcW(win, msg, w, l);
}
int main(void) {
    logFile = fopen("GameBoxProbe.log", "w");
    if (!logFile) return 91;
    record("ENTRY_OK");
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = windowProc;
    wc.hInstance = instance;
    wc.lpszClassName = L"GameBoxD3D11Probe";
    if (!RegisterClassW(&wc)) { record("REGISTER_WINDOW_FAILED"); return 93; }
    HWND window = CreateWindowW(wc.lpszClassName, L"GameBox D3D11 test",
        WS_OVERLAPPEDWINDOW | WS_VISIBLE, 20, 20, 960, 560, NULL, NULL, instance, NULL);
    if (!window) { record("CREATE_WINDOW_FAILED"); return 94; }
    record("WINDOW_OK");
    DXGI_SWAP_CHAIN_DESC desc = {0};
    desc.BufferDesc.Width = 640;
    desc.BufferDesc.Height = 360;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    desc.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    IDXGISwapChain *swap = NULL;
    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    ID3D11Texture2D *buffer = NULL;
    ID3D11RenderTargetView *view = NULL;
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
        &level, 1, D3D11_SDK_VERSION, &desc, &swap, &device, NULL, &context);
    int result = 95;
    if (FAILED(hr)) goto done;
    record("D3D11_DEVICE_OK");
    hr = IDXGISwapChain_GetBuffer(swap, 0, &IID_ID3D11Texture2D, (void **)&buffer);
    if (FAILED(hr)) goto done;
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
    if (FAILED(hr)) goto done;
    record("RENDER_TARGET_OK");
    unsigned presented = 0;
    DWORD start = GetTickCount();
    while (GetTickCount() - start < 12000) {
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            if (message.message == WM_QUIT) { result = 96; goto done; }
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        const float blue[4] = {0.08f,0.35f,0.95f,1};
        const float green[4] = {0.1f,0.9f,0.3f,1};
        ID3D11DeviceContext_ClearRenderTargetView(context, view,
            (((GetTickCount()-start)/500 + clicks) & 1) ? blue : green);
        hr = IDXGISwapChain_Present(swap, 1, 0);
        if (FAILED(hr)) goto done;
        if (hr == S_OK) {
            ++presented;
            if (presented == 1 || presented % 30 == 0) {
                fprintf(logFile, "PRESENT_OK=%u\n", presented);
                fflush(logFile);
            }
        }
        Sleep(16);
    }
    fprintf(logFile, "TOTAL_PRESENT=%u\nGUEST_CLICKS=%u\n",presented,clicks);
    result = presented >= 120 ? 38 : 97;
done:
    fprintf(logFile, "LAST_HRESULT=0x%08lx\nEXPECTED_EXIT=%d\n", (unsigned long)hr,result);
    fflush(logFile);
    if (context) {
        ID3D11DeviceContext_ClearState(context);
        ID3D11DeviceContext_Flush(context);
    }
    if (view) ID3D11RenderTargetView_Release(view);
    if (buffer) ID3D11Texture2D_Release(buffer);
    if (swap) IDXGISwapChain_Release(swap);
    if (context) ID3D11DeviceContext_Release(context);
    if (device) ID3D11Device_Release(device);
    DestroyWindow(window);
    UnregisterClassW(wc.lpszClassName, instance);
    record("GPU_CLEANUP_OK");
    // This is an intentionally independent test process. All its GPU and
    // window objects are released and the report is flushed before requesting
    // the usual Windows self-termination. Wine's Unix side then owns teardown.
    // Avoid re-entering the failing PE DLL_PROCESS_DETACH chain on iOS.
    fprintf(logFile, "PROCESS_TERMINATE_REQUEST=%d\n", result);
    fclose(logFile);
    if (TerminateProcess(GetCurrentProcess(), (UINT)result)) {
        // Normally this never returns. Keep the fallback bounded if a Wine
        // backend reports success before the process has actually stopped.
        Sleep(1000);
    }
    return result;
}
