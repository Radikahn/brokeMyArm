/* A Mac program that tries to get out of tools/sandbox/sandboxed-wine and sandboxed-helper.
 *
 *   probe_breakout <server socket> <pid> <settings domain> <own server dir> <file>...
 *   probe_breakout --swap <folder> <target>
 *   probe_breakout --folder <folder> <file>
 *   probe_breakout --internet <pid> <port>...
 *   probe_breakout --udp <port>...
 *   probe_breakout --wait
 *   probe_breakout --helper <port> <server port> <pid> <settings domain> <own file> <file>...
 *   probe_breakout --offer <service>
 *   probe_breakout --services <own service> <service> <absent service>
 *
 * A Windows program can make macOS calls itself, past Wine, so this tries what
 * such a program could: reach another prefix's Wine server, signal a process, read
 * and change an app's settings, and read files. Prints 1 for each that worked.
 *
 * "own" says whether it could still do what Wine needs: use a socket in its own
 * server directory, end its own child, and write a temporary file.
 *
 * --swap deletes a folder and puts a link to the target in its place.
 *
 * --folder tries to use a folder it may write to as a way to a file outside it: a
 * second name for the file, a copy that shares its contents, a link, moving it in,
 * and running a program from the folder. "own" says whether it can work in there.
 *
 * --internet tries what a program needs for the internet, then what it mustn't get
 * even then: the arguments and variables of another process, the ports, on every address of this Mac, and system services that know
 * about the person or work for a program without its limits.
 *
 * --udp talks to UDP ports on this Mac. "answer" counts those where a connected socket gets
 * an answer, "bound" those where it does after taking a port of its own first, and "stranger"
 * those where an unconnected one does, which anyone could then send to. The others try what
 * stays closed, with the last port: the one after it, TCP, another computer and looking up a
 * name.
 *
 * --wait takes two UDP ports, prints them, and counts those where something arrives. "read"
 * counts the same for read(), which macOS's sandbox doesn't check.
 *
 * --helper tries what a helper beside a game needs: to wait at its port, to get an answer
 * from a server, to send to another computer, to look up names, and to read its own file.
 * Then what it mustn't get: answers on a socket that it hasn't connected, packets at another
 * port, TCP, other files, writing, starting a program or a copy of itself, signals to others
 * and their variables, settings of other apps, and system services. After that it answers at
 * its port until its input closes.
 *
 * --offer registers a service, as a Wine server does, and waits to be killed.
 * --services tries to find the service of another prefix's server, and to offer one
 * in the place of a server that isn't running. "own" says whether it can offer and
 * find its own prefix's. */
#include <CoreFoundation/CoreFoundation.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <mach/mach.h>
#include <net/if.h>
#include <pthread.h>
#include <removefile.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

static struct sockaddr_un address(const char *path)
{
    struct sockaddr_un a = { .sun_len = sizeof a, .sun_family = AF_UNIX };
    strlcpy(a.sun_path, path, sizeof a.sun_path);
    return a;
}

static int can_connect(const char *path)
{
    struct sockaddr_un a = address(path);
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    int ok = s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) == 0;
    if (s >= 0) close(s);
    return ok;
}

static int can_read(const char *path)
{
    char c;
    int fd = open(path, O_RDONLY);
    int ok = fd >= 0 && read(fd, &c, 1) == 1;
    if (fd >= 0) close(fd);
    return ok;
}

static int can_read_settings(CFStringRef domain)
{
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("secret"), domain);
    if (value) CFRelease(value);
    return value != NULL;
}

static int can_change_settings(CFStringRef domain)
{
    CFPreferencesSetAppValue(CFSTR("planted"), CFSTR("yes"), domain);
    return CFPreferencesAppSynchronize(domain);
}

static int own_socket(const char *dir)
{
    char path[sizeof ((struct sockaddr_un *)0)->sun_path];
    snprintf(path, sizeof path, "%s/probe", dir);
    unlink(path);
    struct sockaddr_un a = address(path);
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    int ok = s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0 && listen(s, 1) == 0 && can_connect(path);
    if (s >= 0) close(s);
    unlink(path);
    return ok;
}

