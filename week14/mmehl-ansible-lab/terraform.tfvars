# terraform.tfvars - mmehl (Student A). INPUT, not code.
# Written by mmehl-ansible.sh from what it found on the lab host:
#   addresses: the guide's 192.168.122.30/.21 unless another student already
#              holds them (see evidence/00-discovery.txt)
#   ports:     Student A range 3000-3012, skipping ports already in use
#   golden:    the course images, used read-only as backing files
#   boot/disk_bus/nic_model: read from the image (scripts/inspect-golden.sh)

student_name = "mmehl"

# The Windows VMs sit on libvirt's shared default network (virbr0).
windows_network = "default"
windows_subnet  = "192.168.122.0/24"

# Overlay disks for this student's VMs (the golden images are only backing files).
vm_disk_dir = "/var/lib/libvirt/images/mmehl-ansible"

# ip: static via a DHCP host reservation (mac -> ip), because the client's DNS
# must point at the DC. viewer_port: SPICE console on 127.0.0.1 of the host.
# rdp_port: reserved for an RDP forward (not used by this lab).
vms = {
  "mmehl-win2025core" = {
    os          = "win2025core"
    ip          = "192.168.122.30"
    mac         = "52:54:00:a1:00:1e"
    rdp_port    = 4012
    viewer_port = 4010
    golden      = "/opt/images/win2k25.qcow2"
    boot        = "bios"
    disk_bus    = "sata"
    nic_model   = "e1000e"
  }
  "mmehl-win11" = {
    os          = "win11"
    ip          = "192.168.122.31"
    mac         = "52:54:00:a1:00:1f"
    rdp_port    = 4005
    viewer_port = 4011
    golden      = "/opt/images/win11.qcow2"
    boot        = "uefi"
    disk_bus    = "sata"
    nic_model   = "e1000e"
  }
}
