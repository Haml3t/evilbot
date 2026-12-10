variable "proxmox_api_token" {
  description = "Proxmox API token in format 'user@realm!tokenid=secret' — use hermes-lxc@pve!lxc, scoped to pool 'hermesbots'"
  type        = string
  sensitive   = true
}

variable "vm_id" {
  description = "VMID for the new container (830 = msgbridge, after 810 logseq / 811 logseq-jose / 820 aw-hub)"
  type        = number
  default     = 830
}

variable "hostname" {
  description = "Container hostname"
  type        = string
  default     = "msgbridge"
}

variable "cpu_cores" {
  description = "CPU cores — six Go/Rust daemons idle near 0; 2 helps the first history backfill"
  type        = number
  default     = 2
}

variable "memory_mb" {
  description = "RAM in MB — tuwunel ~150-300 MB + five bridges ~60-200 MB each + msgsync; 3 GB leaves room for backfill spikes"
  type        = number
  default     = 3072
}

variable "disk_storage" {
  description = "Proxmox storage ID for root disk"
  type        = string
  default     = "local-lvm"
}

variable "disk_size_gb" {
  description = "Root disk in GB — OS + binaries (~0.4 GB) + tuwunel RocksDB + media store + archive.sqlite. Media is the variable part; see RUNBOOK 'Media'"
  type        = number
  default     = 32
}

variable "template_file_id" {
  description = "CT template. Debian 13: the tuwunel .deb needs glibc >= 2.39 since 1.9.4 (debian/README.md upstream)"
  type        = string
  default     = "local:vztmpl/debian-13-standard_13.1-2_amd64.tar.zst"
}

variable "ssh_public_key" {
  description = "SSH public key to inject into root's authorized_keys — for INITIAL provisioning only; a dedicated unprivileged 'hermes' user + hermes-grant replaces root access afterward, matching every other guest in the fleet"
  type        = string
}
