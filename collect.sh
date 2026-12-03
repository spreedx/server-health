#!/bin/sh
# server-health collector: writes $OUT/status.json every 5 s for the page in www/.
# Made for Alpine Linux (diskless) on a Raspberry Pi; runs as an OpenRC service (see health.initd).
# Needs curl and jq for the Docker check. Optional: vcgencmd, lbu, apk, chronyc (rows are hidden when missing).
# Fast readings use shell builtins only; slower checks run every Nth loop.

# ---------- settings ----------
OUT=/run/health                        # keep it in RAM (tmpfs)
INTERVAL=5                             # seconds
IFACE=eth0                             # network interface shown on the page
SOCK=/var/run/docker.sock              # Docker API socket; empty = no container section
BACKUP_LOG=/srv/log/backup.log         # log with "=== YYYY-MM-DD hh:mm:ss backup end: OK|FAILED" lines; empty = no backup row
# Services shown on the page, as label=process name
SERVICES="Caddy=caddy Docker=dockerd crond=crond sshd=sshd"
# Containers also checked over HTTP, as name=url. Any HTTP answer below 500 (401 included) counts as answering.
HTTP_CHECKS="dufs=http://127.0.0.1:5000/"
# Disks, one per line, as path:label. A path other than / must be a mount point, else it shows "not mounted".
DISKS="/srv:SSD /srv
/media/mmcblk0p1:SD card
/:RAM root /"

renice -n 19 $$ >/dev/null 2>&1
mkdir -p "$OUT"
read -r HOST < /proc/sys/kernel/hostname
KERNEL="Linux $(uname -r)"

# ---------- fast readings: every loop, no forks ----------
cpu_read() {
	read -r _ u n s i w q sq st _ < /proc/stat
	CPU_IDLE=$((i + w)); CPU_TOTAL=$((u + n + s + i + w + q + sq + st))
}
net_read() {
	NET_RX=0; NET_TX=0
	while read -r line; do
		case $line in "$IFACE:"*) set -- ${line#*:}; NET_RX=$1; NET_TX=$9 ;; esac
	done < /proc/net/dev
}
up_read() { read -r up _ < /proc/uptime; UP_CS=${up%.*}${up#*.}; }   # centiseconds
mem_read() {
	while read -r k v _; do
		case $k in
			MemTotal:) MT=$v ;; MemAvailable:) MA=$v ;; SwapTotal:) ST=$v ;; SwapFree:) SF=$v ;;
		esac
	done < /proc/meminfo
}

# ---------- slower checks ----------
services() {   # every 15 s: one pass over /proc/*/comm, builtins only
	procs=" "
	for f in /proc/[0-9]*/comm; do read -r c 2>/dev/null < "$f" && procs="$procs$c "; done
	SVC_JSON=""
	for pair in $SERVICES; do
		case $procs in *" ${pair#*=} "*) r=true ;; *) r=false ;; esac
		SVC_JSON="$SVC_JSON{\"name\":\"${pair%%=*}\",\"running\":$r},"
	done
	SVC_JSON=${SVC_JSON%,}
}
throttle() {   # every 15 s, Raspberry Pi only
	t=$(vcgencmd get_throttled 2>/dev/null) && THR="\"${t#*=}\"" || THR=null
}
containers() {   # every 5 min: Docker API over its socket
	[ -n "$SOCK" ] || { CONT_JSON="[]"; return; }
	CONT_JSON=null
	list=$(curl -sf --max-time 3 --unix-socket "$SOCK" "http://localhost/containers/json?all=1") || return
	ans=""
	for pair in $HTTP_CHECKS; do
		code=$(curl -s -o /dev/null --max-time 3 -w '%{http_code}' "${pair#*=}")
		[ "$code" -gt 0 ] 2>/dev/null && [ "$code" -lt 500 ] && a=true || a=false
		ans="$ans\"${pair%%=*}\":$a,"
	done
	ids=$(printf '%s' "$list" | jq -r '.[].Id')
	inspect=$(for id in $ids; do curl -sf --max-time 3 --unix-socket "$SOCK" "http://localhost/containers/$id/json"; done)
	# Start time from the kernel (/proc/PID/stat, field 22 = ticks after boot), not Docker's StartedAt:
	# the Pi has no RTC, so containers started at boot get a wrong StartedAt before chrony sets the clock.
	now=$(date +%s); read -r up _ < /proc/uptime; starts=""
	for pid in $(printf '%s' "$inspect" | jq -r '.State.Pid'); do
		[ "$pid" -gt 0 ] && read -r s 2>/dev/null < "/proc/$pid/stat" || continue
		set -- ${s##*) }
		starts="$starts\"$pid\":$((now - ${up%.*} + ${20} / 100)),"
	done
	# Name: the compose project for single-service stacks (dufs), else project-service, else the container name
	CONT_JSON=$(printf '%s' "$inspect" | jq -c -s --argjson ans "{${ans%,}}" --argjson starts "{${starts%,}}" '[.[] |
		.Config.Labels as $l |
		(if $l["com.docker.compose.project"] == null then (.Name | ltrimstr("/"))
		 elif $l["com.docker.compose.project"] == $l["com.docker.compose.service"] then $l["com.docker.compose.project"]
		 else $l["com.docker.compose.project"] + "-" + $l["com.docker.compose.service"] end) as $n |
		{ name: $n, state: .State.Status, restarts: .RestartCount, answering: $ans[$n],
		  started: $starts[.State.Pid | tostring] }
	] | sort_by(.name)') || CONT_JSON=null
	[ -n "$CONT_JSON" ] || CONT_JSON=null
}
disks() {   # every 60 s
	DISKS_JSON=""
	while IFS=: read -r path label; do
		[ -n "$path" ] || continue
		if [ "$path" != / ] && ! grep -q " $path " /proc/mounts; then
			DISKS_JSON="$DISKS_JSON{\"name\":\"$label\",\"mounted\":false},"; continue
		fi
		DISKS_JSON="$DISKS_JSON$(df -Pk "$path" 2>/dev/null | awk -v n="$label" 'NR == 2 {
			printf "{\"name\":\"%s\",\"mounted\":true,\"used\":%.0f,\"total\":%.0f},", n, $3 * 1024, ($3 + $4) * 1024 }')"
	done <<EOF
$DISKS
EOF
	DISKS_JSON=${DISKS_JSON%,}
}
backup() {   # every 60 s: last "=== YYYY-MM-DD hh:mm:ss backup end: OK|FAILED" line
	BACKUP_JSON=null
	[ -n "$BACKUP_LOG" ] || return
	BACKUP_JSON='{"ok":null,"time":null}'   # configured, but no finished backup found yet
	line=$(grep 'backup end:' "$BACKUP_LOG" 2>/dev/null | tail -n 1)
	[ -n "$line" ] || return
	set -- $line
	ts=$(date -d "$2 $3" +%s 2>/dev/null) || return
	[ "$6" = OK ] && ok=true || ok=false
	BACKUP_JSON="{\"ok\":$ok,\"time\":$ts}"
}
clock() {   # every 60 s, needs chrony
	command -v chronyc >/dev/null || { CLOCK=null; return; }
	case $(chronyc -n tracking 2>/dev/null) in *"Leap status"*": Normal"*) CLOCK=true ;; *) CLOCK=false ;; esac
	CLOCK="{\"synced\":$CLOCK}"
}
lbu_changes() {   # every 5 min, Alpine diskless only; ignores files that change by themselves (shell history, rclone token refresh)
	command -v lbu >/dev/null || { LBU=null; return; }
	LBU="{\"changes\":$(lbu status 2>/dev/null | grep -vcE 'root/\.ash_history$|etc/rclone/rclone\.conf$')}"
}
updates() {   # every hour, Alpine only, from the local package index (no download)
	command -v apk >/dev/null || { UPD_N=null; return; }
	UPD_N=$(apk version -l '<' 2>/dev/null | grep -c ' < ')
}

