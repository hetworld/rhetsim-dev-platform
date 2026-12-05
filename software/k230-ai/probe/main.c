// K230 KPU / AI2D register-handshake probe (K3.0).
//
// Runs as an RT-Smart user program. It exercises the same path as the nncase
// K230 runtime: map /dev/mem at the accelerator windows, program the KPU
// control/status handshake, trigger an AI2D job, and poll the vendor drivers.
// It also checks that the KPU L2 and shared SRAM windows are writable.
//
// Build: riscv64-unknown-linux-musl-gcc -static -O2 -o probe.elf main.c
// Run:   msh /> /bin/probe.elf

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define GNNE_BASE 0x80400000UL
#define L2_BASE 0x80000000UL
#define SRAM_BASE 0x80200000UL
#define MAP_SIZE 0x1000UL

#define GNNE_START_PC 0x100
#define GNNE_END_PC 0x104
#define GNNE_BREAK_PC 0x108
#define GNNE_CTRL 0x128
#define GNNE_STATUS 0x130

#define GNNE_CTRL_ENABLE 0x0000000900000009ULL
#define GNNE_CTRL_DISABLE 0x0000000100000000ULL
#define GNNE_CTRL_INTR_CLEAR 0x0000000400000004ULL

#define AI2D_BASE_OFF 0xC00
#define AI2D_CALC_ENABLE 0x8C
#define AI2D_INTR_NUM 0x90
#define AI2D_INTR_CLEAR 0xA0

static volatile uint8_t *accel;
static volatile uint8_t *l2;
static volatile uint8_t *sram;

static int map_phys(unsigned long paddr, size_t size, volatile uint8_t **out) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        printf("PROBE: open /dev/mem failed (%d)\n", errno);
        return -1;
    }
    void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, paddr);
    close(fd);
    if (p == MAP_FAILED) {
        printf("PROBE: mmap 0x%lx failed (%d)\n", paddr, errno);
        return -1;
    }
    *out = (volatile uint8_t *)p;
    return 0;
}

static inline uint32_t rd32(volatile uint8_t *base, unsigned off) {
    return *(volatile uint32_t *)(base + off);
}

static inline void wr32(volatile uint8_t *base, unsigned off, uint32_t value) {
    *(volatile uint32_t *)(base + off) = value;
}

static inline uint64_t rd64(volatile uint8_t *base, unsigned off) {
    return *(volatile uint64_t *)(base + off);
}

static inline void wr64(volatile uint8_t *base, unsigned off, uint64_t value) {
    *(volatile uint64_t *)(base + off) = value;
}

static int probe_memory(void) {
    const int len = 256;
    for (int i = 0; i < len; i++) {
        l2[i] = (uint8_t)(i * 7 + 1);
        sram[i] = (uint8_t)(i * 13 + 3);
    }
    for (int i = 0; i < len; i++) {
        if (l2[i] != (uint8_t)(i * 7 + 1) || sram[i] != (uint8_t)(i * 13 + 3)) {
            printf("SRAM: mismatch at %d (l2=%u sram=%u)\n", i, l2[i], sram[i]);
            printf("SRAM: probe FAIL\n");
            return -1;
        }
    }
    printf("SRAM: probe PASS\n");
    return 0;
}

static int probe_kpu(void) {
    int fd = open("/dev/gnne_device", O_RDWR);
    if (fd < 0) {
        printf("KPU: open /dev/gnne_device failed (%d)\n", errno);
        return -1;
    }

    uint64_t status = rd64(accel, GNNE_STATUS);
    if (((status >> 14) & 3) != 0) {
        printf("KPU: not idle at entry (status=0x%llx)\n",
               (unsigned long long)status);
        close(fd);
        return -1;
    }

    // Clear any stale completion, then start a trivially short program range.
    wr64(accel, GNNE_CTRL, GNNE_CTRL_INTR_CLEAR);
    wr32(accel, GNNE_START_PC, 0);
    wr32(accel, GNNE_END_PC, 4);
    wr32(accel, GNNE_BREAK_PC, 0);
    wr64(accel, GNNE_CTRL, GNNE_CTRL_ENABLE);

    struct pollfd pfd = {.fd = fd, .events = POLLIN, .revents = 0};
    int rc = poll(&pfd, 1, 2000);
    status = rd64(accel, GNNE_STATUS);
    printf("KPU: poll=%d status=0x%llx work=%llu\n",
           rc,
           (unsigned long long)status,
           (unsigned long long)((status >> 14) & 3));

    // The driver acknowledges the interrupt and re-arms; disable the unit so
    // the next probe starts from a known state.
    wr64(accel, GNNE_CTRL, GNNE_CTRL_INTR_CLEAR);
    wr64(accel, GNNE_CTRL, GNNE_CTRL_DISABLE);
    close(fd);

    if (rc <= 0) {
        printf("KPU: poll timeout\n");
        printf("KPU: probe FAIL\n");
        return -1;
    }
    printf("KPU: probe PASS\n");
    return 0;
}

static int probe_ai2d(void) {
    int fd = open("/dev/ai_2d_device", O_RDWR);
    if (fd < 0) {
        printf("AI2D: open /dev/ai_2d_device failed (%d)\n", errno);
        return -1;
    }

    // The last 128-bit register carries calc_enable in bit 31. The AI2D
    // window starts at 0x8040_0C00 inside the same /dev/mem mapping.
    wr32(accel, AI2D_BASE_OFF + AI2D_CALC_ENABLE, 0x80000000U);

    struct pollfd pfd = {.fd = fd, .events = POLLIN, .revents = 0};
    int rc = poll(&pfd, 1, 2000);
    uint16_t intr =
        *(volatile uint16_t *)(accel + AI2D_BASE_OFF + AI2D_INTR_NUM);
    printf("AI2D: poll=%d intr_num=%u\n", rc, (unsigned)intr);
    close(fd);

    if (rc <= 0) {
        printf("AI2D: poll timeout\n");
        printf("AI2D: probe FAIL\n");
        return -1;
    }
    // The functional model rejects this empty configuration with the
    // write-exception code (2); a completed handshake is what the probe
    // checks, so accept the normal and exception codes but not a timeout.
    if (intr == 1) {
        printf("AI2D: probe FAIL (watchdog timeout)\n");
        return -1;
    }
    printf("AI2D: probe PASS (intr_num=%u)\n", (unsigned)intr);
    return 0;
}

int main(void) {
    printf("PROBE: K230 KPU/AI2D handshake probe\n");
    if (map_phys(GNNE_BASE, MAP_SIZE, &accel) != 0 ||
        map_phys(L2_BASE, MAP_SIZE, &l2) != 0 ||
        map_phys(SRAM_BASE, MAP_SIZE, &sram) != 0) {
        return 1;
    }

    int ok = 1;
    ok &= probe_memory() == 0;
    ok &= probe_kpu() == 0;
    ok &= probe_ai2d() == 0;

    printf("PROBE: %s\n", ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
