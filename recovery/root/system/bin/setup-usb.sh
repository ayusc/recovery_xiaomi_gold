#!/system/bin/sh
set +e

# Ensure MUSB driver is un-throttled and awake
echo 1 > /sys/module/musb_hdrc/parameters/kernel_init_done 2>/dev/null
echo 0 > /sys/devices/platform/mt_usb/saving 2>/dev/null
echo 0 > /sys/devices/platform/11200000.usb0/saving 2>/dev/null
echo peripheral > /sys/class/udc/musb-hdrc/device/../mode 2>/dev/null
echo peripheral > /sys/devices/platform/11200000.usb0/mode 2>/dev/null

# Log USB hardware state
log_msg() {
    echo "[setup-usb] $1" >> /tmp/recovery_usb.log 2>/dev/null
}

log_msg "USB setup guardian starting..."
log_msg "kernel_init_done: $(cat /sys/module/musb_hdrc/parameters/kernel_init_done 2>/dev/null)"
log_msg "UDC devices: $(ls /sys/class/udc 2>/dev/null)"

# Wait up to 5s for adbd to write descriptors to FunctionFS
for i in $(seq 1 50); do
    if [ "$(getprop sys.usb.ffs.ready)" = "1" ]; then
        log_msg "sys.usb.ffs.ready became 1 at iteration $i"
        break
    fi
    sleep 0.1
done

# If UDC is not bound to musb-hdrc, manually complete gadget binding
udc_state=$(cat /config/usb_gadget/g1/UDC 2>/dev/null)
log_msg "Initial UDC state: '$udc_state'"

if [ "$udc_state" != "musb-hdrc" ]; then
    log_msg "UDC not bound to musb-hdrc, applying gadget configuration..."
    echo 1 > /sys/module/musb_hdrc/parameters/kernel_init_done 2>/dev/null
    echo peripheral > /sys/class/udc/musb-hdrc/device/../mode 2>/dev/null

    if [ -d /config/usb_gadget/g1 ]; then
        if [ ! -L /config/usb_gadget/g1/configs/b.1/f1 ] && [ -d /config/usb_gadget/g1/functions/ffs.adb ]; then
            ln -s /config/usb_gadget/g1/functions/ffs.adb /config/usb_gadget/g1/configs/b.1/f1 2>/dev/null
        fi
        echo 0x18D1 > /config/usb_gadget/g1/idVendor 2>/dev/null
        echo 0x4EE7 > /config/usb_gadget/g1/idProduct 2>/dev/null
        echo "adb" > /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration 2>/dev/null
        echo "musb-hdrc" > /config/usb_gadget/g1/UDC 2>/dev/null
        setprop sys.usb.state adb
        log_msg "Post-bind UDC: $(cat /config/usb_gadget/g1/UDC 2>/dev/null)"
    fi
fi

# Ensure adbd is running
adbd_state=$(getprop init.svc.adbd)
log_msg "adbd service state: '$adbd_state'"
if [ "$adbd_state" != "running" ]; then
    log_msg "Starting adbd service..."
    start adbd
fi

log_msg "USB setup guardian complete."
exit 0
