/* Connects to itself without waiting, as Steam does, and looks up its own port in the
 * system's list of connections. Exits 0 if the list has the right one. */
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <stdio.h>
#include <stdlib.h>

int main(void)
{
    SOCKET listener, client, server;
    struct sockaddr_in to = {.sin_family = AF_INET}, own;
    int len = sizeof to, own_len = sizeof own, listed = -1;
    u_long on = 1;
    fd_set set;
    struct timeval limit = {5, 0};
    MIB_TCPTABLE_OWNER_PID *table;
    DWORD size = 1 << 20, i;
    WSADATA data;

    WSAStartup(MAKEWORD(2, 2), &data);
    to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    listener = socket(AF_INET, SOCK_STREAM, 0);
    if (bind(listener, (struct sockaddr *)&to, len) || listen(listener, 5) || getsockname(listener, (struct sockaddr *)&to, &len))
        return printf("no listener: %d\n", WSAGetLastError()), 2;

    client = socket(AF_INET, SOCK_STREAM, 0);
    ioctlsocket(client, FIONBIO, &on);
    connect(client, (struct sockaddr *)&to, len);
    FD_ZERO(&set);
    FD_SET(client, &set);
    if (select(0, NULL, &set, NULL, &limit) != 1) return printf("not connected after 5 seconds\n"), 2;
    server = accept(listener, NULL, NULL);
    getsockname(client, (struct sockaddr *)&own, &own_len);

    table = malloc(size);
    if (GetExtendedTcpTable(table, &size, FALSE, AF_INET, TCP_TABLE_OWNER_PID_ALL, 0)) return printf("no list\n"), 2;
    for (i = 0; i < table->dwNumEntries; i++)
        if (table->table[i].dwOwningPid == GetCurrentProcessId() && (u_short)table->table[i].dwRemotePort == to.sin_port)
            listed = ntohs((u_short)table->table[i].dwLocalPort);

    printf("getsockname says %d, the list says %d\n", ntohs(own.sin_port), listed);
    closesocket(server);
    return !listed || listed != ntohs(own.sin_port);
}
