#!/bin/busybox sh
# PID 1 for the plain x86 KVM instance.
#
# There is no initrd and no systemd: mount the pseudo filesystems, select a
# scenario from rhetsim.scenario=, then either start a shell on the virtio
# console (host stdin/stdout are wired to /dev/hvc0) or run a non-interactive
# boot check and power off through ACPI.
/bin/busybox mount -t devtmpfs devtmpfs /dev 2>/dev/null
/bin/busybox mount -t proc proc /proc 2>/dev/null
/bin/busybox mount -t sysfs sysfs /sys 2>/dev/null
exec >/dev/ttyS0 2>&1 </dev/ttyS0

scenario=shell
for arg in $(/bin/busybox cat /proc/cmdline); do
    case "$arg" in
        rhetsim.scenario=*) scenario="${arg#*=}" ;;
    esac
done
echo "RHETSIM_INSTANCE_SCENARIO=$scenario"

/bin/busybox --install -s /bin 2>/dev/null
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

finish() {
    sync
    echo "RHETSIM_INSTANCE_STATUS=$1"
    poweroff -f
    exit 0
}

case "$scenario" in
shell)
    echo RHETSIM_INSTANCE_SHELL
    echo "x86-kvm shell ($(uname -r))"
    /bin/busybox sleep 1
    # COM1 only mirrors kernel output; interactive input goes through the
    # virtio console, whose host side is the simulator's stdin/stdout.
    if [ -c /dev/hvc0 ]; then
        exec </dev/hvc0 >/dev/hvc0 2>&1
    fi
    export PS1='x86-kvm # '
    if [ -x /bin/dash ]; then
        exec /bin/dash -i
    fi
    exec /bin/busybox sh
    ;;
boot)
    echo RHETSIM_INSTANCE_BOOT
    echo "x86-kvm boot ($(uname -r))"
    status=0
    if [ -b /dev/vda ]; then
        echo RHETSIM_INSTANCE_VDA_OK
    else
        echo RHETSIM_INSTANCE_VDA_MISSING
        status=1
    fi
    if [ -c /dev/hvc0 ]; then
        echo RHETSIM_INSTANCE_HVC0_OK
    else
        echo RHETSIM_INSTANCE_HVC0_MISSING
        status=1
    fi
    finish "$status"
    ;;
reboot)
    echo RHETSIM_INSTANCE_REBOOT
    /bin/busybox sync
    /bin/busybox reboot -f
    exit 0
    ;;
*)
    echo "unknown scenario '$scenario'; starting a shell"
    exec /bin/busybox sh
    ;;
esac
