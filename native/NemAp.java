/*
 * EWF's root helper for the projection access point (#143). svc/fw.sh runs it the way am and settings run:
 *   CLASSPATH=<package>/bin/nemap.jar app_process /system/bin NemAp sync|up|boot|extsync <file>
 * It calls the system Wi-Fi service directly, by reflection, so it needs no SDK and is the same on every image.
 * Build: native/build.sh (writes bin/nemap.jar).
 *
 * The images keep two networks in the AP configuration: the owner's hotspot (SSID, preSharedKey) and the
 * projection one (ConnectivitySSID, ConnectivityPSK). CarPlay and Android Auto always tell the phone the
 * projection one. The EV6/Ioniq 5 framework broadcasts it for the projection AP; the Hyundai/Kia main images'
 * framework (Sonata, Elantra, K5, Ioniq...) always broadcasts the hotspot's, so the phone looks for a network
 * that isn't there.
 *   sync  makes the projection network the hotspot's (only run on those images; the hotspot is left as the
 *         owner set it)
 *   up    starts the projection AP when it is off and client Wi-Fi is off (a shutdown saved it as off)
 *   boot  client Wi-Fi the firmware turned on again at boot goes off and the projection AP starts. Exit 3 when neither
 *         is up yet, 4 when an AP is; told so the next time (seen), it leaves client Wi-Fi on
 *   extsync  makes the projection network the external USB hotspot's, from an ssid=/psk= file written by
 *            projection.carplay-aa's svc/extnet.sh (option A for external adapters), and updates the
 *            projection entry in softap.conf when the vendor store keeps two networks there
 *   native   puts the hotspot's network back in both places (used when external mode ends)
 * Prints one line when it changed something, nothing otherwise. Exit 1 if the Wi-Fi service fails.
 */
import java.lang.reflect.Method;
import java.util.BitSet;

public final class NemAp {
    static final int WIFI_DISABLED = 1, WIFI_ENABLING = 2, WIFI_ENABLED = 3;
    static final int AP_DISABLED = 11, AP_ENABLING = 12, AP_ENABLED = 13, AP_FAILED = 14;
    static final int WPA2_PSK = 4; // WifiConfiguration.KeyMgmt
    static final String SOFTAP = "/data/misc/wifi/softap.conf";
    static Class<?> iface, conf;
    static Object wifi;
    static long poll = 200;

