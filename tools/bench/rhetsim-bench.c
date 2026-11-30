// SPDX-License-Identifier: Apache-2.0
//
// RhetSim integer benchmark: an original Dhrystone/CoreMark-style workload.
//
// It is a freestanding static RV64 program (no libc, no dynamic loader) so the
// same binary can be built by the CI cross compiler without the optional musl
// sysroot. Each worker runs the same deterministic workload; the checksum must
// match across workers and against tools/bench/selftest.expected.
//
// Usage:
//   rhetsim-bench selftest
//   rhetsim-bench run <iterations> <worker_id>
//
// Markers (one write per line):
//   RHETSIM_BENCH_SELFTEST ok=<0|1> checksum=<16 hex> iterations=<n>
//   RHETSIM_BENCH_BEGIN id=<id> iterations=<n> cpu=<cpu|-1>
//   RHETSIM_BENCH_DONE<id> checksum=<16 hex> guest_ns=<n> iters=<n> cpu=<cpu|-1>

#include <stddef.h>
#include <stdint.h>

#define SYS_WRITE 64
#define SYS_CLOCK_GETTIME 113
#define SYS_GETCPU 168
#define CLOCK_MONOTONIC 1

#ifndef BENCH_SELFTEST_ITERS
#define BENCH_SELFTEST_ITERS 25000ULL
#endif
#ifndef BENCH_SELFTEST_EXPECTED
#define BENCH_SELFTEST_EXPECTED 0ULL
#endif

#define TABLE_SIZE 1024
#define CHASE_SIZE 512
#define BUF_SIZE 64
#define MAX_WORKERS 64

struct timespec {
    int64_t tv_sec;
    int64_t tv_nsec;
};

static long syscall3(long number, long arg0, long arg1, long arg2)
{
    register long a0 asm("a0") = arg0;
    register long a1 asm("a1") = arg1;
    register long a2 asm("a2") = arg2;
    register long a7 asm("a7") = number;
    asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    return a0;
}

static long sys_write(int fd, const void *buf, size_t len)
{
    return syscall3(SYS_WRITE, fd, (long)buf, (long)len);
}

static int sys_clock_gettime(struct timespec *ts)
{
    register long a0 asm("a0") = CLOCK_MONOTONIC;
    register long a1 asm("a1") = (long)ts;
    register long a7 asm("a7") = SYS_CLOCK_GETTIME;
    asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a7) : "memory");
    return (int)a0;
}

static int sys_getcpu(void)
{
    unsigned cpu = 0;
    unsigned node = 0;
    register long a0 asm("a0") = (long)&cpu;
    register long a1 asm("a1") = (long)&node;
    register long a2 asm("a2") = 0;
    register long a7 asm("a7") = SYS_GETCPU;
    asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
    if (a0 != 0) {
        return -1;
    }
    return (int)cpu;
}

// Freestanding stubs: the compiler may lower aggregate copies or clears to
// these even with -fno-builtin.
void *memcpy(void *dst, const void *src, size_t len)
{
    uint8_t *d = dst;
    const uint8_t *s = src;
    while (len--) {
        *d++ = *s++;
    }
    return dst;
}

void *memset(void *dst, int value, size_t len)
{
    uint8_t *d = dst;
    while (len--) {
        *d++ = (uint8_t)value;
    }
    return dst;
}

// ── Output ──────────────────────────────────────────────────────────────

static size_t append_str(char *buf, size_t pos, const char *text)
{
    while (*text != '\0') {
        buf[pos++] = *text++;
    }
    return pos;
}

static size_t append_dec(char *buf, size_t pos, uint64_t value)
{
    char digits[20];
    size_t count = 0;
    if (value == 0) {
        digits[count++] = '0';
    }
    while (value != 0) {
        digits[count++] = (char)('0' + (value % 10));
        value /= 10;
    }
    while (count != 0) {
        buf[pos++] = digits[--count];
    }
    return pos;
}

static size_t append_hex64(char *buf, size_t pos, uint64_t value)
{
    static const char hex[] = "0123456789abcdef";
    for (int shift = 60; shift >= 0; shift -= 4) {
        buf[pos++] = hex[(value >> shift) & 0xF];
    }
    return pos;
}

static void write_line(const char *buf, size_t len)
{
    (void)sys_write(1, buf, len);
}

// ── Workload ────────────────────────────────────────────────────────────

