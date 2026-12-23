# Copyright (c) 2026 GitOps Manager, S.L.
# SPDX-License-Identifier: Apache-2.0
<#
.SYNOPSIS
  Get a Windows PC ready for examples/k3s/setup.sh: check, and with -Install
  put in place, what it needs. Run on its own, before you have a clone, it
  also makes your private copy of the core-stack repo and clones it.

.DESCRIPTION
  Run it from PowerShell (Windows PowerShell 5.1 or PowerShell 7):

      .\prereqs.ps1              # check only: changes nothing
      .\prereqs.ps1 -Install     # install what is missing, with winget

  If PowerShell refuses to run scripts:

      powershell -ExecutionPolicy Bypass -File .\prereqs.ps1 -Install

  ON ITS OWN, AS THE FIRST STEP. A new PC needs nothing but this one file.
  Download it into the folder your clones live in, and run it:

      irm https://raw.githubusercontent.com/gitopsmanager/core-stack/main/examples/k3s/prereqs.ps1 -OutFile prereqs.ps1
      powershell -ExecutionPolicy Bypass -File .\prereqs.ps1 -Install

  In this order:

  1. WSL 2, with Windows' Virtual Machine Platform. When either is missing it
     installs them and stops: restart the PC and run the same line again.
  2. Git and the other tools, with winget.
  3. podman's machine. Everything about the PC is finished before GitHub
     comes into it.
  4. Your two repos. It asks for your GitHub organization (or user name), the
     name for your private copy of this repo (core-stack), the name of your
     CD repo (continuous-deployment) and the folder to clone into. For a repo
     that does not answer it opens GitHub's page to create it, with the
     owner, the name and Private filled in: you press Create. It then clones
     the public repo into <folder>\<name>, points that clone at your copy and
     pushes. A copy that already has files is cloned as it is: this script
     never updates one.
  5. Headlamp. It asks whether you have an Entra tenant you administer, which
     Headlamp's sign-in needs. Yes: it installs the Azure CLI. No: Headlamp
     is left out of the cluster.
  6. The cluster's stack file, written with your CD repo and your answer
     about Headlamp.

  It is given no GitHub sign-in and no token. Looking for your repos, the
  clone and the push are git's, and git asks you to sign in itself, in the
  browser, the first time. The script says so, and why, before that happens.

  FROM A CLONE of your copy (examples\k3s\prereqs.ps1) it checks the PC and
  leaves the repos alone.

  Without -Install it only looks, and prints the command for each thing that
  is missing. With -Install it installs the missing tools with winget, makes
  podman's machine when there is none (rootful) and starts it when it is
  stopped. It never changes a machine that already exists, never edits
  .wslconfig, never signs you in and never overwrites a stack file that is
  there: it says what to run.

  podman's machine runs in WSL 2, which needs Windows' Virtual Machine
  Platform. When either is missing, -Install installs them (wsl --install
  --no-distribution). That one command needs an administrator, so Windows
  asks you to allow it; nothing else in this script does, and the script
  itself is best run in an ordinary window. Windows then needs a restart, so
  the script stops there: run it again after the restart.

  Run it again at any time. What is already there is left alone.

  prereqs-macos.sh and prereqs-linux.sh check a macOS or Linux PC; there the
  two repos are made with the commands in examples/k3s/README.md.

.PARAMETER Install
  Install what is missing, and (run on its own) make and clone your copy.

.PARAMETER WithHeadlamp
  Answers the Headlamp question with yes: you have an Entra tenant you
  administer. The Azure CLI is installed, and the stack file installs Headlamp.

.PARAMETER SkipHeadlamp
  Answers the Headlamp question with no: no Azure CLI, and the stack file
  leaves Headlamp out. A stack file that is already there decides instead.

.PARAMETER Owner
  Your GitHub organization or user name. Asked for when not given.

.PARAMETER CoreStackRepo
  The name of your private copy of this repo. Default: core-stack.

.PARAMETER CdRepo
  The name of your CD repo, in the same organization or account. Default:
  continuous-deployment.

.PARAMETER Folder
  The folder to clone into. Default: the folder you run this from.

.PARAMETER Cluster
  The cluster's name, which names its stack file. Default: k3s-local.
