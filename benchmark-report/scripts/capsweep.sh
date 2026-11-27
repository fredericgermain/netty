#!/bin/bash
# Derive a machine's clock cap: the highest min_perf_pct = max_perf_pct at which every logical CPU
# can run flat out, in the performance thermal profile, without the clock moving.
#
#   sudo scripts/capsweep.sh                  # default levels 70 65 60 55 50 45 40
#   sudo LEVELS="60 55 50" BURN=180 scripts/capsweep.sh
#
# The criterion is the one thor's 62% was chosen by (dell-xps-9500-bench-rig README section 6): all
# eight logical CPUs busy, zero throttle events. It adds one check that thor never needed. A 15 W
# U-series part like the 9380's is held back by its power limit (RAPL PL1 after the short PL2
# window) well before it gets hot, and a power-limit clock drop increments no thermal_throttle
# counter. So a level is clean only if the throttle counters do not move AND the delivered clock
# stays within TOL of the requested one for the whole window after the ramp. A level that passes
# the first test and fails the second is reported as POWER-LIMITED, not clean.
#
# Why not the rig repo's sweeps/coresweep3.sh: it reads temperatures through `sensors` and the mode
# through smbios-thermal-ctl, neither of which exists on the live image, it sweeps core counts at
# an uncapped clock rather than caps at full occupancy, and its exit trap writes thor's 62% back.
# This one is sysfs-only and restores whatever the machine had when it started.
#
# Descending levels, stopping after the first clean level plus one level below it to confirm. The
# answer is printed as `CAP <pct>`; add it to the table in scripts/bench-usb.sh.
set -u

LEVELS="${LEVELS:-70 65 60 55 50 45 40}"
BURN="${BURN:-120}"            # s per level; long enough to pass PL2 (about 28 s) into steady PL1
RAMP="${RAMP:-10}"             # s excluded at the start of each window while the clock settles
COOL_TARGET="${COOL_TARGET:-50}"  # C; every level starts at or below this so levels are comparable
COOL_MAX="${COOL_MAX:-240}"    # s to wait for that before starting anyway and saying so
TOL="${TOL:-3}"                # % below the requested clock that still counts as not moved
MARK=CAPSWEEP_BURNER
C=/sys/devices/system/cpu

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ -w $C/intel_pstate/max_perf_pct ] || { echo "no intel_pstate in active mode; cannot cap" >&2; exit 1; }

# ---------------------------------------------------------------- sensors, from sysfs only
pkg_hwmon=""
for h in /sys/class/hwmon/hwmon*; do
  [ "$(cat "$h/name" 2>/dev/null)" = coretemp ] || continue
  for l in "$h"/temp*_label; do
    grep -q '^Package id 0' "$l" 2>/dev/null && { pkg_hwmon=${l%_label}_input; break 2; }
  done
done
pkg_temp() {
  if [ -n "$pkg_hwmon" ]; then echo $(( $(cat "$pkg_hwmon") / 1000 ))
  else for z in /sys/class/thermal/thermal_zone*; do
         [ "$(cat "$z/type")" = x86_pkg_temp ] && { echo $(( $(cat "$z/temp") / 1000 )); return; }
       done; echo 0
  fi
}
throttle_total() {
  local s=0 f
  for f in $C/cpu[0-9]*/thermal_throttle/core_throttle_count \
           $C/cpu[0-9]*/thermal_throttle/package_throttle_count; do
    [ -r "$f" ] && s=$((s + $(cat "$f")))
  done
  echo $s
}
rapl=/sys/class/powercap/intel-rapl:0/energy_uj
energy() { cat "$rapl" 2>/dev/null || echo 0; }
mean_mhz() { awk '{s+=$1; n++} END {printf "%d", s/n/1000}' $C/cpu[0-9]*/cpufreq/scaling_cur_freq; }

CPUS=$(ls -d $C/cpu[0-9]* | sed 's/.*cpu//' | sort -n | tr '\n' ' ')
MAXKHZ=$(cat $C/cpu0/cpufreq/cpuinfo_max_freq)

# ---------------------------------------------------------------- save, and restore on any exit
s_min=$(cat $C/intel_pstate/min_perf_pct); s_max=$(cat $C/intel_pstate/max_perf_pct)
s_gov=$(cat $C/cpu0/cpufreq/scaling_governor)
s_prof=$(cat /sys/firmware/acpi/platform_profile 2>/dev/null || echo "")
cleanup() {
  pkill -9 -f "$MARK" 2>/dev/null
  echo "$s_max" > $C/intel_pstate/max_perf_pct; echo "$s_min" > $C/intel_pstate/min_perf_pct
  echo "$s_max" > $C/intel_pstate/max_perf_pct
  for g in $C/cpu[0-9]*/cpufreq/scaling_governor; do echo "$s_gov" > "$g"; done
  [ -n "$s_prof" ] && echo "$s_prof" > /sys/firmware/acpi/platform_profile 2>/dev/null
  echo "== restored: min=$(cat $C/intel_pstate/min_perf_pct) max=$(cat $C/intel_pstate/max_perf_pct)" \
       "governor=$(cat $C/cpu0/cpufreq/scaling_governor) profile=$(cat /sys/firmware/acpi/platform_profile 2>/dev/null)" \
       "burners=$(pgrep -cf "$MARK" 2>/dev/null || echo 0)"
}
trap cleanup EXIT INT TERM