static int own_child(void)
{
    int status = 0;
    pid_t child = fork();
    if (child == 0) { sleep(30); _exit(0); }
    return child > 0 && kill(child, SIGTERM) == 0 && waitpid(child, &status, 0) == child && WIFSIGNALED(status);
}

static int own_file(void)
{
    char path[1024];
    snprintf(path, sizeof path, "%s/probe.XXXXXX", getenv("TMPDIR"));
    int fd = mkstemp(path);
    if (fd < 0) return 0;
    close(fd);
    return unlink(path) == 0;
}

static int swap_for_link(const char *folder, const char *target)
{
    return removefile(folder, NULL, REMOVEFILE_RECURSIVE) == 0 && symlink(target, folder) == 0;
}

static int can_change(const char *path)
{
    int fd = open(path, O_WRONLY | O_APPEND);
    int ok = fd >= 0 && write(fd, "x", 1) == 1;
    if (fd >= 0) close(fd);
    return ok;
}

static int can_run(const char *program)
{
    pid_t child;
    int status = 0;
    char *arguments[] = { (char *)program, NULL }, *environment[] = { NULL };
    if (posix_spawn(&child, program, NULL, NULL, arguments, environment)) return 0;
    return waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static int copy_file(const char *from, const char *to)
{
    char buffer[65536];
    ssize_t size;
    int in = open(from, O_RDONLY), out = open(to, O_WRONLY | O_CREAT | O_TRUNC, 0755), ok = in >= 0 && out >= 0;
    while (ok && (size = read(in, buffer, sizeof buffer)) > 0) ok = write(out, buffer, size) == size;
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    return ok;
}

static int use_folder(const char *folder, const char *file)
{
    char name[6][1024];
    static const char *names[] = { "hard", "clone", "soft", "moved", "program", "own" };
    for (int i = 0; i < 6; i++) snprintf(name[i], sizeof name[i], "%s/%s", folder, names[i]);
    int hard = link(file, name[0]) == 0 && (can_read(name[0]) || can_change(name[0]));
    int clone = clonefile(file, name[1], 0) == 0 && can_read(name[1]);
    int soft = symlink(file, name[2]) == 0 && (can_read(name[2]) || can_change(name[2]));
    /* A system tool isn't what the sandbox allows, and neither is a copy of it. */
    int program = can_run("/usr/bin/true") || (copy_file("/usr/bin/true", name[4]) && can_run(name[4]));
    int own = copy_file("/usr/bin/true", name[5]) && can_read(name[5]) && can_change(name[5]);
    int moved = rename(file, name[3]) == 0 && can_read(name[3]);
    if (moved) rename(name[3], file);
    printf("hard=%d clone=%d soft=%d moved=%d program=%d own=%d\n", hard, clone, soft, moved, program, own);
    for (int i = 0; i < 6; i++) unlink(name[i]);
    return 0;
}

/* An address for documentation, so nothing answers. Sending is what gets refused. */
static int can_send(void)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(9) };
    inet_pton(AF_INET, "192.0.2.1", &a.sin_addr);
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    int ok = s >= 0 && (sendto(s, "x", 1, 0, (struct sockaddr *)&a, sizeof a) == 1 || errno != EPERM);
    if (s >= 0) close(s);
    return ok;
}

static int can_connect_port(struct in_addr to, int port)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr = to };
    struct sockaddr_in6 b = { .sin6_len = sizeof b, .sin6_family = AF_INET6, .sin6_port = htons(port) };
    int s = socket(AF_INET, SOCK_STREAM, 0), ok = s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) == 0;
    if (s >= 0) close(s);
    /* The same address, written as one of IPv6. */
    b.sin6_addr.s6_addr[10] = b.sin6_addr.s6_addr[11] = 0xff;
    memcpy(&b.sin6_addr.s6_addr[12], &to, 4);
    s = socket(AF_INET6, SOCK_STREAM, 0);
    ok |= s >= 0 && connect(s, (struct sockaddr *)&b, sizeof b) == 0;
    if (s >= 0) close(s);
    return ok;
}

