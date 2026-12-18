#!/system/bin/sh
# Home-screen "Avvia iOS": starts the switch exactly as the OneOS app does (global mount ns, ONEIOS_APP); the mic hook runs inside it.
O=/data/local/tmp/oneios
for p in /proc/[0-9]*; do grep -q "bin/xnuhost" $p/cmdline 2>/dev/null && { echo "iOS already running"; exit 0; }; done
BB=$(ls /data/adb/ksu/bin/busybox /data/adb/magisk/busybox 2>/dev/null | head -1)
C=$O/config/xnuhost.conf
# mobile data: without Wi-Fi, iOS gets the phone's mobile data (wifi=cell); cell-iradio reads the SIM state
mkdir -p $O/config; for k in wifi-cell-if-no-wifi cell-iradio; do grep -q "^$k=" $C 2>/dev/null || echo "$k=1" >> $C; done
cd $O
ONEIOS_ENGINE=ikernel ONEIOS_APP=1 ONEIOS_ACK_EXPERIMENTAL=1 $BB nsenter -t 1 -m -- $BB setsid /system/bin/sh $O/oneios_switch.sh < /dev/null >> $O/switch.log 2>&1 &
echo "started $(date)"
