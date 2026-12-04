// SPDX-License-Identifier: GPL-2.0
/*
 * RhetSim NPU platform driver (ABI v0.1).
 *
 * The device queue is a DMA-coherent descriptor ring. The driver exposes
 * /dev/npu0; userspace mmaps the ring, fills descriptors and submits them via
 * the doorbell. The NPU model processes the ring and raises the completion
 * IRQ.
 */
#include <linux/dma-mapping.h>
#include <linux/fs.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/kernel.h>
#include <linux/log2.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/uaccess.h>
#include <linux/wait.h>

#include "npu_uapi.h"

struct npu_dev {
	struct device *dev;
	void __iomem *regs;
	int irq;
	struct miscdevice misc;
	wait_queue_head_t wq;
	struct mutex submit_lock;
	void *queue;
	dma_addr_t queue_dma;
	u32 queue_size;
	u32 done_count;
	void *dma;
	dma_addr_t dma_dma;
	u32 slots_used;
};

static inline u32 npu_read(struct npu_dev *npu, u32 reg)
{
	return readl(npu->regs + reg);
}

static inline void npu_write(struct npu_dev *npu, u32 reg, u32 value)
{
	writel(value, npu->regs + reg);
}

static irqreturn_t npu_irq(int irq, void *data)
{
	struct npu_dev *npu = data;
	u32 status = npu_read(npu, NPU_REG_IRQ_STATUS);

	if (!status)
		return IRQ_NONE;

	/* RW1C: acknowledge the bits we observed. */
	npu_write(npu, NPU_REG_IRQ_STATUS, status);
	npu->done_count++;
	wake_up_interruptible(&npu->wq);
	return IRQ_HANDLED;
}

static int npu_open(struct inode *inode, struct file *file)
{
	struct npu_dev *npu = container_of(file->private_data, struct npu_dev, misc);

	file->private_data = npu;
	return nonseekable_open(inode, file);
}

static int npu_release(struct inode *inode, struct file *file)
{
	return 0;
}

static int npu_mmap(struct file *file, struct vm_area_struct *vma)
{
	struct npu_dev *npu = file->private_data;
	unsigned long size = vma->vm_end - vma->vm_start;
	unsigned long offset = vma->vm_pgoff << PAGE_SHIFT;

	if (offset == 0) {
		if (size > (unsigned long)npu->queue_size * NPU_DESCRIPTOR_SIZE)
			return -EINVAL;
		return dma_mmap_coherent(npu->dev, vma, npu->queue,
					 npu->queue_dma, size);
	}
	if (offset < NPU_DMA_MMAP_OFFSET)
		return -EINVAL;
	offset -= NPU_DMA_MMAP_OFFSET;
	if (offset + size > (unsigned long)NPU_BUFFER_SLOTS * NPU_BUFFER_SLOT_SIZE)
		return -EINVAL;
	vma->vm_pgoff = 0;
	return dma_mmap_coherent(npu->dev, vma, npu->dma + offset,
				 npu->dma_dma + offset, size);
}

