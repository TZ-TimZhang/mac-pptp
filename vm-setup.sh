#!/bin/bash
# Copyright 2024-2026 Tim Zhang
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# ============================================================
# Linux VM Initialization Script
# Run this script inside the VM to set up PPTP client and routing
# For: Ubuntu 22.04/24.04 ARM64
# ============================================================
set -e

# ===== Configuration (modify these values) =====
VPN_DOMAIN="vpn.example.com"         # PPTP server domain
VPN_USER="your_vpn_username"         # PPTP username
VPN_PASS="your_vpn_password"         # PPTP password
VM_NIC="enp2s0"                      # VM network interface (check with: ip link)
# ==================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# ---- 1. Update system ----
log_info "Updating system packages..."
sudo apt update && sudo apt upgrade -y

# ---- 2. Install required packages ----
log_info "Installing PPTP client, tools and avahi (mDNS)..."
sudo apt install -y pptp-linux iptables-persistent dnsutils avahi-daemon

# ---- 3. Configure PPTP authentication ----
log_info "Configuring PPTP authentication..."
sudo tee /etc/ppp/chap-secrets <<EOF
# client       server  secret      IP addresses
${VPN_USER}    PPTP    ${VPN_PASS}    *
EOF
sudo chmod 600 /etc/ppp/chap-secrets

# ---- 4. Configure PPTP connection ----
log_info "Configuring PPTP connection parameters..."
sudo mkdir -p /etc/ppp/peers

sudo tee /etc/ppp/peers/vpn-connection <<EOF
pty "pptp ${VPN_DOMAIN} --nolaunchpppd"
name ${VPN_USER}
remotename PPTP
require-mppe-128
file /etc/ppp/options.pptp
ipparam vpn-connection
persist
maxfail 10
holdoff 30
EOF

# ---- 5. Configure PPTP options ----
log_info "Configuring PPTP options..."
sudo tee /etc/ppp/options.pptp <<EOF
lock
noauth
nobsdcomp
nodeflate
refuse-eap
refuse-chap
refuse-mschap
EOF

# ---- 6. Enable IP forwarding ----
log_info "Enabling IP forwarding..."
sudo sed -i 's/#net.ipv4.ip_forward=1/net.ipv4.ip_forward=1/' /etc/sysctl.conf
sudo sysctl -p

# ---- 7. Configure iptables persistence ----
log_info "Configuring iptables persistence..."
sudo sh -c "iptables-save > /etc/iptables/rules.v4" 2>/dev/null || true

# ---- 8. Done ----
echo ""
log_warn "============================================"
log_warn "  Basic setup complete!"
log_warn "  You can now test PPTP connection:"
log_warn "    sudo pon vpn-connection"
log_warn "    Wait a few seconds, then check: ip addr show ppp0"
log_warn "    Disconnect: sudo poff vpn-connection"
log_warn ""
log_warn "  If connection works, go back to Mac and run:"
log_warn "    vpn-on"
log_warn "============================================"
