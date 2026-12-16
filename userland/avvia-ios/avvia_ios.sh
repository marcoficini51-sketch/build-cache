#!/system/bin/sh
# Home-screen "Avvia iOS": the same start the manual tests use; oneios_switch.sh runs the mic hook itself.
O=/data/local/tmp/oneios
for p in /proc/[0-9]*; do grep -q "bin/xnuhost" $p/cmdline 2>/dev/null && { echo "iOS already running"; exit 0; }; done
cd $O && ONEIOS_ACK_EXPERIMENTAL=1 sh oneios_switch.sh --check 2>&1 | grep PREFLIGHT
ONEIOS_ACK_EXPERIMENTAL=1 exec sh oneios_switch.sh >> $O/manual_switch.log 2>&1
