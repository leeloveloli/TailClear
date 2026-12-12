#ifndef PROCESS_NATIVE_H
#define PROCESS_NATIVE_H
#include <stdint.h>
#include <sys/types.h>
typedef struct {
    int32_t pid, ppid, pgid;
    uint32_t uid;
    uint64_t birth, cpu_ns, rss;
    double start;
    char path[4096];
    char token[65];
    int32_t token_status;
} ARProcess;
int ar_snapshot(ARProcess **output, int tokens);
int ar_snapshot_after(ARProcess **output, int tokens, uint64_t minimum_birth);
void ar_free(void *pointer);
uint64_t ar_birth(int32_t pid);
uint64_t ar_clock_ns(void);
int ar_token(int32_t pid, char *output, int capacity);
int ar_command(int32_t pid, char *output, int capacity);
int ar_spawn(const char *binary, char *const command[], const char *token, int detached, int *gate);
int ar_bootstrap(int gate, int detached, char *const command[]);
int ar_launch_daemon(const char *binary, int idle_exit);
#endif
