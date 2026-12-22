/* A Mac program that tries to get out of tools/sandbox/sandboxed-wine.
 *
 *   probe_breakout <server socket> <pid> <settings domain> <own server dir> <file>...
 *   probe_breakout --swap <folder> <target>
 *   probe_breakout --folder <folder> <file>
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
 * and running a program from the folder. "own" says whether it can work in there. */
#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <removefile.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/socket.h>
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

int main(int argc, char **argv)
{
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
