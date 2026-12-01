/*
 * M5-D inner Linux virtio-blk dataplane service.
 *
 * The outer virtio-pci front-end writes a descriptor chain into the shared
 * window. This process reads guest descriptors/buffers through the host
 * memory aperture and moves block data in the endpoint SRAM.
 */

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define SHARED_PHYS 0x80100000ULL
#define SHARED_SIZE 0x100000ULL
#define APERTURE_PHYS 0x98000000ULL
#define APERTURE_SIZE 0x20000000ULL
#define SRAM_PHYS 0x94000000ULL
#define SRAM_SIZE 0x1000000ULL

#define CMD_OFF 0xc0000ULL
#define CMP_OFF 0xc1000ULL
#define READY_OFF 0xc2000ULL
#define MAX_DESCS 16
#define READY_MAGIC 0x4d354452ULL
#define READY_VERSION 1

#define VIRTQ_DESC_F_WRITE 2
#define SECTOR_SIZE 512
#define DISK_SECTORS (SRAM_SIZE / SECTOR_SIZE)

struct m5d_desc {
	uint64_t addr;
	uint32_t len;
	uint32_t flags;
};

struct m5d_command {
	uint64_t seq;
	uint32_t desc_count;
	uint32_t queue;
	uint64_t reserved;
	struct m5d_desc descs[MAX_DESCS];
};

struct m5d_completion {
	uint64_t seq;
	uint32_t used_len;
	uint32_t status;
	uint64_t commands;
};

struct m5d_ready {
	uint64_t magic;
	uint32_t version;
	uint32_t reserved;
};

static volatile uint8_t *shared;
static volatile uint8_t *aperture;
static volatile uint8_t *sram;

static uint32_t le32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t le64(const uint8_t *p)
{
	return (uint64_t)le32(p) | ((uint64_t)le32(p + 4) << 32);
}

static int guest_range(uint64_t addr, uint64_t len)
{
	return addr <= APERTURE_SIZE && len <= APERTURE_SIZE - addr;
}

static int copy_from_guest(uint64_t addr, void *dst, uint64_t len)
{
	if (!guest_range(addr, len))
		return -1;
	memcpy(dst, (const void *)(aperture + addr), len);
	return 0;
}

static int copy_to_guest(uint64_t addr, const void *src, uint64_t len)
{
	if (!guest_range(addr, len))
		return -1;
	memcpy((void *)(aperture + addr), src, len);
	return 0;
}

static void handle_command(const volatile struct m5d_command *cmd,
			   volatile struct m5d_completion *cmp)
{
	uint8_t header[16];
	uint32_t type;
	uint64_t sector;
	uint64_t offset;
	uint64_t data = 0;
	uint64_t used_len = 1;
	uint32_t status = 0;
	int status_index = -1;
	uint32_t i;

	if (cmd->desc_count < 2 || cmd->desc_count > MAX_DESCS)
		goto malformed;

	for (i = 0; i < cmd->desc_count; i++) {
		if (cmd->descs[i].flags & VIRTQ_DESC_F_WRITE)
			status_index = (int)i;
	}
	if (status_index <= 0)
		goto malformed;
	if (cmd->descs[0].len < sizeof(header) ||
	    copy_from_guest(cmd->descs[0].addr, header, sizeof(header)))
		goto malformed;

	type = le32(header);
	sector = le64(header + 8);
	if (sector >= DISK_SECTORS)
		goto malformed;
	offset = sector * SECTOR_SIZE;

	if (type == 0) { /* VIRTIO_BLK_T_IN */
		for (i = 1; i < cmd->desc_count; i++) {
			const volatile struct m5d_desc *d = &cmd->descs[i];

			if ((int)i == status_index || !(d->flags & VIRTQ_DESC_F_WRITE))
				continue;
			if (data + d->len > SRAM_SIZE - offset ||
			    copy_to_guest(d->addr, (const void *)(sram + offset + data),
					  d->len))
				goto malformed;
			data += d->len;
		}
		used_len = 1 + data;
	} else if (type == 1) { /* VIRTIO_BLK_T_OUT */
		for (i = 1; i < cmd->desc_count; i++) {
			const volatile struct m5d_desc *d = &cmd->descs[i];

			if ((int)i == status_index || (d->flags & VIRTQ_DESC_F_WRITE))
				continue;
			if (data + d->len > SRAM_SIZE - offset ||
			    copy_from_guest(d->addr, (void *)(sram + offset + data),
					    d->len))
				goto malformed;
			data += d->len;
		}
	} else if (type == 4) { /* VIRTIO_BLK_T_FLUSH */
		/* no-op */
	} else {
		status = 1;
	}

	if (copy_to_guest(cmd->descs[status_index].addr, &status, 1))
		status = 1;
	cmp->used_len = (uint32_t)used_len;
	cmp->status = status;
	return;

malformed:
	status = 1;
	if (status_index > 0)
		copy_to_guest(cmd->descs[status_index].addr, &status, 1);
	cmp->used_len = 1;
	cmp->status = status;
}

int main(void)
{
	struct m5d_ready *ready;
	volatile struct m5d_command *cmd;
	volatile struct m5d_completion *cmp;
	uint64_t last_seq = 0;
	uint64_t commands = 0;
	int fd;

	fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) {
		perror("M5D_SERVICE_ERROR open /dev/mem");
		return 1;
	}
	shared = mmap(NULL, SHARED_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		      (off_t)SHARED_PHYS);
	aperture = mmap(NULL, APERTURE_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED,
			fd, (off_t)APERTURE_PHYS);
	sram = mmap(NULL, SRAM_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		    (off_t)SRAM_PHYS);
	if (shared == MAP_FAILED || aperture == MAP_FAILED || sram == MAP_FAILED) {
		perror("M5D_SERVICE_ERROR mmap");
		return 1;
	}

	ready = (struct m5d_ready *)(shared + READY_OFF);
	cmd = (volatile struct m5d_command *)(shared + CMD_OFF);
	cmp = (volatile struct m5d_completion *)(shared + CMP_OFF);
	ready->magic = READY_MAGIC;
	ready->version = READY_VERSION;
	__sync_synchronize();
	printf("M5D_SERVICE_READY\n");
	fflush(stdout);

	for (;;) {
		uint64_t seq = cmd->seq;

		if (seq != 0 && seq != last_seq) {
			handle_command(cmd, cmp);
			cmp->commands = ++commands;
			__sync_synchronize();
			cmp->seq = seq;
			last_seq = seq;
			printf("M5D_SERVICE_CMD seq=%llu\n",
			       (unsigned long long)seq);
			fflush(stdout);
		}
		usleep(100);
	}
}
