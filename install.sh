#!/bin/bash
# =====================================================
#  ALOOZ HOSTING — Ultimate Interactive Installer
# =====================================================

set -e
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; NC='\033[0m'

APP_DIR="/opt/aloooz-hosting"
CONF_FILE="/etc/aloooz.conf"
LOG_FILE="/var/log/aloooz-install.log"
SERVICE_NAME="aloooz-hosting"

if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}ERROR: Run as root (sudo bash install.sh)${NC}"; exit 1
fi

animate_banner() {
    clear
    local text="ALOOZ HOSTING"
    local colors=("$RED" "$YELLOW" "$GREEN" "$CYAN" "$MAGENTA")
    echo ""; echo ""
    for i in {0..2}; do
        for ((j=0; j<${#text}; j++)); do
            local c=${colors[$((RANDOM % 5))]}
            echo -ne "${c}${text:$j:1}${NC}"; sleep 0.04
        done
        echo ""; sleep 0.2
    done
    echo ""
    echo -e "${CYAN}===============================================${NC}"
    echo -e "${GREEN}       Welcome to ALOOZ HOSTING${NC}"
    echo -e "${CYAN}===============================================${NC}"
    echo ""; sleep 1
}

collect_inputs() {
    clear
    echo -e "${CYAN}====================================================${NC}"
    echo -e "${YELLOW}     PLEASE ENTER YOUR SETUP INFORMATION            ${NC}"
    echo -e "${CYAN}====================================================${NC}"
    echo ""
    
    # 1. Domain
    echo -e "${GREEN}➤ 1. Enter Domain Name (e.g., aloooz.bond):${NC}"
    # Using /dev/tty to ensure input is read even if terminal glitches
    read -p "   " DOMAIN < /dev/tty
    DOMAIN=$(echo "$DOMAIN" | tr -d '[:space:]')
    if [[ -z "$DOMAIN" ]]; then echo -e "${RED}   [!] Domain is required! Exiting.${NC}"; exit 1; fi

    echo ""

    # 2. Cloudflare Token
    echo -e "${GREEN}➤ 2. Enter Cloudflare API Token (Press ENTER to skip):${NC}"
    read -p "   " CF_TOKEN < /dev/tty
    CF_TOKEN=$(echo "$CF_TOKEN" | tr -d '[:space:]')

    echo ""

    # 3. Admin Username
    echo -e "${GREEN}➤ 3. Enter Admin Username (Press ENTER for default 'admin'):${NC}"
    read -p "   " ADMIN_USER < /dev/tty
    ADMIN_USER=$(echo "$ADMIN_USER" | tr -d '[:space:]')
    if [[ -z "$ADMIN_USER" ]]; then ADMIN_USER="admin"; fi

    echo ""

    # 4. Admin Password
    while true; do
        echo -e "${GREEN}➤ 4. Enter Admin Password (Min 8 characters):${NC}"
        read -rsp "   " ADMIN_PASS < /dev/tty; echo
        echo -e "${GREEN}➤ 5. Confirm Password:${NC}"
        read -rsp "   " ADMIN_PASS2 < /dev/tty; echo
        
        if [[ "$ADMIN_PASS" == "$ADMIN_PASS2" && ${#ADMIN_PASS} -ge 8 ]]; then
            break
        else
            echo -e "${RED}   [!] Passwords do not match or too short. Try again.${NC}\n"
        fi
    done
    
    echo ""
    echo -e "${GREEN}✅ Setup Complete! Auto-installation starting in 3 seconds...${NC}"
    sleep 3
}

install_deps() {
    echo -e "${YELLOW}[*] Installing system packages (Please wait 2-3 mins)...${NC}"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >>"$LOG_FILE" 2>&1
    apt-get install -y curl wget git nginx sqlite3 certbot python3-certbot-nginx \
        ufw build-essential python3 openssl >>"$LOG_FILE" 2>&1
    if ! command -v node &>/dev/null; then
        curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >>"$LOG_FILE" 2>&1
        apt-get install -y nodejs >>"$LOG_FILE" 2>&1
    fi
    npm install -g pm2 >>"$LOG_FILE" 2>&1
    echo -e "${GREEN}[+] Dependencies installed${NC}"
}

deploy_app() {
    echo -e "${YELLOW}[*] Deploying application...${NC}"
    mkdir -p "$APP_DIR/public"

    cat > "$APP_DIR/package.json" <<'EOF'
{
  "name": "aloooz-hosting",
  "version": "1.0.0",
  "main": "server.js",
  "dependencies": {
    "express": "^4.19.2",
    "sqlite3": "^5.1.7",
    "google-auth-library": "^9.11.0",
    "bcryptjs": "^2.4.3",
    "jsonwebtoken": "^9.0.2",
    "dotenv": "^16.4.5",
    "stripe": "^15.0.0"
  }
}
EOF

    curl -fsSL https://raw.githubusercontent.com/skphdplayz/alooz-website-v1/main/aloooz_server.js -o "$APP_DIR/server.js"
    curl -fsSL https://raw.githubusercontent.com/skphdplayz/alooz-website-v1/main/aloooz_index.html -o "$APP_DIR/public/index.html"

    JWT_SECRET=$(openssl rand -hex 32)
    cat > "$APP_DIR/.env" <<EOF
PORT=3000
JWT_SECRET=$JWT_SECRET
EOF

    cat > "$CONF_FILE" <<EOF
{
  "domain": "$DOMAIN",
  "cfToken": "$CF_TOKEN",
  "adminUser": "$ADMIN_USER",
  "adminPass": "$ADMIN_PASS",
  "jwtSecret": "$JWT_SECRET",
  "googleClientId": "",
  "siteName": "ALOOZ HOSTING",
  "siteLogo": "",
  "stripeKey": "",
  "stripeSecret": "",
  "paypalClientId": "",
  "paypalSecret": "",
  "manualPayment": "bKash/Nagad: 01XXXXXXXXX (pending setup)",
  "currency": "USD"
}
EOF
    chmod 600 "$CONF_FILE"

    cd "$APP_DIR" && npm install >>"$LOG_FILE" 2>&1
    echo -e "${GREEN}[+] Application deployed${NC}"
}

configure_nginx() {
    echo -e "${YELLOW}[*] Configuring Nginx + SSL...${NC}"
    cat > /etc/nginx/sites-available/aloooz <<EOF
server {
    listen 80;
    server_name $DOMAIN;
    client_max_body_size 10M;
    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
}
EOF
    ln -sf /etc/nginx/sites-available/aloooz /etc/nginx/sites-enabled/aloooz
    rm -f /etc/nginx/sites-enabled/default
    nginx -t >>"$LOG_FILE" 2>&1 && systemctl reload nginx

    if [[ -n "$CF_TOKEN" ]]; then
        CF_ZONE=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones?name=$DOMAIN" \
            -H "Authorization: Bearer $CF_TOKEN" -H "Content-Type: application/json" \
            | grep -oP '"id":"\K[^"]+' | head -1)
        if [[ -n "$CF_ZONE" ]]; then
            SERVER_IP=$(curl -s ifconfig.me)
            curl -s -X POST "https://api.cloudflare.com/client/v4/zones/$CF_ZONE/dns_records" \
                -H "Authorization: Bearer $CF_TOKEN" -H "Content-Type: application/json" \
                --data "{\"type\":\"A\",\"name\":\"$DOMAIN\",\"content\":\"$SERVER_IP\",\"proxied\":false}" \
                >>"$LOG_FILE" 2>&1
            echo -e "${GREEN}[+] Cloudflare DNS record created${NC}"
        fi
    fi

    if [[ "$DOMAIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo -e "${YELLOW}[!] IP address detected. Skipping SSL.${NC}"
    else
        sleep 5
        certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "admin@$DOMAIN" --redirect >>"$LOG_FILE" 2>&1 \
            || echo -e "${YELLOW}[!] SSL failed - DNS not ready. Run later: certbot --nginx -d $DOMAIN${NC}"
    fi
}

start_service() {
    cd "$APP_DIR"
    pm2 start server.js --name "$SERVICE_NAME" >>"$LOG_FILE" 2>&1
    pm2 startup systemd -u root --hp /root >>"$LOG_FILE" 2>&1
    pm2 save >>"$LOG_FILE" 2>&1
}

main() {
    : > "$LOG_FILE"
    animate_banner
    collect_inputs
    install_deps
    deploy_app
    configure_nginx
    start_service
    
    clear
    echo -e "${GREEN}+--------------------------------------------------+${NC}"
    echo -e "${GREEN}|       ALOOZ HOSTING INSTALLED SUCCESSFULLY       |${NC}"
    echo -e "${GREEN}+--------------------------------------------------+${NC}"
    echo -e " 🌐 URL      : ${CYAN}http://$DOMAIN${NC}"
    echo -e " 👤 Admin    : ${CYAN}$ADMIN_USER${NC}"
    echo -e " 🔑 Pass     : ${CYAN}$ADMIN_PASS${NC}"
    echo -e " 📁 App Dir  : ${CYAN}$APP_DIR${NC}"
    echo -e " 📄 Config   : ${CYAN}$CONF_FILE${NC}"
    echo -e "${GREEN}+--------------------------------------------------+${NC}"
    echo ""
    echo -e "${YELLOW}Note: If SSL failed, wait 5 mins and run:${NC}"
    echo -e "${CYAN}certbot --nginx -d $DOMAIN${NC}"
    echo ""
}

main