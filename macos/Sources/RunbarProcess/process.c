#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "RunbarProcess.h"
#include <unistd.h>
#include <stdlib.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <pthread.h>
#include <sys/wait.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/file.h>
#ifdef __APPLE__
#include <arpa/inet.h>
#include <libproc.h>
#include <sys/proc.h>
#include <sys/sysctl.h>
#endif
extern char **environ;

int rb_lock_file(const char *file, int *lock_fd) {
    if (!file || !lock_fd) return EINVAL;
    *lock_fd = -1;
    int descriptor = open(file, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (descriptor < 0) return errno;
    int result;
    do { result = flock(descriptor, LOCK_EX); } while (result < 0 && errno == EINTR);
    if (result < 0) { int error = errno; close(descriptor); return error; }
    *lock_fd = descriptor;
    return 0;
}
void rb_unlock_file(int lock_fd) {
    if (lock_fd < 0) return;
    flock(lock_fd, LOCK_UN); close(lock_fd);
}

pid_t rb_parent_process(pid_t pid) {
#ifdef __APPLE__
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    struct kinfo_proc info;
    size_t size = sizeof(info);
    if (pid <= 1 || sysctl(name, 4, &info, &size, NULL, 0) < 0 || size != sizeof(info)) return 0;
    return info.kp_eproc.e_ppid;
#else
    return pid == getpid() ? getppid() : 0;
#endif
}

#ifdef __APPLE__
static int group_has_no_live_processes(pid_t pgid) {
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PGRP, pgid};
    size_t size = 0;
    if (sysctl(name, 4, NULL, &size, NULL, 0) < 0) return 0;
    if (size == 0) return 1;
    struct kinfo_proc *processes = malloc(size);
    if (!processes) return 0;
    // A failed or incomplete snapshot must preserve the original signal error.
    if (sysctl(name, 4, processes, &size, NULL, 0) < 0) {
        free(processes); return 0;
    }
    int no_live_processes = 1;
    for (size_t i = 0; i < size / sizeof(*processes); ++i) {
        if (processes[i].kp_proc.p_stat != SZOMB) {
            no_live_processes = 0; break;
        }
    }
    free(processes); return no_live_processes;
}
#endif

static int owned_descriptors(int descriptors[2]) {
    // GUI processes can inherit closed standard descriptors. Keep pipes above 2
    // so subsequent dup/close actions cannot accidentally close redirected I/O.
    for (int i = 0; i < 2; ++i) {
        if (descriptors[i] <= STDERR_FILENO) {
            int replacement = fcntl(descriptors[i], F_DUPFD_CLOEXEC, 3);
            if (replacement < 0) { int e = errno; close(descriptors[0]); close(descriptors[1]); return e; }
            close(descriptors[i]); descriptors[i] = replacement;
        } else if (fcntl(descriptors[i], F_SETFD, FD_CLOEXEC) < 0) {
            int e = errno; close(descriptors[0]); close(descriptors[1]); return e;
        }
    }
    return 0;
}

static int rb_spawn_unlocked(const char *shell, const char *command, const char *directory,
             const char *path, const char *proxy, pid_t *pid, int *output_fd, int *input_fd) {
    int output[2], input[2] = {-1, -1};
    if (pipe(output) < 0) return errno;
    int error = owned_descriptors(output);
    if (error) return error;
    if (input_fd) {
        // A socket pair provides stdin bytes without changing terminal/output
        // buffering. Suppress SIGPIPE on a closed child without global signals.
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, input) < 0) { error = errno; close(output[0]); close(output[1]); return error; }
        error = owned_descriptors(input);
        if (error) { close(output[0]); close(output[1]); return error; }
        int flags = fcntl(input[1], F_GETFL);
        if (flags < 0 || fcntl(input[1], F_SETFL, flags | O_NONBLOCK) < 0) error = errno;
#ifdef __APPLE__
        int yes = 1;
        if (!error && setsockopt(input[1], SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) < 0) error = errno;
