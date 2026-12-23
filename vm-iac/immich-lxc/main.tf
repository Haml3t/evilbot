terraform {
  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.73"
    }
  }
}

provider "proxmox" {
  endpoint  = "https://192.168.0.145:8006/"
  api_token = var.proxmox_api_token
  insecure  = true # self-signed cert on evilbot
}

resource "proxmox_virtual_environment_container" "immich" {
  node_name   = "evilbot"
  vm_id       = var.vm_id
  description = "Immich photo library (evaluation alongside Google Photos): Docker compose, CPU ML, library on local-lvm + read-only NAS bind mounts"
  pool_id     = "hermesbots" # set at creation ONLY. pool_id is ForceNew in bpg/proxmox;
  # adding it to an existing module later plans a destroy.
  # No `tags`: at create time PVE checks tag perms on /vms/<vmid> with pool=undef
  # (GuestHelpers::assert_tag_permissions), which a pool-scoped token cannot pass.

  unprivileged  = true
  start_on_boot = true

  features {
    nesting = true # systemd in unprivileged Debian 12 CTs; PVE default for new CTs
    # No other feature flags: anything but nesting is root@pam-only
    # (LXC::check_ct_modify_config_perm).
  }

  cpu {
    cores = var.cpu_cores
  }

  memory {
    dedicated = var.memory_mb
    swap      = 512
  }

  disk {
    datastore_id = var.disk_storage
    size         = var.disk_size_gb
  }

  network_interface {
    name   = "eth0"
    bridge = "vmbr0"
  }

  operating_system {
    template_file_id = var.template_file_id
    type             = "debian"
  }

  # Read-only NAS bind mounts (mp0..) are added by root@pam with `pct set` (the API token
  # can't set host paths), so Terraform must not try to remove them. See RUNBOOK.
  lifecycle {
    ignore_changes = [mount_point]
  }

  initialization {
    hostname = var.hostname

    ip_config {
      ipv4 {
        address = "dhcp" # same as logseq (810); reserve it on the router, see RUNBOOK
      }
    }

    user_account {
      keys = [var.ssh_public_key]
    }
  }
}
