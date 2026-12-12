#include "ProcessNative.h"
#include <libproc.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <sys/proc_info.h>
#include <mach/mach_time.h>
#include <spawn.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <fcntl.h>
#include <errno.h>
#include <signal.h>
extern char **environ;

uint64_t ar_clock_ns(void) {
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    return (uint64_t)((__uint128_t)mach_continuous_time()*tb.numer/tb.denom);
}
uint64_t ar_birth(int32_t pid) {
    struct rusage_info_v0 ru={0};
    if(pid<=1 || proc_pid_rusage(pid,RUSAGE_INFO_V0,(rusage_info_t*)&ru)!=0) return 0;
    return ru.ri_proc_start_abstime;
}
static int cached_argmax(void) {
    static int cached = 0;
    int val = __atomic_load_n(&cached, __ATOMIC_RELAXED);
    if (val > 0) return val;
    int argmax = 0;
    size_t n = sizeof(argmax);
    int key[2] = {CTL_KERN, KERN_ARGMAX};
    if (sysctl(key, 2, &argmax, &n, NULL, 0) != 0 || argmax < 1024 || argmax > 16 * 1024 * 1024) {
        return 0;
    }
    __atomic_store_n(&cached, argmax, __ATOMIC_RELAXED);
    return argmax;
}
static int read_procargs_into(pid_t pid, char *buf, int argmax, size_t *length, int *argc) {
    int query[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    *length = (size_t)argmax;
    if (sysctl(query, 3, buf, length, NULL, 0) != 0 || *length < sizeof(int)) return 0;
    memcpy(argc, buf, sizeof(int));
    if (*argc < 0 || *argc > 65536) return 0;
    return 1;
}
static int ar_token_with_buf(int32_t pid, char *b, int argmax, char *output, int capacity) {
    if (capacity < 1 || !b || argmax < 1024) return -1;
    output[0] = 0;
    size_t n = 0;
    int argc = 0;
    if (!read_procargs_into(pid, b, argmax, &n, &argc)) return -1;
    char *p = b + sizeof(int), *end = b + n;
    p += strnlen(p, (size_t)(end - p));
    while (p < end && !*p) p++;
    for (int i = 0; i < argc && p < end; i++) {
        size_t l = strnlen(p, (size_t)(end - p));
        p += l;
        if (p < end) p++;
    }
    const char *prefix = "AGENTREAP_TOKEN=";
    const size_t prefix_len = 16;
    int found = 0;
    while (p < end) {
        size_t l = strnlen(p, (size_t)(end - p));
        if (l >= prefix_len && memcmp(p, prefix, prefix_len) == 0) {
            size_t v = l - prefix_len;
            if (v > 0 && v < (size_t)capacity) {
                memcpy(output, p + prefix_len, v);
                output[v] = 0;
                found = 1;
            }
            break;
        }
        p += l;
        if (p < end) p++;
    }
    memset(b, 0, n);
    return found;
}
int ar_token(int32_t pid, char *output, int capacity) {
    int argmax = cached_argmax();
    if (argmax <= 0) return -1;
    char *b = malloc((size_t)argmax);
    if (!b) return -1;
    int rc = ar_token_with_buf(pid, b, argmax, output, capacity);
    free(b);
    return rc;
}
int ar_command(int32_t pid, char *output, int capacity) {
    if (capacity < 1) return -1;
    output[0] = 0;
    int argmax = cached_argmax();
    if (argmax <= 0) return -1;
    char *b = malloc((size_t)argmax);
    if (!b) return -1;
    size_t n = 0;
    int argc = 0;
    if (!read_procargs_into(pid, b, argmax, &n, &argc)) {
        free(b);
        return -1;
    }
    char *p = b + sizeof(int), *end = b + n;
    size_t used = 0;
    p += strnlen(p, (size_t)(end - p));
    while (p < end && !*p) p++;
    for (int i = 0; i < argc && p < end; i++) {
        size_t l = strnlen(p, (size_t)(end - p));
        if (used + l + 2 >= (size_t)capacity) break;
        if (used) output[used++] = ' ';
        memcpy(output + used, p, l);
        used += l;
        p += l;
        if (p < end) p++;
    }
    output[used] = 0;
    memset(b, 0, n);
    free(b);
    return (int)used;
}
int ar_snapshot_after(ARProcess **output, int tokens, uint64_t minimum_birth) {
    *output = NULL;
    int estimate = proc_listallpids(NULL, 0);
    if (estimate <= 0) return -1;
    int capacity = estimate + 128;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    ARProcess *rows = calloc((size_t)capacity, sizeof(ARProcess));
    if (!pids || !rows) { free(pids); free(rows); return -1; }
    int count = proc_listallpids(pids, capacity * (int)sizeof(pid_t)), used = 0;
    if (count <= 0 || count >= capacity) {
        free(pids); free(rows); return -1;
    }
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    uid_t my_uid = getuid();
    int argmax = tokens ? cached_argmax() : 0;
    char *argbuf = NULL;
    if (tokens) {
        if (argmax <= 0) { free(pids); free(rows); return -1; }
        argbuf = malloc((size_t)argmax);
        if (!argbuf) { free(pids); free(rows); return -1; }
    }
    for (int i = 0; i < count && i < capacity; i++) {
        struct proc_bsdinfo b = {0};
        struct rusage_info_v0 ru = {0};
        pid_t pid = pids[i];
        if (pid <= 1 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, sizeof(b)) != sizeof(b) || b.pbi_uid != my_uid || b.pbi_status == SZOMB) continue;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V0, (rusage_info_t *)&ru) != 0) continue;
        ARProcess *r = &rows[used++];
        r->pid = pid;
        r->ppid = b.pbi_ppid;
        r->pgid = b.pbi_pgid;
        r->uid = b.pbi_uid;
        r->birth = ru.ri_proc_start_abstime;
        r->start = (double)b.pbi_start_tvsec + (double)b.pbi_start_tvusec / 1e6;
        r->cpu_ns = (uint64_t)((__uint128_t)(ru.ri_user_time + ru.ri_system_time) * tb.numer / tb.denom);
        r->rss = ru.ri_resident_size;
        proc_pidpath(pid, r->path, sizeof(r->path));
        if (argbuf && r->birth >= minimum_birth) {
            r->token_status = ar_token_with_buf(pid, argbuf, argmax, r->token, sizeof(r->token));
        }
    }
    free(argbuf);
    free(pids);
    if (!used) { free(rows); return -1; }
    *output = rows;
    return used;
}
int ar_snapshot(ARProcess **output,int tokens){return ar_snapshot_after(output,tokens,0);}
void ar_free(void *p){free(p);}
int ar_spawn(const char *binary,char *const command[],const char *token,int detached,int *gate) {
    int fds[2];if(pipe(fds))return -1;
    fcntl(fds[0],F_SETFD,FD_CLOEXEC);fcntl(fds[1],F_SETFD,FD_CLOEXEC);
    if(fds[0]==3){int source=fcntl(fds[0],F_DUPFD_CLOEXEC,10);if(source<0){close(fds[0]);close(fds[1]);return -1;}close(fds[0]);fds[0]=source;}
    int count=0;while(command[count])count++;
    char **argv=calloc(count+5,sizeof(char*));argv[0]=(char*)binary;argv[1]="--bootstrap";argv[2]="3";argv[3]=detached?"1":"0";
    for(int i=0;i<count;i++)argv[i+4]=command[i];
    int ne=0;while(environ[ne])ne++;
    char **env=calloc(ne+2,sizeof(char*));int j=0;
    for(int i=0;i<ne;i++)if(strncmp(environ[i],"AGENTREAP_TOKEN=",16)!=0)env[j++]=environ[i];
    char marker[128];snprintf(marker,sizeof(marker),"AGENTREAP_TOKEN=%s",token);env[j]=marker;
    posix_spawn_file_actions_t actions;posix_spawn_file_actions_init(&actions);
    // Close the write end before dup2, as pipe() may have allocated descriptor 3.
    posix_spawn_file_actions_addclose(&actions,fds[1]);
    posix_spawn_file_actions_adddup2(&actions,fds[0],3);
    if(fds[0]!=3)posix_spawn_file_actions_addclose(&actions,fds[0]);
    pid_t pid=0;int error=posix_spawn(&pid,binary,&actions,NULL,argv,env);
    posix_spawn_file_actions_destroy(&actions);free(argv);free(env);close(fds[0]);
    if(error){close(fds[1]);errno=error;return -1;}*gate=fds[1];return pid;
}
int ar_bootstrap(int gate,int detached,char *const command[]) {
    char byte=0;ssize_t n;do{n=read(gate,&byte,1);}while(n<0&&errno==EINTR);close(gate);
    if(n!=1||byte!='1')return 125;
    if(detached&&setsid()<0)return 126;
    signal(SIGTERM,SIG_DFL);signal(SIGHUP,SIG_DFL);signal(SIGINT,SIG_DFL);signal(SIGQUIT,SIG_DFL);
    execvp(command[0],command);return 127;
}
int ar_launch_daemon(const char *binary,int idle_exit) {
    char seconds[32];snprintf(seconds,sizeof(seconds),"%d",idle_exit);
    char *argv[]={(char*)binary,"--daemon","--idle-exit",seconds,NULL};
    posix_spawn_file_actions_t a;posix_spawn_file_actions_init(&a);
    for(int fd=0;fd<3;fd++)posix_spawn_file_actions_addopen(&a,fd,"/dev/null",fd==0?O_RDONLY:O_WRONLY,0);
    posix_spawnattr_t attr;posix_spawnattr_init(&attr);posix_spawnattr_setflags(&attr,POSIX_SPAWN_SETPGROUP);posix_spawnattr_setpgroup(&attr,0);
    int ne=0;while(environ[ne])ne++;char **env=calloc(ne+1,sizeof(char*));int j=0;
    for(int i=0;i<ne;i++)if(strncmp(environ[i],"AGENTREAP_TOKEN=",16)!=0)env[j++]=environ[i];
    pid_t pid=0;int e=posix_spawn(&pid,binary,&a,&attr,argv,env);
    free(env);posix_spawn_file_actions_destroy(&a);posix_spawnattr_destroy(&attr);return e? -1:pid;
}
