#!/system/bin/sh
set +e

# Ensure MUSB controller is awake & un-throttled
echo 1 > /sys/module/musb_hdrc/parameters/kernel_init_done 2>/dev/null
echo 0 > /sys/devices/platform/mt_usb/saving 2>/dev/null
echo 0 > /sys/devices/platform/11200000.usb0/saving 2>/dev/null
echo peripheral > /sys/class/udc/musb-hdrc/device/../mode 2>/dev/null
echo peripheral > /sys/devices/platform/11200000.usb0/mode 2>/dev/null

moddir=/lib/modules

# 1. Flashlight & LED Drivers (in strict dependency order)
insmod $moddir/mt6360-core.ko 2>/dev/null
insmod $moddir/mt6360-regulator.ko 2>/dev/null
insmod $moddir/pmic_lbat_service.ko 2>/dev/null
insmod $moddir/pmic_lvsys_notify.ko 2>/dev/null
insmod $moddir/mtk_battery_oc_throttling.ko 2>/dev/null
insmod $moddir/mtk_low_battery_throttling.ko 2>/dev/null
insmod $moddir/mtk_dynamic_loading_throttling.ko 2>/dev/null
insmod $moddir/mtk_mdpm_v1.ko 2>/dev/null
insmod $moddir/mtk_pbm.ko 2>/dev/null
insmod $moddir/v4l2-flash-led-class.ko 2>/dev/null
insmod $moddir/flashlight.ko 2>/dev/null
insmod $moddir/leds-mt6360.ko 2>/dev/null

chmod 0666 /sys/class/leds/mt6360_flash_ch1/brightness 2>/dev/null
chmod 0666 /sys/class/leds/mt6360_flash_ch2/brightness 2>/dev/null
chown system system /sys/class/leds/mt6360_flash_ch1/brightness 2>/dev/null
chown system system /sys/class/leds/mt6360_flash_ch2/brightness 2>/dev/null

# 2. Ensure DLKM partitions and NVRAM directories are mounted
mkdir -p /system_dlkm /vendor_dlkm /mnt/vendor/nvdata /mnt/vendor/nvcfg /nvdata /nvcfg /data/nvram 2>/dev/null
mount -t erofs -o ro /dev/block/mapper/system_dlkm /system_dlkm 2>/dev/null || mount -t erofs -o ro /dev/block/dm-5 /system_dlkm 2>/dev/null
mount -t erofs -o ro /dev/block/mapper/vendor_dlkm /vendor_dlkm 2>/dev/null || mount -t erofs -o ro /dev/block/dm-8 /vendor_dlkm 2>/dev/null
mount -t ext4 -o ro /dev/block/by-name/nvdata /mnt/vendor/nvdata 2>/dev/null
mount -t ext4 -o ro /dev/block/by-name/nvcfg /mnt/vendor/nvcfg 2>/dev/null
mount --bind /mnt/vendor/nvdata /nvdata 2>/dev/null
mount --bind /mnt/vendor/nvcfg /nvcfg 2>/dev/null
mount --bind /mnt/vendor/nvdata /data/nvram 2>/dev/null

# 3. Wi-Fi & WMT Connectivity Module Dependencies (in strict dependency order)
insmod $moddir/aee_aed.ko 2>/dev/null
insmod $moddir/emi-mpu.ko 2>/dev/null
insmod $moddir/mtk_disp_notify.ko 2>/dev/null

# Load GKI-signed rfkill and cfg80211
insmod /system_dlkm/lib/modules/rfkill.ko 2>/dev/null || insmod /vendor_dlkm/lib/modules/rfkill.ko 2>/dev/null || insmod $moddir/rfkill.ko 2>/dev/null
insmod /vendor_dlkm/lib/modules/cfg80211.ko 2>/dev/null || insmod $moddir/cfg80211.ko 2>/dev/null

