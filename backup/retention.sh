#!/usr/bin/env bash
# stdin: names of complete sets (YYYYMMDDTHHMMSSZ). stdout: the ones to delete at time $1 (epoch).
# Keeps everything for 7 days, the last set of each day for 30 days and the last of each month for 12 months. Other names are ignored.
set -euo pipefail
now=${1:?}
week=$(date -u -d "@$((now-7*86400))" +%Y%m%dT%H%M%SZ); month=$(date -u -d "@$((now-30*86400))" +%Y%m%dT%H%M%SZ)
year=$(date -u -d "$(date -u -d "@$now" +%Y-%m-15) -11 months" +%Y%m)
{ grep -E '^[0-9]{8}T[0-9]{6}Z$' || true; } | sort -ru | awk -v w="$week" -v m="$month" -v y="$year" '
  {d=substr($0,1,8); mo=substr($0,1,6); keep=0
   if($0>=w) keep=1
   if($0>=m && !(d in day)) keep=1
   if(mo>=y && !(mo in mon)) keep=1
   day[d]=1; mon[mo]=1
   if(!keep) print}'
