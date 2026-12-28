#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <sys/socket.h>
#include <unistd.h>

// Private, synchronous socket pair. The helper only receives archive-relative
// names and descriptors already opened and validated by the parent.
enum Action { Start, Add, Write, Open, Item, Select, Extract, File, Result, AddVolume, Volume };
typedef struct {
    enum Action action;
    bool success, directory, encrypted, hidden;
    uint32_t index, crc;
    uint64_t size;
    char text[904];
} Packet;

static inline bool transmit(int channel, Packet *packet, int fd) {
    struct iovec data = {packet, sizeof(*packet)};
    struct msghdr msg = {};
    msg.msg_iov = &data;
    msg.msg_iovlen = 1;
    char rights[CMSG_SPACE(sizeof(int))] = {};
    if (fd >= 0) {
        msg.msg_control = rights;
        msg.msg_controllen = sizeof(rights);
        struct cmsghdr *header = CMSG_FIRSTHDR(&msg);
        header->cmsg_level = SOL_SOCKET;
        header->cmsg_type = SCM_RIGHTS;
        header->cmsg_len = CMSG_LEN(sizeof(int));
        __builtin_memcpy(CMSG_DATA(header), &fd, sizeof(fd));
    }
    return sendmsg(channel, &msg, 0) == sizeof(*packet);
}

static inline bool receivePacket(int channel, Packet *packet, int *fd) {
    struct iovec data = {packet, sizeof(*packet)};
    struct msghdr msg = {};
    msg.msg_iov = &data;
    msg.msg_iovlen = 1;
    char rights[CMSG_SPACE(sizeof(int))] = {};
    if (fd) {
        msg.msg_control = rights;
        msg.msg_controllen = sizeof(rights);
        *fd = -1;
    }
    ssize_t length = recvmsg(channel, &msg, MSG_WAITALL);
    struct cmsghdr *header = CMSG_FIRSTHDR(&msg);
    if (fd && header && header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_RIGHTS &&
        header->cmsg_len == CMSG_LEN(sizeof(int))) {
        __builtin_memcpy(fd, CMSG_DATA(header), sizeof(int));
    }
    return length == sizeof(*packet) && !(msg.msg_flags & MSG_CTRUNC);
}
