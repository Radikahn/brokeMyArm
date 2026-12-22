// Loaded into Wine's server. Does what macOS does with some network filters: right
// after a connection starts, it says that the local port is 0, and later the real one.
#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>

static char fresh[65536];

static int late_connect(int fd, const struct sockaddr *to, socklen_t len) {
    int ret = connect(fd, to, len), error = errno;
    if (ret < 0 && error == EINPROGRESS && fd < (int)sizeof fresh) fresh[fd] = 1;
    errno = error;
    return ret;
}

static int late_getsockname(int fd, struct sockaddr *own, socklen_t *len) {
    int ret = getsockname(fd, own, len);
    if (!ret && fd < (int)sizeof fresh && fresh[fd] && own->sa_family == AF_INET) {
        ((struct sockaddr_in *)own)->sin_port = 0;
        fresh[fd] = 0;
    }
    return ret;
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } interpose[] = {
    {late_connect, connect}, {late_getsockname, getsockname}};
