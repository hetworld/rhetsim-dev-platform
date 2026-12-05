/* K230 AI harness: a user-mode MMZ replacement.
 *
 * The nncase RT-Smart runtime allocates shared tensors through the vendor
 * MMZ API.  The vendor kernel carves MMZ out of DDR at 0x1000_0000 (the
 * official K230 Linux memory node ends at 0x0fff_f000), so the harness maps
 * the same physical window through /dev/mem and hands out page-aligned
 * blocks from a bump arena.  The virt<->phys relationship is an identity
 * offset, which lets the harness report physical addresses for tensor
 * dumps.
 */
#include "mmz_shim.h"

#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

#define MMZ_BASE 0x10000000ULL
#define MMZ_SIZE (64ULL * 1024 * 1024)
#define SCRATCH_BASE (MMZ_BASE + MMZ_SIZE)
#define SCRATCH_SIZE (8ULL * 1024 * 1024)
#define MAP_SIZE (MMZ_SIZE + SCRATCH_SIZE)
/* The nncase K230 runtime hands the KPU the low 32 bits of a shared
 * buffer's virtual address, so the mapping must satisfy
 * (virt & 0xffffffff) == phys.  Map the arena at 4 GiB + MMZ_BASE: user
 * virtual addresses start at 4 GiB and the low half then equals the
 * physical address. */
#define MMZ_VA_BASE (0x100000000ULL + MMZ_BASE)

typedef unsigned long k_u64;
typedef int k_s32;
typedef unsigned int k_u32;
typedef char k_char;

static unsigned char *g_arena;
static uint64_t g_used;
static uint64_t g_high;

static int arena_init(void) {
    if (g_arena)
        return 0;
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) {
        printf("AI_ERROR mmz open /dev/mem\n");
        return -1;
    }
    void *p = mmap((void *)(uintptr_t)MMZ_VA_BASE, MAP_SIZE,
                   PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)MMZ_BASE);
    close(fd);
    if (p == MAP_FAILED || p != (void *)(uintptr_t)MMZ_VA_BASE) {
        printf("AI_ERROR mmz mmap 0x%llx -> %p (want %p)\n", MMZ_BASE, p,
               (void *)(uintptr_t)MMZ_VA_BASE);
        return -1;
    }
    g_arena = (unsigned char *)p;
    g_used = 0;
    g_high = 0;
    return 0;
}

k_s32 kd_mpi_sys_mmz_alloc_cached(k_u64 *phy_addr, void **virt_addr,
                                  const k_char *mmb, const k_char *zone,
                                  k_u32 len) {
    (void)mmb;
    (void)zone;
    if (!len || arena_init() != 0)
        return -1;
    uint64_t off = (g_used + 0xfffULL) & ~0xfffULL;
    uint64_t aligned = ((uint64_t)len + 0xfffULL) & ~0xfffULL;
    if (off + aligned > MMZ_SIZE) {
        printf("AI_ERROR mmz exhausted need=%u used=%llu\n", len,
               (unsigned long long)g_used);
        return -1;
    }
    g_used = off + aligned;
    if (g_used > g_high)
        g_high = g_used;
    *virt_addr = g_arena + off;
    *phy_addr = (k_u64)(MMZ_BASE + off);
    printf("AI_MMZ alloc phys=0x%llx bytes=%u\n",
           (unsigned long long)*phy_addr, len);
    return 0;
}

k_s32 kd_mpi_sys_mmz_flush_cache(k_u64 phy_addr, void *virt_addr, k_u32 size) {
    (void)phy_addr;
    (void)virt_addr;
    (void)size;
    return 0;
}

k_s32 kd_mpi_sys_mmz_free(k_u64 phy_addr, void *virt_addr) {
    (void)phy_addr;
    (void)virt_addr;
    return 0;
}

unsigned long long mmz_shim_phys(const void *virt) {
    if (!g_arena || !virt)
        return 0;
    uintptr_t base = (uintptr_t)g_arena;
    uintptr_t p = (uintptr_t)virt;
    if (p < base || p >= base + MAP_SIZE)
        return 0;
    return MMZ_BASE + (p - base);
}

unsigned long long mmz_shim_base(void) { return MMZ_BASE; }
unsigned long long mmz_shim_size(void) { return MMZ_SIZE; }
unsigned long long mmz_shim_scratch_base(void) { return SCRATCH_BASE; }
unsigned long long mmz_shim_scratch_size(void) { return SCRATCH_SIZE; }
void *mmz_shim_scratch_ptr(void) {
    if (arena_init() != 0)
        return 0;
    return g_arena + MMZ_SIZE;
}