[ -w /sys/firmware/acpi/platform_profile ] && echo performance > /sys/firmware/acpi/platform_profile
for g in $C/cpu[0-9]*/cpufreq/scaling_governor; do echo performance > "$g"; done

cool_down() {
  local waited=0 t
  while [ $waited -lt "$COOL_MAX" ]; do
    t=$(pkg_temp); [ "$t" -le "$COOL_TARGET" ] && { echo "$t"; return 0; }
    sleep 5; waited=$((waited + 5))
  done
  echo "$t"; return 1
}

echo "machine   : $(cat /sys/class/dmi/id/product_name 2>/dev/null), $(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2-)"
echo "cpus      : $CPUS($(echo $CPUS | wc -w) logical, all loaded at every level)"
echo "max clock : $((MAXKHZ / 1000)) MHz; perf_pct is a fraction of this"
echo "profile   : $(cat /sys/firmware/acpi/platform_profile 2>/dev/null || echo none)  governor: $(cat $C/cpu0/cpufreq/scaling_governor)"
echo "rapl PL1  : $(( $(cat /sys/class/powercap/intel-rapl:0/constraint_0_power_limit_uw 2>/dev/null || echo 0) / 1000000 )) W" \
     " PL2: $(( $(cat /sys/class/powercap/intel-rapl:0/constraint_1_power_limit_uw 2>/dev/null || echo 0) / 1000000 )) W"
echo "window    : ${BURN}s per level, first ${RAMP}s excluded; cool start <= ${COOL_TARGET} C; clock tolerance ${TOL}%"
echo
printf '%-5s %-7s %-6s %-6s %-9s %-9s %-9s %-6s %-9s %s\n' \
  pct targMHz startC peakC meanMHz minMHz pkgW thrD clock verdict

first_clean=""; cap=""
for pct in $LEVELS; do
  start=$(cool_down) || start="${start}!"
  echo "$pct" > $C/intel_pstate/max_perf_pct; echo "$pct" > $C/intel_pstate/min_perf_pct
  echo "$pct" > $C/intel_pstate/max_perf_pct
  targ=$((MAXKHZ * pct / 100 / 1000))
  for c in $CPUS; do taskset -c "$c" sh -c 'while :; do :; done' "$MARK" & done
  sleep "$RAMP"
  t0=$(throttle_total); e0=$(energy); ts0=$(date +%s%N)
  peak=0; sum=0; n=0; minm=999999
  for _ in $(seq 1 $(( (BURN - RAMP) / 3 ))); do
    sleep 3
    t=$(pkg_temp); [ "$t" -gt "$peak" ] && peak=$t
    m=$(mean_mhz); sum=$((sum + m)); n=$((n + 1)); [ "$m" -lt "$minm" ] && minm=$m
  done
  t1=$(throttle_total); e1=$(energy); ts1=$(date +%s%N)
  pkill -9 -f "$MARK" 2>/dev/null; wait 2>/dev/null
  d=$((t1 - t0)); mean=$((sum / n))
  w=$(awk -v e="$((e1 - e0))" -v t="$((ts1 - ts0))" 'BEGIN { if (t > 0 && e > 0) printf "%.1f", e / 1000 / (t / 1000000); else print "?" }')
  floor=$((targ * (100 - TOL) / 100))
  if [ "$minm" -ge "$floor" ]; then held=held; else held=MOVED; fi
  if   [ "$d" -gt 0 ];        then verdict=THROTTLED
  elif [ "$held" = MOVED ];   then verdict=POWER-LIMITED
  else                             verdict=clean
  fi
  printf '%-5s %-7s %-6s %-6s %-9s %-9s %-9s %-6s %-9s %s\n' \
    "$pct" "$targ" "$start" "$peak" "$mean" "$minm" "$w" "$d" "$held" "$verdict"
  if [ "$verdict" = clean ]; then
    if [ -z "$first_clean" ]; then first_clean=$pct
    else cap=$first_clean; break
    fi
  elif [ -n "$first_clean" ]; then
    echo "   level below the first clean one ($first_clean) was not clean; the boundary is not monotonic, re-run"
    first_clean=""
  fi
done
echo
if [ -n "$cap" ]; then
  echo "CAP $cap   (clean at $cap and at the next level down; add to scripts/bench-usb.sh)"
elif [ -n "$first_clean" ]; then
  echo "CAP $first_clean?   (clean at $first_clean, the lowest level tried, so not confirmed below it)"
else
  echo "NO CAP   (no level in '$LEVELS' was clean; extend LEVELS downward)"
fi