insmod $moddir/rps_perf.ko 2>/dev/null
insmod $moddir/ccci_util_lib.ko 2>/dev/null
insmod $moddir/ccci_auxadc.ko 2>/dev/null
insmod $moddir/ccmni.ko 2>/dev/null
insmod $moddir/conn_md_drv.ko 2>/dev/null
insmod $moddir/connadp.ko 2>/dev/null
insmod $moddir/device-apc-common.ko 2>/dev/null
insmod $moddir/device-apc-mt6833.ko 2>/dev/null
insmod $moddir/ccci_md_all.ko 2>/dev/null
insmod $moddir/btif_drv.ko 2>/dev/null
insmod $moddir/mddp.ko 2>/dev/null

# 4. MediaTek WMT Connectivity driver
insmod /vendor_dlkm/lib/modules/wmt_drv.ko 2>/dev/null || insmod $moddir/wmt_drv.ko 2>/dev/null

# Allow access to connectivity nodes
chmod 0666 /dev/stpwmt 2>/dev/null
chmod 0666 /dev/wmtdetect 2>/dev/null
chmod 0666 /dev/wmtWifi 2>/dev/null
chown system system /dev/stpwmt 2>/dev/null
chown system system /dev/wmtdetect 2>/dev/null
chown wifi wifi /dev/wmtWifi 2>/dev/null

# Signal init that WMT driver is ready so wmt_loader & wmt_launcher start
setprop vendor.wmt.driver.loaded 1

# 5. Wait for wmt_loader to bring connsys up
for i in $(seq 1 30); do
    if [ "$(getprop vendor.connsys.driver.ready)" = "yes" ]; then
        break
    fi
    sleep 0.5
done

# Load Wi-Fi driver
insmod /vendor_dlkm/lib/modules/wmt_chrdev_wifi.ko 2>/dev/null || insmod $moddir/wmt_chrdev_wifi.ko 2>/dev/null
insmod /vendor_dlkm/lib/modules/wlan_drv_gen4m_6833.ko 2>/dev/null || insmod $moddir/wlan_drv_gen4m_6833.ko 2>/dev/null

# Ensure /dev/wmtWifi is created as a character device node (major 493, minor 0)
for i in $(seq 1 50); do
    if [ -e /sys/class/wmtWifi/wmtWifi/dev ] || [ -c /dev/wmtWifi ]; then
        break
    fi
    sleep 0.1
done

if [ ! -c /dev/wmtWifi ]; then
    rm -f /dev/wmtWifi
    devnum=$(cat /sys/class/wmtWifi/wmtWifi/dev 2>/dev/null | tr ':' ' ')
    if [ -n "$devnum" ]; then
        mknod /dev/wmtWifi c $devnum 2>/dev/null
    else
        mknod /dev/wmtWifi c 493 0 2>/dev/null
    fi
fi
chmod 0666 /dev/wmtWifi 2>/dev/null
chown wifi wifi /dev/wmtWifi 2>/dev/null

# Run wlan_assistant once to inject NVRAM calibration
if [ -x /vendor/bin/wlan_assistant ]; then
    /vendor/bin/wlan_assistant &
    sleep 1
fi

# Turn Wi-Fi subsystem power ON via WMT char dev
if [ -c /dev/wmtWifi ]; then
    echo -n 1 > /dev/wmtWifi
fi

# Wait for wlan0 netdevice to appear in sysfs (up to 10s)
for i in $(seq 1 100); do
    if [ "$i" = "50" ] && [ -c /dev/wmtWifi ]; then
        echo -n 1 > /dev/wmtWifi
    fi
    if [ -d /sys/class/net/wlan0 ]; then
        mkdir -p /tmp/recovery/sockets
        if [ ! -f /tmp/recovery/wpa_supplicant.conf ]; then
            printf 'ctrl_interface=/tmp/recovery/sockets\nupdate_config=1\npmf=1\nsae_pwe=2\n' > /tmp/recovery/wpa_supplicant.conf
        fi
        chown -R 1010:1010 /tmp/recovery 2>/dev/null
        chmod 0775 /tmp/recovery 2>/dev/null
        chmod 0775 /tmp/recovery/sockets 2>/dev/null
        chmod 0660 /tmp/recovery/wpa_supplicant.conf 2>/dev/null
        setprop wifi.driver.ready true
        break
    fi
    sleep 0.1
