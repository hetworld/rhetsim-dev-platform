/* SPDX-License-Identifier: GPL-2.0 */
#ifndef RHETSIM_NPU_UMD_H
#define RHETSIM_NPU_UMD_H

#include <stddef.h>
#include <stdint.h>

#include "npu_uapi.h"

struct npu_buffer {
	void *ptr;
	uint64_t phys;
	uint64_t offset;
	uint32_t slot;
	size_t size;
};

int npu_open(const char *path);
void npu_close(int fd);
int npu_alloc(int fd, size_t size, struct npu_buffer *buffer);
int npu_free(int fd, struct npu_buffer *buffer);
int npu_submit_gemm(int fd, uint64_t input_phys, uint64_t output_phys,
		    uint32_t m, uint32_t n, uint32_t k, int relu,
		    uint32_t timeout_ms);
int npu_submit_softmax(int fd, uint64_t input_phys, uint64_t output_phys,
		       uint32_t n, uint32_t timeout_ms);

#endif /* RHETSIM_NPU_UMD_H */
