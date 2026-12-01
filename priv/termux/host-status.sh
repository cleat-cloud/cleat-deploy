#!/data/data/com.termux/files/usr/bin/sh
set -eu

model=$(getprop ro.product.model 2>/dev/null || echo unknown)
android=$(getprop ro.build.version.release 2>/dev/null || echo unknown)
hardware=$(getprop ro.hardware 2>/dev/null || echo unknown)
knox=$(getprop ro.boot.flash.locked 2>/dev/null || echo)
cpu_count=$(grep -c "^processor" /proc/cpuinfo || echo 0)
ram_kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo)
ram_mb=$((ram_kb / 1024))
disk_free_gb=$(df -P "$HOME" | awk 'NR==2 {printf "%d", $4/1024/1024}')
# toybox `df -P` is 512-byte blocks; live used/total must use `df -k`.
disk_used_bytes=null
disk_total_bytes=null
disk_pct=null
disk_k=$(df -k "$HOME" | awk 'NR==2 {print $2, $3, $5}')
if [ -n "$disk_k" ]; then
  set -- $disk_k
  disk_total_kb=$1
  disk_used_kb=$2
  disk_pct=${3%\%}
  disk_used_bytes=$((disk_used_kb * 1024))
  disk_total_bytes=$((disk_total_kb * 1024))
fi
mem_used_bytes=null
mem_total_bytes=null
mem_pct=null
mem_avail_kb=$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)
if [ -n "$ram_kb" ] && [ -n "$mem_avail_kb" ] && [ "$ram_kb" -gt 0 ]; then
  mem_used_kb=$((ram_kb - mem_avail_kb))
  mem_used_bytes=$((mem_used_kb * 1024))
  mem_total_bytes=$((ram_kb * 1024))
  mem_pct=$((mem_used_kb * 100 / ram_kb))
fi
load1=null
load1_raw=$(uptime 2>/dev/null | awk -F'load average:' 'NF>1 {gsub(/ /,"",$2); split($2,a,","); print a[1]}')
[ -n "$load1_raw" ] && load1=$load1_raw
wlan_rx_bytes=null
wlan_tx_bytes=null
rx=$(cat /sys/class/net/wlan0/statistics/rx_bytes 2>/dev/null || true)
tx=$(cat /sys/class/net/wlan0/statistics/tx_bytes 2>/dev/null || true)
[ -n "$rx" ] && wlan_rx_bytes=$rx
[ -n "$tx" ] && wlan_tx_bytes=$tx
battery_pct=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null || echo)
battery_status=$(cat /sys/class/power_supply/battery/status 2>/dev/null || echo)
stay_on=$(settings get global stay_on_while_plugged_in 2>/dev/null || echo)
wlan=$(ip -4 addr show wlan0 2>/dev/null | awk "/inet / {print \$2}" | cut -d/ -f1 | head -1)

sshd_state=down
if sv status sshd >/dev/null 2>&1; then
  sshd_state=$(sv status sshd 2>/dev/null | awk '{print $1}' | tr -d ':')
fi

services="["
first=1
for svc in $PREFIX/var/service/*; do
  [ -d "$svc" ] || continue
  name=$(basename "$svc")
  state=$(sv status "$name" 2>/dev/null | awk '{print $1}' | tr -d ':' || echo down)
  if [ "$first" -eq 1 ]; then first=0; else services="$services,"; fi
  services="$services{\"name\":\"$name\",\"state\":\"$state\"}"
done
services="$services]"

knox_json=null
[ "$knox" = "1" ] && knox_json=true
[ "$knox" = "0" ] && knox_json=false

stay_json=null
[ -n "$stay_on" ] && [ "$stay_on" != "null" ] && stay_json="\"$stay_on\""

bat_json=null
[ -n "$battery_pct" ] && bat_json="$battery_pct"

bat_st_json=null
[ -n "$battery_status" ] && bat_st_json="\"$battery_status\""

wlan_json=null
[ -n "$wlan" ] && wlan_json="\"$wlan\""

printf '{"model":"%s","android":"%s","hardware":"%s","cpu_count":%s,"knox_locked":%s,"ram_mb":%s,"disk_free_gb":%s,"battery_pct":%s,"battery_status":%s,"stay_on":%s,"sshd":"%s","services":%s,"wlan_ipv4":%s,"disk_used_bytes":%s,"disk_total_bytes":%s,"disk_pct":%s,"mem_used_bytes":%s,"mem_total_bytes":%s,"mem_pct":%s,"load1":%s,"wlan_rx_bytes":%s,"wlan_tx_bytes":%s}\n' \
  "$model" "$android" "$hardware" "$cpu_count" "$knox_json" "$ram_mb" "$disk_free_gb" \
  "$bat_json" "$bat_st_json" "$stay_json" "$sshd_state" "$services" "$wlan_json" \
  "$disk_used_bytes" "$disk_total_bytes" "$disk_pct" \
  "$mem_used_bytes" "$mem_total_bytes" "$mem_pct" \
  "$load1" "$wlan_rx_bytes" "$wlan_tx_bytes"
