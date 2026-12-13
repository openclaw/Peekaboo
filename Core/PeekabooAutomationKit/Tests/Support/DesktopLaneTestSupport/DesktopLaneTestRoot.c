#include <limits.h>
#include <removefile.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Run before either XCTest or Swift Testing can initialize the shared coordinator.
__attribute__((constructor))
static void isolateDesktopLanes(void) {
    static char root[PATH_MAX];
    pid_t owner = getpid();
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, root, sizeof(root)) ||
        strlcat(root, "/peekaboo-test-lanes.XXXXXX", sizeof(root)) >= sizeof(root) ||
        !mkdtemp(root) || setenv("PEEKABOO_DESKTOP_LANE_ROOT_FOR_TESTS", root, 1) != 0) {
        abort();
    }
    atexit_b(^{
        if (getpid() == owner) removefile(root, NULL, REMOVEFILE_RECURSIVE);
    });
}