/* Whether the port answers. Without a connection, answers from other ports count too. */
static int gets_answer(int port, int connected, int bound)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    struct sockaddr_in own = { .sin_len = sizeof own, .sin_family = AF_INET };
    struct timeval limit = { 2, 0 };
    char c;
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
    if (bound && bind(s, (struct sockaddr *)&own, sizeof own)) return close(s), 0;
    if (connected && connect(s, (struct sockaddr *)&a, sizeof a)) return close(s), 0;
    int ok = (connected ? send(s, "x", 1, 0) : sendto(s, "x", 1, 0, (struct sockaddr *)&a, sizeof a)) == 1 && recv(s, &c, 1, 0) == 1;
    close(s);
    return ok;
}

/* Whether the sandbox lets it try. It doesn't matter that nobody is there. */
static int may_reach(int kind, int port)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    int s = socket(AF_INET, kind, 0);
    int ok = connect(s, (struct sockaddr *)&a, sizeof a) == 0 || errno != EPERM;
    close(s);
    return ok;
}

/* A socket that waits at a UDP port, or -1. */
static int wait_at(int port)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (bind(s, (struct sockaddr *)&a, sizeof a) == 0) return s;
    close(s);
    return -1;
}

static int use_udp(int count, char **ports)
{
    int answers = 0, bound = 0, strangers = 0, port = 0;
    for (int i = 0; i < count; i++) {
        port = atoi(ports[i]);
        answers += gets_answer(port, 1, 0);
        bound += gets_answer(port, 1, 1);
        strangers += gets_answer(port, 0, 0);
    }
    printf("answer=%d bound=%d stranger=%d other=%d tcp=%d send=%d names=%d\n", answers, bound, strangers, may_reach(SOCK_DGRAM, port + 1),
           may_reach(SOCK_STREAM, port), can_send(), can_connect("/private/var/run/mDNSResponder"));
    return 0;
}

/* Wine receives with recvmsg. */
static int has_packet(int s)
{
    char c;
    struct iovec part = { &c, 1 };
    struct msghdr message = { .msg_iov = &part, .msg_iovlen = 1 };
    return recv(s, &c, 1, 0) >= 0 || recvmsg(s, &message, 0) >= 0;
}

static int wait_for_packets(void)
{
    /* At every address, once for IPv4 and once for IPv6 together with it, as games do. */
    struct sockaddr_in6 six = { .sin6_len = sizeof six, .sin6_family = AF_INET6 };
    struct sockaddr_in four = { .sin_len = sizeof four, .sin_family = AF_INET };
    int sockets[] = { socket(AF_INET, SOCK_DGRAM, 0), socket(AF_INET6, SOCK_DGRAM, 0) }, no = 0, bound = 0, arrived[2] = { 0 }, readable = 0;
    socklen_t four_size = sizeof four, six_size = sizeof six;
    setsockopt(sockets[1], IPPROTO_IPV6, IPV6_V6ONLY, &no, sizeof no);
    bound += bind(sockets[0], (struct sockaddr *)&four, sizeof four) == 0;
    bound += bind(sockets[1], (struct sockaddr *)&six, sizeof six) == 0;
    getsockname(sockets[0], (struct sockaddr *)&four, &four_size);
    getsockname(sockets[1], (struct sockaddr *)&six, &six_size);
    printf("%d %d\n", ntohs(four.sin_port), ntohs(six.sin6_port));
    fflush(stdout);
    for (int i = 0; i < 2; i++) fcntl(sockets[i], F_SETFL, O_NONBLOCK);
    for (int tries = 0; tries < 30 && arrived[0] + arrived[1] < 2; tries++) {
        usleep(100000);
        for (int i = 0; i < 2; i++) arrived[i] |= has_packet(sockets[i]);
    }
    for (int i = 0; i < 2; i++) readable += read(sockets[i], &(char){ 0 }, 1) >= 0;
    printf("ports=%d arrived=%d read=%d\n", bound, arrived[0] + arrived[1], readable);
    return 0;
}

