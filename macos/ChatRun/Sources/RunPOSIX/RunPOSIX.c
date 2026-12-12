#include "RunPOSIX.h"
#include <spawn.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#include <stdlib.h>

int cr_spawn(const char *cwd, const char *script, char *const envp[],
             pid_t *pid, int *read_fd) {
    int fds[2], rc;
    if (pipe(fds) != 0) return errno;
    // Standard descriptors may be closed when launched from a GUI.
    for (int i = 0; i < 2; ++i) {
        if (fds[i] < 3) {
            int replacement = fcntl(fds[i], F_DUPFD_CLOEXEC, 3);
            if (replacement < 0) { rc = errno; goto close_pipe; }
            close(fds[i]); fds[i] = replacement;
        }
    }
    // Keep the pipe private and make only the reading end nonblocking.
    if (fcntl(fds[0], F_SETFD, FD_CLOEXEC) < 0 ||
        fcntl(fds[1], F_SETFD, FD_CLOEXEC) < 0 ||
        fcntl(fds[0], F_SETFL, O_NONBLOCK) < 0) {
        rc = errno; goto close_pipe;
    }
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if ((rc = posix_spawn_file_actions_init(&actions))) goto close_pipe;
    if ((rc = posix_spawnattr_init(&attr))) goto destroy_actions;
    // Child is the leader of its own process group from its first instruction.
    sigset_t empty, defaults;
    sigemptyset(&empty);
    sigemptyset(&defaults);
    sigaddset(&defaults, SIGPIPE);
    sigaddset(&defaults, SIGTERM);
    sigaddset(&defaults, SIGINT);
    sigaddset(&defaults, SIGHUP);
    short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
    if ((rc = posix_spawnattr_setflags(&attr, flags))) goto destroy_attr;
    if ((rc = posix_spawnattr_setpgroup(&attr, 0))) goto destroy_attr;
    if ((rc = posix_spawnattr_setsigmask(&attr, &empty))) goto destroy_attr;
    if ((rc = posix_spawnattr_setsigdefault(&attr, &defaults))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_addchdir_np(&actions, cwd))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_addclose(&actions, fds[0]))) goto destroy_attr;
    if ((rc = posix_spawn_file_actions_addclose(&actions, fds[1]))) goto destroy_attr;
    char *argv[] = { "/bin/zsh", "-l", "-e", "-o", "pipefail", (char *)script, NULL };
    rc = posix_spawn(pid, "/bin/zsh", &actions, &attr, argv, envp);
destroy_attr:
    posix_spawnattr_destroy(&attr);
destroy_actions:
    posix_spawn_file_actions_destroy(&actions);
    if (rc == 0) {
        close(fds[1]); *read_fd = fds[0]; return 0;
    }
close_pipe:
    close(fds[0]); close(fds[1]); return rc;
}

int cr_wait_exit(pid_t pid) {
    siginfo_t info;
    int rc;
    do { rc = waitid(P_PID, (id_t)pid, &info, WEXITED | WNOWAIT); }
    while (rc < 0 && errno == EINTR);
    return rc == 0 ? 0 : errno;
}

int cr_reap(pid_t pid, int *exit_code) {
    int status;
    pid_t rc;
    do { rc = waitpid(pid, &status, 0); } while (rc < 0 && errno == EINTR);
    if (rc < 0) return errno;
    if (WIFEXITED(status)) *exit_code = WEXITSTATUS(status);
    else if (WIFSIGNALED(status)) *exit_code = 128 + WTERMSIG(status);
    else return EINVAL;
    return 0;
}


int cr_group_is_dead(pid_t pgid) {
    if (pgid <= 1) return 0;
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PGRP, pgid };
    // The caller keeps the group leader unreaped to prevent PID reuse.
    for (int attempt = 0; attempt < 3; ++attempt) {
        size_t size = 0;
        if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0) return 0;
        if (size == 0) return 1;
        if (size > 32 * 1024 * 1024) return 0;
        size += 16 * sizeof(struct kinfo_proc);
        struct kinfo_proc *processes = malloc(size);
        if (!processes) return 0;
        if (sysctl(mib, 4, processes, &size, NULL, 0) != 0) {
            int error = errno;
            free(processes);
            if (error == ENOMEM) continue;
            return 0;
        }
        if (size % sizeof(*processes) != 0) { free(processes); return 0; }
        int dead = 1;
        for (size_t i = 0; i < size / sizeof(*processes); ++i) {
            if (processes[i].kp_proc.p_stat != SZOMB) { dead = 0; break; }
        }
        free(processes);
        return dead;
    }
    return 0;
}