#endif
        if (error) { close(output[0]); close(output[1]); close(input[0]); close(input[1]); return error; }
    }
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    error = posix_spawn_file_actions_init(&actions);
    if (error) { close(output[0]); close(output[1]); if (input_fd) { close(input[0]); close(input[1]); } return error; }
    error = posix_spawnattr_init(&attributes);
    if (error) { posix_spawn_file_actions_destroy(&actions); close(output[0]); close(output[1]); if (input_fd) { close(input[0]); close(input[1]); } return error; }
#define CHECK(call) do { if (!error) error = (call); } while (0)
#ifdef __APPLE__
    // macOS 26 implements the standardized API; the _np spelling is deprecated.
    CHECK(posix_spawn_file_actions_addchdir(&actions, directory));
#else
    CHECK(posix_spawn_file_actions_addchdir_np(&actions, directory));
#endif
    CHECK(posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO));
    CHECK(posix_spawn_file_actions_adddup2(&actions, output[1], STDERR_FILENO));
    CHECK(posix_spawn_file_actions_addclose(&actions, output[0]));
    CHECK(posix_spawn_file_actions_addclose(&actions, output[1]));
    if (input_fd) {
        CHECK(posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO));
        CHECK(posix_spawn_file_actions_addclose(&actions, input[0]));
        CHECK(posix_spawn_file_actions_addclose(&actions, input[1]));
    } else { CHECK(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)); }
    sigset_t defaults, mask;
    sigemptyset(&mask); sigemptyset(&defaults);
    sigaddset(&defaults, SIGINT); sigaddset(&defaults, SIGTERM); sigaddset(&defaults, SIGPIPE);
    CHECK(posix_spawnattr_setsigmask(&attributes, &mask));
    CHECK(posix_spawnattr_setsigdefault(&attributes, &defaults));
    CHECK(posix_spawnattr_setpgroup(&attributes, 0));
    CHECK(posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF));
    // The user's command and PATH are positional arguments, never interpolated.
    const char *script = "export PATH=\"$1:$PATH\"; eval \"$2\"";
    if (proxy) script = "export PATH=\"$1:$PATH\"; "
        "export HTTP_PROXY=\"$3\" HTTPS_PROXY=\"$3\" http_proxy=\"$3\" https_proxy=\"$3\"; "
        "export no_proxy=\"${no_proxy-${NO_PROXY-}}\"; export NO_PROXY=\"${NO_PROXY-${no_proxy-}}\"; "
        "export NO_PROXY=\"${NO_PROXY:+$NO_PROXY,}localhost,127.0.0.1,::1\"; "
        "export no_proxy=\"${no_proxy:+$no_proxy,}localhost,127.0.0.1,::1\"; eval \"$2\"";
    char *argv[] = {(char *)shell, "-l", "-c", (char *)script, "runbar", (char *)path,
                    (char *)command, (char *)proxy, NULL};
    if (!error) error = posix_spawn(pid, shell, &actions, &attributes, argv, environ);
    posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes);
    close(output[1]);
    if (input_fd) { close(input[0]); if (error) close(input[1]); else *input_fd = input[1]; }
    if (error) { close(output[0]); return error; }
    *output_fd = output[0]; return 0;
}
int rb_send_key(int input_fd, char key) {
    if (input_fd <= STDERR_FILENO) return EINVAL;
    ssize_t count;
    do {
#ifdef __APPLE__
        count = send(input_fd, &key, 1, 0);
#else
        count = send(input_fd, &key, 1, MSG_NOSIGNAL);
#endif
    } while (count < 0 && errno == EINTR);
    return count == 1 ? 0 : count < 0 ? errno : EIO;
}
int rb_signal(pid_t pid, int sig) {
    if (pid <= 1) return EINVAL;
    if (kill(-pid, sig) == 0) return 0;
    int error = errno;
#ifdef __APPLE__
    // Darwin returns EPERM for a group containing only unreaped zombies.
    // Keep the leader unreaped to reserve its PID, but treat that group as gone.
    // Do not hide genuine permission errors while any live member remains.
    if (error == EPERM && group_has_no_live_processes(pid)) return ESRCH;
#endif
    return error;
}
int rb_wait(pid_t pid, int *exit_code) {
    int status; pid_t result;
    do { result = waitpid(pid, &status, 0); } while (result < 0 && errno == EINTR);
    if (result < 0) return errno;
    *exit_code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    return 0;
}
int rb_poll(pid_t pid, int *exit_code) {
    int status; pid_t result = waitpid(pid, &status, WNOHANG);
    if (result == 0) return 0;
    if (result < 0) return errno == EINTR ? 0 : -errno;
    *exit_code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    return 1;
}

