variable "proxmox_api_token" {
  description = "Proxmox API token in format 'user@realm!tokenid=secret' — use hermes-lxc@pve!lxc, scoped to pool 'hermesbots'"
  type        = string
  sensitive   = true
}

variable "vm_id" {
  description = "VMID for the new container (820 = aw-hub, next to 800 hindsight and 810 logseq)"
  type        = number
  default     = 820
}

variable "hostname" {
  description = "Container hostname"
  type        = string
  default     = "aw-hub"
}

variable "cpu_cores" {
  description = "Number of CPU cores — Syncthing + aw-server-rust + a 15-min aw-sync pass; 1 is enough, 2 helps the first full import"
  type        = number
  default     = 2
}

variable "memory_mb" {
  description = "RAM in MB — aw-server-rust and Syncthing are each well under 200 MB at this scale"
  type        = number
  default     = 1024
}

variable "disk_storage" {
  description = "Proxmox storage ID for root disk"
  type        = string
  default     = "local-lvm"
}

variable "disk_size_gb" {
  description = "Root disk size in GB — OS + binaries + the replicated sync folder (each device's sync.db) + the merged aw-server sqlite.db"
  type        = number
  default     = 16
}

variable "template_file_id" {
  description = "CT template to clone from"
  type        = string
  default     = "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
}

variable "ssh_public_key" {
  description = "SSH public key to inject into root's authorized_keys — for INITIAL provisioning only; a dedicated unprivileged 'hermes' user + hermes-grant replaces root access afterward, matching every other guest in the fleet"
  type        = string
}
