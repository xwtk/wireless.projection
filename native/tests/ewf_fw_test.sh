#!/bin/bash
# Host only (bash stands in for mksh unless EWF_SH=mksh; no guest run): wireless.projection's svc/fw.sh against a fake
# iptables. The chain goes in first with every rule, survives a stock reload, and comes out on down.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
FW=$ROOT/svc/fw.sh
SH=${EWF_SH:-bash} # EWF_SH=mksh runs fw.sh in the unit's shell
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
export FAKE_IPT=$W
for v in 4 6; do
    n=iptables; [ $v = 6 ] && n=ip6tables
    printf '#!/bin/sh\nexec python3 -I "%s" %s "$@"\n' "$ROOT/native/tests/fake_iptables.py" $v > "$W/bin/$n"
done
# Wireless ADB's props from $W/adb_en and $W/adb_port, sys.boot_completed from $W/boot (absent: empty); everything else
# "stopped". Every prop asked for is a line in $W/props
printf '#!/bin/sh\ncd %s\necho "$1" >> props\ncase "$1" in persist.service.adb.tcp.enable) cat adb_en 2>/dev/null ;; service.adb.tcp.port) cat adb_port 2>/dev/null ;; sys.boot_completed) cat boot 2>/dev/null ;; *) echo stopped ;; esac\n' "$W" > "$W/bin/getprop"
# settings get|put global wifi_ap_on [v], in $W/ap, and wifi_on in $W/wifi_on; FAKE_SETTINGS_DOWN=1 fails like it does before zygote
printf '#!/bin/sh\n[ -n "$FAKE_SETTINGS_DOWN" ] && exit 1\nf=%s/ap\n[ "$3" = wifi_on ] && f=${f%%ap}wifi_on\nif [ "$1" = put ]; then echo "$4" > "$f"; elif [ -s "$f" ]; then cat "$f"; else echo null; fi\n' "$W" > "$W/bin/settings"
# bin/nemap.jar through app_process: each command (sync|up|boot) and its class path go to $W/nemap.log. boot exits with $W/bootrc's first
# line, which is used up, or 0; what it is told (seen) goes to $W/seen
printf '#!/bin/sh\necho "$3 $CLASSPATH" >> %s/nemap.log\n[ "$3" = up ] && echo "projection AP started"\n[ "$3" = boot ] || exit 0\ncd %s\necho "$4" >> seen\nr=$(sed -n 1p bootrc 2>/dev/null)\n[ -s bootrc ] && sed -i 1d bootrc\n[ "${r:-0}" = 0 ] && echo "Wi-Fi was left on"\nexit ${r:-0}\n' "$W" "$W" > "$W/bin/app_process"
printf '#!/bin/sh\nmd5sum "$@"\n' > "$W/bin/md5"
# toolbox ifconfig: eth0's address is $W/eth0; setting one is also a line in $W/eth0.set
printf '#!/bin/sh\ncd %s\n[ -n "$2" ] && { echo "$2" >> eth0.set; echo "$2" > eth0; exit 0; }\necho "$1: ip $(cat eth0 2>/dev/null || echo 0.0.0.0) mask 255.255.255.0 flags [up broadcast running multicast]"\n' "$W" > "$W/bin/ifconfig"
chmod +x "$W/bin/"*
# the unit's files under EWF_ROOT: a Hyundai/Kia main image (services.odex without ConnectivitySSID)
export EWF_ROOT=$W/root
mkdir -p "$EWF_ROOT/system/framework" "$EWF_ROOT/data/misc/wifi"
echo "dex NetworkManagementService" > "$EWF_ROOT/system/framework/services.odex"
echo "conf 1" > "$EWF_ROOT/data/misc/wifi/softap.conf"
export PATH=$W/bin:$PATH
print() { shift 2; echo "$*"; } # mksh's print -r --
export -f print
fail=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }
first() { iptables -S INPUT | grep -m1 '^-A ' || true; }
count() { "$1" -S NEM_WPP 2>/dev/null | grep -c '^-A ' || true; }

