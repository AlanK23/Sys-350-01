# winrm-bootstrap.ps1 - the guide's one-time console bootstrap, run unattended.
#
# scripts/winrm-bootstrap.sh copies this file to C:\mmehl-winrm-bootstrap.ps1
# in the VM's overlay disk (never the golden image) and registers a one-shot
# LocalSystem service that runs it at boot. It does exactly what the guide's
# console step does, plus the guide's all-profiles firewall fix:
#
#   Enable-PSRemoting -Force -SkipNetworkProfileCheck
#     starts WinRM, creates the HTTP listener on 5985 and the firewall
#     exception, and writes LocalAccountTokenFilterPolicy=1 so a remote
#     local-admin logon gets a full (not UAC-filtered) token.
#     -SkipNetworkProfileCheck is required because the lab NIC is usually
#     classified Public, where Enable-PSRemoting otherwise refuses to run.
#   New-NetFirewallRule WinRM-Any ... -Profile Any
#     firewall rules are profile-scoped; after the DC promotion the profile
#     flips to Domain, so the 5985 rule must cover every profile.
#
# Every step is logged to C:\mmehl-winrm-bootstrap.log (shown in the evidence).
# The service disables itself after a successful run; a failed run retries on
# the next boot.
$log = 'C:\mmehl-winrm-bootstrap.log'
function Log([string]$m) { "$(Get-Date -Format s)  $m" | Out-File -FilePath $log -Append -Encoding utf8 }

Log "bootstrap start on $env:COMPUTERNAME"
$ok = $false
for ($i = 1; $i -le 40 -and -not $ok; $i++) {
  try {
    Enable-PSRemoting -Force -SkipNetworkProfileCheck -ErrorAction Stop | Out-Null
    Log "Enable-PSRemoting -Force -SkipNetworkProfileCheck : OK (attempt $i)"

    if (-not (Get-NetFirewallRule -DisplayName 'WinRM-Any' -ErrorAction SilentlyContinue)) {
      New-NetFirewallRule -DisplayName WinRM-Any -Direction Inbound -Protocol TCP -Action Allow -LocalPort 5985 -Profile Any -ErrorAction Stop | Out-Null
    }
    Log "New-NetFirewallRule -DisplayName WinRM-Any -LocalPort 5985 -Profile Any : present"

    $key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    New-ItemProperty -Path $key -Name LocalAccountTokenFilterPolicy -Value 1 -PropertyType DWord -Force | Out-Null
    Log "LocalAccountTokenFilterPolicy = $((Get-ItemProperty $key).LocalAccountTokenFilterPolicy)"

    Set-Service -Name WinRM -StartupType Automatic
    $listener = (Get-ChildItem WSMan:\localhost\Listener | ForEach-Object { $_.Keys -join ',' }) -join ' | '
    Log "WinRM service: $((Get-Service WinRM).Status); listener: $listener"
    $ok = $true
  } catch {
    Log "attempt $i failed: $($_.Exception.Message)"
    Start-Sleep -Seconds 15
  }
}

# Two students run identically named guests (dc, client) on the same libvirt
# segment. AD uses DNS, so NetBIOS name broadcasts only cause duplicate-name
# conflicts between the two labs: turn NetBIOS over TCP/IP off on every NIC.
try {
  Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=true' | ForEach-Object {
    Invoke-CimMethod -InputObject $_ -MethodName SetTcpipNetbios -Arguments @{ TcpipNetbiosOptions = [uint32]2 } | Out-Null
  }
  Log "NetBIOS over TCP/IP disabled"
} catch { Log "NetBIOS change skipped: $($_.Exception.Message)" }

# A sleeping or hibernating guest drops WinRM; this is a server-room VM.
powercfg /change standby-timeout-ac 0 2>&1 | Out-Null
powercfg /hibernate off 2>&1 | Out-Null
Log "sleep and hibernation off"

if ($ok) {
  sc.exe config AlankWinRMBootstrap start= disabled | Out-Null
  Log "bootstrap complete; one-shot service disabled"
} else {
  Log "bootstrap FAILED; it runs again on the next boot"
}
