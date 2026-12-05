#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <Security/Security.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define APP_NAME "displaylink-quiet-launcher"
#define APP_VERSION "0.1.0"

#define DISPLAYLINK_APP_PATH "/Applications/DisplayLink Manager.app"
#define DISPLAYLINK_BIN_PATH \
    "/Applications/DisplayLink Manager.app/Contents/MacOS/DisplayLinkUserAgent"

/*
 * Designated requirement for Synaptics / DisplayLink Manager (Team ID 73YQY62QM3).
 */
static const char *kDisplayLinkRequirement =
    "anchor apple generic and identifier \"com.displaylink.DisplayLinkUserAgent\" and "
    "(certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */ or "
    "certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and "
    "certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and "
    "certificate leaf[subject.OU] = \"73YQY62QM3\")";

static volatile sig_atomic_t g_child_pid = 0;

static void signal_handler(int sig) {
    pid_t pid = (pid_t)g_child_pid;
    if (pid > 0) {
        kill(pid, sig);
    }
}

static void install_signal_handlers(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = signal_handler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;

    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
}

static void get_self_path(char *out_buf, size_t out_size) {
    uint32_t size = (uint32_t)out_size;
    char raw_path[PATH_MAX];
    uint32_t raw_size = sizeof(raw_path);

    if (_NSGetExecutablePath(raw_path, &raw_size) == 0) {
        char resolved[PATH_MAX];
        if (realpath(raw_path, resolved) != NULL) {
            snprintf(out_buf, out_size, "%s", resolved);
            return;
        }
        snprintf(out_buf, out_size, "%s", raw_path);
        return;
    }
    (void)size;
    snprintf(out_buf, out_size, "%s", APP_NAME);
}

static void print_usage(FILE *out) {
    fprintf(out,
            "Usage: %s [OPTIONS]\n"
            "\n"
            "Launches DisplayLink Manager's DisplayLinkUserAgent as a child of a\n"
            "non-LaunchServices CLI session leader so macOS ControlCenter does not\n"
            "display the giant purple screen-sharing menu bar pill.\n"
            "\n"
            "Options:\n"
            "  (no args)              Run in foreground (for LaunchAgent use)\n"
            "  --daemonize            Fork and setsid() before launching DisplayLink\n"
            "  --check                Verify DisplayLink binary, signature, and permission\n"
            "  --request-permission   Register binary in Screen Recording privacy settings\n"
            "  --version, -v          Print version and exit\n"
            "  --help, -h             Show this help and exit\n"
#ifdef ALLOW_TEST_TARGET
            "\n"
            "Test-build options (-DALLOW_TEST_TARGET):\n"
            "  --test-target <path> [args...]  Launch an arbitrary target for testing\n"
            "  --verify-target <path>          Run DisplayLink signature check on <path>\n"
#endif
            ,
            APP_NAME);
}

/*
 * Verify that `target_path` exists, is a regular executable file (not a symlink),
 * and satisfies the DisplayLink code signing requirement.
 */