struct bench_state {
    uint64_t seed;
    uint64_t acc;
    uint64_t idx;
    uint64_t table[TABLE_SIZE];
    uint8_t buf[BUF_SIZE];
};

static uint64_t chase[CHASE_SIZE];
static struct bench_state state;
static volatile uint64_t sink;

typedef uint64_t (*op_fn)(uint64_t, uint64_t);

static uint64_t rotl64(uint64_t value, unsigned shift)
{
    return (value << shift) | (value >> (64 - shift));
}

static __attribute__((noinline)) uint64_t op0(uint64_t a, uint64_t b)
{
    return (a * 0x9E3779B97F4A7C15ULL) ^ rotl64(b, 7);
}

static __attribute__((noinline)) uint64_t op1(uint64_t a, uint64_t b)
{
    return (a + (b << 13)) ^ (b >> 11);
}

static __attribute__((noinline)) uint64_t op2(uint64_t a, uint64_t b)
{
    return (a ^ b) * 0xBF58476D1CE4E5B9ULL;
}

static __attribute__((noinline)) uint64_t op3(uint64_t a, uint64_t b)
{
    return rotl64(a, 23) + (b & 0xFFFFULL);
}

static op_fn const ops[4] = { op0, op1, op2, op3 };

static void init_state(struct bench_state *st)
{
    uint64_t seed = 0x13198A2E03707344ULL;
    st->seed = 0x9E3779B97F4A7C15ULL;
    st->acc = 0x243F6A8885A308D3ULL;
    st->idx = 0;
    for (size_t i = 0; i < TABLE_SIZE; i++) {
        seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
        st->table[i] = seed;
    }
    for (size_t i = 0; i < CHASE_SIZE; i++) {
        chase[i] = (i * 73 + 41) & (CHASE_SIZE - 1);
    }
    for (size_t i = 0; i < BUF_SIZE; i++) {
        st->buf[i] = (uint8_t)(i * 17 + 3);
    }
}

static uint64_t compute_checksum(const struct bench_state *st)
{
    uint64_t hash = 1469598103934665603ULL;
    for (size_t i = 0; i < TABLE_SIZE; i++) {
        hash = (hash ^ st->table[i]) * 1099511628211ULL;
    }
    for (size_t i = 0; i < BUF_SIZE; i++) {
        hash = (hash ^ st->buf[i]) * 1099511628211ULL;
    }
    hash = (hash ^ st->acc) * 1099511628211ULL;
    hash ^= st->seed;
    return hash;
}

static __attribute__((noinline)) uint64_t run_workload(uint64_t iterations,
                                                       struct bench_state *st)
{
    uint64_t seed = st->seed;
    uint64_t acc = st->acc;
    uint64_t idx = st->idx;

    for (uint64_t i = 0; i < iterations; i++) {
        seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
        uint64_t r = seed >> 33;

        idx = (idx + (r & (CHASE_SIZE - 1))) & (CHASE_SIZE - 1);
        idx = chase[idx];

        uint64_t value = st->table[idx];
        value ^= (seed << 17) | (seed >> 47);

        uint32_t divisor = (uint32_t)r | 1u;
        value += (uint32_t)value / divisor;
        divisor = (uint32_t)(r >> 32) | 1u;
        value ^= (uint32_t)value % divisor;

        st->table[idx] = value;
        acc ^= value + r;
        acc = ops[r & 3](acc, value);

        for (unsigned j = 0; j < 8; j++) {
            acc += st->buf[(idx + j) & (BUF_SIZE - 1)] ^ (uint8_t)(value >> (8 * j));
        }
        st->buf[idx & (BUF_SIZE - 1)] = (uint8_t)(acc + r);
    }

    st->seed = seed;
    st->acc = acc;
    st->idx = idx;
    uint64_t checksum = compute_checksum(st);
    sink = checksum;
    return checksum;
}

// ── Commands ────────────────────────────────────────────────────────────

static int str_eq(const char *a, const char *b)
{
    while (*a != '\0' && *a == *b) {
        a++;
        b++;
    }
    return *a == *b;
}

static int parse_u64(const char *text, uint64_t *out)
{
    uint64_t value = 0;
    if (*text == '\0') {
        return -1;
    }
    while (*text != '\0') {
        if (*text < '0' || *text > '9') {
            return -1;
        }
        uint64_t digit = (uint64_t)(*text - '0');
        if (value > (UINT64_MAX - digit) / 10) {
            return -1;
        }
        value = value * 10 + digit;
        text++;
    }
    *out = value;
    return 0;
}

