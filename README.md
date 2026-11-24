# Ansible Redis Cluster Bootstrap

Ansible equivalent of `bootstrap-redis-cluster.sh` for deploying a 4-node Redis cluster with 3 VLAN segments on Rocky Linux 9.

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                    4-Node Redis Cluster                         │
├─────────────────────────────────────────────────────────────────┤
│  VLAN 100 (Operational)  10.10.0.0/20  GW: 10.10.0.1          │
│  VLAN 200 (Application)  10.20.0.0/20  GW: 10.20.0.1          │
│  VLAN 300 (Cluster Bus)  10.30.0.0/20  NO GATEWAY             │
└─────────────────────────────────────────────────────────────────┘
```

**Node Mapping:**

| Node | Operational (VLAN 100) | Application (VLAN 200) | Cluster Bus (VLAN 300) |
|------|------------------------|------------------------|------------------------|
| alpabit-dev-01 | 10.10.0.11 | 10.20.0.11 | 10.30.0.11 |
| alpabit-dev-02 | 10.10.0.12 | 10.20.0.12 | 10.30.0.12 |
| alpabit-dev-03 | 10.10.0.13 | 10.20.0.13 | 10.30.0.13 |
| alpabit-dev-04 | 10.10.0.14 | 10.20.0.14 | 10.30.0.14 |

**Why 3 VLANs?**
- **VLAN 100 (Operational)**: Management, monitoring, SSH access. Has gateway for external connectivity.
- **VLAN 200 (Application)**: Client application traffic. Has gateway for app connectivity.
- **VLAN 300 (Cluster Bus)**: Redis cluster replication traffic (ports 16379/16380). **No gateway** - isolated segment for security and performance.

**Why 2 Redis instances per node (6379 + 6380)?**
With 4 nodes × 2 instances = 8 total nodes, using `--cluster-replicas 1` creates 4 masters + 4 replicas, ensuring each master's replica lands on a different physical node for HA.

## Prerequisites

- Ansible 2.12+ installed on control machine
- SSH access to all 4 nodes as root (or with passwordless sudo)
- Rocky Linux 9 (or RHEL 9 compatible) on target nodes
- Physical interface `enp1s0` (configurable via `physical_interface` variable)
- VLAN-capable network infrastructure (switches configured for VLANs 100, 200, 300)

## Quick Start

### 1. Configure Inventory

Copy the example and edit with your actual node IPs:

```bash
cp inventory/hosts.yml.example inventory/hosts.yml
# Edit inventory/hosts.yml with your IPs and credentials
```

For production, encrypt sensitive values:
```bash
ansible-vault encrypt_string 'your-password' --name 'vault_redis_password'
```

### 2. Run Pre-flight Validation (Recommended)

```bash
ansible-playbook preflight.yml
```

This validates:
- OS compatibility (Rocky Linux 9)
- Physical interface existence
- SELinux/firewall status
- Disk space and memory
- SSH connectivity between nodes
- VLAN ID and IP address validity

### 3. Run Bootstrap on All Nodes

```bash
# From control machine
ansible-playbook bootstrap-nodes.yml
```

This will:
1. ✅ Sync time via chrony (Google NTP)
2. ✅ Upgrade system & install Redis + NetworkManager
3. ✅ Apply kernel tuning (THP disabled, network buffers, conntrack)
4. ✅ Create 3 VLANs on physical interface
5. ✅ Configure `/etc/hosts` with all cluster node entries
6. ✅ Open firewall ports (6379, 6380, 16379, 16380)
7. ✅ Configure Redis for cluster mode (2 instances per node)
8. ✅ Start Redis services
9. ✅ Verify cluster bus connectivity

### 4. Create the Cluster

After all 4 nodes are bootstrapped:

```bash
ansible-playbook create-cluster.yml
```

This creates a **4-master, 4-replica cluster** (8 nodes total, 16384 slots covered).

## Project Structure

```
ansible-create-redis-cluster/
├── ansible.cfg                 # Ansible configuration
├── bootstrap-nodes.yml         # Node bootstrap playbook (run first)
├── create-cluster.yml          # Cluster creation playbook (run after bootstrap-nodes.yml)
├── preflight.yml               # Pre-deployment validation
├── inventory/
│   ├── hosts.yml               # Your inventory (create from example)
│   └── hosts.yml.example       # Example with vault placeholders
├── group_vars/
│   └── all.yml                 # Global variables (all configurable)
└── roles/
    └── redis_bootstrap/
        ├── tasks/
        │   ├── main.yml           # Task orchestrator
        │   ├── time_sync.yml      # Chrony/NTP
        │   ├── system_prereqs.yml # DNF, Redis repo
        │   ├── kernel_tuning.yml  # Sysctl, THP
        │   ├── network_vlan.yml   # NMCLI VLANs + firewall + /etc/hosts
        │   ├── redis_config.yml   # Redis config, systemd (instance 1)
        │   ├── redis_multi_port.yml # Redis instance 2 (port 6380)
        │   └── verification.yml   # Health checks
        ├── templates/
        │   ├── chrony.conf.j2     # Chrony template
        │   └── redis.conf.j2      # Redis config template (port-aware)
        └── handlers/
            └── main.yml           # Service restarts
