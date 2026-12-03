#include <err.h>
#include <spawn.h>
#include <unistd.h>

extern char **environ;

static void check_spawn(int error, const char *operation)
{
    if (error != 0)
        errc(127, error, "%s", operation);
}

int main(int argc, char *argv[])
{
    if (argc < 3)
        errx(127, "Expected an executable and its argv[0]");

    // SwiftTerm has already attached these streams to the controlling PTY.
    posix_spawn_file_actions_t files;
    check_spawn(posix_spawn_file_actions_init(&files), "initialize terminal streams");
    for (int fd = STDIN_FILENO; fd <= STDERR_FILENO; fd++)
        check_spawn(posix_spawn_file_actions_addinherit_np(&files, fd), "keep terminal stream");

    // Replace the launcher in place so the PTY session and tracked child PID survive.
    posix_spawnattr_t attributes;
    check_spawn(posix_spawnattr_init(&attributes), "initialize terminal process");
    check_spawn(posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT),
                "isolate terminal descriptors");
    check_spawn(posix_spawn(NULL, argv[1], &files, &attributes, argv + 2, environ), argv[1]);
    return 127;
}
