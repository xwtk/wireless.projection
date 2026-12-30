#!/system/bin/sh
# The service is stopped by now (SIGKILL can beat its trap): take its hotspot firewall rules out.
sh ./svc/fw.sh down
# The stock Android Auto app keeps a random position in a key made from its model name, which this package makes longer
# (standard_m_5_wireless). Past the end of the shorter key, every wired connection crashes the app, for good. The app
# makes a new file when it is gone; .bak would bring the old one back.
AA=$EWF_ROOT/data/data/com.google.android.projection.sink/shared_prefs/local_bt_addr.xml
rm -f "$AA" "$AA.bak"
exit 0
