Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The set-up's decisions, apart from the machine: the layout it writes to /etc/agent-host/config.json, and the
# ordered steps that bring the developer's Debian and the agent distro to it. Each step is a bash command, run in
# Debian or, staged as a script, in the agent distro; setup.ps1 gathers what's already there and runs them.

Import-Module (Join-Path $PSScriptRoot 'AgentHost.psm1')

$script:Distro = 'agents'
$script:Port = 2223
# Client uids and gids start well clear of the developer's 1000.
$script:FirstId = 2001
# Files reach the agent distro through here; root-only, and removed at the end of each run.
$script:Staging = '/mnt/wsl/agent-host-install'

function Get-AgentStagingPath { [OutputType([string])] param() $script:Staging }

function ConvertTo-Quoted { param([string]$Value) "'" + $Value.Replace("'", "'\''") + "'" }

# The folders the agent distro gets read-only at the developer's paths: the fnm folder (Node versions match the
# developer's), ~/.claude/hooks (the merged settings' hook scripts) and each plugin folder. setup.ps1 keeps the ones
# that exist, as a share of a missing folder would stop the agent distro's start script.
function Get-AgentSharedCandidates {
  [OutputType([string[]])]
  param([Parameter(Mandatory)][string]$HomePath, [string[]]$PluginDirs = @())
  @(@("$HomePath/.local/share/fnm", "$HomePath/.claude/hooks") + @($PluginDirs) | Select-Object -Unique)
}

function New-AgentHostConfig {
  [OutputType([System.Collections.IDictionary])]
  param(
    [Parameter(Mandatory)][string]$User, [Parameter(Mandatory)][string]$HomePath, [Parameter(Mandatory)][string[]]$Clients,
    # The agent distro's client users already there, by name, with their uid (equal to their gid).
    [hashtable]$ExistingUsers = @{},
    # Every uid and gid already taken in the agent distro.
    [int[]]$UsedIds = @(),
    # The folders to share read-only, from Get-AgentSharedCandidates.
    [string[]]$Shared = @()
  )
  $taken = [System.Collections.Generic.HashSet[int]]::new()
  foreach ($id in @($UsedIds) + @($ExistingUsers.Values)) { $taken.Add([int]$id) | Out-Null }
  $next = $script:FirstId
  $entries = foreach ($client in $Clients) {
    $name = Get-AgentUserName -Client $client
    $id = if ($ExistingUsers.ContainsKey($name)) { [int]$ExistingUsers[$name] } else {
      # The id map gives the client user's uid for both owner and group, so uid and gid are one free number.
      while ($taken.Contains($next)) { $next++ }
      $taken.Add($next) | Out-Null
      $next
    }
    [ordered]@{ name = $client; user = $name; uid = $id; gid = $id }
  }
  [ordered]@{
    user = $User; home = $HomePath; distro = $script:Distro; port = $script:Port; fnmDir = "$HomePath/.local/share/fnm"
    shared = @($Shared)
    clients = @($entries)
  }
}

# Creates the developer's folders that are missing, leaving the mode and owner of any already there.
function New-FolderCommand {
  param([string]$Owner, [string]$Mode, [string[]]$Paths)
  "for d in $(($Paths | ForEach-Object { ConvertTo-Quoted $_ }) -join ' '); do [ -d `"`$d`" ] || install -d -m $Mode -o $Owner -g $Owner `"`$d`"; done"
}

function New-Step {
  param([string]$Name, [ValidateSet('debian', 'distro')][string]$Where, [string]$Command)
  [pscustomobject]@{ Name = $Name; Where = $Where; Command = $Command }
}

