/* Does an engine check certificates the way launchers rely on?
 *
 *   probe_https.exe [--trust CA.der] URL...
 *
 * Prints one line per URL: "ok 200", or "refused" with the error's number.
 */
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <wincrypt.h>
#include <winhttp.h>
#include <stdio.h>
#include <string.h>

static void check(const char *address)
{
    WCHAR url[512], host[256], path[256];
    DWORD status = 0, size = sizeof status, error = 0;
    MultiByteToWideChar(CP_UTF8, 0, address, -1, url, 512);
    URL_COMPONENTS parts = {.dwStructSize = sizeof parts, .lpszHostName = host, .dwHostNameLength = 256, .lpszUrlPath = path, .dwUrlPathLength = 256};
    WinHttpCrackUrl(url, 0, 0, &parts);
    HINTERNET session = WinHttpOpen(L"probe", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0);
    HINTERNET connection = WinHttpConnect(session, host, parts.nPort, 0);
    HINTERNET request = WinHttpOpenRequest(connection, L"GET", path, NULL, NULL, NULL, WINHTTP_FLAG_SECURE);
    if (!WinHttpSendRequest(request, NULL, 0, NULL, 0, 0, 0) || !WinHttpReceiveResponse(request, NULL)) error = GetLastError();
    else WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, NULL, &status, &size, NULL);
    if (error) printf("refused %lu %s\n", error, address);
    else printf("ok %lu %s\n", status, address);
    WinHttpCloseHandle(request);
    WinHttpCloseHandle(connection);
    WinHttpCloseHandle(session);
}

static int trust(const char *path)
{
    static BYTE data[65536];
    DWORD size = 0;
    HANDLE file = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    ReadFile(file, data, sizeof data, &size, NULL);
    CloseHandle(file);
    HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_SYSTEM_W, 0, 0, CERT_SYSTEM_STORE_LOCAL_MACHINE, L"Root");
    BOOL added = CertAddEncodedCertificateToStore(store, X509_ASN_ENCODING, data, size, CERT_STORE_ADD_REPLACE_EXISTING, NULL);
    CertCloseStore(store, 0);
    return added;
}

int main(int argc, char **argv)
{
    int i = 1;
    if (argc > 2 && !strcmp(argv[1], "--trust")) {
        if (!trust(argv[2])) { printf("can't add the certificate: %lu\n", GetLastError()); return 1; }
        i = 3;
    }
    for (; i < argc; i++) check(argv[i]);
    return 0;
}
