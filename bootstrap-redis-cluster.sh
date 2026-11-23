#!/usr/bin/env bash
# =============================================================================
# REDIS CLUSTER BOOTSTRAP — alpabit-dev (4-Node, 3-Segment)
# =============================================================================
# This script configures a single node for the Redis cluster.
# Run on EACH node with: ./bootstrap-redis-cluster.sh --node <1-4>
#
# After all 4 nodes are configured, run create-cluster.sh from any node.
# =============================================================================

set -Eeuo pipefail

# =============================================================================
# CONFIGURATION
# =============================================================================
PHYS_IF="enp1s0"                    # Physical interface (verify with: ip link)
OP_VLAN=100                         # Operational VLAN
APP_VLAN=200                        # Application VLAN
LOCAL_VLAN=300                      # Local/Cluster VLAN
OP_GW="10.10.0.1"                   # Operational gateway
APP_GW="10.20.0.1"                  # Application gateway

# =============================================================================
# HELPERS
# =============================================================================
log()   { echo -e "\n[INFO] $*"; }
warn()  { echo -e "\n[WARN] $*" >&2; }
die()   { echo -e "\n[ERROR] $*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: $0 --node <1-4> [--physical-if <interface>]

Required:
  --node N              Node index (1, 2, 3, or 4)

Optional:
  --physical-if IF      Physical interface name (default: enp1s0)
  --help                Show this help

Examples:
  $0 --node 1
  $0 --node 2 --physical-if ens192
EOF
}

# =============================================================================
# PARSE ARGUMENTS
# =============================================================================
NODE_INDEX=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --node)
            shift
            NODE_INDEX="${1:-}"
            ;;
        --physical-if)
            shift
            PHYS_IF="${1:-}"
            ;;
        --help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
    shift
done

[[ -n "$NODE_INDEX" && "$NODE_INDEX" =~ ^[1-4]$ ]] || die "Node index required (1-4). Use --help"
[[ $EUID -eq 0 ]] || die "Run as root (sudo)"

# =============================================================================
# NODE-SPECIFIC IPs
# =============================================================================
case "$NODE_INDEX" in
    1) OP_IP="10.10.0.11"; APP_IP="10.20.0.11"; LOCAL_IP="10.30.0.11" ;;
    2) OP_IP="10.10.0.12"; APP_IP="10.20.0.12"; LOCAL_IP="10.30.0.12" ;;
    3) OP_IP="10.10.0.13"; APP_IP="10.20.0.13"; LOCAL_IP="10.30.0.13" ;;
    4) OP_IP="10.10.0.14"; APP_IP="10.20.0.14"; LOCAL_IP="10.30.0.14" ;;
esac

NODE_NAME="alpabit-dev-$(printf "%02d" "$NODE_INDEX")"

log "Bootstrapping $NODE_NAME (Node $NODE_INDEX)"
log "  Physical interface: $PHYS_IF"
log "  Operational: $OP_IP/20 (VLAN $OP_VLAN, GW: $OP_GW)"
log "  Application: $APP_IP/20 (VLAN $APP_VLAN, GW: $APP_GW)"
log "  Local/Cluster: $LOCAL_IP/20 (VLAN $LOCAL_VLAN, NO GATEWAY)"

# =============================================================================
# 1. TIME SYNCHRONIZATION (FIRST - required for repo GPG/SSL)
# =============================================================================
log "=== [1/5] Time Synchronization ==="

# Install chrony first (minimal dependency)
dnf install -y chrony

# Configure chrony with Google NTP
cat <<EOF > /etc/chrony.conf
server time1.google.com iburst
server time2.google.com iburst
server time3.google.com iburst
server time4.google.com iburst
allow 10.10.0.0/20
allow 10.20.0.0/20
allow 10.30.0.0/20
local stratum 10
EOF

systemctl enable --now chronyd
chronyc -a makestep
timedatectl set-ntp true

# Verify time sync
chronyc sources -v
chronyc tracking | grep "System time"

# =============================================================================
# 2. SYSTEM PREREQUISITES
# =============================================================================
log "=== [2/5] System Prerequisites ==="

# Update system
dnf upgrade -y

# Install Redis official repository
cat <<'EOF' > /etc/yum.repos.d/redis.repo
[Redis]
name=Redis
baseurl=http://packages.redis.io/rpm/rockylinux9
enabled=1
gpgcheck=1
gpgkey=http://packages.redis.io/gpg
EOF

dnf makecache

# Install Redis + NetworkManager
dnf install -y redis NetworkManager

# Enable NetworkManager
systemctl enable --now NetworkManager

# =============================================================================
# 3. KERNEL TUNING
# =============================================================================
log "=== [3/5] Kernel Tuning ==="

cat <<'EOF' > /etc/sysctl.d/99-redis.conf
vm.overcommit_memory = 1
vm.transparent_hugepage = never
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 65535
net.ipv4.ip_local_port_range = 1024 65535
net.netfilter.nf_conntrack_max = 1000000
net.netfilter.nf_conntrack_tcp_timeout_established = 86400
EOF

sysctl --system

# Disable THP at runtime
echo never > /sys/kernel/mm/transparent_hugepage/enabled
echo never > /sys/kernel/mm/transparent_hugepage/defrag

# =============================================================================
# 4. NETWORK / VLAN CONFIGURATION
# =============================================================================
log "=== [4/5] Network/VLAN Configuration ==="

# Verify physical interface exists
ip link show "$PHYS_IF" &>/dev/null || die "Physical interface $PHYS_IF not found"

