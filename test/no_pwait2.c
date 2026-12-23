// Preload this library to run the tests as if the kernel did not support
// epoll_pwait2.
//
//  $ cc -shared -fPIC -o /tmp/no_pwait2.so test/no_pwait2.c
//  $ LD_PRELOAD=/tmp/no_pwait2.so testcase ./test/
#include <errno.h>

int epoll_pwait2(void);

int epoll_pwait2(void)
{
    errno = ENOSYS;
    return -1;
}
