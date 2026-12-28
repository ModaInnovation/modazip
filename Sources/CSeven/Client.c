#include "CSeven.h"
#include "Wire.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>

struct Seven {
    pid_t pid;
    int channel;
    SevenCancel cancelled;
    SevenFile volume;
    void *volumeContext;
    Packet reply;
};

static bool request(Seven *s, Packet *message, int fd, SevenFile file, void *context) {
    bool sent = transmit(s->channel, message, fd);
    if (message->action == Start) memset_s(message, sizeof(*message), 0, sizeof(*message));
    if (!sent) return false;
    while (!s->cancelled()) {
        struct pollfd pending = { s->channel, POLLIN, 0 };
        int ready = poll(&pending, 1, 50);
        if (ready == 0 || (ready < 0 && errno == EINTR)) continue;
        if (ready < 0 || !receivePacket(s->channel, &s->reply, NULL)) return false;
        if (s->reply.action == Result) return s->reply.success;
        int member;
        if (s->reply.action == Volume && s->volume) {
            member = s->volume(s->volumeContext, s->reply.index);
        } else if (s->reply.action == File && file) {
            member = file(context, s->reply.index);
        } else {
            return false;
        }
        if (member < 0) return false;
        Packet response = {.action = s->reply.action};
        sent = transmit(s->channel, &response, member);
        close(member);
        if (!sent) return false;
    }
    return false;
}

// Each operation gets a new process, including the SDK's password cache.
Seven *sevenCreate(const char *executable, const char *password, SevenCancel cancelled) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return NULL;
    int on = 1;
    for (int i = 0; i < 2; i++) {
        if (fcntl(pair[i], F_SETFD, FD_CLOEXEC) ||
            setsockopt(pair[i], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on))) goto failed;
    }
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    if (posix_spawn_file_actions_init(&actions)) goto failed;
    if (posix_spawnattr_init(&attributes)) {
        posix_spawn_file_actions_destroy(&actions);
        goto failed;
    }
    bool ready = !posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
        !posix_spawn_file_actions_adddup2(&actions, pair[1], STDIN_FILENO) &&
        !posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) &&
        !posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    char *const argv[] = {(char *)executable, NULL};
    char *const environment[] = {NULL};
    Seven *s = ready ? calloc(1, sizeof(Seven)) : NULL;
    int status = s ? posix_spawn(&s->pid, executable, &actions, &attributes, argv, environment) : ENOMEM;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    close(pair[1]);
    if (status != 0) {
        close(pair[0]);
        free(s);
        return NULL;
    }
    s->channel = pair[0];
    s->cancelled = cancelled;
    Packet start = {.action = Start};
    if (password) strlcpy(start.text, password, sizeof(start.text));
    if (request(s, &start, -1, NULL, NULL)) return s;
    sevenFree(s);
    return NULL;

failed:
    close(pair[0]);
    close(pair[1]);
    return NULL;
}

void sevenFree(Seven *s) {
    close(s->channel);
    if (s->cancelled()) kill(s->pid, SIGKILL);
    while (waitpid(s->pid, NULL, 0) < 0 && errno == EINTR) {}
    free(s);
}

bool sevenAdd(Seven *s, const char *path, uint64_t size, bool directory) {
    Packet add = {.action = Add, .directory = directory, .size = size};
    if (strlcpy(add.text, path, sizeof(add.text)) >= sizeof(add.text)) return false;
    return request(s, &add, -1, NULL, NULL);
}

bool sevenWrite(Seven *s, int fd, bool hideNames, SevenFile source, void *context) {
    return request(s, &(Packet){.action = Write, .hidden = hideNames}, fd, source, context);
}

bool sevenOpen(Seven *s, int fd) {
    return request(s, &(Packet){.action = Open}, fd, NULL, NULL);
}

bool sevenOpenVolumes(Seven *s, const uint64_t *sizes, uint32_t count, SevenFile volume, void *context) {
    s->volume = volume;
    s->volumeContext = context;
    for (uint32_t i = 0; i < count; i++) {
        Packet add = {.action = AddVolume, .size = sizes[i]};
        if (!request(s, &add, -1, NULL, NULL)) return false;
    }
    return sevenOpen(s, -1);
}

bool sevenHidden(Seven *s) { return s->reply.hidden; }
uint32_t sevenCount(Seven *s) { return s->reply.index; }

bool sevenItem(Seven *s, uint32_t index, const char **path, uint64_t *size,
               bool *directory, bool *encrypted, uint32_t *crc) {
    if (!request(s, &(Packet){.action = Item, .index = index}, -1, NULL, NULL)) return false;
    *path = s->reply.text;
    *size = s->reply.size;
    *directory = s->reply.directory;
    *encrypted = s->reply.encrypted;
    *crc = s->reply.crc;
    return true;
}

bool sevenExtract(Seven *s, const uint32_t *indices, uint32_t count, SevenFile target, void *context) {
    for (uint32_t i = 0; i < count; i++) {
        Packet select = {.action = Select, .index = indices[i]};
        if (!request(s, &select, -1, NULL, NULL)) return false;
    }
    return request(s, &(Packet){.action = Extract, .index = count, .success = target != NULL}, -1, target, context);
}