done

# Ensure SSL certificates and DNS are configured for recovery internet access
mkdir -p /system/etc/security /system/etc/ssl/certs /etc/ssl/certs 2>/dev/null
if [ -f /system/etc/security/cacert.pem ]; then
    ln -sf /system/etc/security/cacert.pem /system/etc/ssl/cert.pem 2>/dev/null
    ln -sf /system/etc/security/cacert.pem /system/etc/ssl/certs/ca-certificates.crt 2>/dev/null
fi

# Ensure busybox symlink exists in /system/bin if present in /sbin
if [ -x /sbin/busybox ] && [ ! -e /system/bin/busybox ]; then
    ln -sf /sbin/busybox /system/bin/busybox 2>/dev/null
fi

# Pre-populate public DNS fallbacks and Android DNS properties
setprop net.dns1 8.8.8.8
setprop net.dns2 1.1.1.1
if [ ! -s /etc/resolv.conf ]; then
    printf 'options timeout:2 attempts:2\nnameserver 8.8.8.8\nnameserver 1.1.1.1\nnameserver 9.9.9.9\n' > /etc/resolv.conf
fi

# Provide compatibility device nodes for aera-browser-jail (minijail) on MediaTek
touch /dev/kgsl-3d0 /dev/ion 2>/dev/null
mkdir -p /dev/shm 2>/dev/null
chmod 0666 /dev/kgsl-3d0 /dev/ion 2>/dev/null

# Synchronize timezone with installed Android OS
if [ -f /data/property/persistent_properties ]; then
    os_tz=$(grep -a "persist.sys.timezone" /data/property/persistent_properties 2>/dev/null | tr -d '\000-\037' | sed 's/.*persist\.sys\.timezone//' | tr -d ' ')
    if [ -n "$os_tz" ]; then
        setprop persist.sys.timezone "$os_tz"
        case "$os_tz" in
            Asia/Kolkata|Asia/Calcutta)
                posix_tz="IST-5:30"
                ;;
            *)
                posix_tz="$os_tz"
                ;;
        esac
        if [ -f /sdcard/AERA/preferences.conf ] && [ -n "$posix_tz" ]; then
            sed -i "s|^timezone=.*|timezone=$posix_tz|" /sdcard/AERA/preferences.conf 2>/dev/null
        fi
    fi
fi

