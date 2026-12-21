#ifndef RUNBAR_PROCESS_H
#define RUNBAR_PROCESS_H
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
// Explicit executable/argv/environment only; creates a private process group.
int rb_spawn(const char *shell, const char *command, const char *directory,
             const char *path, pid_t *pid, int *output_fd);
// Optional bounded, non-blocking input channel. Output remains the same pipe.
int rb_spawn_interactive(const char *shell, const char *command, const char *directory,
                         const char *path, pid_t *pid, int *output_fd, int *input_fd);
// Proxy address is a positional argument, exported after login-shell startup.
// A null input_fd keeps stdin closed. Does not mutate the parent environment.
int rb_spawn_proxy(const char *shell, const char *command, const char *directory,
                   const char *path, const char *proxy, pid_t *pid, int *output_fd, int *input_fd);
// Serialize shared CA initialization. The lock FD is private / close-on-exec.
int rb_lock_file(const char *file, int *lock_fd);
void rb_unlock_file(int lock_fd);
int rb_send_key(int input_fd, char key);
int rb_signal(pid_t pid, int signal_number);
int rb_wait(pid_t pid, int *exit_code);
// 0: running, 1: reaped, negative errno: error.
int rb_poll(pid_t pid, int *exit_code);
// Read-only parent lookup. Returns 0 if the process is gone or unavailable.
pid_t rb_parent_process(pid_t pid);

typedef struct {
    pid_t pid;
    int family;            // 4 (IPv4) or 6 (IPv6)
    int state;             // Darwin TSI_S_* (0=CLOSED..10=TIME_WAIT)
    uint16_t local_port;
    uint16_t remote_port;
    char local_addr[64];
    char remote_addr[64];
} rb_tcp_socket_info;

// Collects live descendant PIDs (including matching process group members) for the given root PIDs.
// Returns the number of PIDs written to out_pids (up to max_pids).
size_t rb_list_descendant_pids(const pid_t *roots, size_t root_count, pid_t *out_pids, size_t max_pids);

// Copies the short process name for pid into buffer. Returns 1 on success, 0 otherwise.
int rb_process_name(pid_t pid, char *buffer, size_t size);

// Lists all IPv4/IPv6 TCP sockets currently open by pid.
// Returns the number of sockets written to out_sockets (up to max_sockets).
size_t rb_list_tcp_sockets(pid_t pid, rb_tcp_socket_info *out_sockets, size_t max_sockets);
#endif
