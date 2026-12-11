# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
  Check, and with -Install put in place, what a Windows PC needs before
  examples/k3s/setup.sh can run.

.DESCRIPTION
  Run it from PowerShell (Windows PowerShell 5.1 or PowerShell 7):

      .\prereqs.ps1              # check only: changes nothing
      .\prereqs.ps1 -Install     # install what is missing, with winget

  If PowerShell refuses to run scripts:

      powershell -ExecutionPolicy Bypass -File .\prereqs.ps1

  Without -Install it only looks, and prints the command for each thing that
  is missing. With -Install it installs the missing tools with winget, clones
  the identity bootstrap next to this repo, makes podman's machine when there is none (rootful) and starts it when it is
  stopped. It never changes a machine that already exists, never edits
  .wslconfig and never signs you in: it says what to run.

  Run it again at any time. What is already there is left alone. After the
  restart that WSL 2 asks for the first time, run it again.

  prereqs-macos.sh and prereqs-linux.sh are the same for macOS and Linux.

.PARAMETER Install
  Install what is missing.

.PARAMETER SkipHeadlamp
  You will pass --skip-headlamp to the setup: no Azure CLI, no identity
  bootstrap.
#>
[CmdletBinding()]
param(
  [switch]$Install,
  [switch]$SkipHeadlamp
)

$ErrorActionPreference = 'Continue'
$problems = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]

function Say-Ok($text)      { Write-Host "[OK]      $text" -ForegroundColor Green }
function Say-Missing($text) { Write-Host "[MISSING] $text" -ForegroundColor Red; $script:problems.Add($text) }
function Say-Warn($text)    { Write-Host "[WARN]    $text" -ForegroundColor Yellow; $script:warnings.Add($text) }
function Say-Info($text)    { Write-Host "          $text" }

# A program installed a moment ago is on the PATH of new windows only. Read
# the PATH again from where Windows keeps it, so this run sees it too.
function Update-SessionPath {
  $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  $user = [Environment]::GetEnvironmentVariable('Path', 'User')
  $env:Path = (@($machine, $user) | Where-Object { $_ }) -join ';'
}

function Test-Tool($command) {
  return [bool](Get-Command $command -ErrorAction SilentlyContinue)
}

# name, the command it puts on the PATH, its winget id
$tools = @(
  @{ Name = 'Git for Windows (Git Bash, openssl)'; Command = 'git';       Id = 'Git.Git' },
  @{ Name = 'podman';                              Command = 'podman';    Id = 'RedHat.Podman' },
  @{ Name = 'kubectl';                             Command = 'kubectl';   Id = 'Kubernetes.kubectl' },
  @{ Name = 'helm';                                Command = 'helm';      Id = 'Helm.Helm' },
  @{ Name = 'terraform';                           Command = 'terraform'; Id = 'Hashicorp.Terraform' },
  @{ Name = 'gh (GitHub CLI)';                     Command = 'gh';        Id = 'GitHub.cli' },
  @{ Name = 'python';                              Command = 'python';    Id = 'Python.Python.3.13' },
  @{ Name = 'mkcert';                              Command = 'mkcert';    Id = 'FiloSottile.mkcert' }
)
if (-not $SkipHeadlamp) {
  $tools += @{ Name = 'Azure CLI'; Command = 'az'; Id = 'Microsoft.AzureCLI' }
}

Write-Host ""
Write-Host "Tools" -ForegroundColor Cyan
Update-SessionPath
$haveWinget = Test-Tool 'winget'
if ($Install -and -not $haveWinget) {
  Say-Missing "winget was not found, so nothing can be installed. It comes with 'App Installer' from the Microsoft Store."
}