```

## Customization

### Change Physical Interface

```bash
ansible-playbook bootstrap-nodes.yml -e "physical_interface=ens192"
```

Or edit `group_vars/all.yml`:
```yaml
physical_interface: "ens192"
```

### Change Network CIDR

```yaml
network_cidr: "24"  # Instead of /20
```

### Change VLAN IDs

```yaml
op_vlan: 110
app_vlan: 210
local_vlan: 310
```

### Change NTP Servers

```yaml
ntp_servers:
  - "time.cloudflare.com"
  - "ntp.ubuntu.com"
```

### Configure Redis Memory Limit

```yaml
redis_maxmemory: "4gb"
redis_maxmemory_policy: "allkeys-lru"
```

### Enable Redis Authentication (Production)

Add to `group_vars/all.yml` or vault:
```yaml
redis_requirepass: "your-strong-password"
redis_masterauth: "your-strong-password"
```

Then update `redis.conf.j2` to include:
```jinja
{% if redis_requirepass is defined %}
requirepass {{ redis_requirepass }}
masterauth {{ redis_masterauth }}
{% endif %}
```

## Variable Reference

All variables are defined in `group_vars/all.yml` with detailed comments:

| Variable | Default | Description |
|----------|---------|-------------|
| `physical_interface` | `enp1s0` | Physical NIC for VLANs |
| `op_vlan` | `100` | Operational VLAN ID |
| `app_vlan` | `200` | Application VLAN ID |
| `local_vlan` | `300` | Cluster Bus VLAN ID |
| `op_gateway` | `10.10.0.1` | Gateway for VLAN 100 |
| `app_gateway` | `10.20.0.1` | Gateway for VLAN 200 |
| `network_cidr` | `20` | CIDR for all VLANs |
| `ntp_servers` | Google NTP | List of NTP servers |
| `redis_port` | `6379` | Primary Redis port |
| `redis_cluster_bus_port` | `16379` | Primary cluster bus port |
| `redis_port_2` | `6380` | Secondary Redis port |
| `redis_cluster_bus_port_2` | `16380` | Secondary cluster bus port |
| `redis_maxmemory` | `0` | Max memory (0=unlimited) |
| `redis_maxmemory_policy` | `allkeys-lru` | Eviction policy |

**Per-node variables** (set in inventory):
| Variable | Description |
|----------|-------------|
| `ansible_host` | SSH reachable IP |
| `node_index` | 1-4 (determines IP suffix) |
| `op_ip` | VLAN 100 IP |
| `app_ip` | VLAN 200 IP |
| `local_ip` | VLAN 300 IP |

## Verification Commands

```bash
# Check cluster status (use -c for cluster mode to follow redirects)
redis-cli -c -h 10.30.0.11 -p 6379 cluster info

# Show cluster nodes
redis-cli -c -h 10.30.0.11 -p 6379 cluster nodes

# Check keyspace
redis-cli -c -h 10.30.0.11 -p 6379 info keyspace

# Test replication (use -c to auto-follow MOVED redirects)
redis-cli -c -h 10.30.0.11 -p 6379 set testkey "hello"
redis-cli -c -h 10.30.0.11 -p 6379 get testkey

# Check cluster slots distribution
redis-cli -c -h 10.30.0.11 -p 6379 cluster slots

# Check cluster bus connectivity
for ip in 10.30.0.11 10.30.0.12 10.30.0.13 10.30.0.14; do
  timeout 2 bash -c "cat < /dev/null > /dev/tcp/$ip/16379" && echo "$ip:16379 OK" || echo "$ip:16379 FAIL"
