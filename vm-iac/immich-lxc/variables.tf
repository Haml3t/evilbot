variable "proxmox_api_token" {
  description = "Proxmox API token in format 'user@realm!tokenid=secret' — use hermes-lxc@pve!lxc, scoped to pool 'hermesbots'"
  type        = string
  sensitive   = true
}

variable "vm_id" {
  description = "VMID for the new container (840 = immich; 830 is reserved for msgbridge)"
  type        = number
  default     = 840
}

variable "hostname" {
  description = "Container hostname"
  type        = string
  default     = "immich"
}

variable "cpu_cores" {
  description = "CPU cores - immich-server + CPU machine learning (CLIP smart search, faces); the first import is CPU-bound"
  type        = number
  default     = 4
}

variable "memory_mb" {
  description = "RAM in MB - Immich recommends 6 GB+ (server + ML + Postgres/VectorChord + valkey)"
  type        = number
  default     = 6144
}

variable "disk_storage" {
  description = "Proxmox storage ID for root disk"
  type        = string
  default     = "local-lvm"
}

variable "disk_size_gb" {
  description = "Root disk GB - OS, Docker images (~6 GB), Postgres, ML model cache, thumbnails/encoded video, and phone-app uploads during the evaluation. Grow it (or move uploads to tank) before importing the full Google Takeout"
  type        = number
  default     = 96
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