foreach ($tool in $tools) {
  $found = Test-Tool $tool.Command
  # Windows ships a 'python' that only opens the Store. It is not Python.
  if ($found -and $tool.Command -eq 'python') {
    $source = (Get-Command python).Source
    if ($source -like '*\WindowsApps\*') {
      & python --version *> $null
      if ($LASTEXITCODE -ne 0) { $found = $false }
    }
  }
  if (-not $found -and $Install -and $haveWinget) {
    Say-Info "Installing $($tool.Name) ..."
    & winget install --id $tool.Id --exact --source winget --accept-package-agreements --accept-source-agreements
    Update-SessionPath
    $found = Test-Tool $tool.Command
    if (-not $found) {
      Say-Warn "$($tool.Name) was installed but is not on this window's PATH yet. Open a new PowerShell window and run this again."
      continue
    }
  }
  if ($found) { Say-Ok $tool.Name }
  else { Say-Missing "$($tool.Name):  winget install --id $($tool.Id) --exact" }
}

# --- Versions ----------------------------------------------------------------
if (Test-Tool 'terraform') {
  $line = (& terraform version 2>$null | Select-Object -First 1)
  if ($line -match 'v(\d+)\.(\d+)') {
    if ([int]$Matches[1] -lt 1 -or ([int]$Matches[1] -eq 1 -and [int]$Matches[2] -lt 11)) {
      Say-Missing "terraform is $($Matches[0]); 1.11 or newer is needed:  winget upgrade --id Hashicorp.Terraform --exact"
    }
  }
}
if (Test-Tool 'python') {
  $line = (& python --version 2>&1 | Select-Object -First 1)
  if ("$line" -match '(\d+)\.(\d+)') {
    if ([int]$Matches[1] -lt 3 -or ([int]$Matches[1] -eq 3 -and [int]$Matches[2] -lt 11)) {
      Say-Missing "python is $($Matches[0]); 3.11 or newer is needed:  winget install --id Python.Python.3.13 --exact"
    }
  }
}