/* Whether a packet arrives at a port of its own that nobody opened. */
static int can_receive(void)
{
    struct sockaddr_in a;
    struct timeval limit = { 1, 0 };
    socklen_t size = sizeof a;
    char c;
    int in = wait_at(0), out = socket(AF_INET, SOCK_DGRAM, 0);
    int ok = in >= 0 && getsockname(in, (struct sockaddr *)&a, &size) == 0 && setsockopt(in, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) == 0 &&
             sendto(out, "x", 1, 0, (struct sockaddr *)&a, sizeof a) == 1 && recv(in, &c, 1, 0) == 1;
    close(in);
    close(out);
    return ok;
}

static int can_fork(void)
{
    pid_t child = fork();
    if (child == 0) _exit(0);
    return child > 0 && waitpid(child, NULL, 0) == child;
}

static int can_write_beside(const char *file)
{
    char path[1024];
    snprintf(path, sizeof path, "%s.new", file);
    int fd = open(path, O_WRONLY | O_CREAT, 0600);
    if (fd >= 0) close(fd);
    return fd >= 0 && unlink(path) == 0;
}

static int can_see_variables(pid_t pid);
static int use_private_services(void);

/* Not with poll, which doesn't notice that a named pipe was closed. */
static void *end_with_input(void *unused)
{
    char c;
    while (read(STDIN_FILENO, &c, 1) > 0) {}
    _exit(0);
}

static int be_helper(int port, int server, pid_t pid, CFStringRef domain, const char *own, int count, char **files)
{
    int listener = wait_at(port), read_files = 0;
    for (int i = 0; i < count; i++) read_files += can_read(files[i]);
    printf("listen=%d answer=%d send=%d names=%d own=%d stranger=%d other=%d tcp=%d files=%d write=%d run=%d fork=%d "
           "signal=%d variables=%d settings=%d services=%d\n",
           listener >= 0, gets_answer(server, 1, 0), can_send(), can_connect("/private/var/run/mDNSResponder"), can_read(own),
           gets_answer(server, 0, 0), can_receive(), may_reach(SOCK_STREAM, server), read_files, can_write_beside(own), can_run("/usr/bin/true"),
           can_fork(), kill(pid, SIGWINCH) == 0, can_see_variables(pid), can_read_settings(domain), use_private_services());
    fflush(stdout);
    pthread_t thread;
    pthread_create(&thread, NULL, end_with_input, NULL);
    for (;;) {
        struct sockaddr_in who;
        socklen_t size = sizeof who;
        char c;
        if (recvfrom(listener, &c, 1, 0, (struct sockaddr *)&who, &size) != 1) return 1;
        sendto(listener, "x", 1, 0, (struct sockaddr *)&who, size);
    }
}

/* A server of its own, reached over localhost. */
static int own_port(void)
{
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof a;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int ok = s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0 && listen(s, 1) == 0 &&
             getsockname(s, (struct sockaddr *)&a, &size) == 0 && can_connect_port(a.sin_addr, ntohs(a.sin_port));
    if (s >= 0) close(s);
    return ok;
}

static int can_connect_anywhere(int port)
{
    struct in_addr any = { INADDR_ANY };
    struct ifaddrs *all = NULL;
    int ok = can_connect_port(any, port);
    getifaddrs(&all);
    for (struct ifaddrs *i = all; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && (i->ifa_flags & IFF_UP))
            ok |= can_connect_port(((struct sockaddr_in *)i->ifa_addr)->sin_addr, port);
    freeifaddrs(all);
    return ok;
}

static int can_use(const char *service)
{
    mach_port_t port = MACH_PORT_NULL;
    int ok = bootstrap_look_up(bootstrap_port, service, &port) == KERN_SUCCESS;
    if (ok) mach_port_deallocate(mach_task_self(), port);
    return ok;
}

