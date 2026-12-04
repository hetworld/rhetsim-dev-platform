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
            vfdir="/sys/bus/pci/devices/$vf"
            echo "RHETSIM_INSTANCE_SRIOV_VF_RESOURCE=$(/bin/busybox head -n 1 "$vfdir/resource" 2>/dev/null)"
            driver=$(/bin/busybox readlink "$vfdir/driver" 2>/dev/null)
            echo "RHETSIM_INSTANCE_SRIOV_VF_DRIVER=${driver##*/}"
            # PF control plane: query the endpoint mailbox for VF state.
            if [ -f "$dir/vf_status" ]; then
                echo "RHETSIM_INSTANCE_SRIOV_PF_QUERY=$(/bin/busybox cat "$dir/vf_status")"
            fi
            # virtio-pci probes the VF and virtio-net creates its netdev.
            # The netdev hangs off the VF's virtio device, not the PCI
            # device, so scan /sys/class/net and match the virtio parent.
            tries=0
            ifname=
            while [ "$tries" -lt 30 ] && [ -z "$ifname" ]; do
                for netdev in /sys/class/net/*; do
                    [ -e "$netdev" ] || continue
                    name=${netdev##*/}
                    [ "$name" = "lo" ] && continue
                    devlink=$(/bin/busybox readlink "$netdev/device" 2>/dev/null)
                    case "$devlink" in
                        *virtio*) ifname=$name ;;
                    esac
                    [ -n "$ifname" ] && break
                done
                [ -n "$ifname" ] || /bin/busybox sleep 1
                tries=$((tries + 1))
            done
            echo "RHETSIM_INSTANCE_SRIOV_VIRTIO=$(ls "$vfdir" | /bin/busybox tr '\n' ',')"
            echo "RHETSIM_INSTANCE_SRIOV_NET_CLASS=$(ls /sys/class/net | /bin/busybox tr '\n' ',')"
            if [ -n "$ifname" ]; then
                echo "RHETSIM_INSTANCE_SRIOV_NETDEV=$ifname"
                vfmac=$(/bin/busybox cat "/sys/class/net/$ifname/address" 2>/dev/null)
                echo "RHETSIM_INSTANCE_SRIOV_NET_MAC=$vfmac"
                cat > /etc/udhcpc.script <<'UDHCPC'
#!/bin/busybox sh
case "$1" in
    bound|renew)
        /bin/busybox ifconfig "$interface" "$ip" netmask "$subnet" up
        /bin/busybox route add default gw "$router"
        ;;
esac
UDHCPC
                /bin/busybox chmod 755 /etc/udhcpc.script
                /bin/busybox ifconfig "$ifname" up 2>/dev/null
                if /bin/busybox udhcpc -f -q -n -i "$ifname" -t 5 -T 2 \
                    -s /etc/udhcpc.script >/tmp/udhcpc.log 2>&1; then
                    echo RHETSIM_INSTANCE_SRIOV_NET_DHCP_OK
                else
                    echo RHETSIM_INSTANCE_SRIOV_NET_DHCP_FAIL
                    echo "RHETSIM_INSTANCE_SRIOV_DHCP_ERR=$(/bin/busybox cat /tmp/udhcpc.log | /bin/busybox tr '\n' '|')"
                fi
                if /bin/busybox ping -c 1 -W 3 10.0.2.2 >/tmp/ping.log 2>&1; then
                    echo RHETSIM_INSTANCE_SRIOV_NET_PING_OK
                    echo RHETSIM_INSTANCE_SRIOV_OK
                    echo RHETSIM_INSTANCE_STATUS=0
                else
                    echo RHETSIM_INSTANCE_SRIOV_NET_PING_FAIL
                    echo "RHETSIM_INSTANCE_SRIOV_PING_ERR=$(/bin/busybox cat /tmp/ping.log | /bin/busybox tr '\n' '|')"
                    echo RHETSIM_INSTANCE_STATUS=1
                fi
            else
                echo RHETSIM_INSTANCE_SRIOV_NETDEV_MISSING
                echo "RHETSIM_INSTANCE_SRIOV_DMESG=$(/bin/busybox dmesg | /bin/busybox tail -n 30 | /bin/busybox tr '\n' '|')"
                echo RHETSIM_INSTANCE_STATUS=1
            fi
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
