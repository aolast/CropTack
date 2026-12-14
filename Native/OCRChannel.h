#pragma once
#include <stdint.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <errno.h>

// One mailbox per Reader. The header is followed by BGRA input, overwritten
// with Float32 probabilities (detector) or (id, score) pairs (recognizer).
typedef struct {
    int32_t width, height, batch, detect;
} SnapRequest;
enum { snapCapacity = 960 * 960 * 4, snapHeader = 64, snapSize = snapCapacity + snapHeader };

static inline int snapMemory(const char *name) {
    int fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return -1;
    if (shm_unlink(name) || ftruncate(fd, snapSize)) {
        close(fd);
        return -1;
    }
    return fd;
}

// The socket carries only a one-byte request and completion barrier. A failed
// or stalled helper is discarded so Pin can fall back to local Vision.
static inline int snapExchange(int fd) {
    char signal = 1;
    if (write(fd, &signal, 1) != 1) return 0;
    struct pollfd pending = {fd, POLLIN, 0};
    int ready;
    do { ready = poll(&pending, 1, 8000); } while (ready < 0 && errno == EINTR);
    return ready > 0 && read(fd, &signal, 1) == 1 && signal == 1;
}
