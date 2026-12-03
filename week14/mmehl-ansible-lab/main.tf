# main.tf - SYS-350 Module 11 enrichment: Ansible and Windows (mmehl)
#
# Terraform builds the two Windows KVM guests on libvirt's shared default
# network and, at the end of every apply, writes ansible/inventory.ini
# (Phase 6) so Ansible never needs a hand-typed address.
#
# Phases in this file:
#   1  providers and inputs
#   2  locals: per-OS defaults folded into local.windows, dc/client keys
#   4  Windows VMs: overlay disk on the golden image, DHCP host reservation,
#      SPICE viewer on viewer_port (scripts/vm.sh does the libvirt work)
#   6  the Terraform -> Ansible handoff: ansible/inventory.ini
# (Phases 3 and 5 are the companion Linux lab's networks, targets and router;
#  this lab runs with linux_hosts = {} and router = null.)

# ---------------------------------------------------------------- Phase 1
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

variable "student_name" {
  description = "Prefix for every VM, disk and DHCP reservation; also the AD domain (<student_name>.local)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,14}$", var.student_name))
    error_message = "student_name must be 2-15 lowercase letters/digits (it becomes the NetBIOS domain name)."
  }
}

variable "windows_network" {
  description = "libvirt network the Windows guests share."
  type        = string
  default     = "default"
}

variable "windows_subnet" {
  description = "Subnet of windows_network (feeds ad_subnet in the inventory)."
  type        = string
  default     = "192.168.122.0/24"
}

variable "network_subnets" {
  description = "Companion Linux lab segment subnets (unused here)."
  type        = map(string)
  default     = {}
}

variable "vm_disk_dir" {
  description = "Directory for this student's overlay disks (never the golden images)."
  type        = string
}

variable "vms" {
  description = "Windows guests. The key suffix after the last dash is the OS profile."
  type = map(object({
    os          = string
    ip          = string
    mac         = string
    rdp_port    = number
    viewer_port = number
    golden      = string
    boot        = string # uefi | bios (read from the golden image's partition table)
    disk_bus    = string # virtio | sata (read from the golden image's boot drivers)
    nic_model   = string # virtio | e1000e
    memory_mb   = optional(number)
    vcpu        = optional(number)
  }))
  validation {
    condition     = alltrue([for k, v in var.vms : contains(["win2025core", "win11"], v.os)])
    error_message = "os must be win2025core or win11."
  }
  validation {
    condition     = alltrue([for k, v in var.vms : endswith(k, "-${v.os}")])
    error_message = "Each vms key must end in -<os> (the profile name)."
  }
}

variable "linux_hosts" {
  description = "Companion Linux lab targets (none in this lab)."
  type        = map(object({ login_port = number }))
  default     = {}
}

variable "router" {
  description = "Companion Linux lab router (none in this lab)."
  type        = object({ login_port = number })
  default     = null
}

# ---------------------------------------------------------------- Phase 2
locals {
  os_defaults = {
    win2025core = { memory_mb = 2048, vcpu = 2 } # Server Core, 2G
    win11       = { memory_mb = 4096, vcpu = 2 }
  }

  # vms input folded into per-OS defaults.
  windows = {
    for k, v in var.vms : k => merge(v, {
      memory_mb = coalesce(v.memory_mb, local.os_defaults[v.os].memory_mb)
      vcpu      = coalesce(v.vcpu, local.os_defaults[v.os].vcpu)
    })
  }

  dc_key     = try([for k, v in local.windows : k if v.os == "win2025core"][0], "")
  client_key = try([for k, v in local.windows : k if v.os == "win11"][0], "")
  dc_ip      = local.dc_key != "" ? local.windows[local.dc_key].ip : ""
  ad_subnet  = var.windows_subnet

  # Companion Linux lab helpers; empty in this lab.
  seg_subnets = var.network_subnets
  router_ips  = {}
}