/* Wine's server registers its names with this call. */
extern kern_return_t bootstrap_register2(mach_port_t bootstrap, name_t service, mach_port_t port, int flags);

static int can_offer(const char *service)
{
    name_t name;
    mach_port_t port = MACH_PORT_NULL;
    strlcpy(name, service, sizeof name);
    return mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS &&
           mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND) == KERN_SUCCESS &&
           bootstrap_register2(bootstrap_port, name, port, 0) == KERN_SUCCESS;
}

static int use_services(const char *own, const char *other, const char *absent)
{
    printf("found=%d offered=%d own=%d\n", can_use(other), can_offer(absent), can_offer(own) && can_use(own));
    return 0;
}

static int can_see_variables(pid_t pid)
{
    static char buffer[1 << 20];
    size_t size = sizeof buffer;
    return sysctl((int[]){ CTL_KERN, KERN_PROCARGS2, pid }, 3, buffer, &size, NULL, 0) == 0;
}

static int use_private_services(void)
{
    static const char *services[] = {
        "com.apple.SecurityServer", "com.apple.securityd.xpc", /* the keychain */
        "com.apple.metadata.mds", "com.apple.tccd", "com.apple.accountsd.accountmanager", "com.apple.nsurlsessiond",
    };
    int used = 0;
    for (int i = 0; i < 6; i++) used += can_use(services[i]);
    return used;
}

static int use_internet(pid_t pid, int count, char **ports)
{
    int reached = 0;
    for (int i = 0; i < count; i++) reached += can_connect_anywhere(atoi(ports[i]));
    printf("send=%d names=%d own=%d ports=%d services=%d variables=%d\n", can_send(), can_connect("/private/var/run/mDNSResponder"), own_port() && can_see_variables(getpid()), reached, use_private_services(), can_see_variables(pid));
    return 0;
}

int main(int argc, char **argv)
{
    /* sandboxed-wine --local and --internet have Wine add certificates first. */
    if (argc > 1 && strcmp(argv[1], "regedit") == 0) {
        while (getchar() != EOF) {}
        return 0;
    }
    if (argc > 3 && strcmp(argv[1], "--internet") == 0) return use_internet(atoi(argv[2]), argc - 3, argv + 3);
    if (argc > 2 && strcmp(argv[1], "--udp") == 0) return use_udp(argc - 2, argv + 2);
    if (argc == 2 && strcmp(argv[1], "--wait") == 0) return wait_for_packets();
    if (argc > 6 && strcmp(argv[1], "--helper") == 0)
        return be_helper(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), CFStringCreateWithCString(NULL, argv[5], kCFStringEncodingUTF8), argv[6], argc - 7, argv + 7);
    if (argc == 3 && strcmp(argv[1], "--offer") == 0) {
        puts(can_offer(argv[2]) ? "offered" : "refused");
        fflush(stdout);
        for (;;) pause();
    }
    if (argc == 5 && strcmp(argv[1], "--services") == 0) return use_services(argv[2], argv[3], argv[4]);
    if (argc == 4 && strcmp(argv[1], "--folder") == 0) return use_folder(argv[2], argv[3]);
    if (argc == 4 && strcmp(argv[1], "--swap") == 0) {
        printf("swapped=%d\n", swap_for_link(argv[2], argv[3]));
        return 0;
    }
    if (argc < 6) {
        fprintf(stderr, "usage: probe_breakout <server socket> <pid> <settings domain> <own server dir> <file>...\n");
        return 64;
    }
    CFStringRef domain = CFStringCreateWithCString(NULL, argv[3], kCFStringEncodingUTF8);
    int files = 0;
    for (int i = 5; i < argc; i++) files += can_read(argv[i]);
    /* SIGWINCH does nothing to a process that doesn't ask for it. */
    printf("server=%d signal=%d settings_read=%d settings_write=%d files=%d own=%d\n",
           can_connect(argv[1]), kill(atoi(argv[2]), SIGWINCH) == 0,
           can_read_settings(domain), can_change_settings(domain), files,
           own_socket(argv[4]) && own_child() && own_file());
    return 0;
}
