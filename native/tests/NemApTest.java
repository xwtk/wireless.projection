import java.util.ArrayList;
import java.util.List;

/** Host only: NemAp boot against a fake Wi-Fi service. */
public final class NemApTest {
    public static final class Conf {
    }

    public interface Wifi {
        int getWifiEnabledState();
        int getWifiApEnabledState();
        boolean setWifiEnabled(boolean on);
        Conf getWifiApConfiguration();
        void setWifiApEnabledForConnectivity(Conf c, boolean on);
    }

    /** Client Wi-Fi takes `slow` more questions to go down, as WifiStateMachine does. */
    public static final class Fake implements Wifi {
        final List<String> calls = new ArrayList<String>();
        int client, ap, slow;

        Fake(int client, int ap, int slow) {
            this.client = client;
            this.ap = ap;
            this.slow = slow;
        }

        public int getWifiEnabledState() {
            if (client == 0 && slow-- <= 0) client = 1;
            return client;
        }

        public int getWifiApEnabledState() {
            return ap;
        }

        public boolean setWifiEnabled(boolean on) {
            calls.add("wifi " + on);
            client = 0;
            return true;
        }

        public Conf getWifiApConfiguration() {
            return new Conf();
        }

        public void setWifiApEnabledForConnectivity(Conf c, boolean on) {
            calls.add("ap " + on + " client=" + client);
        }
    }

    static void check(String what, boolean ok) {
        System.out.println((ok ? "ok: " : "FAIL: ") + what);
        if (!ok) System.exit(1);
    }

    static Fake with(int client, int ap, int slow) {
        Fake f = new Fake(client, ap, slow);
        NemAp.wifi = f;
        return f;
    }

    public static void main(String[] a) throws Exception {
        NemAp.iface = Wifi.class;
        NemAp.conf = Conf.class;
        NemAp.poll = 1;
        for (int client : new int[] {2, 3}) {
            Fake f = with(client, 11, 4);
            check("client Wi-Fi " + client + ": off, and the AP only once it is down",
                    NemAp.boot() && f.calls.toString().equals("[wifi false, ap true client=1]"));
        }
        Fake f = with(1, 13, 0);
        check("AP up already (EV6): Wi-Fi saved as off, the AP left alone", NemAp.boot() && f.calls.toString().equals("[wifi false]"));
        f = with(1, 11, 0);
        check("neither up yet: nothing touched, asked again", !NemAp.boot() && f.calls.isEmpty());
        f = with(3, 11, 1000);
        boolean threw = false;
        try {
            NemAp.boot();
        } catch (IllegalStateException e) {
            threw = true;
        }
        check("client Wi-Fi never goes down: no AP asked for", threw && f.calls.toString().equals("[wifi false]"));
        f = with(1, 11, 0);
        NemAp.up();
        check("up: AP started as before", f.calls.toString().equals("[ap true client=1]"));
        f = with(3, 11, 0);
        NemAp.up();
        check("up: client Wi-Fi on is still left alone", f.calls.isEmpty());
    }
}