static long npu_ioctl(struct file *file, unsigned int cmd, unsigned long arg)
{
	struct npu_dev *npu = file->private_data;
	void __user *user = (void __user *)arg;

	switch (cmd) {
	case NPU_IOC_SUBMIT: {
		struct npu_submit submit;
		u32 tail, free_slots, index;
		u32 i;

		if (copy_from_user(&submit, user, sizeof(submit)))
			return -EFAULT;
		if (!submit.count || submit.count > npu->queue_size)
			return -EINVAL;

		mutex_lock(&npu->submit_lock);
		tail = npu_read(npu, NPU_REG_QUEUE_TAIL);
		free_slots = npu->queue_size -
			     (tail - npu_read(npu, NPU_REG_QUEUE_HEAD));
		if (submit.count > free_slots) {
			mutex_unlock(&npu->submit_lock);
			return -ENOSPC;
		}
		for (i = 0; i < submit.count; i++) {
			index = (tail + i) % npu->queue_size;
			if (copy_from_user(npu->queue +
					   (size_t)index * NPU_DESCRIPTOR_SIZE,
					   (void __user *)(unsigned long)submit.desc_addr +
					   (size_t)i * NPU_DESCRIPTOR_SIZE,
					   NPU_DESCRIPTOR_SIZE)) {
				mutex_unlock(&npu->submit_lock);
				return -EFAULT;
			}
		}
		wmb();
		npu_write(npu, NPU_REG_QUEUE_TAIL, tail + submit.count);
		npu_write(npu, NPU_REG_DOORBELL, 1);
		mutex_unlock(&npu->submit_lock);
		return 0;
	}
	case NPU_IOC_WAIT: {
		struct npu_wait wait;
		u32 before;
		long rc;

		if (copy_from_user(&wait, user, sizeof(wait)))
			return -EFAULT;
		before = npu->done_count;
		rc = wait_event_interruptible_timeout(
			npu->wq, npu->done_count != before,
			msecs_to_jiffies(wait.timeout_ms ? wait.timeout_ms : 1000));
		if (rc < 0)
			return rc;
		wait.status = rc ? 0 : NPU_STATUS_TIMEOUT;
		if (copy_to_user(user, &wait, sizeof(wait)))
			return -EFAULT;
		return rc ? 0 : -ETIMEDOUT;
	}
	case NPU_IOC_QUERY: {
		struct npu_query query = {
			.version = npu_read(npu, NPU_REG_VERSION),
			.caps = npu_read(npu, NPU_REG_CAPS),
			.head = npu_read(npu, NPU_REG_QUEUE_HEAD),
			.tail = npu_read(npu, NPU_REG_QUEUE_TAIL),
			.error = npu_read(npu, NPU_REG_ERROR),
		};

		if (copy_to_user(user, &query, sizeof(query)))
			return -EFAULT;
		return 0;
	}
	case NPU_IOC_ALLOC: {
		struct npu_alloc alloc;
		u32 slot;

		if (copy_from_user(&alloc, user, sizeof(alloc)))
			return -EFAULT;
		if (!alloc.size || alloc.size > NPU_BUFFER_SLOT_SIZE)
			return -EINVAL;
		mutex_lock(&npu->submit_lock);
		for (slot = 0; slot < NPU_BUFFER_SLOTS; slot++) {
			if (!(npu->slots_used & (1u << slot)))
				break;
		}
		if (slot == NPU_BUFFER_SLOTS) {
			mutex_unlock(&npu->submit_lock);
			return -ENOSPC;
		}
		npu->slots_used |= 1u << slot;
		mutex_unlock(&npu->submit_lock);

		alloc.size = NPU_BUFFER_SLOT_SIZE;
		alloc.phys = npu->dma_dma + (u64)slot * NPU_BUFFER_SLOT_SIZE;
		alloc.offset = NPU_DMA_MMAP_OFFSET +
			       (u64)slot * NPU_BUFFER_SLOT_SIZE;
		alloc.slot = slot;
		alloc.reserved = 0;
		if (copy_to_user(user, &alloc, sizeof(alloc)))
			return -EFAULT;
		return 0;
	}
	case NPU_IOC_FREE: {
		struct npu_free free_arg;

		if (copy_from_user(&free_arg, user, sizeof(free_arg)))
			return -EFAULT;
		if (free_arg.slot >= NPU_BUFFER_SLOTS)
			return -EINVAL;
		mutex_lock(&npu->submit_lock);
		npu->slots_used &= ~(1u << free_arg.slot);
		mutex_unlock(&npu->submit_lock);
		return 0;
	}
	case NPU_IOC_RESET:
		mutex_lock(&npu->submit_lock);
		npu->slots_used = 0;
		npu_write(npu, NPU_REG_CONTROL, 2);
		npu_write(npu, NPU_REG_CONTROL, 1);
		npu_write(npu, NPU_REG_IRQ_ENABLE, NPU_IRQ_DONE | NPU_IRQ_ERROR);
		mutex_unlock(&npu->submit_lock);
		return 0;
	default:
		return -ENOTTY;
	}
}

static const struct file_operations npu_fops = {
	.owner = THIS_MODULE,
	.open = npu_open,
	.release = npu_release,
	.mmap = npu_mmap,
	.unlocked_ioctl = npu_ioctl,
	.llseek = no_llseek,
};