#>
[CmdletBinding()]
param(
  [switch]$Install,
  [switch]$WithHeadlamp,
  [switch]$SkipHeadlamp,
  [string]$Owner = '',
  [string]$CoreStackRepo = '',
  [string]$CdRepo = '',
  [string]$Folder = '',
  [string]$Cluster = 'k3s-local'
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

$rerunLine = "powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`""
if ($Install) { $rerunLine += ' -Install' }

# You asked to stop: nothing more is checked or made.
function Stop-Now($why) {
  Write-Host ""
  Write-Host "Stopped: $why" -ForegroundColor Yellow
  Write-Host "Nothing more was done. What is already in place is kept; to carry on, run this again:"
  Write-Host "  $rerunLine"
  exit 1
}

# Install one program with winget, when it is not there. True when it is there
# afterwards.
function Install-Tool($tool) {
  $found = Test-Tool $tool.Command
  # Windows ships a 'python' that only opens the Store. It is not Python.
  if ($found -and $tool.Command -eq 'python') {
    $source = (Get-Command python).Source
    if ($source -like '*\WindowsApps\*') {
      & python --version *> $null
      if ($LASTEXITCODE -ne 0) { $found = $false }
    }
  }
  if (-not $found -and $Install -and $script:haveWinget) {
    Say-Info "Installing $($tool.Name) ..."
    & winget install --id $tool.Id --exact --source winget --accept-package-agreements --accept-source-agreements
    Update-SessionPath
    $found = Test-Tool $tool.Command
    if (-not $found) {
      Say-Warn "$($tool.Name) was installed but is not on this window's PATH yet. Open a new PowerShell window and run this again."
      return $false
    }
  }
  if ($found) { Say-Ok $tool.Name }
  else { Say-Missing "$($tool.Name):  winget install --id $($tool.Id) --exact" }
  return $found
}

# name, the command it puts on the PATH, its winget id
$tools = @(
  @{ Name = 'Git for Windows (Git Bash, openssl)'; Command = 'git';       Id = 'Git.Git' },
  @{ Name = 'podman';                              Command = 'podman';    Id = 'RedHat.Podman' },
  @{ Name = 'kubectl';                             Command = 'kubectl';   Id = 'Kubernetes.kubectl' },
  @{ Name = 'helm';                                Command = 'helm';      Id = 'Helm.Helm' },
  @{ Name = 'terraform';                           Command = 'terraform'; Id = 'Hashicorp.Terraform' },
  @{ Name = 'python';                              Command = 'python';    Id = 'Python.Python.3.13' },
  @{ Name = 'mkcert';                              Command = 'mkcert';    Id = 'FiloSottile.mkcert' }
)
# Only for Headlamp, and only once you have said you want it (below).
$azureCli = @{ Name = 'Azure CLI'; Command = 'az'; Id = 'Microsoft.AzureCLI' }

# --- Where this runs ---------------------------------------------------------
# In a clone, this file is examples\k3s\prereqs.ps1 and setup.sh is beside it.
# Anywhere else it was downloaded on its own, and there is no clone yet.
$publicRepo = 'gitopsmanager/core-stack'
$publicUrl = "https://github.com/$publicRepo.git"
$repoRoot = ''
$stackWritten = ''
$cdFull = ''
if ((Test-Path (Join-Path $PSScriptRoot 'setup.sh')) -and (Test-Path (Join-Path $PSScriptRoot '..\..\.git'))) {
  $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}
$standalone = -not $repoRoot

# --- WSL 2 -------------------------------------------------------------------
# podman's machine is a WSL 2 distribution, and podman does not install WSL:
# without it 'podman machine init' fails. Two things have to be true.
#   - wsl.exe answers. Windows ships wsl.exe even when WSL is not installed,
#     so the test is whether it answers, not whether it is there.
#   - Windows' Virtual Machine Platform is on AND running. WSL can answer
#     without it, and podman then fails with HCS_E_SERVICE_NOT_AVAILABLE. The
#     feature is read from Windows (no administrator needed); the service
#     behind it, vmcompute, is only there after the restart that follows
#     turning the feature on.
function Test-WslAnswers {
  if (-not (Test-Tool 'wsl')) { return $false }
  & wsl.exe --status *> $null
  return ($LASTEXITCODE -eq 0)
}
# 'on', 'off', or 'unknown' when Windows does not say.
function Get-VmPlatform {
  $feature = Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name='VirtualMachinePlatform'" -ErrorAction SilentlyContinue
  if (-not $feature) { return 'unknown' }
  if ($feature.InstallState -eq 1) { return 'on' }
  return 'off'
}
function Test-VmService {
  return [bool](Get-Service -Name 'vmcompute' -ErrorAction SilentlyContinue)
}
function Stop-ForRestart {
  Write-Host ""
  Write-Host "WSL 2 is installed, and Windows needs a restart before it works." -ForegroundColor Yellow
  Write-Host "Restart the PC, then run this again, the same way:"
  Write-Host "  $rerunLine"
  exit 1
}

Write-Host ""
Write-Host "WSL 2" -ForegroundColor Cyan
$wslCommand = 'wsl --install --no-distribution'
$wslReady = $false
if (-not (Test-Tool 'wsl')) {
  Say-Missing "wsl.exe was not found. podman needs WSL 2, which is part of Windows 10 (2004 or newer) and Windows 11."
} else {
  $answers = Test-WslAnswers
  $platform = Get-VmPlatform
  $service = Test-VmService
  if ($answers -and $platform -ne 'off' -and $service) {
    $wslReady = $true
    Say-Ok "WSL answers, and the Virtual Machine Platform is running"
  } elseif ($answers -and $platform -eq 'on' -and -not $service) {
    # Turned on, not yet running: only a restart is missing.
    if ($Install) { Stop-ForRestart }
    Say-Missing "Windows' Virtual Machine Platform is turned on but not running yet: restart the PC."
  } else {
    if ($answers) { Say-Info "WSL answers, but Windows' Virtual Machine Platform is not on. podman's machine cannot start without it." }
    if ($Install) {
      # Only this one command runs as an administrator. The rest of the script
      # stays as you: winget and podman put things in your own profile, and an
      # administrator window opened as another account would put them in its.
      # wsl --install turns the Virtual Machine Platform on as well; dism does
      # the same by name, for a PC where WSL was already there without it.
      $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
      $elevated = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
      $installExit = 1
      if ($elevated) {
        Say-Info "Installing WSL 2 and the Virtual Machine Platform ..."
        & wsl.exe --install --no-distribution
        $installExit = $LASTEXITCODE
        & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart | Out-Null
      } else {
        Say-Info "Installing WSL 2 and the Virtual Machine Platform. Windows asks you to allow it as an administrator; it runs in a window of its own."
        try {
          # The window stays open on a failure, so its message can be read.
          $process = Start-Process -FilePath 'cmd.exe' -Verb RunAs -Wait -PassThru `
            -ArgumentList '/c', 'wsl.exe --install --no-distribution || (pause & exit /b 1) & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart >nul & exit /b 0'
          $installExit = $process.ExitCode
        } catch {
          Say-Info "Windows did not run it as an administrator: $($_.Exception.Message)"
        }
      }
      if ((Test-WslAnswers) -and (Get-VmPlatform) -ne 'off' -and (Test-VmService)) {
        $wslReady = $true
        Say-Ok "WSL answers, and the Virtual Machine Platform is running"
      } elseif ($installExit -eq 0 -or (Get-VmPlatform) -eq 'on') {
        # Nothing after this can be finished before the restart, so stop here.
        Stop-ForRestart
      } else {
        Say-Missing "WSL 2 could not be installed. In PowerShell opened with 'Run as administrator':  $wslCommand   Then restart the PC and run this again."
      }
    } else {
      Say-Missing "WSL 2 with the Virtual Machine Platform is not installed. In PowerShell opened with 'Run as administrator':  $wslCommand   Then restart the PC."
    }
  }
}

Write-Host ""
Write-Host "Tools" -ForegroundColor Cyan
Update-SessionPath
$script:haveWinget = Test-Tool 'winget'
if ($Install -and -not $script:haveWinget) {
  Say-Missing "winget was not found, so nothing can be installed. It comes with 'App Installer' from the Microsoft Store."
}

foreach ($tool in $tools) { [void](Install-Tool $tool) }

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

# --- Your repos --------------------------------------------------------------
# Nothing here is given a GitHub sign-in. Whether a repo is there is asked
# with git, which uses its own sign-in on this PC and asks for it in the
# browser the first time. A repo is created by you, on GitHub's own page.
function Ask($question, $default) {
  if ([Console]::IsInputRedirected) { return $default }
  $shown = $question
  if ($default) { $shown = "$question [$default]" }
  $answer = Read-Host $shown
  if ([string]::IsNullOrWhiteSpace($answer)) { return $default }
  return $answer.Trim()
}

# none: git gets no answer (not there, or this PC's sign-in cannot read it).
# empty: there, with no branch yet. content: there, with files.
# What git itself said on a "none" is kept, to show: "not found", a sign-in
# that was cancelled and a sign-in that cannot see the repo look the same
# otherwise.
$gitSaid = ''
function Get-RemoteState($url) {
  $out = @(& git ls-remote $url 2>&1)
  $code = $LASTEXITCODE
  $script:gitSaid = ''
  if ($code -ne 0) {
    $script:gitSaid = (@($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) -join ' ')
    return 'none'
  }
  if (@($out | Where-Object { "$_" -match 'refs/heads/' }).Count -gt 0) { return 'content' }
  return 'empty'
}

function Wait-ForRepo($full, $note, $mayCarryOn) {
  $url = "https://github.com/$full.git"
  $parts = $full.Split('/')
  $createUrl = "https://github.com/new?owner=$($parts[0])&name=$($parts[1])&visibility=private"
  $state = Get-RemoteState $url
  while ($state -eq 'none') {
    Say-Info "$full does not answer: it is not there yet, or git's sign-in on this PC cannot read it."
    if ($script:gitSaid) { Say-Info "git said: $($script:gitSaid)" }
    Say-Info "If it is not there yet, create it here, with the owner, the name and Private already filled in:"
    Say-Info "  $createUrl"
    Say-Info $note
    Say-Info "If it is there, git is signed in to GitHub as an account that cannot see it: sign in as one that can, then look again."
    if ([Console]::IsInputRedirected) { break }
    $choices = "Enter = open that page;  r = look again"
    if ($mayCarryOn) { $choices += ";  c = it is there, carry on" }
    $choices += ";  q = stop this script"
    $answer = "$(Read-Host "          $choices")".Trim().ToLower()
    if ($answer -eq 'q' -or $answer -eq 'quit') { Stop-Now "you chose to stop at $full." }
    if ($answer -eq 'c' -and $mayCarryOn) { return 'assumed' }
    if ($answer -eq '') {
      Start-Process $createUrl
      [void](Read-Host "          Press Enter when you have pressed Create")
    }
    $state = Get-RemoteState $url
  }
  return $state
}

function Test-SameRepo($originUrl, $full) {
  $o = "$originUrl".Trim().ToLower() -replace '\.git$', '' -replace '/+$', ''
  return ($o -match ('github\.com[:/]+' + [regex]::Escape($full.ToLower()) + '$'))
}

function Get-HeldRelease($path) {
  $tag = & git -C $path describe --tags --abbrev=0 2>$null
  if ($LASTEXITCODE -eq 0 -and $tag) { return "$tag".Trim() }
  return ''
}

function Get-PublicRelease {
  $lines = @(& git -c versionsort.suffix=- ls-remote --tags --refs --sort=-v:refname $publicUrl 2>$null)
  if ($LASTEXITCODE -eq 0 -and $lines.Count -gt 0 -and "$($lines[0])" -match 'refs/tags/(.+)$') { return $Matches[1].Trim() }
  return ''
}

# What a stack file that is already there says, as text: '' when the key is
# not in it.
function Get-StackValue($root, $key) {
  $stack = Join-Path $root "stacks\$Cluster.json"
  if (-not (Test-Path $stack)) { return '' }
  $text = [IO.File]::ReadAllText($stack)
  if ($text -match ('"' + [regex]::Escape($key) + '"\s*:\s*"?([^",\s}]*)"?')) { return $Matches[1] }
  return ''
}

# The cluster's stack file is yours: made once from the example, never
# overwritten.
function Set-StackFile($root, $cdFull, $headlamp) {
  $stack = Join-Path $root "stacks\$Cluster.json"
  $example = Join-Path $root 'stacks\example-k3s.json'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if (Test-Path $stack) {
    $have = Get-StackValue $root 'cd_repo'
    if ($have -ieq $cdFull) { Say-Ok "stacks/$Cluster.json names your CD repo, $cdFull" }
    else { Say-Warn "stacks/$Cluster.json is already there and its cd_repo is '$have', not $cdFull. It was left as it is: edit that line yourself if it is wrong." }
    $cloud = Get-StackValue $root 'cloud'
    if ($cloud -ne 'local') {
      Say-Missing "stacks/$Cluster.json has `"cloud`": `"$cloud`". A local cluster has no cloud: its stack file says `"cloud`": `"local`", with no AWS, Azure or Google Cloud settings (see stacks/example-k3s.json). Change it, commit and push."
    }
    return
  }
  if (-not (Test-Path $example)) {
    Say-Missing "stacks/example-k3s.json is not in $root, so the stack file could not be written. Is this a copy of $publicRepo?"
    return
  }
  $wanted = 'false'
  if ($headlamp) { $wanted = 'true' }
  $text = [IO.File]::ReadAllText($example)
  $text = [regex]::Replace($text, '("cd_repo"\s*:\s*")[^"]*(")', "`${1}$cdFull`${2}")
  $text = [regex]::Replace($text, '("cluster"\s*:\s*")[^"]*(")', "`${1}$Cluster`${2}")
  $text = [regex]::Replace($text, '("install_headlamp"\s*:\s*)(true|false)', "`${1}$wanted")
  [IO.File]::WriteAllText($stack, $text, $utf8)
  $script:stackWritten = "stacks/$Cluster.json"
  Say-Ok "Wrote stacks/$Cluster.json from the example: your CD repo $cdFull, `"install_headlamp`": $wanted. It is not committed yet."
}

function New-Copy {
  $namePattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
  $ownerName = $Owner
  if (-not $ownerName) { $ownerName = Ask 'Your GitHub organization, or your user name' '' }
  if ("$ownerName" -notmatch '^[A-Za-z0-9][A-Za-z0-9-]*$') {
    Say-Missing "No GitHub organization or user name was given (letters, digits and hyphens). Give it with -Owner."
    return ''
  }
  $coreName = $CoreStackRepo
  if (-not $coreName) { $coreName = Ask 'Name for your private copy of this repo' 'core-stack' }
  $cdName = $CdRepo
  if (-not $cdName) { $cdName = Ask 'Name of your CD repo' 'continuous-deployment' }
  $into = $Folder
  if (-not $into) { $into = Ask 'Folder to clone into' (Get-Location).Path }
  foreach ($n in $coreName, $cdName) {
    if ("$n" -notmatch $namePattern) { Say-Missing "'$n' is not a repo name (letters, digits, dot, hyphen, underscore)."; return '' }
  }
  if ($Cluster -notmatch '^[a-z0-9][a-z0-9-]*$') { Say-Missing "'$Cluster' is not a cluster name (lower-case letters, digits, hyphens)."; return '' }
  if ($coreName -ieq $cdName) { Say-Missing "The copy and the CD repo cannot be the same repo ($coreName)."; return '' }
  $coreFull = "$ownerName/$coreName"
  $cdFull = "$ownerName/$cdName"
  if ($coreFull -ieq $publicRepo) { Say-Missing "$publicRepo is the public repo. Your copy goes in your own organization or account."; return '' }
  if (-not (Test-Path $into)) { Say-Missing "The folder $into is not there."; return '' }
  $into = (Resolve-Path $into).Path
  $dest = Join-Path $into $coreName
  $coreUrl = "https://github.com/$coreFull.git"

  Say-Info "Your copy      $coreFull  (private), cloned to $dest"
  Say-Info "Your CD repo   $cdFull  (private)"
  Write-Host ""
  Write-Host "          Next, git looks on GitHub for those two repos." -ForegroundColor Yellow
  Say-Info "If git on this PC is not signed in to GitHub yet, a sign-in window or a browser page opens."
  Say-Info "  Why:    both repos are private. git needs your sign-in to see them, to clone your"
  Say-Info "          copy and to push the public repo's files into it."
  Say-Info "  Whose:  git's own (Git Credential Manager). Windows keeps it. This script is not"
  Say-Info "          given it and cannot read it."
  Say-Info "  Reach:  the same as git on any PC: every repo your GitHub account can reach. This"
  Say-Info "          script runs git on these two repos and on the public $publicRepo only."
  if (-not [Console]::IsInputRedirected) {
    $go = "$(Read-Host '          Press Enter to go on, or q to stop this script')".Trim().ToLower()
    if ($go -eq 'q' -or $go -eq 'quit') { Stop-Now 'you chose to stop before git looked on GitHub.' }
  }

  # A folder from an earlier run is carried on with, when it is that clone.
  $haveClone = $false
  if (Test-Path $dest) {
    $origin = ''
    if (Test-Path (Join-Path $dest '.git')) { $origin = "$(& git -C $dest remote get-url origin 2>$null)" }
    if (-not ((Test-SameRepo $origin $coreFull) -or (Test-SameRepo $origin $publicRepo))) {
      Say-Missing "$dest is already there and is not a clone of $coreFull or of $publicRepo. Move it away, or choose another folder with -Folder."
      return ''
    }
    $haveClone = $true
    $fromPublic = Test-SameRepo $origin $publicRepo
  }

  $state = Wait-ForRepo $coreFull 'Leave "Add a README file" unticked: the copy must start empty.' $false
  if ($state -eq 'none') {
    Say-Missing "$coreFull does not answer, so your copy was not made. Create it, then run this again."
    return ''
  }

  if ($state -eq 'content') {
    if ($haveClone -and $fromPublic) {
      Say-Missing "$coreFull already has files, and $dest is a clone of the public repo. Move $dest away and run this again: your copy is then cloned as it is."
      return ''
    }
    if (-not $haveClone) {
      Say-Info "$coreFull already has files: cloning it as it is ..."
      & git clone $coreUrl $dest | Out-Host
      if ($LASTEXITCODE -ne 0) { Say-Missing "$coreFull could not be cloned:  git clone $coreUrl `"$dest`""; return '' }
    }
    if (-not (Test-Path (Join-Path $dest 'examples\k3s\setup.sh'))) {
      Say-Missing "$coreFull has no examples/k3s/setup.sh: it is not a copy of $publicRepo. Choose another name with -CoreStackRepo."
      return ''
    }
    Say-Ok "Your copy $coreFull is cloned at $dest"
    $held = Get-HeldRelease $dest
    $latest = Get-PublicRelease
    if ($held -and $latest -and $held -eq $latest) {
      Say-Ok "It holds $held, the newest public release"
    } elseif ($held) {
      Say-Warn "Your copy holds $held; the public repo is at $latest. This script does not update a copy."
    } else {
      Say-Warn "Your copy has no release tag, so its release cannot be told (the public repo is at $latest). This script does not update a copy."
    }
  } else {
    if (-not $haveClone) {
      Say-Info "Cloning $publicRepo to $dest ..."
      & git clone $publicUrl $dest | Out-Host
      if ($LASTEXITCODE -ne 0) { Say-Missing "The public repo could not be cloned:  git clone $publicUrl `"$dest`""; return '' }
    }
    & git -C $dest remote set-url origin $coreUrl | Out-Host
    Say-Info "Pushing it to $coreFull ..."
    & git -C $dest push -u origin main --follow-tags | Out-Host
    if ($LASTEXITCODE -ne 0) {
      Say-Missing "The push to $coreFull did not finish (see the message above). When it is put right:  git -C `"$dest`" push -u origin main --follow-tags"
      return ''
    }
    $held = Get-HeldRelease $dest
    if ($held) { Say-Ok "Your copy $coreFull holds $held and is cloned at $dest" }
    else { Say-Ok "Your copy $coreFull is made, and cloned at $dest" }
  }

  $cdState = Wait-ForRepo $cdFull 'Tick "Add a README file": the CD repo needs a first commit.' $true
  if ($cdState -eq 'none') {
    Say-Missing "Your CD repo $cdFull does not answer. Create it (private, with a README), then run this again."
  } elseif ($cdState -eq 'empty') {
    Say-Missing "Your CD repo $cdFull has no first commit. Add a README file to it on GitHub, then run this again."
  } elseif ($cdState -eq 'assumed') {
    Say-Warn "Your CD repo $cdFull was not seen by git on this PC; carried on because you said it is there."
  } else {
    Say-Ok "Your CD repo $cdFull answers"
  }

  $script:cdFull = $cdFull
  return $dest
}

# --- podman's machine --------------------------------------------------------
Write-Host ""
Write-Host "podman" -ForegroundColor Cyan
if (-not (Test-Tool 'podman')) {
  Say-Info "podman is not installed yet; its machine is checked once it is."
} elseif (-not $wslReady) {
  Say-Info "podman's machine runs in WSL 2; it is made and checked once WSL 2 is installed."
} else {
  $machines = @(& podman machine list --format '{{.Name}}' 2>$null | Where-Object { $_ })
  if ($machines.Count -eq 0) {
    if ($Install) {
      Say-Info "Making podman's machine (rootful) ..."
      & podman machine init --rootful
      if ($LASTEXITCODE -ne 0) {
        Say-Missing "podman machine init did not finish (see the message above). If it says HCS_E_SERVICE_NOT_AVAILABLE or 'a required feature is not installed', Windows' Virtual Machine Platform is not running: in PowerShell opened with 'Run as administrator' run  $wslCommand  , restart the PC, and run this again."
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
}

# --- Your repos, now -----------------------------------------------------------
# Everything about the PC is done above: GitHub comes into it only here.
Write-Host ""
Write-Host "Your repos" -ForegroundColor Cyan
if ($standalone) {
  if (-not $Install) {
    Say-Missing "This is not run from a clone of your copy of $publicRepo. With -Install this script makes that copy and clones it."
  } elseif ($problems.Count -gt 0) {
    # The PC first: nothing is asked of GitHub until everything above is right.
    Say-Info "Your repos are made once the PC is ready. Put right what is marked [MISSING] above and run this again."
  } elseif (-not (Test-Tool 'git')) {
    Say-Missing "git is needed to make your copy. Put the tools above right, then run this again."
  } else {
    $repoRoot = New-Copy
  }
} else {
  $origin = ''
  if (Test-Tool 'git') { $origin = "$(& git -C $repoRoot remote get-url origin 2>$null)" }
  if (Test-SameRepo $origin $publicRepo) {
    Say-Missing "This clone's origin is the public repo. Create a private, empty repo of your own (https://github.com/new?name=core-stack&visibility=private), then:  git remote set-url origin https://github.com/<your-org>/core-stack.git;  git push -u origin main --follow-tags"
  } elseif ($origin) {
    Say-Ok "This clone's origin is $origin"
  } else {
    Say-Warn "This clone's origin could not be read."
  }
}

# --- Headlamp ----------------------------------------------------------------
# Headlamp signs people in with two applications in an Entra tenant, which the
# setup makes with the Azure CLI. That needs a tenant you administer (no Azure
# subscription). Without one, Headlamp is left out of the cluster. A stack
# file that is already there has the answer; otherwise it is asked, and
# written into the new stack file.
Write-Host ""
Write-Host "Headlamp" -ForegroundColor Cyan
$headlamp = $false
$fromStack = ''
if ($repoRoot) { $fromStack = Get-StackValue $repoRoot 'install_headlamp' }
$stackThere = [bool]($repoRoot -and (Test-Path (Join-Path $repoRoot "stacks\$Cluster.json")))
if ($stackThere) {
  # Not in the file means the default, which is to install it.
  $headlamp = ($fromStack -ne 'false')
  if ($headlamp) { Say-Info "stacks/$Cluster.json installs Headlamp." }
  else { Say-Ok "stacks/$Cluster.json leaves Headlamp out (`"install_headlamp`": false): nothing is needed from Azure" }
  if ($SkipHeadlamp -and $headlamp) { Say-Warn "-SkipHeadlamp was given, and stacks/$Cluster.json installs Headlamp. The stack file decides: set `"install_headlamp`": false in it to go without." }
  if ($WithHeadlamp -and -not $headlamp) { Say-Warn "-WithHeadlamp was given, and stacks/$Cluster.json has `"install_headlamp`": false. The stack file decides: set it to true to install Headlamp." }
} elseif ($WithHeadlamp) {
  $headlamp = $true
} elseif ($SkipHeadlamp) {
  $headlamp = $false
} elseif ($Install -and $script:cdFull) {
  Say-Info "Headlamp is the cluster's web console. Its sign-in is two applications in a Microsoft Entra"
  Say-Info "tenant, which the setup makes. That needs a tenant where you are an administrator (Global"
  Say-Info "Administrator or Privileged Role Administrator). No Azure subscription is needed. Without"
  Say-Info "such a tenant, say no: the cluster is installed without Headlamp, and everything else works."
  $answer = Ask 'Do you have an Entra tenant you administer? (y/n)' 'n'
  $headlamp = ("$answer".ToLower() -in 'y', 'yes')
} else {
  # Nothing decided yet, and no stack file to write the answer into.
  Say-Info "Headlamp needs an Entra tenant you administer, and the Azure CLI. This script asks about it when it writes your stack file (run on its own, with -Install); otherwise the stack file's `"install_headlamp`" says."
}
if ($headlamp) {
  if (Install-Tool $azureCli) {
    $tenant = (& az account show --query tenantId --output tsv 2>$null)
    if ($LASTEXITCODE -eq 0 -and $tenant) {
      Say-Ok "The Azure CLI is signed in. Headlamp's Entra applications will be made in tenant $tenant"
    } else {
      Say-Missing "The Azure CLI is not signed in:  az login --allow-no-subscriptions"
      Say-Info "Why: the setup makes Headlamp's two applications in your Entra tenant with it."
      Say-Info "Whose: the Azure CLI's own sign-in, kept by it on this PC. This script is not given it."
      Say-Info "Reach: whatever your account can do in that tenant. The setup makes the two applications and nothing else."
    }
  }
} elseif (-not $stackThere -and ($SkipHeadlamp -or ($Install -and $script:cdFull))) {
  Say-Ok "Headlamp is left out: nothing is needed from Azure"
}

# --- The stack file -----------------------------------------------------------
if ($repoRoot -and $script:cdFull) {
  Write-Host ""
  Write-Host "Stack file" -ForegroundColor Cyan
  Set-StackFile $repoRoot $script:cdFull $headlamp
} elseif ($repoRoot -and -not $standalone) {
  Write-Host ""
  Write-Host "Stack file" -ForegroundColor Cyan
  if ($stackThere) {
    $cloud = Get-StackValue $repoRoot 'cloud'
    if ($cloud -eq 'local') { Say-Ok "stacks/$Cluster.json is there, for a local cluster. Its CD repo: $(Get-StackValue $repoRoot 'cd_repo')" }
    else { Say-Missing "stacks/$Cluster.json has `"cloud`": `"$cloud`". A local cluster has no cloud: its stack file says `"cloud`": `"local`", with no AWS, Azure or Google Cloud settings (see stacks/example-k3s.json). Change it, commit and push." }
  } else {
    Say-Missing "There is no stacks/$Cluster.json. Copy stacks/example-k3s.json to it, set cd_repo to your CD repo (and `"install_headlamp`": false if you have no Entra tenant you administer), commit and push."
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
  Write-Host "Next, in Git Bash:"
  Write-Host "  cd $($repoRoot -replace '\\', '/')"
  if ($stackWritten) {
    Write-Host "  git add $stackWritten"
    Write-Host "  git commit -m `"$Cluster stack file`""
    Write-Host "  git push"
    Write-Host "Then follow examples/k3s/README.md from 'Fill the image cache'."
  } else {
    Write-Host "Then follow the steps in examples/k3s/README.md."
  }
  exit 0
}
Write-Host "$($problems.Count) thing(s) to put right:" -ForegroundColor Red
foreach ($p in $problems) { Write-Host "  - $p" }
Write-Host ""
if (-not $Install) {
  Write-Host "Run each command above, or let this script do it:  powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Install"
} else {
  Write-Host "Put them right, then run this again:  $rerunLine"
}
exit 1
