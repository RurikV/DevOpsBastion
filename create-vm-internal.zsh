#!/usr/bin/env zsh
# Create a VM instance on internal subnet without external IP (idempotent)
# Usage:
#   ./create-vm-internal.zsh <vm_name>
# Env overrides:
#   YC_SUBNET_NAME (default: bastion-internal-segment)
#   YC_SA_NAME (default: otus)
#   METADATA_YAML (default: ./metadata.yaml)
#   SSH_USERNAME (optional; if set with a pubkey, authorizes this user; default: ubuntu)
#   SSH_PUBKEY_FILE or SSH_PUBKEY (optional; path or content of public key)

set -euo pipefail
SCRIPT_DIR=$(cd -- "${0:A:h}" && pwd)
source "$SCRIPT_DIR/yc-common.zsh"
require_cmd yc jq

if [ ${#} -lt 1 ]; then
  echo "Usage: $0 <vm_name>" >&2
  exit 2
fi

vm_name="$1"
YC_SUBNET_NAME=${YC_SUBNET_NAME:-bastion-internal-segment}
YC_SA_NAME=${YC_SA_NAME:-otus}
METADATA_YAML=${METADATA_YAML:-./metadata.yaml}
SSH_USERNAME=${SSH_USERNAME:-ubuntu}

if [ ! -f "$METADATA_YAML" ]; then
  log "Metadata file '$METADATA_YAML' not found" >&2
  exit 1
fi

# Prepare optional ssh key and, if present, build a dedicated cloud-init user-data file
TEMP_USER_DATA=""
SSH_META_ARGS=()
if [ -n "${SSH_PUBKEY_FILE:-}" ] || [ -n "${SSH_PUBKEY:-}" ]; then
  if [ -n "${SSH_PUBKEY_FILE:-}" ]; then
    if [ ! -f "$SSH_PUBKEY_FILE" ]; then
      log "SSH_PUBKEY_FILE '$SSH_PUBKEY_FILE' not found" >&2
      exit 1
    fi
    PUBKEY_CONTENT=$(cat "$SSH_PUBKEY_FILE")
  else
    PUBKEY_CONTENT="$SSH_PUBKEY"
  fi
  TEMP_USER_DATA="$SCRIPT_DIR/.tmp-user-data-${vm_name}.yaml"
  cat > "$TEMP_USER_DATA" <<EOF
#cloud-config
users:
  - name: ${SSH_USERNAME}
    groups: sudo
    shell: /bin/bash
    sudo: ['ALL=(ALL) NOPASSWD:ALL']
    ssh_authorized_keys:
      - ${PUBKEY_CONTENT}
EOF
  SSH_META_ARGS=( --metadata "ssh-keys=${SSH_USERNAME}:${PUBKEY_CONTENT}" )
  log "Will seed cloud-init authorized_keys and instance metadata for user '${SSH_USERNAME}'."
fi

log "Ensuring instance '$vm_name' is absent (to recreate fresh)..."
delete_instance_by_name "$vm_name" || true
wait_instance_absent "$vm_name" 60 5 || true

log "Creating VM '$vm_name' in zone $YC_ZONE, subnet '$YC_SUBNET_NAME' (internal only)..."
yc compute instance create \
  --preemptible \
  --name "$vm_name" \
  --hostname "$vm_name" \
  --zone "$YC_ZONE" \
  --memory=2 \
  --cores=2 \
  --create-boot-disk image-folder-id=standard-images,image-family=ubuntu-2004-lts,type=network-hdd,size=10 \
  --network-interface subnet-name="$YC_SUBNET_NAME" \
  --service-account-name "$YC_SA_NAME" \
  --serial-port-settings ssh-authorization=INSTANCE_METADATA \
  --metadata-from-file user-data="${TEMP_USER_DATA:-$METADATA_YAML}" \
  ${SSH_META_ARGS:+${SSH_META_ARGS[@]}}

log "VM '$vm_name' created on internal network (no external IP)."