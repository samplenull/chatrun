#pragma once
#include <sys/types.h>
int cr_spawn(const char *cwd, const char *script, char *const envp[], pid_t *pid, int *read_fd);
int cr_wait_exit(pid_t pid);
int cr_reap(pid_t pid, int *exit_code);
