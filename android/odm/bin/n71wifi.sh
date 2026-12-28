#!/system/bin/sh
# Wait for brcmfmac's wlan0 and (re)start the Wi-Fi HAL so it opens an
# interface that exists. The HAL is built with the standard nl80211 client.
LOG=/metadata/n71logs
mkdir -p $LOG
i=0
while [ ! -e /sys/class/net/wlan0 ] && [ $i -lt 120 ]; do
  sleep 0.5
  i=$((i + 1))
done
if [ ! -e /sys/class/net/wlan0 ]; then
  echo "wifi: wlan0 did not appear" >> $LOG/wifi.log
  exit 0
fi
echo "wifi: wlan0 present" >> $LOG/wifi.log
sleep 1
S=$(getprop init.svc.vendor.wifi_hal_legacy)
if [ "$S" = running ]; then
  setprop ctl.restart vendor.wifi_hal_legacy
else
  start vendor.wifi_hal_legacy
fi
echo "wifi: HAL $S -> restart requested" >> $LOG/wifi.log
exit 0
