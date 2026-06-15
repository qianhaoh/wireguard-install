#!/bin/bash
set -e

# ─────────────────────────────────────────────
#  WireGuard Install & Config Generator
# ─────────────────────────────────────────────

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()     { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# ── Root check ───────────────────────────────
[[ $EUID -ne 0 ]] && die "Run this script as root (sudo)."

# ── Config ───────────────────────────────────
WG_IFACE="wg0"
WG_PORT=51820
WG_DIR="/etc/wireguard"
SERVER_SUBNET="10.0.0.1/24"
CLIENT_IP="10.0.0.2/32"
SERVER_ENDPOINT_IP=$(curl -s --max-time 5 https://api.ipify.org || hostname -I | awk '{print $1}')
DNS="1.1.1.1, 8.8.8.8"
CLIENT_NAME="client1"
CLIENT_CONF_OUTPUT="/root/${CLIENT_NAME}.conf"

# ── Install WireGuard ─────────────────────────
info "Updating package lists..."
apt-get update -qq

info "Installing WireGuard..."
apt-get install -y wireguard wireguard-tools iproute2 iptables > /dev/null
success "WireGuard installed."

# ── Generate server keys ──────────────────────
info "Generating server key pair..."
SERVER_PRIVATE_KEY=$(wg genkey)
SERVER_PUBLIC_KEY=$(echo "$SERVER_PRIVATE_KEY" | wg pubkey)
success "Server keys generated."

# ── Generate client keys ──────────────────────
info "Generating client key pair..."
CLIENT_PRIVATE_KEY=$(wg genkey)
CLIENT_PUBLIC_KEY=$(echo "$CLIENT_PRIVATE_KEY" | wg pubkey)
CLIENT_PRESHARED_KEY=$(wg genpsk)
success "Client keys generated."

# ── Write server config ───────────────────────
info "Writing server config to ${WG_DIR}/${WG_IFACE}.conf ..."
mkdir -p "$WG_DIR"
chmod 700 "$WG_DIR"

# Detect default network interface for NAT
DEFAULT_IFACE=$(ip route show default | awk '/default/ {print $5; exit}')
[[ -z "$DEFAULT_IFACE" ]] && warn "Could not detect default interface; PostUp/PostDown rules may need adjustment."

cat > "${WG_DIR}/${WG_IFACE}.conf" <<EOF
[Interface]
Address = ${SERVER_SUBNET}
ListenPort = ${WG_PORT}
PrivateKey = ${SERVER_PRIVATE_KEY}

# Enable NAT / IP forwarding
PostUp   = iptables -A FORWARD -i %i -j ACCEPT; \
           iptables -A FORWARD -o %i -j ACCEPT; \
           iptables -t nat -A POSTROUTING -o ${DEFAULT_IFACE:-eth0} -j MASQUERADE
PostDown = iptables -D FORWARD -i %i -j ACCEPT; \
           iptables -D FORWARD -o %i -j ACCEPT; \
           iptables -t nat -D POSTROUTING -o ${DEFAULT_IFACE:-eth0} -j MASQUERADE

# ── ${CLIENT_NAME} ──
[Peer]
PublicKey    = ${CLIENT_PUBLIC_KEY}
PresharedKey = ${CLIENT_PRESHARED_KEY}
AllowedIPs   = ${CLIENT_IP}
EOF

chmod 600 "${WG_DIR}/${WG_IFACE}.conf"
success "Server config written."

# ── Enable IP forwarding ──────────────────────
info "Enabling IP forwarding..."
if ! grep -q "^net.ipv4.ip_forward=1" /etc/sysctl.conf; then
    echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
fi
sysctl -qw net.ipv4.ip_forward=1
success "IP forwarding enabled."

# ── Enable & start WireGuard ──────────────────
info "Enabling wg-quick@${WG_IFACE} service..."
systemctl enable wg-quick@${WG_IFACE} > /dev/null 2>&1
systemctl restart wg-quick@${WG_IFACE}
success "WireGuard interface ${WG_IFACE} is up."

# ── Write client config ───────────────────────
info "Writing client config to ${CLIENT_CONF_OUTPUT} ..."

cat > "$CLIENT_CONF_OUTPUT" <<EOF
[Interface]
PrivateKey = ${CLIENT_PRIVATE_KEY}
Address    = ${CLIENT_IP}
DNS        = ${DNS}

[Peer]
PublicKey    = ${SERVER_PUBLIC_KEY}
PresharedKey = ${CLIENT_PRESHARED_KEY}
Endpoint     = ${SERVER_ENDPOINT_IP}:${WG_PORT}
AllowedIPs   = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF

chmod 600 "$CLIENT_CONF_OUTPUT"
success "Client config written."

# ── Summary ───────────────────────────────────
echo ""
echo -e "${GREEN}══════════════════════════════════════════════${NC}"
echo -e "${GREEN}  WireGuard setup complete!${NC}"
echo -e "${GREEN}══════════════════════════════════════════════${NC}"
echo -e "  Interface : ${CYAN}${WG_IFACE}${NC}  (port ${WG_PORT}/UDP)"
echo -e "  Server IP : ${CYAN}${SERVER_ENDPOINT_IP}${NC}"
echo -e "  Subnet    : ${CYAN}${SERVER_SUBNET}${NC}"
echo ""
echo -e "${YELLOW}── Server keys ──────────────────────────────${NC}"
echo -e "  Private : ${SERVER_PRIVATE_KEY}"
echo -e "  Public  : ${SERVER_PUBLIC_KEY}"
echo ""
echo -e "${YELLOW}── Client keys (${CLIENT_NAME}) ───────────────${NC}"
echo -e "  Private    : ${CLIENT_PRIVATE_KEY}"
echo -e "  Public     : ${CLIENT_PUBLIC_KEY}"
echo -e "  Preshared  : ${CLIENT_PRESHARED_KEY}"
echo ""
echo -e "${YELLOW}── Client config (${CLIENT_CONF_OUTPUT}) ─────${NC}"
echo ""
cat "$CLIENT_CONF_OUTPUT"
echo ""
echo -e "${GREEN}══════════════════════════════════════════════${NC}"
echo -e "  Import ${CLIENT_CONF_OUTPUT} into your WireGuard"
echo -e "  client app or copy the block above."
echo -e "${GREEN}══════════════════════════════════════════════${NC}"