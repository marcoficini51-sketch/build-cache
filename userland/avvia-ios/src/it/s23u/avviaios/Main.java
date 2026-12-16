package it.s23u.avviaios;

import android.app.Activity;
import android.os.Bundle;
import android.widget.Toast;

// One tap: root runs /data/local/tmp/avvia_ios.sh (mic bridge, then the iOS switch) detached, in the global mount namespace.
public class Main extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        try {
            Runtime.getRuntime().exec(new String[]{"su", "--mount-master", "-c",
                "cp /sdcard/Download/avvia_ios.sh /data/local/tmp/ 2>/dev/null; setsid sh /data/local/tmp/avvia_ios.sh > /data/local/tmp/avvia_ios.log 2>&1 < /dev/null &"});
            Toast.makeText(this, "Avvio iOS…", Toast.LENGTH_LONG).show();
        } catch (Exception e) {
            Toast.makeText(this, "Serve il root: " + e.getMessage(), Toast.LENGTH_LONG).show();
        }
        finish();
    }
}