// pipe()+FD_CLOEXEC is not atomic on every supported platform. Serialize the entire
// setup/spawn/close window so concurrent runners cannot inherit each other's pipe.
static pthread_mutex_t spawn_mutex = PTHREAD_MUTEX_INITIALIZER;
int rb_spawn(const char *shell, const char *command, const char *directory,
             const char *path, pid_t *pid, int *output_fd) {
    int error = pthread_mutex_lock(&spawn_mutex);
    if (error) return error;
    int result = rb_spawn_unlocked(shell, command, directory, path, NULL, pid, output_fd, NULL);
    pthread_mutex_unlock(&spawn_mutex);
    return result;
}
int rb_spawn_interactive(const char *shell, const char *command, const char *directory,
                         const char *path, pid_t *pid, int *output_fd, int *input_fd) {
    if (!input_fd) return EINVAL;
    *input_fd = -1;
    int error = pthread_mutex_lock(&spawn_mutex);
    if (error) return error;
    int result = rb_spawn_unlocked(shell, command, directory, path, NULL, pid, output_fd, input_fd);
    pthread_mutex_unlock(&spawn_mutex);
    return result;
}
int rb_spawn_proxy(const char *shell, const char *command, const char *directory,
                   const char *path, const char *proxy, pid_t *pid, int *output_fd, int *input_fd) {
    if (!proxy || !*proxy) return EINVAL;
    if (input_fd) *input_fd = -1;
    int error = pthread_mutex_lock(&spawn_mutex);
    if (error) return error;
    int result = rb_spawn_unlocked(shell, command, directory, path, proxy, pid, output_fd, input_fd);
    pthread_mutex_unlock(&spawn_mutex);
    return result;
}

#ifdef __APPLE__
static int pid_in_set(pid_t pid, const pid_t *set, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        if (set[i] > 1 && set[i] == pid) return 1;
    }
    return 0;
}

static pid_t lookup_ppid_in_snapshot(pid_t pid, const struct kinfo_proc *procs, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        if (procs[i].kp_proc.p_pid == pid) {
            return procs[i].kp_eproc.e_ppid;
        }
    }
    return 0;
}
#endif

size_t rb_list_descendant_pids(const pid_t *roots, size_t root_count, pid_t *out_pids, size_t max_pids) {
    if (!roots || root_count == 0 || !out_pids || max_pids == 0) return 0;
#ifdef __APPLE__
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL};
    size_t size = 0;
    if (sysctl(name, 3, NULL, &size, NULL, 0) < 0 || size == 0) return 0;
    size += size / 8 + sizeof(struct kinfo_proc) * 32;
    struct kinfo_proc *procs = malloc(size);
    if (!procs) return 0;
    if (sysctl(name, 3, procs, &size, NULL, 0) < 0) {
        free(procs);
        return 0;
    }
    size_t count = size / sizeof(struct kinfo_proc);
    size_t written = 0;
    for (size_t i = 0; i < count && written < max_pids; ++i) {
        if (procs[i].kp_proc.p_stat == SZOMB) continue;
        pid_t pid = procs[i].kp_proc.p_pid;
        pid_t pgid = procs[i].kp_eproc.e_pgid;
        if (pid <= 1) continue;
        int match = pid_in_set(pid, roots, root_count) || pid_in_set(pgid, roots, root_count);
        if (!match) {
            pid_t cursor = procs[i].kp_eproc.e_ppid;
            for (int depth = 0; depth < 64 && cursor > 1; ++depth) {
                if (pid_in_set(cursor, roots, root_count)) {
                    match = 1;
                    break;
                }
                pid_t next = lookup_ppid_in_snapshot(cursor, procs, count);
                if (next == cursor) break;
                cursor = next;
            }
        }
        if (match && !pid_in_set(pid, out_pids, written)) {
            out_pids[written++] = pid;
        }
    }
    free(procs);
    return written;