function Get-AgentSetupSteps {
  [OutputType([object[]])]
  param(
    [Parameter(Mandatory)][System.Collections.IDictionary]$Config,
    # Distro: the agent distro exists. Base: a run has finished its machine-wide steps. ReadyUsers: client users
    # whose set-up finished.
    [Parameter(Mandatory)][hashtable]$Existing,
    [string]$Wsl = '/mnt/c/WINDOWS/system32/wsl.exe'
  )
  $stage = $script:Staging
  $user = $Config.user
  $homePath = $Config.home
  $distro = $Config.distro
  $wslQuoted = ConvertTo-Quoted $Wsl

  if (-not $Existing.Distro) {
    # --no-launch skips the first-run prompt for a default user, so the distro has no uid 1000 account.
    New-Step 'create the agents distro' debian "$wslQuoted --install Debian --name $distro --no-launch"
  }
  if (-not $Existing.Base) {
    # uid 1000 owns the developer's files and the shares under /mnt/wsl, so no account there may have it.
    New-Step 'write wsl.conf' distro "set -e`nif getent passwd 1000 >/dev/null; then echo 'the agents distro has a uid 1000 account; it must have none' >&2; exit 1; fi`ninstall -m 644 $stage/wsl.conf /etc/wsl.conf"
    New-Step 'restart the agents distro' debian "$wslQuoted --terminate $distro"
    New-Step 'install packages' distro @'
set -e
export DEBIAN_FRONTEND=noninteractive
. /etc/os-release
# Only agent-host.service's sshd takes the port; masked first, so installing openssh-server doesn't start another.
systemctl mask ssh.service ssh.socket
apt-get update
apt-get install -y ca-certificates curl gnupg git libatomic1 jq uidmap dbus-user-session slirp4netns fuse-overlayfs iptables libicu76 azure-cli openssh-server
# PowerShell comes from Microsoft's repo, as Debian doesn't package it.
if ! ls /etc/apt/sources.list.d/microsoft-prod.* >/dev/null 2>&1; then
  curl -fsSL -o /tmp/packages-microsoft-prod.deb "https://packages.microsoft.com/config/debian/$VERSION_ID/packages-microsoft-prod.deb"
  dpkg -i /tmp/packages-microsoft-prod.deb
  rm -f /tmp/packages-microsoft-prod.deb
fi
# Docker's rootless extras come from Docker's own repo.
install -d -m 755 /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
chmod 644 /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list
apt-get update
apt-get install -y powershell docker-ce docker-ce-cli containerd.io docker-ce-rootless-extras docker-buildx-plugin docker-compose-plugin
# Each client user runs its own rootless daemon; the rootful one stays off.
systemctl disable --now docker.service docker.socket containerd.service
'@
    New-Step 'configure sshd' distro "set -e`ninstall -m 644 $stage/sshd_config /etc/ssh/sshd_config.d/agent-host.conf`ninstall -d -m 755 /etc/ssh/agents`nsshd -t"
    New-Step 'write managed settings' distro "install -D -m 644 $stage/managed-settings.json /etc/claude-code/managed-settings.json"
  }

  foreach ($client in @($Config.clients)) {
    if (@($Existing.ReadyUsers) -contains $client.user) { continue }
    $name = $client.user
    $id = $client.uid
    $clientHome = "/home/$name"
    # Each command checks before it changes, so a run that stopped part-way can be run again.
    New-Step "set up $name" distro @"
set -e
getent group $name >/dev/null || groupadd -g $id $name
id $name >/dev/null 2>&1 || useradd -m -u $id -g $id -s /bin/bash $name
chmod 700 $clientHome
loginctl enable-linger $name
systemctl start user@$id.service
# The systemd cgroup driver fails under hidepid; with cgroupfs, containers' CPU and memory limits have no effect.
install -d -o $id -g $id -m 755 $clientHome/.config $clientHome/.config/docker
echo '{ "exec-opts": ["native.cgroupdriver=cgroupfs"] }' > $clientHome/.config/docker/daemon.json
chown ${id}:$id $clientHome/.config/docker/daemon.json
runuser -u $name -- env HOME=$clientHome XDG_RUNTIME_DIR=/run/user/$id DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$id/bus dockerd-rootless-setuptool.sh install
runuser -l $name -c 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
"@
    $key = "$homePath/.ssh/agents/$($client.name)"
    New-Step "create the key for $name" debian @"
set -e
chmod 700 $(ConvertTo-Quoted "$homePath/projects/$($client.name)")
$(New-FolderCommand $user 700 "$homePath/.ssh", "$homePath/.ssh/agents")
[ -f $(ConvertTo-Quoted $key) ] || runuser -u $user -- ssh-keygen -q -t ed25519 -N '' -C $name -f $(ConvertTo-Quoted $key)
install -d -m 700 $stage/keys
install -m 644 $(ConvertTo-Quoted "$key.pub") $stage/keys/$name.pub
"@
    New-Step "authorise the key for $name" distro "install -m 644 -o root -g root $stage/keys/$name.pub /etc/ssh/agents/$name"
  }

  New-Step 'install the scripts and config in Debian' debian @"
set -e
install -d -m 755 /etc/agent-host /usr/local/lib/agent-host /usr/local/lib/agent-host/lib
install -m 644 $stage/config.json /etc/agent-host/config.json
install -m 755 $stage/debian/agent-host-start.ps1 /usr/local/lib/agent-host/
install -m 644 $stage/debian/lib/*.psm1 /usr/local/lib/agent-host/lib/
"@
  New-Step 'install the scripts in the agents distro' distro @"
set -e
install -d -m 755 /usr/local/lib/agent-host /usr/local/lib/agent-host/lib
install -m 755 $stage/distro/*.ps1 /usr/local/lib/agent-host/
install -m 644 $stage/distro/lib/*.psm1 /usr/local/lib/agent-host/lib/
install -m 755 $stage/distro/bin/* /usr/local/bin/
"@
  # These run each time too, so a changed unit, op.exe path or host key reaches the machine.
  New-Step 'install agent-host.service' debian "set -e`ninstall -m 644 $stage/agent-host.service /etc/systemd/system/agent-host.service`nsystemctl daemon-reload`nsystemctl enable agent-host.service"
  $dropIn = "$homePath/.config/systemd/user/agent-broker.service.d"
  New-Step 'enable the broker' debian @"
set -e
$(New-FolderCommand $user 755 "$homePath/.config/systemd", "$homePath/.config/systemd/user", $dropIn)
install -m 644 -o $user -g $user $stage/op.conf $(ConvertTo-Quoted "$dropIn/op.conf")
systemctl --user -M $user@ daemon-reload
systemctl --user -M $user@ enable --now agent-broker.service
"@
  New-Step 'copy out the agents distro''s host key' distro "install -m 644 /etc/ssh/ssh_host_ed25519_key.pub $stage/host_key.pub"
  $knownHosts = "$homePath/.ssh/agents/known_hosts"
  $hostLine = '"[127.0.0.1]:' + $Config.port + ' $(cut -d'' '' -f1,2 ' + "$stage/host_key.pub" + ')"'
  New-Step 'trust the agents distro''s host key' debian @"
set -e
$(New-FolderCommand $user 700 "$homePath/.ssh", "$homePath/.ssh/agents")
echo $hostLine > $(ConvertTo-Quoted $knownHosts)
chown ${user}:$user $(ConvertTo-Quoted $knownHosts)
chmod 644 $(ConvertTo-Quoted $knownHosts)
"@
  # Written last in the agent distro, as it marks the machine-wide steps done.
  New-Step 'write the config in the agents distro' distro "install -D -m 644 $stage/config.json /etc/agent-host/config.json"
  New-Step 'restart agent-host.service' debian 'systemctl restart agent-host.service'
}

Export-ModuleMember -Function Get-AgentStagingPath, Get-AgentSharedCandidates, New-AgentHostConfig, Get-AgentSetupSteps
