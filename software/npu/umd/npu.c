// SPDX-License-Identifier: GPL-2.0
/*
 * Minimal NPU UMD: buffer allocation plus GEMM/softmax submission.
 */
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include "npu.h"

int npu_open(const char *path)
{
	return open(path, O_RDWR);
}

void npu_close(int fd)
{
	if (fd >= 0)
		close(fd);
}

int npu_alloc(int fd, size_t size, struct npu_buffer *buffer)
{
	struct npu_alloc alloc;
	void *ptr;

	if (!buffer || !size)
		return -1;
	memset(&alloc, 0, sizeof(alloc));
	alloc.size = size;
	if (ioctl(fd, NPU_IOC_ALLOC, &alloc) < 0)
		return -1;
	ptr = mmap(NULL, alloc.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		   (off_t)alloc.offset);
	if (ptr == MAP_FAILED)
		return -1;
	buffer->ptr = ptr;
	buffer->phys = alloc.phys;
	buffer->offset = alloc.offset;
	buffer->slot = alloc.slot;
	buffer->size = alloc.size;
	return 0;
}

int npu_free(int fd, struct npu_buffer *buffer)
{
	struct npu_free arg;

	if (!buffer || !buffer->ptr)
		return -1;
	munmap(buffer->ptr, buffer->size);
	memset(&arg, 0, sizeof(arg));
	arg.slot = buffer->slot;
	memset(buffer, 0, sizeof(*buffer));
	return ioctl(fd, NPU_IOC_FREE, &arg);
}

static int submit_one(int fd, struct npu_descriptor *descriptor,
		      uint32_t timeout_ms)
{
	struct npu_submit submit;
	struct npu_wait wait;

	memset(&submit, 0, sizeof(submit));
	submit.desc_addr = (uint64_t)(uintptr_t)descriptor;
	submit.count = 1;
	submit.timeout_ms = timeout_ms;
	if (ioctl(fd, NPU_IOC_SUBMIT, &submit) < 0)
		return -1;

	memset(&wait, 0, sizeof(wait));
	wait.timeout_ms = timeout_ms;
	if (ioctl(fd, NPU_IOC_WAIT, &wait) < 0)
		return -1;
	return wait.status == NPU_STATUS_PENDING ? 0 : wait.status;
}

int npu_submit_gemm(int fd, uint64_t input_phys, uint64_t output_phys,
		    uint32_t m, uint32_t n, uint32_t k, int relu,
		    uint32_t timeout_ms)
{
	struct npu_descriptor descriptor;

	memset(&descriptor, 0, sizeof(descriptor));
	descriptor.opcode = NPU_OP_GEMM_INT8;
	descriptor.flags = relu ? NPU_FLAG_RELU : 0;
	descriptor.input_addr = input_phys;
	descriptor.input_len = (uint64_t)m * k + (uint64_t)k * n;
	descriptor.output_addr = output_phys;
	descriptor.output_len = (uint64_t)m * n * 4;
	descriptor.m = m;
	descriptor.n = n;
	descriptor.k = k;
	descriptor.dtype = NPU_DTYPE_INT8;
	return submit_one(fd, &descriptor, timeout_ms);
}

int npu_submit_softmax(int fd, uint64_t input_phys, uint64_t output_phys,
		       uint32_t n, uint32_t timeout_ms)
{
	struct npu_descriptor descriptor;

	memset(&descriptor, 0, sizeof(descriptor));
	descriptor.opcode = NPU_OP_SOFTMAX;
	descriptor.input_addr = input_phys;
	descriptor.input_len = (uint64_t)n * 4;
	descriptor.output_addr = output_phys;
	descriptor.output_len = (uint64_t)n * 4;
	descriptor.m = 1;
	descriptor.n = n;
	descriptor.dtype = NPU_DTYPE_FP32;
	return submit_one(fd, &descriptor, timeout_ms);
}