#else
    size_t written = 0;
    for (size_t i = 0; i < root_count && written < max_pids; ++i) {
        if (roots[i] > 1) out_pids[written++] = roots[i];
    }
    return written;
#endif
}

int rb_process_name(pid_t pid, char *buffer, size_t size) {
    if (pid <= 1 || !buffer || size == 0) return 0;
    buffer[0] = '\0';
#ifdef __APPLE__
    int len = proc_name(pid, buffer, (uint32_t)size);
    if (len > 0) {
        buffer[size - 1] = '\0';
        return 1;
    }
#endif
    return 0;
}

size_t rb_list_tcp_sockets(pid_t pid, rb_tcp_socket_info *out_sockets, size_t max_sockets) {
    if (pid <= 1 || !out_sockets || max_sockets == 0) return 0;
#ifdef __APPLE__
    int buf_size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (buf_size <= 0) return 0;
    buf_size += (int)(sizeof(struct proc_fdinfo) * 32);
    struct proc_fdinfo *fds = malloc((size_t)buf_size);
    if (!fds) return 0;
    int actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, buf_size);
    if (actual <= 0) {
        free(fds);
        return 0;
    }
    size_t fd_count = (size_t)actual / sizeof(struct proc_fdinfo);
    size_t written = 0;
    for (size_t i = 0; i < fd_count && written < max_sockets; ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo si;
        int info_size = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, (int)sizeof(si));
        if (info_size != (int)sizeof(si)) continue;
        if (si.psi.soi_kind != SOCKINFO_TCP) continue;
        int family = si.psi.soi_family;
        if (family != AF_INET && family != AF_INET6) continue;
        int state = si.psi.soi_proto.pri_tcp.tcpsi_state;
        // Skip unbound/closed TCP sockets (TSI_S_CLOSED == 0).
        if (state == 0) continue;

        rb_tcp_socket_info item;
        memset(&item, 0, sizeof(item));
        item.pid = pid;
        item.family = (family == AF_INET6) ? 6 : 4;
        item.state = state;
        const struct in_sockinfo *in_info = &si.psi.soi_proto.pri_tcp.tcpsi_ini;
        item.local_port = ntohs((uint16_t)in_info->insi_lport);
        item.remote_port = ntohs((uint16_t)in_info->insi_fport);
        if (family == AF_INET) {
            inet_ntop(AF_INET, &in_info->insi_laddr.ina_46.i46a_addr4, item.local_addr, sizeof(item.local_addr));
            inet_ntop(AF_INET, &in_info->insi_faddr.ina_46.i46a_addr4, item.remote_addr, sizeof(item.remote_addr));
        } else {
            inet_ntop(AF_INET6, &in_info->insi_laddr.ina_6, item.local_addr, sizeof(item.local_addr));
            inet_ntop(AF_INET6, &in_info->insi_faddr.ina_6, item.remote_addr, sizeof(item.remote_addr));
        }
        out_sockets[written++] = item;
    }
    free(fds);
    return written;
#else
    (void)pid;
    (void)out_sockets;
    (void)max_sockets;
    return 0;
#endif
}
