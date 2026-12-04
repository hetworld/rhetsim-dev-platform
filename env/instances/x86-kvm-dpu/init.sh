#!/bin/busybox sh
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

find_endpoint() {
    ep=
    for d in /sys/bus/pci/devices/*; do
        [ -f "$d/device" ] || continue
        [ "$(/bin/busybox cat "$d/device")" = "0x1042" ] || continue
        bdf=${d##*/}
        sibling=${bdf%.*}.0
        [ -f "/sys/bus/pci/devices/$sibling/device" ] || continue
        [ "$(/bin/busybox cat "/sys/bus/pci/devices/$sibling/device")" = "0x5256" ] || continue
        ep=$bdf
    done
    echo "$ep"
}

find_pf() {
    pf=
    for d in /sys/bus/pci/devices/*; do
        [ -f "$d/device" ] || continue
        [ "$(/bin/busybox cat "$d/device")" = "0x5256" ] || continue
        pf=${d##*/}
    done
    echo "$pf"
}

wait_vdb() {
    tries=0
    while [ "$tries" -lt 30 ] && [ ! -b /dev/vdb ]; do
        /bin/busybox sleep 1
        tries=$((tries + 1))
    done
    [ -b /dev/vdb ]
}

compare_vdb() {
    if [ -b /dev/vda ] && [ -b /dev/vdb ]; then
        echo RHETSIM_INSTANCE_VDB_OK
        /bin/busybox dd if=/dev/vda of=/tmp/vda-block bs=4096 count=16 2>/dev/null
        /bin/busybox dd if=/tmp/vda-block of=/dev/vdb bs=4096 count=16 conv=notrunc 2>/dev/null
        /bin/busybox dd if=/dev/vdb of=/tmp/vdb-block bs=4096 count=16 2>/dev/null
        if /bin/busybox cmp -s /tmp/vda-block /tmp/vdb-block; then
            echo RHETSIM_INSTANCE_MATCH
            return 0
        fi
        echo RHETSIM_INSTANCE_MISMATCH
    else
        echo RHETSIM_INSTANCE_VDB_MISSING
    fi
    return 1
}

finish() {
    /bin/busybox sync
    /bin/busybox poweroff -f
    exit 0
}

case "$scenario" in
shell)
    echo RHETSIM_INSTANCE_SHELL
    /bin/busybox sleep 1
    if [ -c /dev/hvc0 ]; then
        exec </dev/hvc0 >/dev/hvc0 2>&1
    fi
    /bin/busybox --install -s /bin 2>/dev/null
    export PATH=/bin:/sbin:/usr/bin:/usr/sbin
    echo "x86-kvm-dpu shell ($(uname -r))"
    echo "endpoint: $(find_endpoint)"
    if [ -x /bin/dash ]; then
        export PS1='x86-kvm-dpu # '
        exec /bin/dash -i
    fi
    exec /bin/busybox sh
    ;;
baremetal)
    [ -f /hetero_pci.ko ] && /bin/busybox insmod /hetero_pci.ko
    if [ -x /hetero-test ]; then
        /hetero-test ring; echo "RHETSIM_INSTANCE_HETERO_RING=$?"
        if [ -c /dev/hetero ]; then
            /hetero-test ioctl; echo "RHETSIM_INSTANCE_HETERO_IOCTL=$?"
            /hetero-test dma; echo "RHETSIM_INSTANCE_HETERO_DMA=$?"
            /hetero-test batch; echo "RHETSIM_INSTANCE_HETERO_BATCH=$?"
            /hetero-test inner; echo "RHETSIM_INSTANCE_HETERO_INNER=$?"
        fi
    else
        echo RHETSIM_INSTANCE_HETERO_MISSING
    fi
    finish
    ;;
