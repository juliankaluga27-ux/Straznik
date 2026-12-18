// szhelper – pomocnik Strażnika z uprawnieniami roota (setuid, ustawiane w postinst).
// Uruchamia go wyłącznie SpringBoard (tweak Strażnik) i tylko z kilkoma poleceniami:
// apt-get update / install / dist-upgrade / remove, apt-cache search, lista aktualizacji,
// restart SpringBoardu i restart iPada. Nazwy pakietów są ściśle sprawdzane.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/stat.h>

extern int proc_pidpath(int pid, void *buffer, unsigned int buffersize);

#define SPRINGBOARD "/System/Library/CoreServices/SpringBoard.app/SpringBoard"
#define APT_GET "/usr/bin/apt-get"
#define APT_CACHE "/usr/bin/apt-cache"
#define LOG_PATH "/var/mobile/Library/Logs/straznik-apt.log"

// Pakietów systemowych i samego Strażnika nie da się usunąć zdalnie.
static const char *PROTECTED[] = {
    "pl.juliankaluga.straznik", "cydia", "cydia-lproj", "mobilesubstrate", "com.saurik.substrate.safemode",
    "apt7", "apt7-lib", "apt7-key", "dpkg", "firmware", "base", "bash", "coreutils", "coreutils-bin",
    "uikittools", "preferenceloader", "darwintools", "system-cmds", "shell-cmds", "openssl", "gnupg",
    "com.saurik.patcyh", "org.thebigboss.repo.icons", NULL
};

static int logfd = -1;

static void out(const char *s) {
    size_t n = strlen(s);
    if (write(1, s, n) < 0) { /* SpringBoard mógł się zrestartować – piszemy dalej do logu */ }
    if (logfd >= 0 && write(logfd, s, n) < 0) {}
}

static int valid_pkg(const char *s) {
    size_t n = strlen(s);
    if (n < 2 || n > 100) return 0;
    if (!((s[0] >= 'a' && s[0] <= 'z') || (s[0] >= '0' && s[0] <= '9'))) return 0;
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '+' || c == '-')) return 0;
    }
    return 1;
}

static int valid_term(const char *s) {
    size_t n = strlen(s);
    if (n < 2 || n > 40) return 0;
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '+' || c == '-' || c == ' ')) return 0;
    }
    return 1;
}

static int is_protected(const char *p) {
    for (int i = 0; PROTECTED[i]; i++) if (!strcmp(PROTECTED[i], p)) return 1;
    return 0;
}

// Uruchamia program; wyjście idzie do SpringBoardu (stdout) i do logu.
static int run(char *const argv[]) {
    int fds[2];
    if (pipe(fds)) return 127;
    pid_t pid = fork();
    if (pid < 0) return 127;
    if (pid == 0) {
        dup2(fds[1], 1); dup2(fds[1], 2);
        close(fds[0]); close(fds[1]);
        execv(argv[0], argv);
        _exit(127);
    }
    close(fds[1]);
    char buf[4096];
    ssize_t r;
    while ((r = read(fds[0], buf, sizeof buf - 1)) > 0) { buf[r] = 0; out(buf); }
    close(fds[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : 128;
}

static int need_apt(void) {
    if (access(APT_GET, X_OK)) {
        out("BŁĄD: brak apt-get. Zainstaluj w Cydii pakiet „APT 0.7 Strict” (apt7).\n");
        return 0;
    }
    return 1;
}

static void stop_cydia(void) {
    char *k[] = { "/usr/bin/killall", "-9", "Cydia", NULL };
    if (!access(k[0], X_OK)) run(k);
}

static int configure_pending(void) {
    char *a[] = { "/usr/bin/dpkg", "--configure", "-a", NULL };
    return run(a);
}

#define APT_OPTS "-y", "--force-yes", "-o", "Dpkg::Options::=--force-confdef", "-o", "Dpkg::Options::=--force-confold"

int main(int argc, char **argv) {
    char parent[1024] = {0};
    if (proc_pidpath(getppid(), parent, sizeof parent) <= 0 || strcmp(parent, SPRINGBOARD)) {
        fprintf(stderr, "szhelper: może go uruchomić tylko SpringBoard.\n");
        return 77;
    }
    if (setgid(0) || setuid(0)) {
        fprintf(stderr, "szhelper: brak uprawnień roota (przeinstaluj Strażnika).\n");
        return 78;
    }
    signal(SIGPIPE, SIG_IGN); // restart SpringBoardu w trakcie nie przerywa instalacji
    signal(SIGHUP, SIG_IGN);
    setsid();
    setenv("PATH", "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", 1);
    setenv("DEBIAN_FRONTEND", "noninteractive", 1);
    setenv("HOME", "/var/root", 1);
    if (argc < 2) return 64;
    const char *cmd = argv[1];

    if (!strcmp(cmd, "respring")) {
        char *a[] = { "/usr/bin/killall", "-9", "SpringBoard", NULL };
        execv(a[0], a);
        return 127;
    }
    if (!strcmp(cmd, "reboot")) {
        sync();
        char *a[] = { "/sbin/reboot", NULL };
        execv(a[0], a);
        return 127;
    }

    mkdir("/var/mobile/Library/Logs", 0755);
    logfd = open(LOG_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (logfd >= 0) fchown(logfd, 501, 501);

    if (!strcmp(cmd, "search")) {
        if (argc != 3 || !valid_term(argv[2])) { out("BŁĄD: zła fraza wyszukiwania.\n"); return 65; }
        if (access(APT_CACHE, X_OK)) { out("BŁĄD: brak apt-cache.\n"); return 69; }
        char *a[] = { APT_CACHE, "search", argv[2], NULL };
        return run(a);
    }
    if (!need_apt()) return 69;
    if (!strcmp(cmd, "update")) {
        char *a[] = { APT_GET, "update", NULL };
        stop_cydia();
        return run(a);
    }
    if (!strcmp(cmd, "upgradable")) {
        char *a[] = { APT_GET, "-s", "-u", "dist-upgrade", NULL };
        return run(a);
    }
    if (!strcmp(cmd, "upgrade")) {
        stop_cydia();
        configure_pending();
        char *a[] = { APT_GET, APT_OPTS, "dist-upgrade", NULL };
        return run(a);
    }
    if (!strcmp(cmd, "install") || !strcmp(cmd, "remove")) {
        int remove = !strcmp(cmd, "remove");
        if (argc < 3 || argc > 12) { out("BŁĄD: podaj od 1 do 10 pakietów.\n"); return 65; }
        char *a[32];
        int n = 0;
        a[n++] = APT_GET;
        const char *opts[] = { APT_OPTS };
        for (unsigned i = 0; i < sizeof opts / sizeof opts[0]; i++) a[n++] = (char *)opts[i];
        a[n++] = remove ? "remove" : "install";
        for (int i = 2; i < argc; i++) {
            if (!valid_pkg(argv[i])) { out("BŁĄD: zła nazwa pakietu.\n"); return 65; }
            if (remove && is_protected(argv[i])) { out("BŁĄD: tego pakietu nie można usunąć zdalnie.\n"); return 66; }
            a[n++] = argv[i];
        }
        a[n] = NULL;
        stop_cydia();
        configure_pending();
        return run(a);
    }
    out("BŁĄD: nieznane polecenie.\n");
    return 64;
}
