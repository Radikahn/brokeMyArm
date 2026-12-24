// Sends something to a UDP port on this computer, and exits with 0 if it gets an answer.
#include <winsock2.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons(argc > 1 ? atoi(argv[1]) : 0)};
    DWORD limit = 5000;
    char answer[100];
    int length = SOCKET_ERROR;
    WSADATA data;

    WSAStartup(MAKEWORD(2, 2), &data);
    to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    SOCKET s = socket(AF_INET, SOCK_DGRAM, 0);
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (char *)&limit, sizeof limit);
    if (!connect(s, (struct sockaddr *)&to, sizeof to) && send(s, "hello", 5, 0) == 5) length = recv(s, answer, sizeof answer, 0);
    if (length == SOCKET_ERROR) return printf("error %d\n", WSAGetLastError()), 1;
    printf("answer: %.*s\n", length, answer);
    return 0;
}
