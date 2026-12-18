package it.s23u.avviaios;

import android.app.Activity;
import android.os.Bundle;
import android.widget.Toast;

// One tap: root runs /data/local/tmp/avvia_ios.sh (mic bridge, then the iOS switch) detached, in the global mount namespace.
public class Main extends Activity {
    static final String SCRIPT = "#!/system/bin/sh\n# Home-screen \"Avvia iOS\": starts the switch exactly as the OneOS app does (global mount ns, ONEIOS_APP); the mic hook runs inside it.\nO=/data/local/tmp/oneios\nfor p in /proc/[0-9]*; do grep -q \"bin/xnuhost\" $p/cmdline 2>/dev/null && { echo \"iOS already running\"; exit 0; }; done\nBB=$(ls /data/adb/ksu/bin/busybox /data/adb/magisk/busybox 2>/dev/null | head -1)\nC=$O/config/xnuhost.conf\n# mobile data: without Wi-Fi, iOS gets the phone's mobile data (wifi=cell); cell-iradio reads the SIM state\nmkdir -p $O/config; for k in wifi-cell-if-no-wifi cell-iradio; do grep -q \"^$k=\" $C 2>/dev/null || echo \"$k=1\" >> $C; done\ncd $O\nONEIOS_ENGINE=ikernel ONEIOS_APP=1 ONEIOS_ACK_EXPERIMENTAL=1 $BB nsenter -t 1 -m -- $BB setsid /system/bin/sh $O/oneios_switch.sh < /dev/null >> $O/switch.log 2>&1 &\necho \"started $(date)\"\n"; exit 0; }; done\nBB=$(ls /data/adb/ksu/bin/busybox /data/adb/magisk/busybox 2>/dev/null | head -1)\ncd $O\nONEIOS_ENGINE=ikernel ONEIOS_APP=1 ONEIOS_ACK_EXPERIMENTAL=1 $BB nsenter -t 1 -m -- $BB setsid /system/bin/sh $O/oneios_switch.sh < /dev/null >> $O/switch.log 2>&1 &\necho \"started $(date)\"\n";
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        try {
            Runtime.getRuntime().exec(new String[]{"su", "--mount-master", "-c",
                "cat > /data/local/tmp/avvia_ios.sh <<'EOS'\n" + SCRIPT + "EOS\n"
                + "setsid sh /data/local/tmp/avvia_ios.sh > /data/local/tmp/avvia_ios.log 2>&1 < /dev/null &"});
            Toast.makeText(this, "Avvio iOS…", Toast.LENGTH_LONG).show();
        } catch (Exception e) {
            Toast.makeText(this, "Serve il root: " + e.getMessage(), Toast.LENGTH_LONG).show();
        }
        finish();
    }
}
