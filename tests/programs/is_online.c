// Asks in every way we know whether there is a network, and prints the answers in one line.
//
//   is_online.exe
//
// list       the network list manager: connected, and to the internet. Qt and the EA app ask it
// wininet    InternetGetConnectedState
// alive      IsNetworkAlive
// awareness  how many networks are connected, or "unknown". Chromium asks like this
// adapters   whether one has a hardware address and one has an IP address: these must never change,
//            because some programs recognise a PC by them
#define COBJMACROS
#define INITGUID
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netlistmgr.h>
#include <sensapi.h>
#include <wininet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *awareness(void)
{
    static char answer[16];
    union { WSAQUERYSETW set; char bytes[4096]; } result;
    WSAQUERYSETW query = { .dwSize = sizeof query, .dwNameSpace = NS_NLA };
    HANDLE lookup;
    int count = 0;
    if (WSALookupServiceBeginW(&query, LUP_RETURN_ALL, &lookup)) return "unknown";
    for (;;) {
        DWORD size = sizeof result;
        memset(&result, 0, sizeof result);
        result.set.dwSize = sizeof result.set;
        if (WSALookupServiceNextW(lookup, LUP_RETURN_NAME, &size, &result.set)) break;
        count++;
    }
    int error = WSAGetLastError();
    WSALookupServiceEnd(lookup);
    if (error != WSA_E_NO_MORE && error != WSAENOMORE) return "unknown";
    snprintf(answer, sizeof answer, "%d", count);
    return answer;
}

int main(void)
{
    INetworkListManager *manager;
    VARIANT_BOOL connected = 9, internet = 9;
    NLM_CONNECTIVITY connectivity = 0;
    int hardware = 0, address = 0;
    ULONG size = 0;
    DWORD flags = 0;
    WSADATA data;

    WSAStartup(MAKEWORD(2, 2), &data);
    CoInitialize(NULL);
    if (SUCCEEDED(CoCreateInstance(&CLSID_NetworkListManager, NULL, CLSCTX_ALL, &IID_INetworkListManager, (void **)&manager))) {
        INetworkListManager_IsConnected(manager, &connected);
        INetworkListManager_IsConnectedToInternet(manager, &internet);
        INetworkListManager_GetConnectivity(manager, &connectivity);
        INetworkListManager_Release(manager);
        // They all have to agree.
        if (!connected != !connectivity) connected = 9;
    }

    GetAdaptersAddresses(AF_UNSPEC, 0, NULL, NULL, &size);
    size += 4096;
    IP_ADAPTER_ADDRESSES *all = malloc(size);
    if (all && !GetAdaptersAddresses(AF_UNSPEC, 0, NULL, all, &size))
        for (IP_ADAPTER_ADDRESSES *a = all; a; a = a->Next) {
            if (a->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
            hardware |= a->PhysicalAddressLength > 0;
            address |= a->FirstUnicastAddress != NULL;
        }

    printf("list=%d,%d wininet=%d alive=%d awareness=%s adapters=%d,%d\n", connected == 9 ? 9 : !!connected, internet == 9 ? 9 : !!internet,
           !!InternetGetConnectedState(&flags, 0), !!IsNetworkAlive(&flags), awareness(), hardware, address);
    return 0;
}