done
```

### Important: Use `-c` flag for cluster mode

Redis Cluster uses **hash slots** (0-16383) distributed across masters. When you send a command to a node that doesn't own the key's slot, Redis returns a `MOVED` redirect.

**Without `-c`** (your experience):
```bash
$ redis-cli -h 10.30.0.11 -p 6379 set testkey "hello"
(error) MOVED 4757 10.30.0.12:6379
```

**With `-c`** (auto-follows redirect):
```bash
$ redis-cli -c -h 10.30.0.11 -p 6379 set testkey "hello"
-> Redirected to slot [4757] located at 10.30.0.12:6379
OK
```

Your application client library should also use cluster mode (e.g., `redis-py` with `RedisCluster`, `lettuce` with `RedisClusterClient`, etc.).

## Troubleshooting

| Issue | Solution |
|-------|----------|
| VLAN not created | Verify physical interface name with `ip link`; check switch VLAN config |
| Redis won't start | Check `/var/log/redis/redis.log` and `journalctl -u redis -n 50` |
| Cluster creation fails | Ensure all 4 nodes have Redis running on 6379, 6380, 16379, 16380 |
| Time sync fails | Check firewall allows NTP (UDP 123); verify chrony sources with `chronyc sources -v` |
| THP not disabled | Run `cat /sys/kernel/mm/transparent_hugepage/enabled` - should show `[never]` |
| Firewall blocks cluster bus | Verify `firewall-cmd --list-ports` includes 16379/tcp 16380/tcp |
| "Already cluster node" error | Nodes already clustered; use `redis-cli cluster reset` on all nodes first |
| Replica on same node | Ensure 2 instances per node; cluster-replicas=1 distributes across nodes |
| `MOVED` redirect error | Use `redis-cli -c` (cluster mode) to auto-follow redirects; this is normal cluster behavior |

## Security Considerations

**Current defaults (development):**
- `protected-mode no` - allows connections from any interface
- No password authentication
- No TLS encryption
- Firewall opens ports on `public` zone

**Production hardening (recommended):**
1. **Enable authentication**: Set `redis_requirepass` and `redis_masterauth` (use Ansible Vault)
2. **Enable TLS**: Generate certs, configure `tls-port`, `tls-cert-file`, `tls-key-file`
3. **Restrict firewall**: Create dedicated zone, limit to VLAN 300 CIDR only
4. **Enable protected-mode**: Set `protected-mode yes` (requires bind to specific IPs)
5. **Use ACL users**: Redis 6+ supports fine-grained ACL instead of simple password

## Equivalent to Original Script

| Bash Script Section | Ansible Equivalent |
|---------------------|-------------------|
| Time sync (chrony) | `tasks/time_sync.yml` |
| System prerequisites | `tasks/system_prereqs.yml` |
| Kernel tuning | `tasks/kernel_tuning.yml` |
| Network/VLAN | `tasks/network_vlan.yml` |
| Redis config (instance 1) | `tasks/redis_config.yml` + templates |
| Redis config (instance 2) | `tasks/redis_multi_port.yml` |
| Verification | `tasks/verification.yml` |
| Cluster creation | `create-cluster.yml` |

## Design Decisions & Reasoning

### Why NMCLI over `ip` commands?
- **Persistence**: NMCLI creates permanent connection profiles surviving reboots
- **Idempotency**: Declarative state management
- **Integration**: Works with NetworkManager (standard on RHEL 9)

### Why 2 Redis instances per node?
- **HA topology**: 4 nodes × 2 = 8 nodes → `--cluster-replicas 1` = 4 masters + 4 replicas
- **Rack awareness**: Each master's replica lands on different physical node
- **Resource utilization**: Better CPU/core utilization on multi-core systems

### Why VLAN 300 has NO GATEWAY?
- **Isolation**: Cluster bus traffic never leaves the segment
- **Security**: No route to external networks reduces attack surface
- **Performance**: Dedicated L2 segment for replication traffic

### Why `cluster-announce-ip` uses local_ip (VLAN 300)?
- **Cluster bus communication**: Nodes discover each other via cluster bus port
- **Consistency**: All cluster traffic stays on isolated VLAN 300
- **NAT avoidance**: Direct L2 connectivity prevents NAT issues

### Why `vm.overcommit_memory = 1`?
- **Redis fork()**: Redis uses fork() for RDB/AOF; overcommit allows fork without 2x RAM
- **Standard Redis recommendation**: Required for production Redis deployments

### Why `transparent_hugepage = never`?
- **Latency spikes**: THP causes latency spikes during Redis fork() and background saves
- **Redis documentation**: Explicitly recommends disabling THP

## License

MIT