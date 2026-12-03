#!/usr/bin/env bash
# Boots a REAL Windows machine (dockur/windows -> QEMU) inside this Codespace.
# Runs once, right after the Codespace is created.
set -euo pipefail
cd "$(dirname "$0")"

log(){ printf '\n\033[36m[windows-pc]\033[0m %s\n' "$*"; }

# ---------------------------------------------------------------- credentials
if [ ! -f .env ]; then
  PW="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16 || true)"
  if [ -z "$PW" ]; then PW="win$(date +%s | tail -c 6)"; fi
  cat > .env <<EOF
WINDOWS_VERSION=10
WINDOWS_USERNAME=admin
WINDOWS_PASSWORD=$PW
EOF
  echo "admin:$PW" > "$HOME/windows-password.txt"
  chmod 600 "$HOME/windows-password.txt"
  log "Windows login -> admin / $PW   (also in ~/windows-password.txt)"
fi

# ------------------------------------------------------------- sizing to host
TOTAL_MB="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
RAM_MB=$(( TOTAL_MB * 6 / 10 ))
[ "$RAM_MB" -lt 4096 ] && RAM_MB=4096
CPUS="$(nproc)"
[ "$CPUS" -gt 4 ] && CPUS=4
log "guest sizing -> ${RAM_MB}M RAM, ${CPUS} cores"

# ------------------------------------------------------------ storage choice
if [ -d /mnt/data ] && [ -w /mnt/data ]; then
  DATA_ROOT=/mnt/data
else
  DATA_ROOT="$(df -BG --output=target,avail 2>/dev/null | tail -n +2 | awk '{gsub(/G/,"",$2); if ($2+0 > m) {m=$2+0; d=$1}} END {print d}')"
  [ -z "$DATA_ROOT" ] && DATA_ROOT=/tmp
fi
mkdir -p "$DATA_ROOT/windows-storage"
AVAIL_G="$(df -BG --output=avail "$DATA_ROOT" | tail -1 | tr -dc '0-9')"
DISK_G=$(( AVAIL_G - 8 ))
[ "$DISK_G" -gt 40 ] && DISK_G=40
[ "$DISK_G" -lt 25 ] && DISK_G=25
log "windows disk -> $DATA_ROOT/windows-storage (virtual size ${DISK_G}G)"

set_env(){
  if grep -q "^$1=" .env 2>/dev/null; then
    sed -i "s|^$1=.*|$1=$2|" .env
  else
    echo "$1=$2" >> .env
  fi
}
set_env WIN_DATA_DIR "$DATA_ROOT/windows-storage"
set_env RAM_SIZE "${RAM_MB}M"
set_env CPU_CORES "$CPUS"
set_env DISK_SIZE "${DISK_G}G"

# ---------------------------------------------------------------- compose gen
# some codespace images ship without the tun device node
if [ ! -e /dev/net/tun ] && [ -d /dev/net ]; then
  sudo -n mknod /dev/net/tun c 10 200 2>/dev/null || true
  sudo -n chmod 666 /dev/net/tun 2>/dev/null || true
fi

DEVLIST=""
for d in /dev/kvm /dev/net/tun; do
  if [ -e "$d" ]; then DEVLIST="$DEVLIST, $d"; fi
done
DEVICES="[${DEVLIST#, }]"
if [ -e /dev/kvm ]; then
  log "KVM available -> hardware accelerated"
else
  log "NO /dev/kvm -> Windows installs WITHOUT acceleration (slow). Recreate the codespace with a machine type that has nested virtualization."
fi
if [ -f windows/compose.template.yml ]; then
  sed "s|__DEVICES__|$DEVICES|" windows/compose.template.yml > windows/compose.yml
else
  log "compose template not found - writing a built-in default"
  mkdir -p windows
  cat > windows/compose.yml <<EOF
services:
  windows:
    image: dockurr/windows
    container_name: windows
    environment:
      VERSION: "\${WINDOWS_VERSION}"
      USERNAME: "\${WINDOWS_USERNAME}"
      PASSWORD: "\${WINDOWS_PASSWORD}"
      RAM_SIZE: "\${RAM_SIZE}"
      CPU_CORES: "\${CPU_CORES}"
      DISK_SIZE: "\${DISK_SIZE}"
    cap_add:
      - NET_ADMIN
    ports:
      - "8006:8006"
      - "3389:3389/tcp"
    devices: $DEVICES
    volumes:
      - \${WIN_DATA_DIR}:/storage
    restart: always
    stop_grace_period: 2m
EOF
fi

# -------------------------------------------------------------- docker daemon
if ! docker info >/dev/null 2>&1; then
  log "starting docker daemon..."
  (sudo /usr/local/share/docker-init.sh >/tmp/docker-init.log 2>&1 &) || true
  for _ in $(seq 1 45); do
    docker info >/dev/null 2>&1 && break
    sleep 2
  done
fi
if ! docker info >/dev/null 2>&1; then
  log "docker is not running. Check /tmp/docker-init.log, then try: sudo /usr/local/share/docker-init.sh &"
  exit 1
fi

# ------------------------------------------------------------------- launch
log "starting Windows 10. The first boot downloads and installs it unattended (30-90 min)."
docker compose --env-file .env -f windows/compose.yml up -d

cat <<'EOF'

  Next:
   1. In the PORTS panel right-click port 8006 -> Port Visibility -> Public.
   2. Copy its URL (https://<space>-8006.<domain>.app.github.dev).
   3. Paste it into the Cloud PC page and press "Launch Windows".
   4. Watch the install progress in the browser client.
   5. When you are done: Code -> Stop Codespace (stops burning hours).

EOF
