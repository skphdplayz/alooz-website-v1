#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/alooz-hosting"
SERVICE="alooz-hosting"
CF_SERVICE="cloudflared-alooz"
REPO_RAW="${ALOOZ_RAW_BASE:-https://raw.githubusercontent.com/skphdgamer1/alooz-hosting-website/main}"
PORT="3000"

c_reset='\033[0m'; c_purple='\033[95m'; c_cyan='\033[96m'; c_green='\033[92m'; c_red='\033[91m'; c_yellow='\033[93m'
banner() {
  clear || true
  echo -e "${c_purple}"
  cat <<'ART'
     _    _     ___   ___  ______
    / \  | |   / _ \ / _ \|__  / |
   / _ \ | |  | | | | | | | / /| |
  / ___ \| |__| |_| | |_| |/ /_| |
 /_/   \_\_____\___/ \___//____|_|
             HOSTING
ART
  echo -e "${c_cyan}        PREMIUM HOSTING CONTROL${c_reset}"
  for s in 'A' 'AL' 'ALO' 'ALOO' 'ALOOZ' 'ALOOZ HOSTING'; do
    printf "\r${c_purple}  >>> %-22s${c_reset}" "$s"; sleep 0.12
  done
  echo -e "\n${c_green}  Welcome to ALOOZ HOSTING installer${c_reset}\n"
}
die(){ echo -e "${c_red}ERROR: $*${c_reset}" >&2; exit 1; }
pause(){ read -rp "Press Enter to continue..."; }
need_root(){ [[ $EUID -eq 0 ]] || die "Run as root: sudo bash install.sh"; }
ask_secret(){
  local prompt="$1" var="$2" value=""
  while [[ -z "$value" ]]; do read -rsp "$prompt: " value; echo; done
  printf -v "$var" '%s' "$value"
}
fetch_files(){
  mkdir -p "$APP_DIR"
  echo -e "${c_cyan}Downloading ALOOZ HOSTING system...${c_reset}"
  curl -fL --retry 3 "$REPO_RAW/app.js" -o "$APP_DIR/app.js" || die "Could not download app.js. Check GitHub repository and branch."
  chmod 600 "$APP_DIR/app.js"
}
install_deps(){
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y curl ca-certificates gnupg sqlite3 lsb-release build-essential python3
  if ! command -v node >/dev/null 2>&1 || [[ "$(node -p 'Number(process.versions.node.split(".")[0])')" -lt 20 ]]; then
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg
    echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_20.x nodistro main" >/etc/apt/sources.list.d/nodesource.list
    apt-get update -y
    apt-get install -y nodejs
  fi
  cd "$APP_DIR"
  npm init -y >/dev/null 2>&1
  npm install --omit=dev express@4 better-sqlite3 bcryptjs express-session connect-sqlite3 helmet express-rate-limit multer dotenv
}
configure_app(){
  local user="$1" pass="$2"
  local hash
  hash="$(node -e "console.log(require('bcryptjs').hashSync(process.argv[1],12))" "$pass")"
  cat >"$APP_DIR/.env" <<EOF
PORT=$PORT
SESSION_SECRET=$(openssl rand -hex 48)
ADMIN_USERNAME=$user
ADMIN_PASSWORD_HASH=$hash
NODE_ENV=production
EOF
  chmod 600 "$APP_DIR/.env"
  chown -R root:root "$APP_DIR"
  cat >/etc/systemd/system/$SERVICE.service <<EOF
[Unit]
Description=ALOOZ HOSTING Website
After=network.target

[Service]
Type=simple
WorkingDirectory=$APP_DIR
ExecStart=/usr/bin/node $APP_DIR/app.js
Restart=always
RestartSec=5
EnvironmentFile=$APP_DIR/.env
User=root

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$SERVICE"
}
configure_cloudflare(){
  local token="$1"
  install -d -m 700 /etc/alooz-hosting
  printf '%s' "$token" >/etc/alooz-hosting/cloudflare.token
  chmod 600 /etc/alooz-hosting/cloudflare.token
  cat >/usr/local/bin/alooz-cloudflared-run <<'EOF'
#!/usr/bin/env bash
set -e
TOKEN="$(cat /etc/alooz-hosting/cloudflare.token)"
exec /usr/bin/cloudflared tunnel run --token "$TOKEN"
EOF
  chmod 700 /usr/local/bin/alooz-cloudflared-run
  if ! command -v cloudflared >/dev/null 2>&1; then
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg | gpg --dearmor -o /usr/share/keyrings/cloudflare-main.gpg
    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" >/etc/apt/sources.list.d/cloudflared.list
    apt-get update -y
    apt-get install -y cloudflared
  fi
  cat >/etc/systemd/system/$CF_SERVICE.service <<EOF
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
}
install_all(){
  banner
  need_root
  echo -e "${c_yellow}This installs the website and required packages on this VPS.${c_reset}"
  read -rp "Admin username: " admin_user
  [[ "$admin_user" =~ ^[a-zA-Z0-9_.-]{3,32}$ ]] || die "Username must be 3-32 characters (letters, numbers, dot, underscore, hyphen)."
  ask_secret "Admin password (minimum 12 characters)" admin_pass
  [[ ${#admin_pass} -ge 12 ]] || die "Use at least 12 characters for the admin password."
  ask_secret "Cloudflare Tunnel token" cf_token
  [[ "$cf_token" == eyJ* ]] || echo -e "${c_yellow}Warning: token format looks unusual; continuing.${c_reset}"
  install_deps
  fetch_files
  configure_app "$admin_user" "$admin_pass"
  configure_cloudflare "$cf_token"
  unset admin_pass cf_token
  echo -e "\n${c_green}INSTALLATION COMPLETE${c_reset}"
  echo "Website service: $SERVICE"
  echo "Admin URL: /admin"
  echo "Cloudflare Tunnel service: $CF_SERVICE"
  echo "Management menu will open now."
  pause
  management_menu
}
status(){
  echo "Website: $(systemctl is-active "$SERVICE" 2>/dev/null || true)"
  echo "Cloudflare: $(systemctl is-active "$CF_SERVICE" 2>/dev/null || true)"
  echo "Local health:"
  curl -fsS --max-time 3 "http://127.0.0.1:$PORT/api/health" || true
  echo
}
reset_admin(){
  read -rp "New admin username: " u
  [[ "$u" =~ ^[a-zA-Z0-9_.-]{3,32}$ ]] || { echo "Invalid username."; return; }
  ask_secret "New admin password (minimum 12 characters)" p
  [[ ${#p} -ge 12 ]] || { echo "Password too short."; return; }
  local hash
  hash="$(node -e "console.log(require('bcryptjs').hashSync(process.argv[1],12))" "$p")"
  ADMIN_USER="$u" ADMIN_HASH="$hash" node - <<'NODE'
require('dotenv').config({path:'/opt/alooz-hosting/.env'});
const fs=require('fs'),p='/opt/alooz-hosting/.env';
let s=fs.readFileSync(p,'utf8').replace(/^ADMIN_USERNAME=.*$/m,'ADMIN_USERNAME='+process.env.ADMIN_USER).replace(/^ADMIN_PASSWORD_HASH=.*$/m,'ADMIN_PASSWORD_HASH='+process.env.ADMIN_HASH);
if(!/^ADMIN_PASSWORD_HASH=/m.test(s))s+='\nADMIN_PASSWORD_HASH='+process.env.ADMIN_HASH+'\n';
fs.writeFileSync(p,s,{mode:0o600});
NODE
  systemctl restart "$SERVICE"
  unset p hash
  echo "Admin credentials updated."
}
reset_cf(){
  ask_secret "New Cloudflare Tunnel token" t
  printf '%s' "$t" >/etc/alooz-hosting/cloudflare.token
  chmod 600 /etc/alooz-hosting/cloudflare.token
  unset t
  systemctl restart "$CF_SERVICE"
  echo "Cloudflare token updated and tunnel restarted."
}
resources(){
  echo "===== VPS RESOURCES ====="
  echo "Hostname: $(hostname)"
  echo "Uptime: $(uptime -p)"
  echo; free -h
  echo; df -h /
  echo; nproc
  echo; echo "Load: $(cat /proc/loadavg)"
}
reinstall(){
  echo -e "${c_yellow}This replaces website code but preserves database and admin credentials.${c_reset}"
  read -rp "Type REINSTALL to continue: " confirm
  [[ "$confirm" == REINSTALL ]] || return
  fetch_files
  cd "$APP_DIR" && npm install --omit=dev
  systemctl restart "$SERVICE"
  echo "Website code reinstalled. Existing database preserved."
}
uninstall(){
  echo -e "${c_red}WARNING: This removes ALOOZ HOSTING application, database, and tunnel token.${c_reset}"
  read -rp "Type DELETE-ALOOZ to permanently remove: " confirm
  [[ "$confirm" == DELETE-ALOOZ ]] || return
  systemctl disable --now "$SERVICE" "$CF_SERVICE" 2>/dev/null || true
  rm -f "/etc/systemd/system/$SERVICE.service" "/etc/systemd/system/$CF_SERVICE.service" /usr/local/bin/alooz-cloudflared-run
  rm -rf "$APP_DIR" /etc/alooz-hosting
  systemctl daemon-reload
  echo "ALOOZ HOSTING removed. Node.js and cloudflared packages were left installed."
  exit 0
}
management_menu(){
  need_root
  while true; do
    echo -e "\n${c_purple}========== ALOOZ HOSTING MANAGEMENT ==========${c_reset}"
    echo "1. Reset Admin user & Admin pass"
    echo "2. Website status"
    echo "3. Reset Cloudflare Token"
    echo "4. VPS resources"
    echo "5. Reinstall Full system"
    echo "6. Uninstall Full system"
    echo "7. Exit"
    echo "=============================================="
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