# Background Network Time Sync: automatically sync system clock once Wi-Fi acquires IP
(
    parse_http_date() {
        awk '/[Dd]ate:/ { m["Jan"]="01";m["Feb"]="02";m["Mar"]="03";m["Apr"]="04";m["May"]="05";m["Jun"]="06";m["Jul"]="07";m["Aug"]="08";m["Sep"]="09";m["Oct"]="10";m["Nov"]="11";m["Dec"]="12"; split($6, t, ":"); printf "%s%02d%s%s%s.%s\n", m[$4], $3, t[1], t[2], $5, t[3]; exit }'
    }
    for attempt in $(seq 1 60); do
        if [ -n "$(toybox ifconfig wlan0 2>/dev/null | grep 'inet addr')" ]; then
            utc_ts=""
            if [ -x /sbin/busybox ]; then
                utc_ts=$(/sbin/busybox wget -S --spider http://clients3.google.com/generate_204 2>&1 | parse_http_date)
            fi
            if [ -z "$utc_ts" ] && [ -x /system/bin/curl ]; then
                utc_ts=$(/system/bin/curl -sI http://clients3.google.com/generate_204 2>&1 | parse_http_date)
            fi
            if [ -n "$utc_ts" ]; then
                toybox date -u "$utc_ts" 2>/dev/null || /sbin/busybox date -u "$utc_ts" 2>/dev/null
                break
            fi
        fi
        sleep 2
    done
) &

# Stage SiPA speaker amp firmware from vendor partition before loading snd-soc-sipa.ko
if [ ! -f /vendor/firmware/sipa.bin ]; then
    slot=$(getprop ro.boot.slot_suffix 2>/dev/null)
    mkdir -p /tmp/.v_fw /vendor/firmware 2>/dev/null
    for vdev in "/dev/block/mapper/vendor${slot}" "/dev/block/mapper/vendor"; do
        if [ -b "$vdev" ] && mount -o ro "$vdev" /tmp/.v_fw 2>/dev/null; then
            if [ -f /tmp/.v_fw/firmware/sipa.bin ]; then
                cp /tmp/.v_fw/firmware/sipa.bin /vendor/firmware/sipa.bin 2>/dev/null
                chmod 0644 /vendor/firmware/sipa.bin 2>/dev/null
            fi
            umount /tmp/.v_fw 2>/dev/null
            break
        fi
    done
    rmdir /tmp/.v_fw 2>/dev/null
fi

# Load MediaTek MT6833 ASoC audio drivers from /vendor_dlkm so sound card comes up
for m in nvmem-mt635x-efuse.ko mtk-mbox.ko mtk_rpmsg_mbox.ko mtk_tinysys_ipi.ko \
         mtk-btcvsd.ko extdev_io_class.ko snd-soc-rt5509.ko mtk-sp-spk-amp.ko \
         snd-soc-sipa.ko snd-soc-sipa-tuning.ko snd-soc-aw87xx.ko \
         mt6359p-accdet.ko snd-soc-mt6359.ko mtk-afe-external.ko \
         snd-soc-mtk-common.ko snd-soc-mt6833-afe.ko mt6833-mt6359p.ko; do
    insmod "/vendor_dlkm/lib/modules/$m" 2>/dev/null || insmod "$moddir/$m" 2>/dev/null
done
chmod 0666 /dev/snd/* 2>/dev/null

# Load MediaTek CPU DVFS, DRAM devfreq, Mali GPU, and thermal sensor modules
for m in mediatek_static_power.ko Upower.ko mtk_cpuhp.ko mtk_ppm_v3.ko \
         mcupm.ko CPU_DVFS.ko cpumaxfreq.ko \
         mtk_gpu_hal.ko mtk_gpufreq_wrapper_legacy.ko mtk_gpufreq_mt6833.ko \
         sspm.ko mtk_qos.ko mtk_gpu_qos.ko ged.ko \
         mali_mgm_mt6833_r49.ko mali_prot_alloc_mt6833_r49.ko mali_kbase_mt6833_r49.ko \
         leds-mtk.ko imgsensor_isp6s.ko thermal_monitor.ko; do
    insmod "/vendor_dlkm/lib/modules/$m" 2>/dev/null || insmod "$moddir/$m" 2>/dev/null
done
for p in /sys/devices/system/cpu/cpufreq/policy*; do
    if [ -d "$p" ]; then
        echo schedutil > "$p/scaling_governor" 2>/dev/null
        echo 500 > "$p/schedutil/rate_limit_us" 2>/dev/null
        cat "$p/cpuinfo_max_freq" > "$p/scaling_max_freq" 2>/dev/null
    fi
done
if [ -w /sys/class/devfreq/mtk-dvfsrc-devfreq/userspace/set_freq ]; then
    max_ddr=$(tr ' ' '\n' < /sys/class/devfreq/mtk-dvfsrc-devfreq/available_frequencies 2>/dev/null | sort -n | tail -n 1)
    [ -n "$max_ddr" ] && echo "$max_ddr" > /sys/class/devfreq/mtk-dvfsrc-devfreq/userspace/set_freq 2>/dev/null
fi

exit 0