# Create VLAN 100 - Operational
log "Creating VLAN $OP_VLAN ($OP_IP/20)..."
nmcli con add type vlan con-name "vlan$OP_VLAN" dev "$PHYS_IF" id "$OP_VLAN" \
    ip4 "$OP_IP/20" gw4 "$OP_GW" ipv4.method manual 2>/dev/null || \
    nmcli con modify "vlan$OP_VLAN" ipv4.addresses "$OP_IP/20" ipv4.gateway "$OP_GW" ipv4.method manual
nmcli con up "vlan$OP_VLAN"

# Create VLAN 200 - Application
log "Creating VLAN $APP_VLAN ($APP_IP/20)..."
nmcli con add type vlan con-name "vlan$APP_VLAN" dev "$PHYS_IF" id "$APP_VLAN" \
    ip4 "$APP_IP/20" gw4 "$APP_GW" ipv4.method manual 2>/dev/null || \
    nmcli con modify "vlan$APP_VLAN" ipv4.addresses "$APP_IP/20" ipv4.gateway "$APP_GW" ipv4.method manual
nmcli con up "vlan$APP_VLAN"

# Create VLAN 300 - Local/Cluster (NO GATEWAY)
log "Creating VLAN $LOCAL_VLAN ($LOCAL_IP/20)..."
nmcli con add type vlan con-name "vlan$LOCAL_VLAN" dev "$PHYS_IF" id "$LOCAL_VLAN" \
    ip4 "$LOCAL_IP/20" ipv4.method manual 2>/dev/null || \
    nmcli con modify "vlan$LOCAL_VLAN" ipv4.addresses "$LOCAL_IP/20" ipv4.method manual
nmcli con modify "vlan$LOCAL_VLAN" ipv4.never-default yes ipv4.ignore-auto-routes yes ipv4.ignore-auto-dns yes
nmcli con up "vlan$LOCAL_VLAN"

# =============================================================================
# 5. REDIS CONFIGURATION
# =============================================================================
log "=== [5/5] Redis Configuration ==="

# Data & log directories
mkdir -p /var/lib/redis /var/log/redis
chown -R redis:redis /var/lib/redis /var/log/redis
chmod 750 /var/lib/redis /var/log/redis

# Redis config
cat <<EOF > /etc/redis/redis.conf
# =============================================================================
# REDIS CLUSTER CONFIG — $NODE_NAME
# =============================================================================

# --- Network ---
bind $APP_IP $LOCAL_IP 127.0.0.1
port 6379
cluster-announce-ip $LOCAL_IP
cluster-announce-port 6379
cluster-announce-bus-port 16379

# --- Cluster ---
cluster-enabled yes
cluster-config-file nodes.conf
cluster-node-timeout 5000
cluster-require-full-coverage yes

# --- Persistence ---
appendonly yes
appendfilename "appendonly.aof"
appendfsync everysec
auto-aof-rewrite-percentage 100
auto-aof-rewrite-min-size 64mb

save 900 1
save 300 10
save 60 10000
rdbcompression yes
rdbchecksum yes
dbfilename dump.rdb
dir /var/lib/redis

# --- Memory ---
maxmemory 0
maxmemory-policy allkeys-lru
lazyfree-lazy-eviction yes
lazyfree-lazy-expire yes
lazyfree-lazy-server-del yes
replica-lazy-flush yes

# --- Security ---
protected-mode no

# --- Clients ---
tcp-backlog 65535
timeout 0
tcp-keepalive 300

# --- Logging ---
loglevel notice
logfile /var/log/redis/redis.log
syslog-enabled no

# --- Slow Log ---
slowlog-log-slower-than 10000
slowlog-max-len 128

# --- Replication ---
replica-serve-stale-data yes
replica-read-only yes
repl-diskless-sync yes
repl-diskless-sync-delay 5

# =============================================================================
EOF

chown root:redis /etc/redis/redis.conf
chmod 640 /etc/redis/redis.conf

# Systemd drop-in for resource limits
mkdir -p /etc/systemd/system/redis.service.d/
cat <<'EOF' > /etc/systemd/system/redis.service.d/limits.conf
[Service]
LimitNOFILE=65535
LimitNPROC=65535
LimitMEMLOCK=infinity
Nice=-5
Restart=on-failure
RestartSec=5
StartLimitIntervalSec=60
StartLimitBurst=3
EOF

systemctl daemon-reload

# =============================================================================
# START REDIS
# =============================================================================
log "Starting Redis..."
systemctl enable --now redis
sleep 3

# =============================================================================
# VERIFICATION
# =============================================================================
log "=== Verification ==="

echo "Redis status: $(systemctl is-active redis)"
echo "Redis version: $(redis-server --version)"
echo ""
echo "Listening ports:"
ss -ltnp | grep redis | awk '{print "  " $4}'
echo ""
echo "Network interfaces:"
ip -br addr | grep -E "(vlan|$PHYS_IF\.)"

# Test Local segment cluster bus
log "Testing Local segment cluster bus (16379)..."
for ip in 10.30.0.11 10.30.0.12 10.30.0.13 10.30.0.14; do
    timeout 2 bash -c "cat < /dev/null > /dev/tcp/$ip/16379" 2>/dev/null \
        && echo "  $ip:16379 OK" || echo "  $ip:16379 NOT REACHABLE (other nodes may not be ready yet)"
done

log "=== Bootstrap Complete for $NODE_NAME ==="
log ""
log "Next steps:"
log "  1. Run this script on all 4 nodes (--node 1, 2, 3, 4)"
log "  2. Then run: ./create-cluster.sh from any node"