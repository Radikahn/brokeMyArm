// The other side of asks_port.c, for the Mac: waits at a UDP port, says what it gets, and
// sends an answer. Ends when its input does, or with 2 if the port is taken.
#include <arpa/inet.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    struct sockaddr_in here = {.sin_family = AF_INET, .sin_port = htons(argc > 1 ? atoi(argv[1]) : 0)}, from;
    socklen_t size = sizeof from;
    char text[100], answer[120];
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct pollfd both[] = {{.fd = STDIN_FILENO, .events = POLLIN}, {.fd = s, .events = POLLIN}};

    setlinebuf(stdout);
    here.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&here, sizeof here)) return perror("can't wait at this port"), 2;
    printf("waiting at %s\n", argv[1]);
    while (poll(both, 2, -1) > 0 && !both[0].revents) {
        ssize_t length = recvfrom(s, text, sizeof text, 0, (struct sockaddr *)&from, &size);
        if (length < 0) continue;
        printf("got: %.*s\n", (int)length, text);
        int count = snprintf(answer, sizeof answer, "you said %.*s", (int)length, text);
        sendto(s, answer, count, 0, (struct sockaddr *)&from, size);
    }
    puts("my input has ended");
    return 0;
}