virtio|inner)
    if [ "$scenario" = inner ]; then
        /bin/busybox sleep 90
    fi
    if wait_vdb && compare_vdb; then
        echo RHETSIM_INSTANCE_STATUS=0
    else
        echo RHETSIM_INSTANCE_STATUS=1
    fi
    finish
    ;;
sriov)
    pf=$(find_pf)
    echo "RHETSIM_INSTANCE_PF=$pf"
    if [ -z "$pf" ]; then
        echo RHETSIM_INSTANCE_SRIOV_MISSING
        echo RHETSIM_INSTANCE_STATUS=1
        finish
    fi
    [ -f /hetero_pci.ko ] && /bin/busybox insmod /hetero_pci.ko
    /bin/busybox sleep 1
    dir=/sys/bus/pci/devices/$pf
    if [ ! -f "$dir/sriov_totalvfs" ]; then
        echo RHETSIM_INSTANCE_SRIOV_UNSUPPORTED
        echo RHETSIM_INSTANCE_STATUS=1
        finish
    fi
    echo "RHETSIM_INSTANCE_SRIOV_TOTAL=$(/bin/busybox cat "$dir/sriov_totalvfs")"
    if echo 1 > "$dir/sriov_numvfs" 2>/dev/null; then
        /bin/busybox sleep 1
        echo "RHETSIM_INSTANCE_SRIOV_NUM=$(/bin/busybox cat "$dir/sriov_numvfs")"
        vf=$(/bin/busybox readlink "$dir/virtfn0" 2>/dev/null)
        vf=${vf##*/}
        echo "RHETSIM_INSTANCE_SRIOV_VF=$vf"
        if [ -n "$vf" ] && [ -f "/sys/bus/pci/devices/$vf/device" ]; then
            echo "RHETSIM_INSTANCE_SRIOV_DEVICE=$(/bin/busybox cat "/sys/bus/pci/devices/$vf/device")"
            echo RHETSIM_INSTANCE_SRIOV_OK
            echo RHETSIM_INSTANCE_STATUS=0
        else
            echo RHETSIM_INSTANCE_STATUS=1
        fi
    else
        echo RHETSIM_INSTANCE_SRIOV_ENABLE_FAILED
        echo "RHETSIM_INSTANCE_SRIOV_ERR=$(/bin/busybox dmesg | /bin/busybox tail -n 20 | /bin/busybox tr '\n' '|')"
        echo RHETSIM_INSTANCE_STATUS=1
    fi
    finish
    ;;
vdpa|shell-vdpa)
    /bin/busybox sleep 90
    ep=$(find_endpoint)
    echo "RHETSIM_INSTANCE_BDF=$ep"
    if [ -z "$ep" ]; then
        echo RHETSIM_INSTANCE_BDF_MISSING
        echo RHETSIM_INSTANCE_STATUS=1
        finish
    fi
    [ -e "/sys/bus/pci/devices/$ep/driver" ] &&
        echo "$ep" > /sys/bus/pci/drivers/virtio-pci/unbind
    /bin/busybox insmod /vdpa/vdpa.ko 2>/dev/null
    /bin/busybox insmod /vdpa/vp_vdpa.ko 2>/dev/null
    /bin/busybox insmod /vdpa/virtio_vdpa.ko 2>/dev/null
    echo -n vp-vdpa > "/sys/bus/pci/devices/$ep/driver_override"
    echo "$ep" > /sys/bus/pci/drivers/vp-vdpa/bind
    /bin/busybox sleep 1
    /usr/sbin/vdpa mgmtdev show
    /usr/sbin/vdpa dev add name blk0 mgmtdev "pci/$ep"
    wait_vdb
    /usr/sbin/vdpa dev show
    if compare_vdb; then
        echo RHETSIM_INSTANCE_STATUS=0
    else
        echo RHETSIM_INSTANCE_STATUS=1
    fi
    finish
    ;;
*)
    echo "unknown scenario '$scenario'; starting a shell"
    exec /bin/busybox sh
    ;;
esac