    public static void main(String[] a) {
        String cmd = a.length > 0 ? a[0] : "";
        try {
            iface = Class.forName("android.net.wifi.IWifiManager");
            conf = Class.forName("android.net.wifi.WifiConfiguration");
            Object b = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "wifi");
            wifi = Class.forName("android.net.wifi.IWifiManager$Stub").getMethod("asInterface", Class.forName("android.os.IBinder"))
                    .invoke(null, b);
            if (wifi == null)
                throw new IllegalStateException("no wifi service");
            if (cmd.equals("sync"))
                sync();
            else if (cmd.equals("up"))
                up();
            else if (cmd.equals("boot")) {
                int r = boot(a.length > 1);
                if (r != 0)
                    System.exit(r);
            } else if (cmd.equals("extsync"))
                extsync(a.length > 1 ? a[1] : "/data/nemesis/epp/state/ext-ap.conf");
            else if (cmd.equals("native"))
                restore();
            else {
                System.err.println("usage: NemAp sync|up|boot [seen]|extsync <file>|native");
                System.exit(2);
            }
        } catch (Throwable t) {
            Throwable c = t.getCause() != null ? t.getCause() : t; // reflection wraps the service's exception
            System.err.println("NemAp " + cmd + ": " + c);
            System.exit(1);
        }
    }

    static Object call(String name, Class<?>[] types, Object... args) throws Exception {
        Method m = iface.getMethod(name, types);
        return m.invoke(wifi, args);
    }

    static Object get(Object c, String f) throws Exception {
        return conf.getField(f).get(c);
    }

    static void sync() throws Exception {
        Object c = call("getWifiApConfiguration", new Class<?>[0]);
        if (c == null)
            return;
        String ssid = (String) get(c, "SSID"), psk = (String) get(c, "preSharedKey");
        BitSet km = (BitSet) get(c, "allowedKeyManagement");
        // the phone is given a WPA2 network; an open hotspot can't stand in for it
        if (ssid == null || ssid.length() == 0 || psk == null || psk.length() < 8 || km == null || !km.get(WPA2_PSK))
            return;
        if (ssid.equals(get(c, "ConnectivitySSID")) && psk.equals(get(c, "ConnectivityPSK")))
            return;
        conf.getField("ConnectivitySSID").set(c, ssid);
        conf.getField("ConnectivityPSK").set(c, psk);
        call("setWifiApConfiguration", new Class<?>[] {conf}, c);
        System.out.println("projection network set to the hotspot's (" + ssid + ")");
    }

    /** ssid= and psk= from the external hotspot's config, or null when it is not a WPA2 network. */
    static String[] extConfig(String path) throws Exception {
        String ssid = null, psk = null;
        java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader(path));
        try {
            for (String l; (l = r.readLine()) != null;) {
                int i = l.indexOf('=');
                if (i <= 0) continue;
                String k = l.substring(0, i).trim(), v = l.substring(i + 1);
                if (v.length() >= 2 && ((v.charAt(0) == '"' && v.charAt(v.length() - 1) == '"')
                        || (v.charAt(0) == '\'' && v.charAt(v.length() - 1) == '\'')))
                    v = v.substring(1, v.length() - 1);
                if (k.equals("ssid")) ssid = v;
                else if (k.equals("psk")) psk = v;
            }
        } finally {
            r.close();
        }
        if (ssid == null || ssid.length() == 0 || psk == null || psk.length() < 8) return null;
        return new String[] {ssid, psk};
    }

    static void extsync(String path) throws Exception {
        String[] e = extConfig(path);
        if (e == null)
            throw new IllegalArgumentException("no WPA2 ssid/psk in " + path);
        Object c = call("getWifiApConfiguration", new Class<?>[0]);
        if (c == null)
            throw new IllegalStateException("no AP configuration");
        boolean cfg = !(e[0].equals(get(c, "ConnectivitySSID")) && e[1].equals(get(c, "ConnectivityPSK")));
        if (cfg) {
            java.io.File sf = new java.io.File(SOFTAP);
            long before = sf.lastModified(), size = sf.length();
            conf.getField("ConnectivitySSID").set(c, e[0]);
            conf.getField("ConnectivityPSK").set(c, e[1]);
            call("setWifiApConfiguration", new Class<?>[] {conf}, c);
            waitFor(before, size, 3000); // the store writes softap.conf asynchronously
        }
        boolean soft = false;
        try {
            java.io.File f = new java.io.File(SOFTAP);
            if (SoftapEntry.set(f, 1, e[0], e[1])) {
                soft = true;
                for (int i = 0; i < 5 && !SoftapEntry.matches(f, 1, e[0], e[1]); i++) {
                    Thread.sleep(100);
                    if (SoftapEntry.set(f, 1, e[0], e[1])) soft = true;
                }
            }
        } catch (Exception x) {
            System.err.println("NemAp extsync softap: " + x);
        }
        if (cfg)
            System.out.println("projection network set to the external hotspot's (" + e[0] + ")");
        if (soft)
            System.out.println("projection softap entry set to the external hotspot's (" + e[0] + ")");
    }

    static void restore() throws Exception {
        Object c = call("getWifiApConfiguration", new Class<?>[0]);
        if (c == null) return;
        String ssid = (String) get(c, "SSID"), psk = (String) get(c, "preSharedKey");
        BitSet km = (BitSet) get(c, "allowedKeyManagement");
        boolean ok = ssid != null && ssid.length() > 0 && psk != null && psk.length() >= 8
                && km != null && km.get(WPA2_PSK);
        boolean changed = false;
        if (ok) {
            if (!ssid.equals(get(c, "ConnectivitySSID")) || !psk.equals(get(c, "ConnectivityPSK"))) {
                java.io.File sf = new java.io.File(SOFTAP);
                long before = sf.lastModified(), size = sf.length();
                conf.getField("ConnectivitySSID").set(c, ssid);
                conf.getField("ConnectivityPSK").set(c, psk);
                call("setWifiApConfiguration", new Class<?>[] {conf}, c);
                waitFor(before, size, 3000);
                changed = true;
            }
        } else {
            String cs = (String) get(c, "ConnectivitySSID"), cp = (String) get(c, "ConnectivityPSK");
            if ((cs != null && cs.length() > 0) || (cp != null && cp.length() > 0)) {
                java.io.File sf = new java.io.File(SOFTAP);
                long before = sf.lastModified(), size = sf.length();
                conf.getField("ConnectivitySSID").set(c, null);
                conf.getField("ConnectivityPSK").set(c, null);
                call("setWifiApConfiguration", new Class<?>[] {conf}, c);
                waitFor(before, size, 3000);
                changed = true;
            }
        }
        if (changed)
            System.out.println(ok ? "projection network set to the hotspot's"
                    : "projection network cleared");
        if (SoftapEntry.copy(new java.io.File(SOFTAP), 0, 1))
            System.out.println("projection softap entry set to the hotspot's");
    }

    static void waitFor(long mtime, long size, long ms) throws InterruptedException {
        long end = System.currentTimeMillis() + ms;
        java.io.File f = new java.io.File(SOFTAP);
        while (System.currentTimeMillis() < end) {
            if (f.lastModified() != mtime || f.length() != size) return;
            Thread.sleep(50);
        }
    }

    static int state(String getter) throws Exception {
        return (Integer) call(getter, new Class<?>[0]);
    }

    /** 0: done; 3: neither client Wi-Fi nor an AP is up yet; 4: an AP is up. seen: one was up before. */
    static int boot(boolean seen) throws Exception {
        int client = state("getWifiEnabledState"), ap = state("getWifiApEnabledState");
        boolean on = client == WIFI_ENABLING || client == WIFI_ENABLED;
        if (!on && ap != AP_ENABLING && ap != AP_ENABLED)
            return 3;
        if (on && seen)
            return 0; // the firmware's own start is dropped while an AP is up: this is the user's
        call("setWifiEnabled", new Class<?>[] {boolean.class}, false); // with an AP up it only saves wifi_on=0
        if (!on)
            return 4;
        // an AP asked for before client Wi-Fi is down is dropped by WifiController
        for (int i = 0; state("getWifiEnabledState") != WIFI_DISABLED; i++) {
            if (i == 100) {
                System.out.println("client Wi-Fi stays on: it did not go off, or was turned on again");
                return 0;
            }
            Thread.sleep(poll);
        }
        startAp();
        System.out.println("Wi-Fi was left on before the restart: turned off, projection AP started");
        return 0;
    }

    static void startAp() throws Exception {
        Object c = call("getWifiApConfiguration", new Class<?>[0]);
        call("setWifiApEnabledForConnectivity", new Class<?>[] {conf, boolean.class}, c, true);
    }

    static void up() throws Exception {
        int client = state("getWifiEnabledState"), ap = state("getWifiApEnabledState");
        if (client != WIFI_DISABLED || (ap != AP_DISABLED && ap != AP_FAILED))
            return; // client Wi-Fi has wlan0, or the AP is up or on its way
        startAp();
        System.out.println("projection AP started (it was saved as off at shutdown)");
    }
}
