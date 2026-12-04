# SPDX-License-Identifier: GPL-2.0
#
# Out-of-tree NPU platform driver. The guest kernel must be built with
# CONFIG_MODULES=y; the current rv64imac guest defconfig disables modules, so
# this is a compile/staging target until the module-enabled kernel lands.

KDIR ?= /lib/modules/$(shell uname -r)/build
obj-m := npu.o
ccflags-y += -I$(src)/../uapi

.PHONY: all modules clean

all: modules

modules:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
