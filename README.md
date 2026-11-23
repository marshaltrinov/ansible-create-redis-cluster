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

Node Mapping:
┌──────────────┬──────────────┬──────────────┬──────────────┐
│ alpabit-dev-01 │ alpabit-dev-02 │ alpabit-dev-03 │ alpabit-dev-04 │
├──────────────┼──────────────┼──────────────┼──────────────┤
│ Op: 10.10.0.11 │ Op: 10.10.0.12 │ Op: 10.10.0.13 │ Op: 10.10.0.14 │
│ App: 10.20.0.11│ App: 10.20.0.12│ App: 10.20.0.13│ App: 10.20.0.14│
│ Local:10.30.0.11│ Local:10.30.0.12│ Local:10.30.0.13│ Local:10.30.0.14│
└──────────────┴──────────────┴──────────────┴──────────────┘
```

## Prerequisites

- Ansible 2.12+ installed on control machine
- SSH access to all 4 nodes as root
- Rocky Linux 9 on target nodes
- Physical interface `enp1s0` (configurable via `physical_interface` variable)

## Quick Start

### 1. Configure Inventory

Edit `inventory/hosts.yml` with your actual node IPs:

```yaml
all:
  children:
    redis_cluster:
      hosts:
        alpabit-dev-01:
          ansible_host: 10.10.0.11   # Your node 1 operational IP
          node_index: 1
          op_ip: 10.10.0.11
          app_ip: 10.20.0.11
          local_ip: 10.30.0.11
        # ... repeat for nodes 2-4
```

### 2. Run Bootstrap on All Nodes

```bash
# From control machine
ansible-playbook site.yml
```

This will:
1. ✅ Sync time via chrony (Google NTP)
2. ✅ Upgrade system & install Redis + NetworkManager
3. ✅ Apply kernel tuning (THP disabled, network buffers, conntrack)
4. ✅ Create 3 VLANs on physical interface
5. ✅ Configure Redis for cluster mode
6. ✅ Start Redis service
7. ✅ Verify cluster bus connectivity

### 3. Create the Cluster

After all 4 nodes are bootstrapped:

```bash
ansible-playbook create-cluster.yml
```

This creates a 3-master, 1-replica-per-master cluster (6 shards total).

## Project Structure

```
ansible-create-redis-cluster/
├── ansible.cfg              # Ansible configuration
├── site.yml                 # Main bootstrap playbook
├── create-cluster.yml       # Cluster creation playbook
├── inventory/
│   └── hosts.yml            # Inventory with node IPs
├── group_vars/
│   └── all.yml              # Global variables
└── roles/
    └── redis_bootstrap/
        ├── tasks/
        │   ├── main.yml           # Task orchestrator
        │   ├── time_sync.yml      # Chrony/NTP
        │   ├── system_prereqs.yml # DNF, Redis repo
        │   ├── kernel_tuning.yml  # Sysctl, THP
        │   ├── network_vlan.yml   # NMCLI VLANs
        │   ├── redis_config.yml   # Redis config, systemd
        │   └── verification.yml   # Health checks
        ├── templates/
        │   ├── chrony.conf.j2     # Chrony template
        │   └── redis.conf.j2      # Redis config template
        └── handlers/
            └── main.yml           # Service restarts
```

## Customization

### Change Physical Interface

```bash
ansible-playbook site.yml -e "physical_interface=ens192"
```

Or edit `group_vars/all.yml`:
```yaml
physical_interface: "ens192"
```

### Change Network CIDR

```yaml
network_cidr: "24"  # Instead of /20
```

### Disable Specific VLAN

Set the VLAN ID to empty or comment out in tasks.

## Verification Commands

```bash
# Check cluster status
redis-cli -h 10.30.0.11 -p 6379 cluster info

# Show cluster nodes
redis-cli -h 10.30.0.11 -p 6379 cluster nodes

# Check keyspace
redis-cli -h 10.30.0.11 -p 6379 info keyspace
```

## Troubleshooting

| Issue | Solution |
|-------|----------|
| VLAN not created | Verify physical interface name with `ip link` |
| Redis won't start | Check `/var/log/redis/redis.log` |
| Cluster creation fails | Ensure all 4 nodes have Redis running on port 6379 & 16379 |
| Time sync fails | Check firewall allows NTP (UDP 123) |

## Equivalent to Original Script

| Bash Script Section | Ansible Equivalent |
|---------------------|-------------------|
| Time sync (chrony) | `tasks/time_sync.yml` |
| System prerequisites | `tasks/system_prereqs.yml` |
| Kernel tuning | `tasks/kernel_tuning.yml` |
| Network/VLAN | `tasks/network_vlan.yml` |
| Redis config | `tasks/redis_config.yml` + templates |
| Verification | `tasks/verification.yml` |
| Cluster creation | `create-cluster.yml` |

## License

MIT