# ---------- main loop ----------
SVC_JSON="" THR=null CONT_JSON=null DISKS_JSON="" BACKUP_JSON=null CLOCK=null LBU=null UPD_N=null
cpu_read; net_read; up_read
P_IDLE=$CPU_IDLE P_TOTAL=$CPU_TOTAL P_RX=$NET_RX P_TX=$NET_TX P_UP=$UP_CS
sleep 1
i=0
while :; do
	[ $((i % 3)) -eq 0 ] && { services; throttle; }
	[ $((i % 60)) -eq 0 ] && containers
	[ $((i % 12)) -eq 0 ] && { disks; backup; clock; }
	[ $((i % 60)) -eq 0 ] && lbu_changes
	[ $((i % 720)) -eq 0 ] && updates

	cpu_read; net_read; up_read; mem_read
	read -r l1 l5 l15 _ < /proc/loadavg
	read -r T < /sys/class/thermal/thermal_zone0/temp
	dt=$((CPU_TOTAL - P_TOTAL)) di=$((CPU_IDLE - P_IDLE))
	[ "$dt" -gt 0 ] && c=$((1000 * (dt - di) / dt)) || c=0
	el=$((UP_CS - P_UP)); [ "$el" -gt 0 ] || el=1
	rx=$(((NET_RX - P_RX) * 100 / el)) tx=$(((NET_TX - P_TX) * 100 / el))
	[ "$rx" -ge 0 ] || rx=0; [ "$tx" -ge 0 ] || tx=0

	printf '{"time":%s,"host":"%s","kernel":"%s","uptime":%s,"cpu":{"pct":%d.%d,"load":[%s,%s,%s]},"mem":{"total":%s,"used":%s},"swap":{"total":%s,"used":%s},"temp":%d.%d,"throttled":%s,"net":{"rx":%s,"tx":%s},"disks":[%s],"services":[%s],"containers":%s,"backup":%s,"lbu":%s,"updates":%s,"clock":%s}\n' \
		"$(date +%s)" "$HOST" "$KERNEL" $((UP_CS / 100)) $((c / 10)) $((c % 10)) "$l1" "$l5" "$l15" \
		$((MT * 1024)) $(((MT - MA) * 1024)) $((ST * 1024)) $(((ST - SF) * 1024)) $((T / 1000)) $((T % 1000 / 100)) \
		"$THR" "$rx" "$tx" "$DISKS_JSON" "$SVC_JSON" "$CONT_JSON" "$BACKUP_JSON" "$LBU" "${UPD_N:-null}" "$CLOCK" \
		> "$OUT/status.json.tmp" && mv "$OUT/status.json.tmp" "$OUT/status.json"

	P_IDLE=$CPU_IDLE P_TOTAL=$CPU_TOTAL P_RX=$NET_RX P_TX=$NET_TX P_UP=$UP_CS
	i=$((i + 1))
	sleep "$INTERVAL"
done
