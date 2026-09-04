// Compiled during the image build to prove the staged EWDK toolchain works:
// MSVC headers (<cstdio>, <string>), the Windows SDK (windows.h) and the
// UCRT/um import libraries (kernel32.lib) must all resolve.
#include <windows.h>

#include <cstdio>
#include <string>

int main() {
    char name[MAX_COMPUTERNAME_LENGTH + 1] = {};
    DWORD len = sizeof(name);
    GetComputerNameA(name, &len);
    const std::string host(name, len);
    std::printf("EWDK smoke test OK: MSVC %d, host %s\n", _MSC_FULL_VER, host.c_str());
    return 0;
}
