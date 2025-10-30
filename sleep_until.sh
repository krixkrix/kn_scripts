#!/usr/bin/env bash
if [ $# -lt 1 ]; then
  echo "Usage: sleep-to <time>"
  echo "Example: sleep_until.sh 05:30 && echo 'Good morning'"
  exit 1
fi

target=$(date -d "$1" +%s 2>/dev/null)
now=$(date +%s)
if [ -z "$target" ]; then
  echo "Invalid time format. Try '04:30' or '04:30 tomorrow'."
  exit 1
fi
delay=$(( target - now ))
[ $delay -le 0 ] && target=$(date -d "tomorrow $1" +%s) && delay=$(( target - now ))

echo "Sleeping until $1 ($(date -d "@$target"))..."
sleep $delay
