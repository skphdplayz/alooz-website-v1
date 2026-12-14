#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/alooz-hosting"
SERVICE="alooz-hosting"
CF_SERVICE="cloudflared-alooz"
REPO_RAW="${ALOOZ_RAW_BASE:-https://raw.githubusercontent.com/skphdplayz/alooz-website-v1/main}"
PORT="3000"
NODE_VERSION="22.16.0"
RUN_MODE=""

C_RESET='\033[0m'; C_PURPLE='\033[95m'; C_CYAN='\033[96m'; C_GREEN='\033[92m'; C_RED='\033[91m'; C_YELLOW='\033[93m'
banner() {
  clear 2>/dev/null || true
  echo -e "${C_PURPLE}"
  cat <<'ART'
     _    _     ___   ___  ______
    / \  | |   / _ \ / _ \|__  / |
   / _ \ | |  | | | | | | | / /| |
  / ___ \| |__| |_| | |_| |/ /_| |
 /_/   \_\_____\___/ \___//____|_|
             HOSTING
ART
  echo -e "${C_CYAN}      UNIVERSAL LINUX VPS INSTALLER${C_RESET}"
  for s in 'A' 'AL' 'ALO' 'ALOO' 'ALOOZ' 'ALOOZ HOSTING'; do
    printf "\r${C_PURPLE}  >>> %-22s${C_RESET}" "$s"; sleep 0.10
  done
  echo -e "\n${C_GREEN}  Welcome to ALOOZ HOSTING V2${C_RESET}\n"
}
die(){ echo -e "${C_RED}ERROR: $*${C_RESET}" >&2; exit 1; }
pause(){ read -rp "Press Enter to continue..."; }
need_root(){ [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run as root: sudo bash install.sh"; }
ask_secret(){
  local prompt="$1" var="$2" value=""
  while [[ -z "$value" ]]; do read -rsp "$prompt: " value; echo; done
  printf -v "$var" '%s' "$value"
}
detect_platform() {
  [[ -r /etc/os-release ]] && . /etc/os-release || true
  OS_ID="${ID:-unknown}"
  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64|amd64) NODE_ARCH="x64"; CF_ARCH="amd64" ;;
    aarch64|arm64) NODE_ARCH="arm64"; CF_ARCH="arm64" ;;
    armv7l|armv7*) NODE_ARCH="armv7l"; CF_ARCH="arm" ;;
    *) die "Unsupported CPU architecture: $ARCH" ;;
  esac
  if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system || "$(ps -p 1 -o comm= 2>/dev/null | tr -d ' ')" == "systemd" ]]; then
    RUN_MODE="systemd"
  else
    RUN_MODE="fallback"
  fi
  echo "Detected OS: ${PRETTY_NAME:-$OS_ID} | Architecture: $ARCH | Service mode: $RUN_MODE"
  echo "Virtualization checks are intentionally skipped (KVM/LXC/Docker not required)."
}
install_packages() {
  mkdir -p "$APP_DIR"
  export DEBIAN_FRONTEND=noninteractive
  case "$OS_ID" in
    ubuntu|debian|linuxmint|pop)
      apt-get update -y
      apt-get install -y curl ca-certificates tar xz-utils make g++ python3 python3-setuptools pkg-config openssl sqlite3
      ;;
    fedora)
      dnf install -y curl ca-certificates tar xz make gcc-c++ python3 python3-setuptools pkgconf-pkg-config openssl sqlite
      ;;
    rhel|rocky|almalinux|centos)
      if command -v dnf >/dev/null 2>&1; then
        dnf install -y curl ca-certificates tar xz make gcc-c++ python3 python3-setuptools pkgconf-pkg-config openssl sqlite
      else
        yum install -y curl ca-certificates tar xz make gcc-c++ python3 openssl sqlite
      fi
      ;;
    alpine)
      apk add --no-cache bash curl ca-certificates tar xz make g++ python3 py3-setuptools pkgconf openssl sqlite
      ;;
    *)
      echo "Unknown distro package manager. Trying common package managers..."
      if command -v apt-get >/dev/null 2>&1; then apt-get update -y && apt-get install -y curl ca-certificates tar xz-utils make g++ python3 python3-setuptools pkg-config openssl sqlite3
      elif command -v dnf >/dev/null 2>&1; then dnf install -y curl ca-certificates tar xz make gcc-c++ python3 openssl sqlite
      elif command -v apk >/dev/null 2>&1; then apk add --no-cache bash curl ca-certificates tar xz make g++ python3 py3-setuptools pkgconf openssl sqlite
      else die "Unsupported package manager. Install curl, tar, xz, compiler, Python 3 and OpenSSL manually."
      fi
      ;;
  esac
}
install_node() {
  if [[ "$OS_ID" == "alpine" ]]; then
    apk add --no-cache nodejs npm
    node -e 'process.exit(Number(process.versions.node.split(".")[0])>=20?0:1)' || die "Alpine repository Node.js is older than 20; upgrade Alpine or use Debian/Ubuntu."
    echo "Using Alpine Node.js $(node --version)"
    return
  fi
  if command -v node >/dev/null 2>&1 && node -e 'process.exit(Number(process.versions.node.split(".")[0])>=20?0:1)'; then
    echo "Using existing Node.js $(node --version)"
  else
    local archive="node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz"
    local url="https://nodejs.org/dist/v${NODE_VERSION}/${archive}"
    echo "Installing Node.js ${NODE_VERSION} (${NODE_ARCH})..."
    curl -fL --retry 3 "$url" -o "/tmp/$archive" || die "Could not download Node.js for $NODE_ARCH."
    tar -xJf "/tmp/$archive" -C /usr/local --strip-components=1
    rm -f "/tmp/$archive"
  fi
  command -v node >/dev/null || die "Node.js installation failed."
  command -v npm >/dev/null || die "npm was not found after Node.js installation."
}
install_cloudflared() {
  if ! command -v cloudflared >/dev/null 2>&1; then
    local url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}"
    echo "Installing cloudflared binary..."
    curl -fL --retry 3 "$url" -o /usr/local/bin/cloudflared || die "Could not download cloudflared for $CF_ARCH."
    chmod 755 /usr/local/bin/cloudflared
  fi
  cloudflared --version >/dev/null 2>&1 || die "cloudflared binary is not runnable on this VPS."
}
fetch_files() {
  mkdir -p "$APP_DIR"
  echo -e "${C_CYAN}Downloading ALOOZ HOSTING website...${C_RESET}"
  curl -fL --retry 3 "$REPO_RAW/app.js" -o "$APP_DIR/app.js" || die "Could not download app.js. Upload app.js to the GitHub repository root."
  chmod 600 "$APP_DIR/app.js"
}
write_env() {
  local user="$1" pass="$2" hash
  hash="$(node -e "console.log(require('bcryptjs').hashSync(process.argv[1],12))" "$pass")"
  cat >"$APP_DIR/.env" <<EOF
PORT=$PORT
SESSION_SECRET=$(openssl rand -hex 48)
ADMIN_USERNAME=$user
ADMIN_PASSWORD_HASH=$hash
NODE_ENV=production
EOF
  chmod 600 "$APP_DIR/.env"
}
start_service() {
  if [[ "$RUN_MODE" == "systemd" ]]; then
    cat >"/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=ALOOZ HOSTING Website
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
WorkingDirectory=$APP_DIR
ExecStart=$(command -v node) $APP_DIR/app.js
Restart=always
RestartSec=5
EnvironmentFile=$APP_DIR/.env
User=root
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$SERVICE"
  else
    mkdir -p /var/log/alooz-hosting
    cat >/usr/local/bin/alooz-hosting-start <<EOF
#!/usr/bin/env bash
mkdir -p "$APP_DIR"
cd "$APP_DIR"
if [[ -f "$APP_DIR/alooz.pid" ]] && kill -0 "\$(cat "$APP_DIR/alooz.pid")" 2>/dev/null; then exit 0; fi
nohup /usr/local/bin/node "$APP_DIR/app.js" >>/var/log/alooz-hosting/website.log 2>&1 &
echo \$! > "$APP_DIR/alooz.pid"
EOF
    chmod 700 /usr/local/bin/alooz-hosting-start
    /usr/local/bin/alooz-hosting-start
    (crontab -l 2>/dev/null | grep -v 'alooz-hosting-start' || true; echo '@reboot /usr/local/bin/alooz-hosting-start') | crontab -
  fi
}
stop_service() {
  if [[ "$RUN_MODE" == "systemd" ]] && systemctl list-unit-files "$SERVICE.service" >/dev/null 2>&1; then
    systemctl disable --now "$SERVICE" 2>/dev/null || true
  else
    if [[ -f "$APP_DIR/alooz.pid" ]]; then kill "$(cat "$APP_DIR/alooz.pid")" 2>/dev/null || true; rm -f "$APP_DIR/alooz.pid"; fi
    pkill -f "$APP_DIR/app.js" 2>/dev/null || true
  fi
}
start_cf() {
  install -d -m 700 /etc/alooz-hosting
  cat >/usr/local/bin/alooz-cloudflared-run <<'EOF'
#!/usr/bin/env bash
set -e
TOKEN="$(cat /etc/alooz-hosting/cloudflare.token)"
exec /usr/local/bin/cloudflared tunnel run --token "$TOKEN"
EOF
  chmod 700 /usr/local/bin/alooz-cloudflared-run
  if [[ "$RUN_MODE" == "systemd" ]]; then
    cat >"/etc/systemd/system/$CF_SERVICE.service" <<EOF
[Unit]
Description=ALOOZ HOSTING Cloudflare Tunnel
After=network-online.target $SERVICE.service
Wants=network-online.target
[Service]
Type=simple
ExecStart=/usr/local/bin/alooz-cloudflared-run
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now "$CF_SERVICE"
  else
    cat >/usr/local/bin/alooz-cloudflared-start <<'EOF'
#!/usr/bin/env bash
if [[ -f /run/alooz-cloudflared.pid ]] && kill -0 "$(cat /run/alooz-cloudflared.pid)" 2>/dev/null; then exit 0; fi
nohup /usr/local/bin/alooz-cloudflared-run >/var/log/alooz-hosting/cloudflared.log 2>&1 &
echo $! >/run/alooz-cloudflared.pid
EOF
    chmod 700 /usr/local/bin/alooz-cloudflared-start
    /usr/local/bin/alooz-cloudflared-start
    (crontab -l 2>/dev/null | grep -v 'alooz-cloudflared-start' || true; echo '@reboot /usr/local/bin/alooz-cloudflared-start') | crontab -
  fi
}
install_all() {
  banner
  need_root
  detect_platform
  read -rp "Admin username: " admin_user
  [[ "$admin_user" =~ ^[a-zA-Z0-9_.-]{3,32}$ ]] || die "Username must be 3-32 characters."
  ask_secret "Admin password (minimum 12 characters)" admin_pass
  [[ ${#admin_pass} -ge 12 ]] || die "Use at least 12 characters."
  ask_secret "Cloudflare Tunnel token" cf_token
  mkdir -p "$APP_DIR"
  install_packages
  install_node
  fetch_files
  cd "$APP_DIR"
  npm init -y >/dev/null 2>&1
  # Prefer the upstream N-API prebuilt binary. Do NOT force source compilation:
  # that caused Debian 13 to invoke an old node-gyp which imports removed distutils.
  npm install --no-audit --no-fund --omit=dev \
    express@4 better-sqlite3@^12 bcryptjs express-session connect-sqlite3 helmet express-rate-limit multer dotenv
  write_env "$admin_user" "$admin_pass"
  install_cloudflared
  printf '%s' "$cf_token" >/etc/alooz-hosting/cloudflare.token
  chmod 600 /etc/alooz-hosting/cloudflare.token
  chown -R root:root "$APP_DIR"
  start_service
  start_cf
  unset admin_pass cf_token
  echo -e "\n${C_GREEN}INSTALLATION COMPLETE${C_RESET}"
  echo "Admin URL: https://YOUR-DOMAIN/admin"
  echo "Cloudflare Tunnel must route its Public Hostname to http://localhost:$PORT"
  echo "Management menu: bash install.sh menu"
  pause
  management_menu
}
service_state() {
  if [[ "$RUN_MODE" == "systemd" ]]; then systemctl is-active "$1" 2>/dev/null || true
  else
    local f="$APP_DIR/alooz.pid"
    [[ "$1" == "$CF_SERVICE" ]] && f="/run/alooz-cloudflared.pid"
    [[ -f "$f" ]] && kill -0 "$(cat "$f")" 2>/dev/null && echo running || echo stopped
  fi
}
status() {
  detect_platform
  echo "Website: $(service_state "$SERVICE")"
  echo "Cloudflare: $(service_state "$CF_SERVICE")"
  echo "Local health:"
  curl -fsS --max-time 4 "http://127.0.0.1:$PORT/api/health" || true
  echo
}
reset_admin() {
  read -rp "New admin username: " u
  [[ "$u" =~ ^[a-zA-Z0-9_.-]{3,32}$ ]] || { echo "Invalid username."; return; }
  ask_secret "New admin password (minimum 12 characters)" p
  [[ ${#p} -ge 12 ]] || { echo "Password too short."; return; }
  local hash
  hash="$(node -e "console.log(require('bcryptjs').hashSync(process.argv[1],12))" "$p")"
  ADMIN_USER="$u" ADMIN_HASH="$hash" node - <<'NODE'
const fs=require('fs'),p='/opt/alooz-hosting/.env';
let s=fs.readFileSync(p,'utf8');
s=s.replace(/^ADMIN_USERNAME=.*$/m,'ADMIN_USERNAME='+process.env.ADMIN_USER);
s=s.replace(/^ADMIN_PASSWORD_HASH=.*$/m,'ADMIN_PASSWORD_HASH='+process.env.ADMIN_HASH);
fs.writeFileSync(p,s,{mode:0o600});
NODE
  detect_platform
  if [[ "$RUN_MODE" == "systemd" ]]; then systemctl restart "$SERVICE"; else stop_service; start_service; fi
  unset p hash
  echo "Admin credentials updated."
}
reset_cf() {
  ask_secret "New Cloudflare Tunnel token" t
  printf '%s' "$t" >/etc/alooz-hosting/cloudflare.token
  chmod 600 /etc/alooz-hosting/cloudflare.token
  detect_platform
  if [[ "$RUN_MODE" == "systemd" ]]; then systemctl restart "$CF_SERVICE"; else pkill -f 'cloudflared tunnel run' 2>/dev/null || true; /usr/local/bin/alooz-cloudflared-start; fi
  unset t
  echo "Cloudflare token updated."
}
resources() {
  echo "===== VPS RESOURCES ====="
  echo "Hostname: $(hostname)"
  uptime -p 2>/dev/null || uptime
  echo; free -h 2>/dev/null || true
  echo; df -h / 2>/dev/null || true
  echo; echo "CPU cores: $(nproc 2>/dev/null || echo unknown)"
  echo "Architecture: $(uname -m)"
  echo "Load: $(cat /proc/loadavg 2>/dev/null || echo unknown)"
  echo "Virtualization: not required"
}
reinstall() {
  echo "This replaces website code and preserves database, uploads and credentials."
  read -rp "Type REINSTALL to continue: " confirm
  [[ "$confirm" == "REINSTALL" ]] || return
  detect_platform
  mkdir -p "$APP_DIR"
  fetch_files
  cd "$APP_DIR" && npm install --omit=dev
  if [[ "$RUN_MODE" == "systemd" ]]; then systemctl restart "$SERVICE"; else stop_service; start_service; fi
  echo "Website code updated. Database and uploads preserved."
}
uninstall() {
  echo -e "${C_RED}This removes ALOOZ HOSTING app data and tunnel configuration.${C_RESET}"
  read -rp "Type DELETE-ALOOZ to permanently remove: " confirm
  [[ "$confirm" == "DELETE-ALOOZ" ]] || return
  detect_platform
  stop_service
  if [[ "$RUN_MODE" == "systemd" ]]; then systemctl disable --now "$CF_SERVICE" 2>/dev/null || true; fi
  rm -f "/etc/systemd/system/$SERVICE.service" "/etc/systemd/system/$CF_SERVICE.service" /usr/local/bin/alooz-cloudflared-run /usr/local/bin/alooz-hosting-start /usr/local/bin/alooz-cloudflared-start
  (crontab -l 2>/dev/null | grep -v 'alooz-hosting-start' | grep -v 'alooz-cloudflared-start' || true) | crontab - 2>/dev/null || true
  rm -rf "$APP_DIR" /etc/alooz-hosting /var/log/alooz-hosting
  systemctl daemon-reload 2>/dev/null || true
  echo "ALOOZ HOSTING application removed. Node.js/cloudflared binaries were left installed."
  exit 0
}
management_menu() {
  need_root
  while true; do
    echo -e "\n${C_PURPLE}========== ALOOZ HOSTING V2 ==========${C_RESET}"
    echo "1. Reset Admin user & Admin pass"
    echo "2. Website status"
    echo "3. Reset Cloudflare Token"
    echo "4. VPS resources"
    echo "5. Reinstall website system (keep data)"
    echo "6. Uninstall Full system"
    echo "7. Exit"
    echo "======================================"
    read -rp "Select option [1-7]: " choice
    case "$choice" in
      1) reset_admin ;;
      2) status ;;
      3) reset_cf ;;
      4) resources ;;
      5) reinstall ;;
      6) uninstall ;;
      7) exit 0 ;;
      *) echo "Invalid option." ;;
    esac
    pause
  done
}
if [[ "${1:-}" == "menu" ]]; then need_root; management_menu; else install_all; fi
