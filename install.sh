#!/bin/bash
# =====================================================
#  ALOOZ HOSTING — One-Click Installer (Fixed Inputs)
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
    echo -e "${YELLOW}=========================================${NC}"
    echo -e "${YELLOW}   Enter Required Information Below      ${NC}"
    echo -e "${YELLOW}=========================================${NC}"
    
    # 1. Domain Input
    echo -e "${CYAN}1. Domain Name${NC} (Example: panel.yourdomain.com)"
    echo -e "${YELLOW}   [Press ENTER to use VPS IP instead]${NC}"
    read -p "   > " DOMAIN
    if [[ -z "$DOMAIN" ]]; then
        DOMAIN=$(curl -s ifconfig.me)
        echo -e "${GREEN}   Using IP: $DOMAIN${NC}"
    fi
    echo ""

    # 2. Cloudflare Token
    echo -e "${CYAN}2. Cloudflare API Token${NC}"
    echo -e "${YELLOW}   [Press ENTER to skip]${NC}"
    read -p "   > " CF_TOKEN
    echo ""

    # 3. Google Client ID
    echo -e "${CYAN}3. Google OAuth Client ID${NC}"
    echo -e "${YELLOW}   [Press ENTER to skip]${NC}"
    read -p "   > " GOOGLE_CID
    echo ""

    # 4. Admin Username
    echo -e "${CYAN}4. Admin Username${NC} (Default: admin)"
    read -p "   > " ADMIN_USER
    if [[ -z "$ADMIN_USER" ]]; then ADMIN_USER="admin"; fi
    echo ""

    # 5. Admin Password
    while true; do
        echo -e "${CYAN}5. Admin Password${NC} (Minimum 8 characters)"
        read -rsp "   > " ADMIN_PASS; echo
        echo -e "${CYAN}6. Confirm Password${NC}"
        read -rsp "   > " ADMIN_PASS2; echo
        
        if [[ "$ADMIN_PASS" == "$ADMIN_PASS2" && ${#ADMIN_PASS} -ge 8 ]]; then
            break
        else
            echo -e "${RED}   [!] Passwords do not match or too short. Try again.${NC}\n"
        fi
    done
    
    echo -e "${GREEN}   [+] Inputs accepted!${NC}"
    sleep 1
}

install_deps() {
    echo -e "${YELLOW}[*] Installing system packages (Please wait)...${NC}"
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

    # Fetch files from GitHub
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
  "googleClientId": "$GOOGLE_CID",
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
            echo -e "${GREEN}[+] Cloudflare DNS record created (DNS only mode)${NC}"
        fi
    fi

    # Only try SSL if it's a real domain (not an IP)
    if [[ "$DOMAIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo -e "${YELLOW}[!] IP address detected. Skipping SSL generation.${NC}"
    else
        sleep 15
        certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "admin@$DOMAIN" --redirect >>"$LOG_FILE" 2>&1 \
            || echo -e "${YELLOW}[!] SSL failed - run later: certbot --nginx -d $DOMAIN${NC}"
    fi
}

start_service() {
    cd "$APP_DIR"
    pm2 start server.js --name "$SERVICE_NAME" >>"$LOG_FILE" 2>&1
    pm2 startup systemd -u root --hp /root >>"$LOG_FILE" 2>&1
    pm2 save >>"$LOG_FILE" 2>&1
    echo -e "${GREEN}[+] Service started${NC}"
}

management_panel() {
    while true; do
        clear
        echo -e "${CYAN}+----------------------------------------------+${NC}"
        echo -e "${CYAN}|        ALOOZ MANAGEMENT PANEL                |${NC}"
        echo -e "${CYAN}+----------------------------------------------+${NC}"
        echo -e "${GREEN} 1)${NC} Reset Cloudflare Token"
        echo -e "${GREEN} 2)${NC} Reset Admin Username & Password"
        echo -e "${GREEN} 3)${NC} Bot Status"
        echo -e "${GREEN} 4)${NC} VPS Resources"
        echo -e "${GREEN} 5)${NC} Uninstall Full System"
        echo -e "${GREEN} 6)${NC} Reinstall Full System"
        echo -e "${GREEN} 7)${NC} Reset Google Client ID"
        echo -e "${GREEN} 8)${NC} View Config File"
        echo -e "${GREEN} 9)${NC} Restart Service"
        echo -e "${GREEN} 0)${NC} Exit"
        echo ""
        read -rp "$(echo -e ${YELLOW}"Choice: "${NC})" choice
        case $choice in
            1) read -rp "New CF Token: " T
               python3 -c "import json;c=json.load(open('$CONF_FILE'));c['cfToken']='$T';json.dump(c,open('$CONF_FILE','w'),indent=2)"
               chmod 600 "$CONF_FILE"; echo -e "${GREEN}Updated${NC}" ;;
            2) read -rp "New Username: " NU
               read -rsp "New Password: " NP; echo
               HASH=$(cd "$APP_DIR" && node -e "console.log(require('bcryptjs').hashSync('$NP',10))")
               sqlite3 "$APP_DIR/data.db" "UPDATE admins SET username='$NU', password='$HASH' WHERE id=1;"
               python3 -c "import json;c=json.load(open('$CONF_FILE'));c['adminUser']='$NU';c['adminPass']='$NP';json.dump(c,open('$CONF_FILE','w'),indent=2)"
               echo -e "${GREEN}Updated${NC}" ;;
            3) pm2 status "$SERVICE_NAME" 2>/dev/null
               curl -s -o /dev/null -w "HTTP: %{http_code}\n" "http://$DOMAIN" 2>/dev/null ;;
            4) echo "--- CPU ---"; top -bn1 | grep "Cpu(s)"
               echo "--- MEM ---"; free -h
               echo "--- DISK ---"; df -h /
               echo "--- UPTIME ---"; uptime ;;
            5) read -rp "Confirm uninstall (yes/no): " c
               [[ "$c" == "yes" ]] && {
                 pm2 delete "$SERVICE_NAME" 2>/dev/null || true
                 pm2 save 2>/dev/null || true
                 rm -f /etc/nginx/sites-enabled/aloooz /etc/nginx/sites-available/aloooz
                 nginx -t && systemctl reload nginx 2>/dev/null || true
                 rm -rf "$APP_DIR" "$CONF_FILE"
                 echo -e "${GREEN}Uninstalled${NC}"
               } ;;
            6) read -rp "Reinstall (yes/no): " c
               [[ "$c" == "yes" ]] && {
                 pm2 delete "$SERVICE_NAME" 2>/dev/null || true
                 rm -rf "$APP_DIR" "$CONF_FILE"
                 collect_inputs; deploy_app; configure_nginx; start_service
                 echo -e "${GREEN}Reinstalled${NC}"
               } ;;
            7) read -rp "New Google Client ID: " G
               python3 -c "import json;c=json.load(open('$CONF_FILE'));c['googleClientId']='$G';json.dump(c,open('$CONF_FILE','w'),indent=2)"
               pm2 restart "$SERVICE_NAME" >/dev/null 2>&1
               echo -e "${GREEN}Updated${NC}" ;;
            8) cat "$CONF_FILE" ;;
            9) pm2 restart "$SERVICE_NAME" >/dev/null 2>&1 && echo -e "${GREEN}Restarted${NC}" ;;
            0) exit 0 ;;
            *) echo -e "${RED}Invalid choice${NC}" ;;
        esac
        echo ""; read -rp "Press Enter to continue..." _
    done
}

main() {
    : > "$LOG_FILE"
    animate_banner
    collect_inputs
    install_deps
    deploy_app
    configure_nginx
    start_service
    echo ""
    echo -e "${GREEN}+----------------------------------------------+${NC}"
    echo -e "${GREEN}|   ALOOZ HOSTING INSTALLED SUCCESSFULLY       |${NC}"
    echo -e "${GREEN}+----------------------------------------------+${NC}"
    echo -e "URL     : ${CYAN}http://$DOMAIN${NC}"
    echo -e "Admin   : ${CYAN}$ADMIN_USER${NC}"
    echo -e "App Dir : ${CYAN}$APP_DIR${NC}"
    echo -e "Config  : ${CYAN}$CONF_FILE${NC}"
    echo ""
    sleep 2
    management_panel
}

main