static int npu_probe(struct platform_device *pdev)
{
	struct npu_dev *npu;
	struct resource *res;
	u32 version, queue_size = 64;
	int ret;

	npu = devm_kzalloc(&pdev->dev, sizeof(*npu), GFP_KERNEL);
	if (!npu)
		return -ENOMEM;
	npu->dev = &pdev->dev;

	res = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!res)
		return -ENODEV;
	npu->regs = devm_ioremap_resource(&pdev->dev, res);
	if (IS_ERR(npu->regs))
		return PTR_ERR(npu->regs);

	version = npu_read(npu, NPU_REG_VERSION);
	if ((version >> 16) != 0x0001)
		return dev_err_probe(&pdev->dev, -ENODEV,
				     "unsupported NPU version %08x\n", version);

	of_property_read_u32(pdev->dev.of_node, "queue-size", &queue_size);
	if (queue_size < 16 || queue_size > NPU_MAX_QUEUE ||
	    !is_power_of_2(queue_size))
		return dev_err_probe(&pdev->dev, -EINVAL,
				     "invalid queue-size %u\n", queue_size);
	npu->queue_size = queue_size;
	npu->queue = dmam_alloc_coherent(&pdev->dev,
					 (size_t)queue_size * NPU_DESCRIPTOR_SIZE,
					 &npu->queue_dma, GFP_KERNEL);
	if (!npu->queue)
		return -ENOMEM;
	npu->dma = dmam_alloc_coherent(&pdev->dev,
				       (size_t)NPU_BUFFER_SLOTS *
					       NPU_BUFFER_SLOT_SIZE,
				       &npu->dma_dma, GFP_KERNEL);
	if (!npu->dma)
		return -ENOMEM;

	npu->irq = platform_get_irq(pdev, 0);
	if (npu->irq < 0)
		return npu->irq;

	init_waitqueue_head(&npu->wq);
	mutex_init(&npu->submit_lock);

	npu_write(npu, NPU_REG_CONTROL, 0);
	npu_write(npu, NPU_REG_QUEUE_BASE_LO, lower_32_bits(npu->queue_dma));
	npu_write(npu, NPU_REG_QUEUE_BASE_HI, upper_32_bits(npu->queue_dma));
	npu_write(npu, NPU_REG_QUEUE_SIZE, queue_size);
	npu_write(npu, NPU_REG_QUEUE_TAIL, 0);
	npu_write(npu, NPU_REG_IRQ_ENABLE, NPU_IRQ_DONE | NPU_IRQ_ERROR);
	npu_write(npu, NPU_REG_CONTROL, 1);

	ret = devm_request_irq(&pdev->dev, npu->irq, npu_irq, 0, "rhetsim-npu", npu);
	if (ret)
		return ret;

	npu->misc.minor = MISC_DYNAMIC_MINOR;
	npu->misc.name = "npu0";
	npu->misc.fops = &npu_fops;
	npu->misc.parent = &pdev->dev;
	ret = misc_register(&npu->misc);
	if (ret)
		return ret;

	platform_set_drvdata(pdev, npu);
	dev_info(&pdev->dev, "NPU v%08x ready, queue %u, irq %d\n",
		 version, queue_size, npu->irq);
	return 0;
}

static int npu_remove(struct platform_device *pdev)
{
	struct npu_dev *npu = platform_get_drvdata(pdev);

	npu_write(npu, NPU_REG_CONTROL, 0);
	npu_write(npu, NPU_REG_IRQ_ENABLE, 0);
	misc_deregister(&npu->misc);
	return 0;
}

static const struct of_device_id npu_of_match[] = {
	{ .compatible = "rhetsim,npu-v0" },
	{ }
};
MODULE_DEVICE_TABLE(of, npu_of_match);

static struct platform_driver npu_driver = {
	.probe = npu_probe,
	.remove = npu_remove,
	.driver = {
		.name = "rhetsim-npu",
		.of_match_table = npu_of_match,
	},
};
module_platform_driver(npu_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("RhetSim NPU v0.1 platform driver");