out=$(FAKE_SETTINGS_DOWN=1 $SH "$FW" once)
check "Android not up yet: wifi_ap_on untouched, no error" '[ ! -e "$W/ap" ] && ! echo "$out" | grep -q wifi_ap_on'
check "Android not up yet: the helper is not run" '[ ! -e "$W/nemap.log" ]'
rm -f "$W"/*.json
out=$($SH "$FW" once)
check "wifi_ap_on unset: set to 1 (Hyundai US image restores the AP at boot)" '[ "$(cat "$W/ap")" = 1 ] && echo "$out" | grep -q "wifi_ap_on 1"'
check "wifi_ap_on was off at boot: the AP is started now (#143)" 'grep -q "^up " "$W/nemap.log" && echo "$out" | grep -q "projection AP started"'
check "the helper runs from the package's bin/nemap.jar" 'grep -q "^up .*/svc/\.\./bin/nemap\.jar$" "$W/nemap.log"'
check "Hyundai/Kia main image: the projection network is synced (#143)" 'grep -q "^sync " "$W/nemap.log"'
rm -f "$W/nemap.log"
$SH "$FW" once > /dev/null
check "wifi_ap_on already 1: the AP is left to WifiService" '! grep -q "^up " "$W/nemap.log"'
mkdir -p "$EWF_ROOT/data/nemesis/epp/state"
echo "external rtwlan0 HKG_USB_Hotspot" > "$EWF_ROOT/data/nemesis/epp/state/projection_net"
rm -f "$W/nemap.log"
$SH "$FW" once > /dev/null
check "external adapter selected: native sync does not overwrite it" '[ ! -e "$W/nemap.log" ]'
# external-unavailable matches the existing external* guard and names no interface.
echo "external-unavailable config" > "$EWF_ROOT/data/nemesis/epp/state/projection_net"
rm -f "$W/nemap.log"
$SH "$FW" once > /dev/null
check "external unavailable: native sync is not invoked" '[ ! -e "$W/nemap.log" ]'
rm -f "$EWF_ROOT/data/nemesis/epp/state/projection_net"
rm -f "$W/nemap.log"
$SH "$FW" once > /dev/null
check "missing external marker: normal native sync still runs" 'grep -q "^sync " "$W/nemap.log"'
echo "dex ConnectivitySSID" > "$EWF_ROOT/system/framework/services.odex"
rm -f "$W/nemap.log"
$SH "$FW" once > /dev/null
check "EV6/Ioniq 5 image (broadcasts the projection network): no sync" '[ ! -e "$W/nemap.log" ]'
check "first run puts both chains in" '[ "$(first)" = "-A INPUT -j NEM_WPP" ] && [ "$(count iptables)" = 35 ] && [ "$(count ip6tables)" = 38 ]'
check "first run says so" 'echo "$out" | grep -q "IPv4: 35 hotspot rules in"'
check "replies to the car's connections come first (#129)" '[ "$(ip6tables -S NEM_WPP | grep -m1 "^-A ")" = "-A NEM_WPP -i wlan0 -s fe80::/10 -m state --state ESTABLISHED,RELATED -j ACCEPT" ]'
check "a second run changes nothing" '[ -z "$($SH "$FW" once)" ]'

iptables -D INPUT -j NEM_WPP
iptables -I INPUT 1 -j fw_INPUT
$SH "$FW" once > /dev/null
check "stock reload: ours first again, once" '[ "$(first)" = "-A INPUT -j NEM_WPP" ] && [ "$(iptables -S INPUT | grep -c NEM_WPP)" = 1 ]'

iptables -I INPUT 1 -j fw_INPUT2
$SH "$FW" once > /dev/null
check "a stock jump ahead of ours: moved back first" '[ "$(first)" = "-A INPUT -j NEM_WPP" ] && [ "$(iptables -S INPUT | grep -c NEM_WPP)" = 1 ]'

