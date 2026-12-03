# Evidence from the run

| File | Stage |
|---|---|
| 00-discovery.txt | golden images found, image settings, addresses and ports picked |
| 01-terraform-apply.txt | terraform apply, generated inventory.ini, gitignore check, group_vars/host_vars |
| 02-first-contact.txt | 5985 probes, win_ping both hosts, win_shell hostname, WinRM bootstrap log, listener, WinRM-Any rule, LocalAccountTokenFilterPolicy |
| 03-build-domain.txt | build-domain.yml (forest task changed; run once) |
| 04-join-domain-run1.txt | join-domain.yml first run (join changed) |
| 05-join-domain-run2.txt | join-domain.yml second run (join ok, idempotent) |
| 06-end-to-end.txt | win_ping after the join, smoke.sh, virsh list --all, addresses, AD checks |
| console-*.png | VM consoles (virsh screenshot) at first boot and at the end |
