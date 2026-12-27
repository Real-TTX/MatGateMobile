#!/bin/bash
# The throwaway Sambas of the live SMB tests (docs/MATGATE.md › 19), started on a machine with Docker:
#   MATGATE_LIVE_FILES_PASSWORD=… ssh <host> "MATGATE_LIVE_FILES_PASSWORD=… bash -s" -- up|down < scripts/test-samba.sh
# One smbd per set of rules, each on a port of its own (LiveSMB3Tests has the same list), user demo, the shares "Data" and "Zweite Freigabe" in the
# container's memory (tmpfs). Nothing of it is written to the disk of the machine.
set -euo pipefail
prefix=${SAMBA_PREFIX:-matgate-lane-smb3}
if [ "${1:-up}" = down ]; then docker rm -f "$prefix-a" "$prefix-b" "$prefix-c" 2>/dev/null; exit 0; fi
password=${MATGATE_LIVE_FILES_PASSWORD:?}

inside='
adduser -D -H demo 2>/dev/null || true
base=/srv/smb
mkdir -p $base
serve() { # port, rules of the server, rules of "Zweite Freigabe"
  d=$base/$1; mkdir -p $d/data $d/zwei $d/lock $d/private; chmod 777 $d/data $d/zwei
  {
    echo "[global]"; echo "workgroup = WORKGROUP"; echo "server string = test"; echo "smb ports = $1"; echo "disable netbios = yes"
    echo "load printers = no"; echo "printcap name = /dev/null"; echo "disable spoolss = yes"; echo "max log size = 0"
    echo "log file = /dev/null"; echo "map to guest = ${GUEST:-never}"; echo "guest account = nobody"
    for k in "lock directory" "state directory" "cache directory" "pid directory" "ncalrpc dir"; do echo "$k = $d/lock"; done
    echo "private dir = $d/private"; echo "passdb backend = tdbsam:$d/private/passdb.tdb"
    printf "%b\n" "$2"
    echo "[Data]"; echo "path = $d/data"; echo "read only = no"; echo "guest ok = yes"; echo "force user = root"
    echo "[Zweite Freigabe]"; echo "path = $d/zwei"; echo "read only = no"; echo "force user = root"; printf "%b\n" "${3:-}"
  } > $d/smb.conf
  printf "%s\n%s\n" "$PASS" "$PASS" | smbpasswd -c $d/smb.conf -s -a demo >/dev/null
  smbd -D -s $d/smb.conf
}
'
run() { # name, memory, size of the tmpfs, ports, the script
  local publish=(); for port in $4; do publish+=(-p "$port:$port"); done
  docker run -d --name "$1" --memory "$2" --log-driver none --tmpfs "/srv/smb:size=$3" -e PASS="$password" "${publish[@]}" --entrypoint sh dockurr/samba \
    -c "$inside
$5
exec sleep infinity" >/dev/null
}
off='server smb encrypt = off'
run "$prefix-a" 128m 70m "14860 14861 14862 14863 14864 14865 14866" "
serve 14860 'server max protocol = SMB2_10'
serve 14861 'server min protocol = SMB3_00\nserver max protocol = SMB3_00'
serve 14862 'server min protocol = SMB3_02\nserver max protocol = SMB3_02'
serve 14863 'server min protocol = SMB3_11'
serve 14864 'server smb encrypt = required'
serve 14865 '' 'server smb encrypt = required'
serve 14866 'server max protocol = SMB2_10\nserver signing = mandatory'
"
run "$prefix-b" 128m 70m "14867 14868 14869 14870 14871 14872 14873 14874" "
serve 14867 'server signing = mandatory\n$off'
serve 14868 'server signing = mandatory\nserver smb3 signing algorithms = AES-128-CMAC\n$off'
serve 14869 'server signing = mandatory\nserver smb3 signing algorithms = HMAC-SHA256\n$off'
serve 14870 'server max protocol = SMB3_00\n$off'
serve 14871 'server smb encrypt = required\nserver smb3 encryption algorithms = AES-128-CCM'
serve 14872 'server smb encrypt = required\nserver smb3 encryption algorithms = AES-256-CCM'
serve 14873 'server smb encrypt = required\nserver smb3 encryption algorithms = AES-256-GCM'
GUEST='bad user' serve 14874 ''
"
# large files and the speed; the last two keep a client short of credits
run "$prefix-c" 640m 500m "14875 14876 14877 14878 14879 14895" "
serve 14875 'server smb encrypt = required'
serve 14876 'server max protocol = SMB2_10'
serve 14877 'server smb encrypt = required\nserver smb3 encryption algorithms = AES-128-CCM'
serve 14878 '$off'
serve 14879 'smb2 max credits = 1'
serve 14895 'smb2 max credits = 3\nserver max protocol = SMB3_00\n$off'
"
sleep 2
docker ps --filter "name=$prefix" --format '{{.Names}} {{.Status}}'