iptables -D NEM_WPP -i wlan0 -s 192.168.0.0/24 -p tcp --dport 7000 -j ACCEPT
$SH "$FW" once > /dev/null
check "a lost rule is put back" '[ "$(count iptables)" = 35 ]'

# with everything in place a check only reads: INPUT and our chain, once each, per IP version
: > "$W/calls"
out=$(FAKE_IPT_LOG=$W/calls $SH "$FW" once)
check "rules in place: INPUT and the chain read once each, nothing written" '[ -z "$out" ] && [ "$(cat "$W/calls")" = "$(printf "%s\n" "iptables -S INPUT" "iptables -S NEM_WPP" "ip6tables -S INPUT" "ip6tables -S NEM_WPP")" ]'

$SH "$FW" down
check "down takes everything out" '! iptables -S NEM_WPP > /dev/null 2>&1 && ! ip6tables -S NEM_WPP > /dev/null 2>&1 && ! iptables -S INPUT | grep -q NEM_WPP'
check "down keeps the stock rules" '[ "$(iptables -S INPUT | grep -c "^-A ")" = 2 ]'

rm -f "$W"/*.json
FAKE_IPT_NO6=1 $SH "$FW" once > /dev/null
check "no IPv6 firewall: IPv4 only" '[ "$(count iptables)" = 35 ]'

# another iptables (netd, the stock firewall) writing at the same moment: exit 4, "Try again", the rule not in (#190)
rm -f "$W"/*.json
printf '%s\n' '1 iptables -N NEM_WPP' '1 iptables -A NEM_WPP -i wlan0 -s 192.168.0.0/24 -m state' '2 iptables -A NEM_WPP -i wlan0 -s 192.168.0.0/24 -p tcp --dport 7000' \
    '1 iptables -I INPUT' '1 ip6tables -A NEM_WPP -i wlan0 -s fe80::/10 -p icmpv6' > "$W/busy"
out=$($SH "$FW" once 2>/dev/null)
check "iptables busy for a moment: every rule is in" '[ "$(count iptables)" = 35 ] && [ "$(count ip6tables)" = 38 ] && [ "$(first)" = "-A INPUT -j NEM_WPP" ]'
check "iptables busy for a moment: no rule is in twice" '[ -z "$(iptables -S NEM_WPP | sort | uniq -d)" ]'
rm -f "$W/busy"; $SH "$FW" once > /dev/null
printf '%s\n' '1 iptables -D INPUT' '1 iptables -F NEM_WPP' '1 iptables -X NEM_WPP' > "$W/busy"
$SH "$FW" down 2>/dev/null
check "iptables busy on down: everything still comes out" '! iptables -S NEM_WPP > /dev/null 2>&1 && ! iptables -S INPUT | grep -q NEM_WPP'

# the service itself, until it has asked for a prop three times (2 minutes at most). Each check starts with
# init.svc.iptrules, so that one means two whole checks, however slow the host. The chains are only looked at
# afterwards. A short sleep where the shell takes ours
printf '#!/bin/sh\nexec /bin/sleep 0.2\n' > "$W/bin/sleep"; chmod +x "$W/bin/sleep"
asked() { grep -cx "$1" "$W/props" || true; }
serve() { # prop [times asked for, 3]
    : > "$W/props"
    $SH "$FW" > "$W/serve.log" 2>/dev/null &
    local pid=$! i=0
    while [ $i -lt 600 ] && [ "$(asked "$1")" -lt ${2:-3} ]; do /bin/sleep 0.2; i=$((i + 1)); done
    kill $pid 2>/dev/null; wait $pid 2>/dev/null || true
}
rm -f "$W"/*.json
serve sys.boot_completed
check "Android still booting: nothing is written to the firewall" '[ "$(asked sys.boot_completed)" -ge 3 ] && [ ! -e "$W/4.json" ] && [ ! -e "$W/6.json" ]'
rm -f "$W"/*.json
echo 1 > "$W/boot"
echo '8 iptables -A NEM_WPP -i wlan0 -s 192.168.0.0/24 -p tcp --dport 7000' > "$W/busy"
echo '8 ip6tables -A NEM_WPP -i wlan0 -s fe80::/10 -p icmpv6' >> "$W/busy"
serve init.svc.iptrules
check "Android up: asked once, so an install clearing it stops nothing" '[ "$(asked sys.boot_completed)" = 1 ] && [ "$(asked init.svc.iptrules)" -ge 3 ]'
check "iptables busy for longer: the missing rules go in on a later check" '[ "$(count iptables)" = 35 ] && [ "$(count ip6tables)" = 38 ]'
rm -f "$W/busy" "$W"/*.json
FAKE_IPT_REFUSE="-m state" serve init.svc.iptrules
check "a rule this unit never takes: the others are in, and stay" '[ "$(asked init.svc.iptrules)" -ge 3 ] && [ "$(count iptables)" = 34 ] && [ "$(grep -c "IPv4: 34 hotspot rules in" "$W/serve.log")" = 1 ]'
rm -f "$W/bin/sleep"

# Wireless ADB (#137): TCP 5555 on wlan0, from anywhere, only while it is on
rm -f "$W"/*.json
$SH "$FW" once > /dev/null
adb() { iptables -S NEM_WPP | grep -c -- "-i wlan0 -p tcp --dport 5555 -j ACCEPT" || true; }
check "Wireless ADB off: 5555 stays closed" '[ "$(adb)" = 0 ]'
echo 1 > "$W/adb_en"
out=$($SH "$FW" once)
check "Wireless ADB on: 5555 opened, the hotspot rules kept" '[ "$(adb)" = 1 ] && [ "$(count iptables)" = 36 ] && [ "$(first)" = "-A INPUT -j NEM_WPP" ] && echo "$out" | grep -q "Wireless ADB open"'
check "Wireless ADB on: no IPv6 rule for it" '! ip6tables -S NEM_WPP | grep -q 5555'
check "Wireless ADB on: a second run changes nothing" '[ -z "$($SH "$FW" once)" ]'
iptables -D INPUT -j NEM_WPP
iptables -I INPUT 1 -j fw_INPUT
$SH "$FW" once > /dev/null
check "Wireless ADB on, stock reload: 5555 back, once" '[ "$(adb)" = 1 ] && [ "$(first)" = "-A INPUT -j NEM_WPP" ]'
echo 0 > "$W/adb_en"; echo 5555 > "$W/adb_port"
$SH "$FW" once > /dev/null
check "Wireless ADB turned off in the Manager: 5555 closed, hotspot rules kept" '[ "$(adb)" = 0 ] && [ "$(count iptables)" = 35 ]'
rm -f "$W/adb_en"
$SH "$FW" once > /dev/null
check "no Manager setting, adb port set: on (as host.c tcp_adb_is_on)" '[ "$(adb)" = 1 ]'
echo 0 > "$W/adb_port"
$SH "$FW" once > /dev/null
check "no Manager setting, port 0: off" '[ "$(adb)" = 0 ]'
rm -f "$W/adb_port"

# Wireless ADB's address on eth0, in the hotspot's network (#190)
check "eth0 without an address: left alone" '[ ! -e "$W/eth0.set" ]'
echo 192.168.0.123 > "$W/eth0"
out=$($SH "$FW" once)
check "Wireless ADB's address on eth0: taken off, and said" '[ "$(cat "$W/eth0.set")" = 0.0.0.0 ] && echo "$out" | grep -q "192.168.0.123"'
check "Wireless ADB's address on eth0: taken off once" '[ -z "$($SH "$FW" once)" ] && [ "$(grep -c . "$W/eth0.set")" = 1 ]'
rm -f "$W/eth0.set"
for a in 192.168.0.12 192.168.0.124 10.0.0.5; do echo $a > "$W/eth0"; $SH "$FW" once > /dev/null; done
check "any other address on eth0: left alone" '[ ! -e "$W/eth0.set" ]'
printf '#!/bin/sh\nexec /bin/sleep 0.2\n' > "$W/bin/sleep"; chmod +x "$W/bin/sleep"
rm -f "$W/boot"
echo 192.168.0.123 > "$W/eth0"
serve sys.boot_completed
check "Android still booting: the service already takes it off" '[ "$(cat "$W/eth0")" = 0.0.0.0 ]'
rm -f "$W/bin/sleep" "$W/eth0" "$W/eth0.set"

# Wi-Fi left on before the restart (wifi_on=1): off again once per boot, and never this drive's own
printf '#!/bin/sh\nexec /bin/sleep 0.1\n' > "$W/bin/sleep"; chmod +x "$W/bin/sleep"
mkdir -p "$EWF_ROOT/proc"
boots() { grep -c '^boot ' "$W/nemap.log" || true; }
drive() { # uptime wifi_on [checks, 3]: the service for that many once Android is up
    rm -f "$W"/*.json; : > "$W/nemap.log"; echo "$1.50 1.00" > "$EWF_ROOT/proc/uptime"; echo "$2" > "$W/wifi_on"
    serve init.svc.iptrules ${3:-3}
}
echo 1 > "$W/boot"
drive 9 1
check "Wi-Fi left on: turned off once after the restart, and said" '[ "$(boots)" = 1 ] && grep -q "Wi-Fi was left on" "$W/serve.log"'
printf '3\n' > "$W/bootrc"
drive 9 1
check "Wi-Fi left on, the firmware not there yet: looked at again" '[ "$(boots)" = 2 ]'
printf '4\n4\n4\n4\n' > "$W/bootrc"; rm -f "$W/seen"
drive 9 1 6
check "Wi-Fi left on, the AP up first: looked at until the firmware is done" '[ "$(boots)" = 3 ]'
check "after the AP was up, NemAp is told: client Wi-Fi on is the user's" '[ "$(sort "$W/seen" | tr "\n" ,)" = ",seen,seen," ]'
printf '1\n' > "$W/bootrc"
drive 9 1 6
check "NemAp fails: not tried again" '[ "$(boots)" = 1 ]'
rm -f "$W/bootrc"
drive 9 0
check "Wi-Fi was off: left alone" '[ "$(boots)" = 0 ]'
drive 900 1
check "service started again during a drive: the Wi-Fi in use stays on" '[ "$(boots)" = 0 ]'
mkdir -p "$EWF_ROOT/data/nemesis/epp/state"; echo "external tether MyHotspot" > "$EWF_ROOT/data/nemesis/epp/state/projection_net"
drive 9 1
check "Wi-Fi left on, projection on a USB adapter: left alone" '[ "$(boots)" = 0 ]'
rm -f "$EWF_ROOT/data/nemesis/epp/state/projection_net" "$W/boot"
echo 9.50 1.00 > "$EWF_ROOT/proc/uptime"; echo 1 > "$W/wifi_on"; : > "$W/nemap.log"
serve sys.boot_completed
check "Wi-Fi left on, Android still booting: nothing yet" '[ "$(boots)" = 0 ]'
rm -f "$W/bin/sleep" "$W/wifi_on" "$W/bootrc" "$EWF_ROOT/proc/uptime"

# an external USB adapter in use: its rules are there only while it is
PN=$EWF_ROOT/data/nemesis/epp/state/projection_net
tether() { "$1" -S NEM_WPP | grep -c -- "-i tether " || true; }
rm -f "$W"/*.json
$SH "$FW" once > /dev/null
check "no adapter: no tether rule" '[ "$(tether iptables)" = 0 ] && [ "$(tether ip6tables)" = 0 ] && [ "$(count iptables)" = 35 ]'
mkdir -p "$EWF_ROOT/sys/class/net/tether"
check "a tether interface, no adapter in use: nothing changes" '[ -z "$($SH "$FW" once)" ] && [ "$(tether iptables)" = 0 ] && [ "$(tether ip6tables)" = 0 ]'
echo "external-unavailable sync" > "$PN"
check "a tether interface, external mode failed: nothing changes" '[ -z "$($SH "$FW" once)" ] && [ "$(tether iptables)" = 0 ]'
echo "external tether MyHotspot" > "$PN"
$SH "$FW" once > /dev/null
check "adapter in: every rule for tether too" '[ "$(tether iptables)" = 35 ] && [ "$(tether ip6tables)" = 38 ] && [ "$(count iptables)" = 70 ] && [ "$(count ip6tables)" = 76 ]'
check "adapter in: IPv6 from link-local addresses only, as on wlan0" '[ "$(ip6tables -S NEM_WPP | grep -c -- "-i tether -s fe80::/10 ")" = 38 ]'
check "adapter in: a second run changes nothing" '[ -z "$($SH "$FW" once)" ]'
echo 1 > "$W/adb_en"
$SH "$FW" once > /dev/null
check "adapter in, Wireless ADB on: 5555 on both" '[ "$(adb)" = 1 ] && [ "$(iptables -S NEM_WPP | grep -c -- "-i tether -p tcp --dport 5555 -j ACCEPT")" = 1 ] && [ "$(count iptables)" = 72 ]'
check "adapter in, Wireless ADB on: a second run changes nothing" '[ -z "$($SH "$FW" once)" ]'
rm -f "$W/adb_en" "$PN"
$SH "$FW" once > /dev/null
check "adapter out: the wlan0 rules alone again" '[ "$(tether iptables)" = 0 ] && [ "$(tether ip6tables)" = 0 ] && [ "$(count iptables)" = 35 ] && [ "$(count ip6tables)" = 38 ]'
rmdir "$EWF_ROOT/sys/class/net/tether"

# preuninstall: the Android Auto app's saved key position goes, its other settings stay
P=$EWF_ROOT/data/data/com.google.android.projection.sink/shared_prefs
mkdir -p "$P"
touch "$P/local_bt_addr.xml" "$P/local_bt_addr.xml.bak" "$P/pref_name_gpm.xml"
check "uninstall: the firewall rules and Android Auto's saved key position go, nothing else of the app's" '(cd "$ROOT" && $SH scripts/preun.sh) && [ "$(ls "$P")" = pref_name_gpm.xml ] && ! iptables -S NEM_WPP > /dev/null 2>&1'
check "uninstall without that file: no error" '(cd "$ROOT" && $SH scripts/preun.sh)'

# bin/lp-edit featurexml: DN822 260507 excludes wifihotspot (no AP); EV6 already has it commented
LP=$ROOT/bin/lp-edit
printf '%s\n' '-/system/etc/permissions/com.hkmc.software.wifihotspot.xml' '-/system/etc/permissions/com.mobis.welcome.xml' \
    '#-/system/etc/permissions/com.hkmc.software.connectivity.carplay_wireless.xml' > "$W/dn8.cfg"
bash "$LP" featurexml "$W/dn8.cfg" "$W/dn8.out" > /dev/null
check "lp-edit: wifihotspot exclusion commented, others kept" '[ "$(cat "$W/dn8.out")" = "$(printf "%s\n" "#-/system/etc/permissions/com.hkmc.software.wifihotspot.xml" "-/system/etc/permissions/com.mobis.welcome.xml" "#-/system/etc/permissions/com.hkmc.software.connectivity.carplay_wireless.xml")" ]'
printf '%s\n' '#-/system/etc/permissions/com.hkmc.software.wifihotspot.xml' '-/system/etc/permissions/com.mobis.welcome.xml' > "$W/ev6.cfg"
check "lp-edit: nothing to change exits 10" 'bash "$LP" featurexml "$W/ev6.cfg" "$W/ev6.out" > /dev/null; [ $? = 10 ] && [ ! -e "$W/ev6.out" ]'
[ $fail = 0 ] && echo "ewf_fw_test: PASS" || { echo "ewf_fw_test: FAIL"; exit 1; }