static bool verify_displaylink_binary(const char *target_path, char *err_buf, size_t err_size) {
    struct stat st;
    if (lstat(target_path, &st) != 0) {
        snprintf(err_buf, err_size, "target not found (%s): %s", target_path, strerror(errno));
        return false;
    }
    if (S_ISLNK(st.st_mode)) {
        snprintf(err_buf, err_size, "target must not be a symlink (%s)", target_path);
        return false;
    }
    if (!S_ISREG(st.st_mode)) {
        snprintf(err_buf, err_size, "target is not a regular file (%s)", target_path);
        return false;
    }
    if (access(target_path, X_OK) != 0) {
        snprintf(err_buf, err_size, "target is not executable (%s): %s", target_path,
                 strerror(errno));
        return false;
    }

    /* If checking the production DisplayLink path, also ensure the .app bundle is not a symlink. */
    if (strcmp(target_path, DISPLAYLINK_BIN_PATH) == 0) {
        struct stat app_st;
        if (lstat(DISPLAYLINK_APP_PATH, &app_st) != 0) {
            snprintf(err_buf, err_size, "DisplayLink app bundle not found (%s): %s",
                     DISPLAYLINK_APP_PATH, strerror(errno));
            return false;
        }
        if (S_ISLNK(app_st.st_mode) || !S_ISDIR(app_st.st_mode)) {
            snprintf(err_buf, err_size, "DisplayLink app bundle is not a real directory (%s)",
                     DISPLAYLINK_APP_PATH);
            return false;
        }
    }

    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *)target_path, (CFIndex)strlen(target_path), false);
    if (url == NULL) {
        snprintf(err_buf, err_size, "failed to create CFURL for %s", target_path);
        return false;
    }

    SecStaticCodeRef static_code = NULL;
    OSStatus status = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &static_code);
    CFRelease(url);
    if (status != errSecSuccess || static_code == NULL) {
        snprintf(err_buf, err_size, "SecStaticCodeCreateWithPath failed (OSStatus %d)",
                 (int)status);
        return false;
    }

    CFStringRef req_str =
        CFStringCreateWithCString(kCFAllocatorDefault, kDisplayLinkRequirement, kCFStringEncodingUTF8);
    if (req_str == NULL) {
        CFRelease(static_code);
        snprintf(err_buf, err_size, "failed to allocate requirement CFString");
        return false;
    }

    SecRequirementRef requirement = NULL;
    status = SecRequirementCreateWithString(req_str, kSecCSDefaultFlags, &requirement);
    CFRelease(req_str);
    if (status != errSecSuccess || requirement == NULL) {
        CFRelease(static_code);
        snprintf(err_buf, err_size, "SecRequirementCreateWithString failed (OSStatus %d)",
                 (int)status);
        return false;
    }

    status = SecStaticCodeCheckValidity(static_code, kSecCSStrictValidate, requirement);
    CFRelease(requirement);
    CFRelease(static_code);

    if (status != errSecSuccess) {
        snprintf(err_buf, err_size, "code signature validation failed (OSStatus %d)", (int)status);
        return false;
    }

    return true;
}

static int cmd_check(void) {
    char err_buf[512] = {0};
    bool bin_ok = verify_displaylink_binary(DISPLAYLINK_BIN_PATH, err_buf, sizeof(err_buf));
    bool perm_ok = CGPreflightScreenCaptureAccess();

    printf("DisplayLink binary & signature: %s", bin_ok ? "OK" : "FAIL");
    if (!bin_ok) {
        printf(" (%s)", err_buf);
    }
    printf("\n");

    printf("Screen Recording permission:    %s\n", perm_ok ? "OK" : "MISSING");
    if (!perm_ok) {
        char self_path[PATH_MAX];
        get_self_path(self_path, sizeof(self_path));
        printf("  Enable in: System Settings > Privacy & Security > Screen & System Audio Recording\n");
        printf("  Binary:    %s\n", self_path);
        printf("  Or run:    %s --request-permission\n", self_path);
    }

    if (!bin_ok) {
        return 3;
    }
    if (!perm_ok) {
        return 2;
    }
    return 0;
}

static int cmd_request_permission(void) {
    char self_path[PATH_MAX];
    get_self_path(self_path, sizeof(self_path));

    bool granted = CGRequestScreenCaptureAccess();
    printf("Binary path: %s\n", self_path);
    if (granted) {
        printf("Screen Recording permission is already granted.\n");
        return 0;
    }
    printf("Requested Screen Recording permission.\n");
    printf("Next steps:\n");
    printf("  1. Open System Settings > Privacy & Security > Screen & System Audio Recording.\n");
    printf("  2. Enable \"%s\" (%s).\n", APP_NAME, self_path);
    printf("  3. Start or restart the LaunchAgent:\n");
    printf("       launchctl kickstart -k gui/$(id -u)/com.arthaxllc.displaylink-quiet-launcher\n");
    return 0;
}

static int daemonize_self(void) {
    pid_t pid = fork();
    if (pid < 0) {
        fprintf(stderr, "%s: fork failed: %s\n", APP_NAME, strerror(errno));
        return -1;
    }
    if (pid > 0) {
        /* Parent exits cleanly so caller returns immediately. */
        _exit(0);
    }

    if (setsid() < 0 && errno != EPERM) {
        fprintf(stderr, "%s: setsid failed: %s\n", APP_NAME, strerror(errno));
        return -1;
    }

    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        dup2(devnull, STDIN_FILENO);
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        if (devnull > STDERR_FILENO) {
            close(devnull);
        }
    }
    return 0;
}

