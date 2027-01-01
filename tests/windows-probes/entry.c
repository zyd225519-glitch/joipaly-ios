#include <windows.h>

void WINAPI entry(void) {
    const char message[] = "ENTRY_OK\r\nEXPECTED_EXIT=37\r\n";
    DWORD written = 0;
    HANDLE file = CreateFileW(L"GameBoxProbe.log", GENERIC_WRITE, FILE_SHARE_READ, NULL,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE) ExitProcess(91);
    BOOL ok = WriteFile(file, message, sizeof(message)-1, &written, NULL);
    FlushFileBuffers(file);
    CloseHandle(file);
    ExitProcess(ok && written == sizeof(message)-1 ? 37 : 92);
}
