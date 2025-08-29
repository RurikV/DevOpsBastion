#!/usr/bin/env zsh
# Example driver to provision Yandex Cloud resources using zsh scripts
# - Creates external and internal networks/subnets
# - Creates a service account and access key
# - Reserves a static public IP
# - Creates a bastion VM with the reserved static IP (single NIC on external subnet)
# Note: Security groups and multi-NIC configuration are not included in example scripts.

set -euo pipefail
SCRIPT_DIR=$(cd -- "${0:A:h}" && pwd)
cd "$SCRIPT_DIR"

require_cmd() { for c in "$@"; do command -v "$c" >/dev/null 2>&1 || { echo "Missing command: $c" >&2; exit 1; }; done; }
require_cmd zsh yc jq

# Create external network + subnet
YC_NETWORK_NAME=external-bastion-network \
YC_SUBNET_NAME=bastion-external-segment \
YC_SUBNET_RANGE=172.16.17.0/28 \
./create-network.zsh

# Create internal network + subnet
YC_NETWORK_NAME=internal-bastion-network \
YC_SUBNET_NAME=bastion-internal-segment \
YC_SUBNET_RANGE=172.16.16.0/24 \
./create-network.zsh

# Create service account and keys
YC_SA_NAME=otus ./create-sa.zsh

# Reserve a static IP for bastion
BASTION_IP=$(YC_ADDRESS_NAME=bastion-static-ip ./create-static-ip.zsh)
echo "Bastion static IP: $BASTION_IP"

# Create bastion VM (single NIC on external subnet) and inject your SSH public key
# Ensure we have a public key; generate if missing
KEY_PUB=${SSH_PUBKEY_FILE:-./bastion_ed25519.pub}
if [ ! -f "$KEY_PUB" ]; then
  echo "SSH public key '$KEY_PUB' not found. Generating a new ed25519 keypair..."
  KEY_PUB=$(zsh ./generate-ssh-key.zsh ./bastion_ed25519 bastion@bastion-host)
  echo "Generated keypair. Public key: $KEY_PUB"
fi

YC_SUBNET_NAME=bastion-external-segment \
METADATA_YAML=./metadata.yaml \
SSH_USERNAME=${SSH_USERNAME:-bastion} \
SSH_PUBKEY_FILE="$KEY_PUB" \
./create-vm-static-ip.zsh bastion-host

# Note: Dual-homing (multiple NICs) requires special permissions in Yandex Cloud
# For simplicity, all VMs will be created on the same external network
echo "All VMs will use the external network for connectivity"

# Generate SSH keys for VM1 and VM2
VM1_KEY_PUB=./vm1_ed25519.pub
if [ ! -f "$VM1_KEY_PUB" ]; then
  echo "Generating SSH keypair for VM1..."
  VM1_KEY_PUB=$(zsh ./generate-ssh-key.zsh ./vm1_ed25519 ubuntu@vm1-host)
  echo "Generated VM1 keypair. Public key: $VM1_KEY_PUB"
fi

VM2_KEY_PUB=./vm2_ed25519.pub
if [ ! -f "$VM2_KEY_PUB" ]; then
  echo "Generating SSH keypair for VM2..."
  VM2_KEY_PUB=$(zsh ./generate-ssh-key.zsh ./vm2_ed25519 ubuntu@vm2-host)
  echo "Generated VM2 keypair. Public key: $VM2_KEY_PUB"
fi

# Create VM1 on external network (same as bastion) without external IP
echo "Creating VM1 on external network (no external IP)..."
YC_SUBNET_NAME=bastion-external-segment \
METADATA_YAML=./metadata.yaml \
SSH_USERNAME=ubuntu \
SSH_PUBKEY_FILE="$VM1_KEY_PUB" \
./create-vm.zsh vm1-host

# Remove external IP from VM1 and configure SSH authorization
yc compute instance remove-one-to-one-nat --name vm1-host --network-interface-index 0 || true
yc compute instance update --name vm1-host --serial-port-settings ssh-authorization=INSTANCE_METADATA

# Create VM2 on external network (same as bastion) without external IP
echo "Creating VM2 on external network (no external IP)..."
YC_SUBNET_NAME=bastion-external-segment \
METADATA_YAML=./metadata.yaml \
SSH_USERNAME=ubuntu \
SSH_PUBKEY_FILE="$VM2_KEY_PUB" \
./create-vm.zsh vm2-host

# Remove external IP from VM2 and configure SSH authorization
yc compute instance remove-one-to-one-nat --name vm2-host --network-interface-index 0 || true
yc compute instance update --name vm2-host --serial-port-settings ssh-authorization=INSTANCE_METADATA

# Apply SSH keys to VMs explicitly via instance metadata and verify
echo "Applying SSH keys to VMs via instance metadata..."
VM1_PUB=$(cat "$VM1_KEY_PUB")
yc compute instance update --name vm1-host --metadata "ssh-keys=ubuntu:$VM1_PUB" >/dev/null
VM2_PUB=$(cat "$VM2_KEY_PUB")
yc compute instance update --name vm2-host --metadata "ssh-keys=ubuntu:$VM2_PUB" >/dev/null

# Verify metadata presence
VM1_KEYS=$(yc compute instance get --name vm1-host --format json | jq -r '.metadata["ssh-keys"] // ""')
VM2_KEYS=$(yc compute instance get --name vm2-host --format json | jq -r '.metadata["ssh-keys"] // ""')
if [ -z "$VM1_KEYS" ] || [ -z "$VM2_KEYS" ]; then
  echo "Warning: ssh-keys metadata missing after update (vm1:${#VM1_KEYS}, vm2:${#VM2_KEYS}). Re-applying..."
  yc compute instance update --name vm1-host --metadata "ssh-keys=ubuntu:$VM1_PUB" >/dev/null || true
  yc compute instance update --name vm2-host --metadata "ssh-keys=ubuntu:$VM2_PUB" >/dev/null || true
fi

# Restart VMs to apply changes
echo "Restarting VMs to apply SSH configuration..."
yc compute instance restart --name vm1-host
yc compute instance restart --name vm2-host

# Quick SSH tip
echo "You can test SSH with: ./ssh-bastion.zsh"
echo "For VM connections, use:"
echo "  ssh -i ./vm1_ed25519 -o IdentitiesOnly=yes -o ProxyJump=bastion@$BASTION_IP ubuntu@\$(yc compute instance get --name vm1-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')"
echo "  ssh -i ./vm2_ed25519 -o IdentitiesOnly=yes -o ProxyJump=bastion@$BASTION_IP ubuntu@\$(yc compute instance get --name vm2-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')"

echo "Done. All VMs created:"
echo "  Bastion: $BASTION_IP"
echo "  VM1: $(yc compute instance get --name vm1-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')"
echo "  VM2: $(yc compute instance get --name vm2-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')"
