DevOps Bastion + Internal VMs (Yandex Cloud)

Short guide to provision a bastion and two internal VMs (vm1, vm2) in Yandex Cloud and connect to them via SSH.

Prerequisites
- macOS/Linux with zsh
- yc (Yandex Cloud CLI) and jq installed
- Authenticated to YC: yc init
- Have a folder and default zone configured (scripts use YC_* env from yc-common.zsh)

Quick start
1) Provision infrastructure
   ./main.zsh
   What it does:
   - Creates two VPCs/subnets (external and internal)
   - Creates a Service Account and access key
   - Reserves a static public IP for bastion
   - Creates bastion-host (with public IP)
   - Creates vm1-host and vm2-host on the same subnet, removes their public IPs, and injects SSH keys
   - Prints useful SSH commands at the end

2) Connect via SSH
- Bastion:
  ./ssh-bastion.zsh
  or
  ssh -i ./bastion_ed25519 bastion@$(yc compute instance get --name bastion-host --format json | jq -r '.network_interfaces[0].primary_v4_address.one_to_one_nat.address')

- VM1 and VM2 (ProxyJump via bastion):
  BASTION_IP=$(yc compute instance get --name bastion-host --format json | jq -r '.network_interfaces[0].primary_v4_address.one_to_one_nat.address')
  ssh -i ./vm1_ed25519 -o IdentitiesOnly=yes -o ProxyJump=bastion@$BASTION_IP ubuntu@$(yc compute instance get --name vm1-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')
  ssh -i ./vm2_ed25519 -o IdentitiesOnly=yes -o ProxyJump=bastion@$BASTION_IP ubuntu@$(yc compute instance get --name vm2-host --format json | jq -r '.network_interfaces[0].primary_v4_address.address')

Tip: For quick tests, you can add -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null to suppress host key prompts.

SSH keys
- If ./bastion_ed25519(.pub), ./vm1_ed25519(.pub), or ./vm2_ed25519(.pub) are missing, main.zsh generates them automatically.
- VM creation scripts seed the provided public key via cloud-init user-data and instance metadata, and enforce ssh-authorization=INSTANCE_METADATA.

Teardown
- Destroy everything (instances, static IP, subnets, networks, SA):
  ./destroy-all.zsh

- Optional local cleanup flags:
  CLEAN_LOCAL_KEYS=true ./destroy-all.zsh   # removes local SSH keypairs
  CLEAN_SA_KEY=true ./destroy-all.zsh       # removes sa-key.json (default true)

Troubleshooting
- Permission denied (publickey): ensure the correct user/key and IdentitiesOnly=yes are used. Re-append key if needed:
  SSH_USERNAME=ubuntu SSH_PUBKEY_FILE=./vm1_ed25519.pub zsh ./add-ssh-key.zsh vm1-host
  SSH_USERNAME=ubuntu SSH_PUBKEY_FILE=./vm2_ed25519.pub zsh ./add-ssh-key.zsh vm2-host
- If you recreated VMs, remove stale known_hosts entries or use StrictHostKeyChecking=no for a quick check.

Environment overrides (common)
- Networks/subnets (examples used by scripts):
  YC_NETWORK_NAME, YC_SUBNET_NAME, YC_SUBNET_RANGE, YC_ZONE
- Service account name:
  YC_SA_NAME (default: otus)
- VM SSH settings:
  SSH_USERNAME (default: ubuntu), SSH_PUBKEY_FILE or SSH_PUBKEY
- See each script header for more override options.

Notes
- Default images: Ubuntu LTS families (bastion uses nat-instance-ubuntu-2204)
- Default users: bastion (bastion VM), ubuntu (vm1, vm2)
- The project avoids multi-NIC bastion for simplicity.

Using .env for YC IDs
- You can provide YC_CLOUD_ID and YC_FOLDER_ID (and optionally YC_ZONE) via a .env file in the project root.
- Copy .env.example to .env and fill your values:
  YC_CLOUD_ID=<your-cloud-id>
  YC_FOLDER_ID=<your-folder-id>
  YC_ZONE=ru-central1-b
- All scripts source yc-common.zsh, which auto-loads .env before using defaults. You may also point to a custom file via ENV_FILE, e.g.:
  ENV_FILE=~/secrets/my-yc.env ./main.zsh


Security FAQ: Is it safe to commit metadata.yaml with ssh-authorized-keys?
- Public vs Private: Public SSH keys are not secrets; publishing a public key is generally safe. Never commit private keys.
- Recommended practice: Keep metadata.yaml generic without ssh-authorized-keys. Inject public keys at create time via:
  - SSH_PUBKEY_FILE or SSH_PUBKEY environment variables used by scripts, and/or
  - Instance metadata (ssh-keys) passed by the scripts.
- Why avoid committing keys anyway:
  - Avoids accidental inclusion of private keys or sensitive comments.
  - Prevents stale keys remaining in history after rotation.
  - Keeps repo reusable for different users/environments.
- What this repo does:
  - metadata.yaml contains only user definitions and no embedded keys.
  - create-vm*.zsh will seed keys via cloud-init and instance metadata when SSH_PUBKEY_FILE/SSH_PUBKEY is provided.
- If you must embed a key for a demo, ensure it is a disposable public key, never a private key, and document rotation.
