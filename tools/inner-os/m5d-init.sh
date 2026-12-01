#!/bin/sh
# M5-D inner Linux init: start the virtio-blk service and keep the standard
# RhetSim boot markers/shell.

/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
/bin/busybox mknod /dev/mem c 1 1 2>/dev/null

echo "RHETSIM_INIT_BEGIN"
/m5d-service >/dev/ttyS0 2>&1 &
echo "RHETSIM_INIT_SLEEP"
/bin/busybox sleep 1
echo "RHETSIM_INIT_SLEPT"
/bin/busybox sleep 1
echo "RHETSIM_INIT_OK"

exec </dev/ttyS0 >/dev/ttyS0 2>&1
exec /bin/setsid -c /bin/sh -i