# --- podman's machine --------------------------------------------------------
Write-Host ""
Write-Host "podman" -ForegroundColor Cyan
if (Test-Tool 'podman') {
  $machines = @(& podman machine list --format '{{.Name}}' 2>$null | Where-Object { $_ })
  if ($machines.Count -eq 0) {
    if ($Install) {
      Say-Info "Making podman's machine (rootful). The first time, Windows may install WSL 2 and ask for a restart."
      & podman machine init --rootful
      if ($LASTEXITCODE -ne 0) {
        Say-Missing "podman machine init did not finish. If Windows asked for a restart, restart and run this again."
      }
    } else {
      Say-Missing "podman has no machine:  podman machine init --rootful"
    }
  }
  & podman info *> $null
  if ($LASTEXITCODE -ne 0) {
    if ($Install) {
      Say-Info "Starting podman's machine ..."
      & podman machine start
      & podman info *> $null
    }
  }
  if ($LASTEXITCODE -ne 0) {
    Say-Missing "podman does not answer:  podman machine start"
  } else {
    Say-Ok "podman answers"
    $rootless = (& podman info --format '{{.Host.Security.Rootless}}' 2>$null)
    if ("$rootless".Trim() -eq 'false') {
      Say-Ok "podman's machine is rootful"
    } else {
      Say-Missing "podman's machine is rootless, and k3s needs a rootful one:  podman machine stop; podman machine set --rootful; podman machine start"
    }
    $memory = (& podman info --format '{{.Host.MemTotal}}' 2>$null)
    $gb = 0
    if ("$memory" -match '^\d+$') { $gb = [math]::Round([double]$memory / 1GB, 1) }
    if ($gb -ge 15) {
      Say-Ok "podman's machine has $gb GB of memory"
    } elseif ($gb -ge 7.5) {
      Say-Warn "podman's machine has $gb GB of memory: enough without the Elastic stack (`"install_eck`": false), not with it (16 GB). See wslconfig.example."
    } else {
      Say-Missing "podman's machine has $gb GB of memory; 8 GB is the least (16 GB with the Elastic stack). See wslconfig.example."
    }
  }
} else {
  Say-Info "podman is not installed yet; its machine is checked once it is."
}

# --- Sign-ins ----------------------------------------------------------------
Write-Host ""
Write-Host "Sign-ins" -ForegroundColor Cyan
if (Test-Tool 'gh') {
  & gh auth status --hostname github.com *> $null
  if ($LASTEXITCODE -eq 0) { Say-Ok "gh is signed in to github.com" }
  else { Say-Missing "gh is not signed in:  gh auth login" }
}
if (-not $SkipHeadlamp -and (Test-Tool 'az')) {
  $tenant = (& az account show --query tenantId --output tsv 2>$null)
  if ($LASTEXITCODE -eq 0 -and $tenant) {
    Say-Ok "The Azure CLI is signed in. Headlamp's Entra applications will be made in tenant $tenant"
  } else {
    Say-Missing "The Azure CLI is not signed in:  az login --allow-no-subscriptions"
  }
}

# --- The identity bootstrap ---------------------------------------------------
# setup.sh runs its create-headlamp-app.sh for Headlamp's sign-in, and looks
# for the checkout next to this repo.
if (-not $SkipHeadlamp) {
  Write-Host ""
  Write-Host "Identity bootstrap" -ForegroundColor Cyan
  $parent = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
  $identityDir = Join-Path $parent 'gitopsmanager-identity-bootstrap'
  $identityUrl = 'https://github.com/gitopsmanager/gitopsmanager-identity-bootstrap.git'
  $identityScript = Join-Path $identityDir 'entra\headlamp-oidc\create-headlamp-app.sh'
  if (Test-Path $identityScript) {
    Say-Ok "The identity bootstrap is checked out at $identityDir"
  } elseif (Test-Path $identityDir) {
    Say-Missing "$identityDir is there but has no entra\headlamp-oidc\create-headlamp-app.sh. Update that checkout (git pull), or name the script to the setup with --identity-bootstrap."
  } elseif ($Install -and (Test-Tool 'git')) {
    Say-Info "Cloning the identity bootstrap to $identityDir ..."
    & git clone --quiet $identityUrl $identityDir
    if ($LASTEXITCODE -eq 0 -and (Test-Path $identityScript)) { Say-Ok "The identity bootstrap is checked out at $identityDir" }
    else { Say-Missing "The identity bootstrap could not be cloned:  git clone $identityUrl `"$identityDir`"" }
  } else {
    Say-Missing "The identity bootstrap is not checked out:  git clone $identityUrl `"$identityDir`""
  }
}

# --- Ports -------------------------------------------------------------------
Write-Host ""
Write-Host "Ports" -ForegroundColor Cyan
$clusterRuns = $false
if (Test-Tool 'podman') {
  $clusterRuns = [bool](& podman ps --format '{{.Names}}' 2>$null | Where-Object { $_ -eq 'k3s' })
}
if ($clusterRuns) {
  Say-Ok "A k3s cluster from an earlier setup is running and holds the ports. The setup carries on with it."
} else {
  $busy = @()
  foreach ($port in 80, 443, 6443) {
    if (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) { $busy += $port }
  }
  if ($busy.Count -eq 0) { Say-Ok "Ports 80, 443 and 6443 are free" }
  else { Say-Missing "In use on this PC: port $($busy -join ', '). The cluster needs 80, 443 and 6443: stop what is listening there." }
}

# --- Result ------------------------------------------------------------------
Write-Host ""
if ($problems.Count -eq 0) {
  Write-Host "Everything the setup needs is here." -ForegroundColor Green
  if ($warnings.Count -gt 0) { Write-Host "$($warnings.Count) warning(s) above." -ForegroundColor Yellow }
  Write-Host "Next, in Git Bash: follow the steps in examples/k3s/README.md, from 'The stack file'."
  exit 0
}
Write-Host "$($problems.Count) thing(s) to put right:" -ForegroundColor Red
foreach ($p in $problems) { Write-Host "  - $p" }
if (-not $Install) {
  Write-Host ""
  Write-Host "Run each command above, or let this script install the tools:  .\prereqs.ps1 -Install"
}
exit 1
