/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
/*
 * RhetSim NPU ABI v0.1 userspace/kernel interface.
 * Keep in sync with docs/memory/plans/npu-abi.md.
 */
#ifndef RHETSIM_NPU_UAPI_H
#define RHETSIM_NPU_UAPI_H

#ifdef __KERNEL__
#include <linux/types.h>
#include <linux/ioctl.h>
#else
#include <stdint.h>
#include <sys/ioctl.h>
typedef uint32_t __u32;
typedef uint64_t __u64;
#endif

#define NPU_ABI_VERSION   0x00010000u
#define NPU_DESCRIPTOR_SIZE 64u
#define NPU_MAX_QUEUE     256u

/*
 * DMA buffers: a fixed arena of 16 x 64 KiB slots. mmap offset 0 is the
 * descriptor ring; the arena starts at NPU_DMA_MMAP_OFFSET.
 */
#define NPU_BUFFER_SLOTS      16u
#define NPU_BUFFER_SLOT_SIZE  (64u * 1024u)
#define NPU_DMA_MMAP_OFFSET   (64u * 1024u)

/* Register offsets (BAR0, 4 KiB). */
#define NPU_REG_VERSION       0x000
#define NPU_REG_CAPS          0x004
#define NPU_REG_CONTROL       0x008
#define NPU_REG_STATUS        0x00c
#define NPU_REG_QUEUE_BASE_LO 0x010
#define NPU_REG_QUEUE_BASE_HI 0x014
#define NPU_REG_QUEUE_SIZE    0x018
#define NPU_REG_QUEUE_TAIL    0x01c
#define NPU_REG_QUEUE_HEAD    0x020
#define NPU_REG_IRQ_STATUS    0x024
#define NPU_REG_IRQ_ENABLE    0x028
#define NPU_REG_ERROR         0x02c
#define NPU_REG_DOORBELL      0x030

/* Performance counters (N4, additive v0.1; read-only, low/high words). */
#define NPU_REG_LAST_COMPUTE_LO    0x040
#define NPU_REG_LAST_COMPUTE_HI    0x044
#define NPU_REG_LAST_MEMORY_LO     0x048
#define NPU_REG_LAST_MEMORY_HI     0x04c
#define NPU_REG_LAST_DURATION_LO   0x050
#define NPU_REG_LAST_DURATION_HI   0x054
#define NPU_REG_LAST_MACS_LO       0x058
#define NPU_REG_LAST_MACS_HI       0x05c
#define NPU_REG_LAST_BYTES_LO      0x060
#define NPU_REG_LAST_BYTES_HI      0x064
#define NPU_REG_TOTAL_COMPUTE_LO   0x068
#define NPU_REG_TOTAL_COMPUTE_HI   0x06c
#define NPU_REG_TOTAL_MEMORY_LO    0x070
#define NPU_REG_TOTAL_MEMORY_HI    0x074
#define NPU_REG_TOTAL_DURATION_LO  0x078
#define NPU_REG_TOTAL_DURATION_HI  0x07c
#define NPU_REG_TOTAL_MACS_LO      0x080
#define NPU_REG_TOTAL_MACS_HI      0x084
#define NPU_REG_TOTAL_BYTES_LO     0x088
#define NPU_REG_TOTAL_BYTES_HI     0x08c
#define NPU_REG_DESCRIPTOR_COUNT_LO 0x090
#define NPU_REG_DESCRIPTOR_COUNT_HI 0x094

/* IRQ_STATUS bits. */
#define NPU_IRQ_DONE        (1u << 0)
#define NPU_IRQ_ERROR       (1u << 1)
#define NPU_IRQ_QUEUE_EMPTY (1u << 2)

/* Opcodes. */
#define NPU_OP_NOP       0u
#define NPU_OP_GEMM_INT8 1u
#define NPU_OP_GEMM_FP16 2u
#define NPU_OP_SOFTMAX   3u
#define NPU_OP_SYNC      4u

/* Data types. */
#define NPU_DTYPE_INT8 0u
#define NPU_DTYPE_FP16 1u
#define NPU_DTYPE_BF16 2u
#define NPU_DTYPE_FP32 3u

/* Descriptor status / error codes. */
#define NPU_STATUS_PENDING       0u
#define NPU_STATUS_DONE          1u
#define NPU_STATUS_INVALID_OPCODE 2u
#define NPU_STATUS_BAD_ADDRESS   3u
#define NPU_STATUS_OUT_OF_RANGE  4u
#define NPU_STATUS_QUEUE_ERROR   5u
#define NPU_STATUS_TIMEOUT       6u
#define NPU_STATUS_DEVICE_ERROR  7u

/* Descriptor flags. */
#define NPU_FLAG_RELU (1u << 0)
#define NPU_FLAG_BIAS (1u << 1)

struct npu_descriptor {
	__u32 opcode;
	__u32 flags;
	__u64 input_addr;
	__u64 input_len;
	__u64 output_addr;
	__u64 output_len;
	__u32 m;
	__u32 n;
	__u32 k;
	__u32 dtype;
	__u32 scale;
	__u32 status;
} __attribute__((packed));

struct npu_submit {
	__u64 desc_addr;
	__u32 count;
	__u32 timeout_ms;
	__u64 tag;
};

struct npu_wait {
	__u64 tag;
	__u32 timeout_ms;
	__u32 status;
};

struct npu_query {
	__u32 version;
	__u32 caps;
	__u32 head;
	__u32 tail;
	__u32 error;
};

struct npu_alloc {
	__u64 size;
	__u64 phys;
	__u64 offset;
	__u32 slot;
	__u32 reserved;
};

struct npu_free {
	__u32 slot;
	__u32 reserved;
};

#define NPU_IOC_SUBMIT _IOWR('N', 0x00, struct npu_submit)
#define NPU_IOC_WAIT   _IOWR('N', 0x01, struct npu_wait)
#define NPU_IOC_QUERY  _IOR('N', 0x02, struct npu_query)
#define NPU_IOC_RESET  _IO('N', 0x03)
#define NPU_IOC_ALLOC  _IOWR('N', 0x04, struct npu_alloc)
#define NPU_IOC_FREE   _IOW('N', 0x05, struct npu_free)

_Static_assert(sizeof(struct npu_descriptor) == NPU_DESCRIPTOR_SIZE,
	       "NPU descriptor must be 64 bytes");

#endif /* RHETSIM_NPU_UAPI_H */
