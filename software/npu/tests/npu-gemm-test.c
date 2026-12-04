// SPDX-License-Identifier: GPL-2.0
/*
 * N3 guest test: INT8 GEMM + FP32 softmax through the UMD and KMD.
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "npu.h"

#define M 8u
#define N 8u
#define K 8u
#define SOFTMAX_N 8u

static int run_gemm(int fd, struct npu_buffer *input, struct npu_buffer *output)
{
	int8_t *a = input->ptr;
	int8_t *b = a + M * K;
	int32_t *c = output->ptr;
	uint32_t i, j, k;
	int32_t expected[M][N];

	for (i = 0; i < M; i++) {
		for (k = 0; k < K; k++)
			a[i * K + k] = (int8_t)((i + k) % 5 - 2);
	}
	for (k = 0; k < K; k++) {
		for (j = 0; j < N; j++)
			b[k * N + j] = (int8_t)((j + 2 * k) % 7 - 3);
	}

	for (i = 0; i < M; i++) {
		for (j = 0; j < N; j++) {
			int32_t sum = 0;
			for (k = 0; k < K; k++)
				sum += (int32_t)a[i * K + k] *
				       (int32_t)b[k * N + j];
			expected[i][j] = sum;
		}
	}

	if (npu_submit_gemm(fd, input->phys, output->phys, M, N, K, 0,
			    1000) != 0) {
		fprintf(stderr, "GEMM submission failed\n");
		return -1;
	}

	for (i = 0; i < M; i++) {
		for (j = 0; j < N; j++) {
			if (c[i * N + j] != expected[i][j]) {
				fprintf(stderr,
					"GEMM mismatch at [%u][%u]: %d != %d\n",
					i, j, c[i * N + j], expected[i][j]);
				return -1;
			}
		}
	}
	return 0;
}

static int run_softmax(int fd, struct npu_buffer *input,
		       struct npu_buffer *output)
{
	float *in = input->ptr;
	float *out = output->ptr;
	float expected[SOFTMAX_N];
	float max = -INFINITY;
	float sum = 0.0f;
	uint32_t i;

	for (i = 0; i < SOFTMAX_N; i++) {
		in[i] = (float)(i + 1);
		if (in[i] > max)
			max = in[i];
	}
	for (i = 0; i < SOFTMAX_N; i++) {
		expected[i] = expf(in[i] - max);
		sum += expected[i];
	}
	for (i = 0; i < SOFTMAX_N; i++)
		expected[i] /= sum;

	if (npu_submit_softmax(fd, input->phys, output->phys, SOFTMAX_N,
			       1000) != 0) {
		fprintf(stderr, "softmax submission failed\n");
		return -1;
	}
	for (i = 0; i < SOFTMAX_N; i++) {
		if (fabsf(out[i] - expected[i]) > 1e-5f) {
			fprintf(stderr, "softmax mismatch at %u: %f != %f\n", i,
				out[i], expected[i]);
			return -1;
		}
	}
	return 0;
}

int main(void)
{
	struct npu_buffer input, output;
	int fd;
	int rc = 1;

	fd = npu_open("/dev/npu0");
	if (fd < 0) {
		perror("open /dev/npu0");
		return 1;
	}
	if (npu_alloc(fd, 256, &input) < 0 ||
	    npu_alloc(fd, 256, &output) < 0) {
		perror("npu_alloc");
		goto out;
	}

	if (run_gemm(fd, &input, &output) == 0) {
		printf("RHETSIM_NPU_GEMM_OK\n");
		if (run_softmax(fd, &input, &output) == 0) {
			printf("RHETSIM_NPU_SOFTMAX_OK\n");
			rc = 0;
		}
	}

	npu_free(fd, &output);
	npu_free(fd, &input);
out:
	npu_close(fd);
	return rc;
}
