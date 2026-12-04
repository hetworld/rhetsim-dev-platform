// SPDX-License-Identifier: GPL-2.0
/*
 * Minimal N2 userspace smoke: open /dev/npu0 and issue NPU_IOC_QUERY.
 */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include "npu_uapi.h"

int main(void)
{
	struct npu_query query;
	int fd;

	fd = open("/dev/npu0", O_RDWR);
	if (fd < 0) {
		perror("open /dev/npu0");
		return 1;
	}
	memset(&query, 0, sizeof(query));
	if (ioctl(fd, NPU_IOC_QUERY, &query) < 0) {
		perror("NPU_IOC_QUERY");
		close(fd);
		return 1;
	}
	printf("RHETSIM_NPU_QUERY version=%08x caps=%08x head=%u tail=%u error=%u\n",
	       query.version, query.caps, query.head, query.tail, query.error);
	close(fd);
	return query.version == NPU_ABI_VERSION ? 0 : 1;
}
