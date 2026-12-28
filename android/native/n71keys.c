/*
 * n71keys - translate the iPhone 6s gpio-keys into an Android keyboard.
 *
 * Home (short) -> HOME, Home held 500 ms -> APP_SWITCH (recents), then no
 * HOME on release. Volume, mute and Power pass through at once. The raw
 * gpio-keys node is grabbed, so Android sees only this virtual device.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define LONG_MS 500

static volatile sig_atomic_t stop_flag;

static void on_signal(int sig)
{
    (void)sig;
    stop_flag = 1;
}

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int find_gpio_keys(void)
{
    char path[64], name[128];
    for (int i = 0; i < 32 && !stop_flag; i++) {
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0)
            continue;
        memset(name, 0, sizeof(name));
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) >= 0 &&
            (strstr(name, "gpio-keys") || strstr(name, "gpio_keys"))) {
            fprintf(stderr, "n71keys: %s is %s\n", path, name);
            return fd;
        }
        close(fd);
    }
    return -1;
}

static int make_uinput(void)
{
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        perror("n71keys: open /dev/uinput");
        return -1;
    }
    const int keys[] = { KEY_HOMEPAGE, KEY_APPSELECT, KEY_VOLUMEUP,
                         KEY_VOLUMEDOWN, KEY_POWER, KEY_MUTE };
    if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 || ioctl(fd, UI_SET_EVBIT, EV_SYN) < 0)
        goto fail;
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++)
        if (ioctl(fd, UI_SET_KEYBIT, keys[i]) < 0)
            goto fail;

    struct uinput_user_dev u;
    memset(&u, 0, sizeof(u));
    snprintf(u.name, sizeof(u.name), "n71-keys");
    u.id.bustype = BUS_HOST;
    u.id.vendor = 0x05ac;
    u.id.product = 0x6e01;
    u.id.version = 1;
    if (write(fd, &u, sizeof(u)) != (ssize_t)sizeof(u))
        goto fail;
    if (ioctl(fd, UI_DEV_CREATE) < 0)
        goto fail;
    usleep(150000);
    return fd;
fail:
    perror("n71keys: uinput setup");
    close(fd);
    return -1;
}

static void emit(int fd, uint16_t type, uint16_t code, int32_t value)
{
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = value;
    if (write(fd, &ev, sizeof(ev)) < 0)
        perror("n71keys: write");
    if (type != EV_SYN) {
        memset(&ev, 0, sizeof(ev));
        ev.type = EV_SYN;
        ev.code = SYN_REPORT;
        ev.value = 0;
        if (write(fd, &ev, sizeof(ev)) < 0)
            perror("n71keys: write syn");
    }
}

int main(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int evfd = -1;
    while (!stop_flag && evfd < 0) {
        evfd = find_gpio_keys();
        if (evfd < 0)
            usleep(200000);
    }
    if (evfd < 0)
        return 1;
    if (ioctl(evfd, EVIOCGRAB, 1) < 0) {
        perror("n71keys: EVIOCGRAB");
        return 1;
    }
    int ufd = make_uinput();
    if (ufd < 0) {
        ioctl(evfd, EVIOCGRAB, 0);
        return 1;
    }
    fprintf(stderr, "n71keys: ready\n");

    int home_down = 0, long_sent = 0;
    long long home_at = 0;

    while (!stop_flag) {
        int timeout = -1;
        if (home_down && !long_sent) {
            long long left = home_at + LONG_MS - now_ms();
            timeout = left > 0 ? (int)left : 0;
        }
        struct pollfd p = { .fd = evfd, .events = POLLIN };
        int r = poll(&p, 1, timeout);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            perror("n71keys: poll");
            break;
        }
        if (home_down && !long_sent && now_ms() - home_at >= LONG_MS) {
            /* Long press: recent apps once; swallow the later release. */
            emit(ufd, EV_KEY, KEY_APPSELECT, 1);
            emit(ufd, EV_KEY, KEY_APPSELECT, 0);
            long_sent = 1;
        }
        if (r == 0)
            continue;
        if (p.revents & (POLLERR | POLLHUP | POLLNVAL)) {
            fprintf(stderr, "n71keys: input device went away\n");
            break;
        }
        struct input_event ev;
        ssize_t n;
        while ((n = read(evfd, &ev, sizeof(ev))) == (ssize_t)sizeof(ev)) {
            if (ev.type != EV_KEY)
                continue;
            if (ev.code == KEY_HOMEPAGE || ev.code == KEY_HOME) {
                if (ev.value == 1) {
                    home_down = 1;
                    long_sent = 0;
                    home_at = now_ms();
                } else if (ev.value == 0) {
                    if (home_down && !long_sent) {
                        emit(ufd, EV_KEY, KEY_HOMEPAGE, 1);
                        emit(ufd, EV_KEY, KEY_HOMEPAGE, 0);
                    }
                    home_down = 0;
                    long_sent = 0;
                }
                continue;
            }
            if (ev.code == KEY_VOLUMEUP || ev.code == KEY_VOLUMEDOWN ||
                ev.code == KEY_POWER || ev.code == KEY_MUTE) {
                emit(ufd, EV_KEY, ev.code, ev.value);
                continue;
            }
            /* No physical Back on the 6s: drop any other key. */
        }
    }

    ioctl(ufd, UI_DEV_DESTROY);
    close(ufd);
    ioctl(evfd, EVIOCGRAB, 0);
    close(evfd);
    return 0;
}
