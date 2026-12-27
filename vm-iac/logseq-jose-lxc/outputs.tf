output "container_id" {
  description = "VMID of the created container"
  value       = proxmox_virtual_environment_container.logseq_jose.vm_id
}

output "hostname" {
  description = "Hostname of the created container"
  value       = proxmox_virtual_environment_container.logseq_jose.initialization[0].hostname
}