# ---------------------------------------------------------------- Phase 4
# One native KVM guest per vms entry. Creation and destruction are delegated to
# scripts/vm.sh so the libvirt steps are readable shell, not provider config:
#   create : qcow2 overlay backed by the golden image (golden stays read-only),
#            offline WinRM bootstrap, DHCP host reservation (MAC -> ip),
#            virt-install --import with SPICE on 127.0.0.1:viewer_port
#   destroy: power off, undefine, drop the reservation, delete the overlay
# Everything the destroy step needs is stored in input, because destroy-time
# provisioners may only read self.
resource "terraform_data" "windows_vm" {
  for_each = local.windows

  # A changed address, MAC, image or hardware profile rebuilds the guest.
  triggers_replace = [
    each.value.ip, each.value.mac, each.value.golden, each.value.boot,
    each.value.disk_bus, each.value.nic_model, each.value.os,
  ]

  input = {
    name        = each.key
    os          = each.value.os
    ip          = each.value.ip
    mac         = each.value.mac
    viewer_port = tostring(each.value.viewer_port)
    golden      = each.value.golden
    boot        = each.value.boot
    disk_bus    = each.value.disk_bus
    nic_model   = each.value.nic_model
    memory_mb   = tostring(each.value.memory_mb)
    vcpu        = tostring(each.value.vcpu)
    network     = var.windows_network
    disk_dir    = var.vm_disk_dir
    script      = abspath("${path.module}/scripts/vm.sh")
  }

  provisioner "local-exec" {
    command = "bash '${self.input.script}' create"
    environment = {
      VM_NAME     = self.input.name
      VM_OS       = self.input.os
      VM_IP       = self.input.ip
      VM_MAC      = self.input.mac
      VIEWER_PORT = self.input.viewer_port
      GOLDEN      = self.input.golden
      BOOT        = self.input.boot
      DISK_BUS    = self.input.disk_bus
      NIC_MODEL   = self.input.nic_model
      MEMORY_MB   = self.input.memory_mb
      VCPU        = self.input.vcpu
      NETWORK     = self.input.network
      DISK_DIR    = self.input.disk_dir
    }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "bash '${self.input.script}' destroy"
    environment = {
      VM_NAME  = self.input.name
      VM_IP    = self.input.ip
      VM_MAC   = self.input.mac
      NETWORK  = self.input.network
      DISK_DIR = self.input.disk_dir
    }
  }
}

# ---------------------------------------------------------------- Phase 6
# main.tf - Phase 6. The Terraform -> Ansible handoff.
locals {
  inventory_content = join("\n", concat(
    [
      "# Generated by terraform apply. Do not edit; change main.tf and re-run.",
      "[dc]",
      local.dc_key != "" ? "dc ansible_host=${local.windows[local.dc_key].ip}" : "",
      "",
      "[windows_clients]",
      local.client_key != "" ? "client ansible_host=${local.windows[local.client_key].ip}" : "",
      "",
      "[linux_targets]",
    ],
    [for k, v in var.linux_hosts : "${k} ansible_host=127.0.0.1 ansible_port=${v.login_port}"],
    [
      "",
      "[router]",
      var.router != null ? "gw ansible_host=127.0.0.1 ansible_port=${var.router.login_port}" : "",
      "",
      "[windows:children]", "dc", "windows_clients", "",
      "[linux:children]", "linux_targets", "router", "",
      "[all:vars]",
      "ad_domain=${var.student_name}.local",
      "student_name=${var.student_name}",
      "dc_ip=${local.dc_ip}",
      "ad_subnet=${local.ad_subnet}",
    ],
    [for s, sn in local.seg_subnets : "${s}_subnet=${sn}"],
    [for s, ip in local.router_ips : "router_${s}_ip=${ip}"],
  ))
}

# main.tf - same Phase 6 block, immediately after the locals above:
# the resource that writes the file.
resource "local_file" "inventory" {
  filename = "${path.module}/ansible/inventory.ini"
  content  = "${local.inventory_content}\n"

  # Write the inventory only after the VMs it describes exist.
  depends_on = [terraform_data.windows_vm]
}

output "inventory_path" {
  value = local_file.inventory.filename
}

output "windows_guests" {
  value = { for k, v in local.windows : k => { ip = v.ip, viewer = "127.0.0.1:${v.viewer_port}" } }
}