static int launch_and_supervise(const char *target_path, char *const target_argv[], bool daemonize) {
    if (daemonize) {
        if (daemonize_self() != 0) {
            return 1;
        }
    } else {
        /*
         * Ensure we are a session leader so replayd attributes the child's
         * ScreenCaptureKit capture to this non-LaunchServices CLI binary.
         * Under launchd we are already a session leader, so setsid() returns EPERM.
         */
        if (setsid() < 0 && errno != EPERM) {
            fprintf(stderr, "%s: warning: setsid failed: %s\n", APP_NAME, strerror(errno));
        }
    }

    install_signal_handlers();

    sigset_t block_set, old_set;
    sigemptyset(&block_set);
    sigaddset(&block_set, SIGTERM);
    sigaddset(&block_set, SIGINT);
    sigaddset(&block_set, SIGHUP);
    sigprocmask(SIG_BLOCK, &block_set, &old_set);

    pid_t child = fork();
    if (child < 0) {
        sigprocmask(SIG_SETMASK, &old_set, NULL);
        fprintf(stderr, "%s: fork failed: %s\n", APP_NAME, strerror(errno));
        return 1;
    }

    if (child == 0) {
        /* Restore default signal handlers and mask in the child before execv. */
        signal(SIGTERM, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        sigprocmask(SIG_SETMASK, &old_set, NULL);

        execv(target_path, target_argv);
        fprintf(stderr, "%s: execv(%s) failed: %s\n", APP_NAME, target_path, strerror(errno));
        _exit(127);
    }

    g_child_pid = child;
    sigprocmask(SIG_SETMASK, &old_set, NULL);

    int status = 0;
    for (;;) {
        pid_t waited = waitpid(child, &status, 0);
        if (waited < 0) {
            if (errno == EINTR) {
                continue;
            }
            fprintf(stderr, "%s: waitpid failed: %s\n", APP_NAME, strerror(errno));
            return 1;
        }
        break;
    }

    g_child_pid = 0;

    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    if (WIFSIGNALED(status)) {
        return 128 + WTERMSIG(status);
    }
    return 1;
}

int main(int argc, char *argv[]) {
    bool daemonize = false;
#ifdef ALLOW_TEST_TARGET
    const char *test_target = NULL;
    int test_target_idx = -1;
#endif

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(stdout);
            return 0;
        }
        if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-v") == 0) {
            printf("%s %s\n", APP_NAME, APP_VERSION);
            return 0;
        }
        if (strcmp(argv[i], "--check") == 0) {
            return cmd_check();
        }
        if (strcmp(argv[i], "--request-permission") == 0) {
            return cmd_request_permission();
        }
        if (strcmp(argv[i], "--daemonize") == 0) {
            daemonize = true;
            continue;
        }
#ifdef ALLOW_TEST_TARGET
        if (strcmp(argv[i], "--verify-target") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "%s: --verify-target requires a path\n", APP_NAME);
                return 64;
            }
            char err_buf[512] = {0};
            if (verify_displaylink_binary(argv[i + 1], err_buf, sizeof(err_buf))) {
                printf("OK: %s\n", argv[i + 1]);
                return 0;
            }
            fprintf(stderr, "FAIL: %s\n", err_buf);
            return 3;
        }
        if (strcmp(argv[i], "--test-target") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "%s: --test-target requires a path\n", APP_NAME);
                return 64;
            }
            test_target = argv[i + 1];
            test_target_idx = i + 1;
            break;
        }
#endif
        fprintf(stderr, "%s: unknown option: %s\n", APP_NAME, argv[i]);
        print_usage(stderr);
        return 64;
    }

#ifdef ALLOW_TEST_TARGET
    if (test_target != NULL) {
        return launch_and_supervise(test_target, &argv[test_target_idx], daemonize);
    }
#endif

    if (!CGPreflightScreenCaptureAccess()) {
        char self_path[PATH_MAX];
        get_self_path(self_path, sizeof(self_path));
        fprintf(stderr,
                "%s: Screen Recording permission is not granted.\n"
                "Run: %s --request-permission\n"
                "Then enable it in System Settings > Privacy & Security > Screen & System Audio Recording.\n",
                APP_NAME, self_path);
        return 2;
    }

    char err_buf[512] = {0};
    if (!verify_displaylink_binary(DISPLAYLINK_BIN_PATH, err_buf, sizeof(err_buf))) {
        fprintf(stderr, "%s: DisplayLink verification failed: %s\n", APP_NAME, err_buf);
        return 3;
    }

    char *const dl_argv[] = {
        (char *)DISPLAYLINK_BIN_PATH,
        NULL,
    };
    return launch_and_supervise(DISPLAYLINK_BIN_PATH, dl_argv, daemonize);
}