static void emit_selftest(int ok, uint64_t checksum, uint64_t iterations)
{
    char line[128];
    size_t pos = 0;
    pos = append_str(line, pos, "RHETSIM_BENCH_SELFTEST ok=");
    pos = append_dec(line, pos, (uint64_t)(ok ? 1 : 0));
    pos = append_str(line, pos, " checksum=");
    pos = append_hex64(line, pos, checksum);
    pos = append_str(line, pos, " iterations=");
    pos = append_dec(line, pos, iterations);
    line[pos++] = '\n';
    write_line(line, pos);
}

static void emit_begin(uint64_t worker, uint64_t iterations, int cpu)
{
    char line[128];
    size_t pos = 0;
    pos = append_str(line, pos, "RHETSIM_BENCH_BEGIN id=");
    pos = append_dec(line, pos, worker);
    pos = append_str(line, pos, " iterations=");
    pos = append_dec(line, pos, iterations);
    pos = append_str(line, pos, " cpu=");
    if (cpu < 0) {
        pos = append_str(line, pos, "-1");
    } else {
        pos = append_dec(line, pos, (uint64_t)cpu);
    }
    line[pos++] = '\n';
    write_line(line, pos);
}

static void emit_done(uint64_t worker, uint64_t checksum, uint64_t guest_ns,
                      uint64_t iterations, int cpu)
{
    char line[160];
    size_t pos = 0;
    pos = append_str(line, pos, "RHETSIM_BENCH_DONE");
    pos = append_dec(line, pos, worker);
    pos = append_str(line, pos, " checksum=");
    pos = append_hex64(line, pos, checksum);
    pos = append_str(line, pos, " guest_ns=");
    pos = append_dec(line, pos, guest_ns);
    pos = append_str(line, pos, " iters=");
    pos = append_dec(line, pos, iterations);
    pos = append_str(line, pos, " cpu=");
    if (cpu < 0) {
        pos = append_str(line, pos, "-1");
    } else {
        pos = append_dec(line, pos, (uint64_t)cpu);
    }
    line[pos++] = '\n';
    write_line(line, pos);
}

static int selftest_command(void)
{
    struct bench_state st;
    init_state(&st);
    uint64_t checksum = run_workload(BENCH_SELFTEST_ITERS, &st);
    uint64_t expected = BENCH_SELFTEST_EXPECTED;
    int ok = (expected == 0) || (checksum == expected);
    emit_selftest(ok, checksum, BENCH_SELFTEST_ITERS);
    return ok ? 0 : 3;
}

static int run_command(uint64_t iterations, uint64_t worker)
{
    if (worker >= MAX_WORKERS || iterations == 0) {
        return 2;
    }

    init_state(&state);
    int cpu = sys_getcpu();
    emit_begin(worker, iterations, cpu);

    struct timespec start;
    struct timespec end;
    int timed = sys_clock_gettime(&start) == 0;

    uint64_t checksum = run_workload(iterations, &state);

    uint64_t guest_ns = 0;
    if (timed && sys_clock_gettime(&end) == 0) {
        int64_t sec = end.tv_sec - start.tv_sec;
        int64_t nsec = end.tv_nsec - start.tv_nsec;
        if (sec >= 0 && nsec > -1000000000 && nsec < 1000000000) {
            int64_t total = sec * 1000000000 + nsec;
            if (total > 0) {
                guest_ns = (uint64_t)total;
            }
        }
    }

    emit_done(worker, checksum, guest_ns, iterations, cpu);
    return timed ? 0 : 4;
}

static const char usage[] =
    "usage: rhetsim-bench selftest | rhetsim-bench run <iterations> <worker_id>\n";

int bench_main(uintptr_t stack)
{
    long argc = *(const long *)stack;
    char **argv = (char **)(stack + sizeof(long));

    if (argc >= 2 && str_eq(argv[1], "selftest")) {
        return selftest_command();
    }
    if (argc >= 4 && str_eq(argv[1], "run")) {
        uint64_t iterations = 0;
        uint64_t worker = 0;
        if (parse_u64(argv[2], &iterations) != 0 ||
            parse_u64(argv[3], &worker) != 0) {
            (void)sys_write(2, usage, sizeof(usage) - 1);
            return 2;
        }
        return run_command(iterations, worker);
    }

    (void)sys_write(2, usage, sizeof(usage) - 1);
    return 2;
}
