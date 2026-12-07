#ifndef ODIN_FD_FLAGS_H_
#define ODIN_FD_FLAGS_H_

#include <fcntl.h>

/* fcntl takes an int in its variadic argument. Combine the bits unsigned. */
static inline int odin_fd_nonblocking_flags(int flags) {
  return (int)((unsigned)flags | (unsigned)O_NONBLOCK);
}

static inline int odin_fd_set_nonblocking(int fd) {
  const int flags = fcntl(fd, F_GETFL, 0);
  if (flags == -1) {
    return -1;
  }
  return fcntl(fd, F_SETFL, odin_fd_nonblocking_flags(flags));
}

#endif /* ODIN_FD_FLAGS_H_ */
