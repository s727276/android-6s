/*
 * n71bt - bridge Cuttlefish's IDC-framed Bluetooth serial to the kernel hci0
 * user channel.
 *
 * The Cuttlefish Bluetooth HAL opens vendor.ser.bt-uart (set to /dev/n71bt)
 * and reads/writes [IDC byte][HCI packet], where IDC 1..5 are the H4 packet
 * types. Linux HCI_CHANNEL_USER uses the same [H4 byte][HCI packet] form on
 * its socket. This daemon creates a PTY at /dev/n71bt and copies complete
 * packets both ways.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#ifndef AF_BLUETOOTH
#define AF_BLUETOOTH 31
#endif
#define BTPROTO_HCI 1
#define HCI_CHANNEL_USER 1
#define HCIDEVDOWN _IOW('H', 202, int)

struct sockaddr_hci {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

#define PKT_BUF 65536
#define IDC_CMD 1
#define IDC_ACL 2
#define IDC_SCO 3
#define IDC_EVENT 4
#define IDC_ISO 5

static volatile sig_atomic_t stop_flag;

static void on_signal(int sig)
{
    (void)sig;
    stop_flag = 1;
}

/* Total frame length from the first bytes, including the type byte.
 * Returns 0 if more bytes are needed, -1 for an unknown type. */
static int frame_len(const uint8_t *b, size_t n)
{
    switch (b[0]) {
    case IDC_CMD:
        return n >= 4 ? 4 + b[3] : 0;
    case IDC_ACL:
        return n >= 5 ? 5 + (b[3] | (b[4] << 8)) : 0;
    case IDC_SCO:
        return n >= 4 ? 4 + b[3] : 0;
    case IDC_EVENT:
        return n >= 3 ? 3 + b[2] : 0;
    case IDC_ISO:
        return n >= 5 ? 5 + ((b[3] | (b[4] << 8)) & 0x3fff) : 0;
    default:
        return -1;
    }
}

static int write_all(int fd, const uint8_t *p, size_t n)
{
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

/* Move complete frames from buf to out. from_hal limits types to what the
 * HAL may send (no events). Returns bytes left in buf. */
static size_t pump(uint8_t *buf, size_t len, int out, int from_hal)
{
    size_t off = 0;
    while (off < len) {
        int total = frame_len(buf + off, len - off);
        if (total < 0) {
            /* Resynchronise: drop the bad byte. */
            off++;
            continue;
        }
        if (total == 0 || (size_t)total > len - off)
            break;
        uint8_t type = buf[off];
        if (from_hal && type != IDC_CMD && type != IDC_ACL &&
            type != IDC_SCO && type != IDC_ISO) {
            off += (size_t)total;
            continue;
        }
        if (!from_hal && type != IDC_ACL && type != IDC_SCO &&
            type != IDC_EVENT && type != IDC_ISO) {
            off += (size_t)total;
            continue;
        }
        if (write_all(out, buf + off, (size_t)total) < 0)
            break;
        off += (size_t)total;
    }
    if (off && off < len)
        memmove(buf, buf + off, len - off);
    return len - off;
}

static int open_user_channel(void)
{
    for (int tries = 0; tries < 300 && !stop_flag; tries++) {
        if (access("/sys/class/bluetooth/hci0", F_OK) != 0) {
            usleep(200000);
            continue;
        }
        int ctl = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
        if (ctl < 0) {
            perror("n71bt: HCI control socket");
            usleep(500000);
            continue;
        }
        /* The kernel must be down before its user channel can be bound. */
        if (ioctl(ctl, HCIDEVDOWN, 0) < 0 && errno != EALREADY && errno != ENODEV)
            perror("n71bt: HCIDEVDOWN");
        close(ctl);
        usleep(200000);

        int fd = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
        if (fd < 0) {
            perror("n71bt: HCI socket");
            usleep(500000);
            continue;
        }
        struct sockaddr_hci a;
        memset(&a, 0, sizeof(a));
        a.hci_family = AF_BLUETOOTH;
        a.hci_dev = 0;
        a.hci_channel = HCI_CHANNEL_USER;
        if (bind(fd, (struct sockaddr *)&a, sizeof(a)) == 0) {
            fprintf(stderr, "n71bt: hci0 user channel open\n");
            return fd;
        }
        if (errno != EBUSY && errno != EALREADY)
            perror("n71bt: bind HCI_CHANNEL_USER");
        close(fd);
        usleep(500000);
    }
    return -1;
}

static int make_pty(void)
{
    int master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (master < 0) {
        perror("n71bt: posix_openpt");
        return -1;
    }
    if (grantpt(master) < 0 || unlockpt(master) < 0) {
        perror("n71bt: grantpt/unlockpt");
        close(master);
        return -1;
    }
    char *name = ptsname(master);
    if (!name) {
        perror("n71bt: ptsname");
        close(master);
        return -1;
    }
    struct termios t;
    if (tcgetattr(master, &t) == 0) {
        cfmakeraw(&t);
        t.c_cflag |= CLOCAL | CREAD;
        t.c_cc[VMIN] = 1;
        t.c_cc[VTIME] = 0;
        tcsetattr(master, TCSANOW, &t);
    }
    chmod(name, 0666);
    unlink("/dev/n71bt");
    if (symlink(name, "/dev/n71bt") < 0) {
        perror("n71bt: symlink /dev/n71bt");
        close(master);
        return -1;
    }
    fprintf(stderr, "n71bt: %s -> /dev/n71bt\n", name);
    return master;
}

int main(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int master = make_pty();
    if (master < 0)
        return 1;
    int hci = open_user_channel();
    if (hci < 0) {
        fprintf(stderr, "n71bt: hci0 not available\n");
        unlink("/dev/n71bt");
        close(master);
        return 1;
    }

    uint8_t *from_hal = malloc(PKT_BUF), *from_hci = malloc(PKT_BUF);
    if (!from_hal || !from_hci)
        return 1;
    size_t n_hal = 0, n_hci = 0;

    while (!stop_flag) {
        struct pollfd p[2] = {
            { .fd = hci, .events = POLLIN },
            { .fd = master, .events = POLLIN },
        };
        int r = poll(p, 2, 500);
        if (r < 0) {
            if (errno == EINTR)
                continue;
            perror("n71bt: poll");
            break;
        }
        if (p[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            fprintf(stderr, "n71bt: HCI socket closed\n");
            break;
        }
        if (p[0].revents & POLLIN) {
            ssize_t got = read(hci, from_hci + n_hci, PKT_BUF - n_hci);
            if (got > 0) {
                n_hci += (size_t)got;
                n_hci = pump(from_hci, n_hci, master, 0);
            } else if (got < 0 && errno != EINTR && errno != EAGAIN) {
                perror("n71bt: read hci");
                break;
            }
        }
        if (p[1].revents & POLLIN) {
            ssize_t got = read(master, from_hal + n_hal, PKT_BUF - n_hal);
            if (got > 0) {
                n_hal += (size_t)got;
                n_hal = pump(from_hal, n_hal, hci, 1);
            } else if (got < 0 && errno != EINTR && errno != EAGAIN) {
                /* EIO until the HAL opens the slave side: wait for it. */
                usleep(100000);
                n_hal = 0;
            }
        }
        if (p[1].revents & (POLLHUP | POLLERR)) {
            /* HAL closed its end; keep the PTY for the next open. */
            n_hal = 0;
            usleep(100000);
        }
    }

    unlink("/dev/n71bt");
    close(hci);
    close(master);
    return 0;
}
