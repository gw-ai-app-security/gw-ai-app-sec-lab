<#
.SYNOPSIS
  Course setup for Windows computers where you can't use the course container
  (for example the GW lab computers: no admin rights, no Docker, no WSL).

.DESCRIPTION
  Installs, for your Windows account only (no admin rights needed):
    - Python 3.12 with the same pinned packages as the course container (via uv);
    - Ollama (if missing) and the lab model, qwen3:4b-instruct;
    - Claude Code (the container's pinned version) and Git, which Claude Code needs on Windows;
    - the VS Code extensions the labs use (Claude Code, Python, Jupyter);
    - a current VS Code for your account, if the computer's own is too old;
    - three commands for later: course-check, course-setup-claude and course-code.
  Then it asks for your GW AI gateway keys, as course-setup-claude does in the container.

  Run it from PowerShell (not as administrator), in the folder where you saved it:
      powershell -ExecutionPolicy Bypass -File .\course-setup-windows.ps1

  Run it again at any time: it skips what's already installed.
      -Check   only report what's installed and working (same as: course-check)
      -Keys    only set or change your gateway keys (same as: course-setup-claude)
      -SkipModel   don't download the model now
#>
param(
    [switch]$Check,
    [switch]$Keys,
    [switch]$SkipModel,
    # For testing only. Students: leave these out and type the keys when asked, so they
    # don't end up in your PowerShell history.
    [string]$CourseKey,
    [string]$StudentKey
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is much faster without the progress bar

# ---- Versions: keep in step with the course image (Dockerfile and requirements.lock). ----
$ImageTag      = 'v1.1.2'                  # the image release whose packages this mirrors
$LockUrl       = "https://raw.githubusercontent.com/gw-ai-app-security/gw-ai-app-sec-lab/$ImageTag/requirements.lock"
$UvVersion     = '0.14.0'
$ClaudeVersion = '2.1.352'
$ExtClaude     = '2.1.358'
$LabModel      = 'qwen3:4b-instruct'
# Oldest VS Code the course's extensions are expected to work with. An older system-wide
# VS Code (lab computers had 1.102 in Dec 2026) is left alone, and a current per-user copy
# is installed next to it. Raise this when the pinned extensions need a newer VS Code.
$MinVSCode     = [version]'1.140'
$GatewayUrl    = 'https://api.aigateway.it.gwu.edu'

$UserHome   = $env:USERPROFILE
$Root       = Join-Path $UserHome 'gw-lab'
$Venv       = Join-Path $Root 'venv'
$VenvPython = Join-Path $Venv 'Scripts\python.exe'
$Bin        = Join-Path $Root 'bin'
$ClaudeDir  = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $UserHome '.claude' }
$LocalBin   = Join-Path $UserHome '.local\bin'   # where uv and Claude Code install themselves

function Say($text)  { Write-Host "`n== $text" -ForegroundColor Cyan }
function Ok($text)   { Write-Host "   OK   $text" -ForegroundColor Green }
function Warn($text) { Write-Host "   NOTE $text" -ForegroundColor Yellow }

# Environment variables and PATH entries for your account only (no admin), kept for new
# terminals and also applied to this one.
function Set-UserEnv($Name, $Value) {
    [Environment]::SetEnvironmentVariable($Name, $Value, 'User')
    Set-Item -Path "Env:$Name" -Value $Value
}
function Add-UserPath($Dir) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @(); if ($userPath) { $parts = $userPath.Split(';') | Where-Object { $_ } }
    if ($parts -notcontains $Dir) {
        [Environment]::SetEnvironmentVariable('Path', (@($Dir) + $parts) -join ';', 'User')
    }
    if (($env:Path.Split(';')) -notcontains $Dir) { $env:Path = "$Dir;$env:Path" }
}
function Find-Exe($Name, [string[]]$Candidates) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($c in $Candidates) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

function Get-OllamaHost {
    $h = if ($env:OLLAMA_HOST) { $env:OLLAMA_HOST } else { 'http://127.0.0.1:11434' }
    if ($h -notmatch '^https?://') { $h = "http://$h" }
    return $h.TrimEnd('/') -replace '0\.0\.0\.0', '127.0.0.1'
}
function Get-Json($Url) {
    try { return Invoke-RestMethod -Uri $Url -TimeoutSec 5 } catch { return $null }
}
function Find-Ollama {
    return Find-Exe 'ollama' @((Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'))
}

# VS Code: the per-user copy (installed by this script if needed) comes first, then any
# system-wide copy. Returns the path to its command-line tool, code.cmd.
$UserCode = Join-Path $env:LOCALAPPDATA 'Programs\Microsoft VS Code\bin\code.cmd'
function Get-CodeVersion($Code) {
    try { return [version]((& $Code --version 2>$null | Select-Object -First 1).Trim()) } catch { return $null }
}
function Find-Code {
    $found = @($UserCode, "$env:ProgramFiles\Microsoft VS Code\bin\code.cmd", "${env:ProgramFiles(x86)}\Microsoft VS Code\bin\code.cmd") |
             Where-Object { $_ -and (Test-Path $_) }
    $cmd = Get-Command 'code' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $found += $cmd.Source }
    foreach ($c in ($found | Select-Object -Unique)) {
        $v = Get-CodeVersion $c
        if ($v -and $v -ge $MinVSCode) { return $c }
    }
    return $null
}
$CourseExtensions = @('ms-python.python', 'ms-toolsai.jupyter', 'anthropic.claude-code')

# ------------------------------------------------------------------------------------------
# Gateway keys (the Windows version of course-setup-claude). Keys are shown as typed, so you
# can check them; they're saved only in Claude Code's own settings file, never in a lab folder.
# ------------------------------------------------------------------------------------------
function Set-Prop($Obj, $Name, $Value) {
    if ($Obj.PSObject.Properties[$Name]) { $Obj.$Name = $Value }
    else { $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}
function Set-GatewayKeys {
    Say 'GW AI gateway keys for Claude Code'
    $url = $GatewayUrl
    if (-not $CourseKey) { $typed = Read-Host "Gateway URL [$GatewayUrl]"; if ($typed) { $url = $typed.Trim() } }
    $course = $CourseKey;   if (-not $course)  { $course  = Read-Host 'Course key (shared by the class)' }
    $student = $StudentKey; if (-not $student) { $student = Read-Host 'Your student key (yours only; never share it)' }
    $course = ($course -replace '\s', ''); $student = ($student -replace '\s', '')
    if (-not $course -or -not $student) { throw 'Both keys are required.' }

    New-Item -ItemType Directory -Force -Path $ClaudeDir | Out-Null
    $path = Join-Path $ClaudeDir 'settings.json'
    $settings = $null
    if (Test-Path $path) { try { $settings = Get-Content $path -Raw | ConvertFrom-Json } catch { $settings = $null } }
    if (-not $settings) { $settings = [pscustomobject]@{} }
    if (-not $settings.PSObject.Properties['env']) { Set-Prop $settings 'env' ([pscustomobject]@{}) }
    $e = $settings.env
    $e.PSObject.Properties.Remove('ANTHROPIC_AUTH_TOKEN')
    Set-Prop $e 'ANTHROPIC_BASE_URL' $url
    Set-Prop $e 'ANTHROPIC_API_KEY' $course
    Set-Prop $e 'ANTHROPIC_CUSTOM_HEADERS' "x-api-key: $course`nx-student-key: $student"   # one header per line
    # The gateway's names for the course models (dashes, not dots: the dotted form gets a 400).
    Set-Prop $e 'ANTHROPIC_DEFAULT_OPUS_MODEL' 'claude-opus-5-5'
    Set-Prop $e 'ANTHROPIC_DEFAULT_SONNET_MODEL' 'claude-sonnet-5-5'
    Set-Prop $e 'ANTHROPIC_DEFAULT_HAIKU_MODEL' 'claude-haiku-5-5'
    # The GW gateway rejects Claude Code's pre-release request fields (context_management).
    Set-Prop $e 'CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS' '1'
    # Course defaults, the same as in the container: start on Haiku; Sonnet and opusplan
    # available; medium effort; no Ultracode; keep session logs for the term.
    Set-Prop $settings 'model' 'haiku'
    Set-Prop $settings 'availableModels' @('haiku', 'sonnet', 'opusplan')
    Set-Prop $settings 'enforceAvailableModels' $true
    Set-Prop $settings 'effortLevel' 'medium'
    Set-Prop $settings 'disableWorkflows' $true
    Set-Prop $settings 'cleanupPeriodDays' 180
    # UTF-8 without a byte-order mark (Windows PowerShell 5.1 adds one with -Encoding UTF8).
    [IO.File]::WriteAllText($path, ($settings | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    Ok "Saved to $path"
    Write-Host '   Check it works (on the GW network or VPN):  claude -p "Reply with the single word OK" --model haiku'
}

# ------------------------------------------------------------------------------------------
# course-check: what's installed and working. Prints no keys.
# ------------------------------------------------------------------------------------------
function Invoke-Check {
    Say 'Course setup check'
    if (Test-Path $VenvPython) {
        $v = & $VenvPython -c "import sys, ollama, pydantic, jupyterlab; print(sys.version.split()[0])" 2>$null
        if ($LASTEXITCODE -eq 0) { Ok "Python $v with the lab packages ($Venv)" } else { Warn "Python found, but the lab packages don't import. Run the setup again." }
    } else { Warn 'Course Python not installed. Run the setup.' }

    $h = Get-OllamaHost
    $ver = Get-Json "$h/api/version"
    if (-not $ver) {
        # Ollama doesn't restart by itself after a reboot or logout: start it if it's installed.
        $ollamaExe = Find-Ollama
        if ($ollamaExe) {
            Write-Host "   Ollama isn't running; starting it..."
            Start-Process -FilePath $ollamaExe -ArgumentList 'serve' -WindowStyle Hidden
            foreach ($i in 1..20) { $ver = Get-Json "$h/api/version"; if ($ver) { break }; Start-Sleep 1 }
        }
    }
    if ($ver) {
        Ok "Ollama $($ver.version) at $h"
        $tags = Get-Json "$h/api/tags"
        if ($tags -and ($tags.models | Where-Object { $_.name -eq $LabModel })) {
            Ok "Model $LabModel is downloaded"
            $ps = Get-Json "$h/api/ps"
            $m = $ps.models | Where-Object { $_.name -eq $LabModel } | Select-Object -First 1
            if ($m -and $m.size) { Ok ("Model loaded, {0:P0} on the GPU" -f ($m.size_vram / $m.size)) }
            else { Write-Host "   (the model isn't loaded right now; the first lab call loads it)" }
        } else { Warn "Model $LabModel not downloaded: ollama pull $LabModel" }
    } else { Warn "Ollama not reachable at $h. Start the Ollama app (or run: ollama serve), or check OLLAMA_HOST." }

    $code = Find-Code
    if ($code) {
        $have = @(& $code --list-extensions 2>$null)
        $missing = $CourseExtensions | Where-Object { $have -notcontains $_ }
        if ($missing) { Warn ("VS Code $(Get-CodeVersion $code) is missing extensions: " + ($missing -join ', ')) }
        else { Ok "VS Code $(Get-CodeVersion $code) with the course extensions (open it with: course-code .)" }
    } else { Warn "No VS Code $MinVSCode or newer. Run the setup to install a current one for your account." }

    $claude = Find-Exe 'claude' @((Join-Path $LocalBin 'claude.exe'))
    if ($claude) { Ok ("Claude Code " + ((& $claude --version 2>$null) -join ' ')) } else { Warn 'Claude Code not installed. Run the setup.' }
    if ($env:CLAUDE_CODE_GIT_BASH_PATH -and (Test-Path $env:CLAUDE_CODE_GIT_BASH_PATH)) { Ok "Git Bash for Claude Code: $env:CLAUDE_CODE_GIT_BASH_PATH" }
    elseif (Get-Command git -ErrorAction SilentlyContinue) { Ok 'Git found' } else { Warn 'Git not found (Claude Code needs Git Bash on Windows).' }

    $path = Join-Path $ClaudeDir 'settings.json'
    $set = $null; if (Test-Path $path) { try { $set = Get-Content $path -Raw | ConvertFrom-Json } catch { } }
    if ($set -and $set.env -and $set.env.ANTHROPIC_BASE_URL -and $set.env.ANTHROPIC_CUSTOM_HEADERS -match 'x-student-key') {
        Ok "Gateway set: $($set.env.ANTHROPIC_BASE_URL) (keys not shown)"
        try {
            Invoke-WebRequest -Uri $set.env.ANTHROPIC_BASE_URL -Method Head -TimeoutSec 5 -UseBasicParsing | Out-Null
            Ok 'Gateway reachable'
        } catch {
            if ($_.Exception.Response) { Ok 'Gateway reachable' }
            else { Warn 'Gateway not reachable: it only answers on the GW network or VPN.' }
        }
    } else { Warn 'Gateway keys not set: run course-setup-claude' }
}

if ($Check) { Invoke-Check; return }
if ($Keys)  { Set-GatewayKeys; return }

# ------------------------------------------------------------------------------------------
# Full setup
# ------------------------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Warn 'You are running as administrator. That works, but this setup is meant for a normal account.'
}
New-Item -ItemType Directory -Force -Path $Root, $Bin | Out-Null

# 1. Git (Claude Code on Windows runs its commands through Git Bash).
Say 'Git'
$git = Find-Exe 'git' @("$env:ProgramFiles\Git\cmd\git.exe", (Join-Path $UserHome 'scoop\shims\git.exe'))
if (-not $git) {
    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
        Write-Host '   Installing Scoop (a per-user installer) to get Git...'
        Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
        Invoke-RestMethod get.scoop.sh | Invoke-Expression
    }
    scoop install git
    $git = Find-Exe 'git' @((Join-Path $UserHome 'scoop\shims\git.exe'))
}
$bash = @("$env:ProgramFiles\Git\bin\bash.exe", (Join-Path $UserHome 'scoop\apps\git\current\bin\bash.exe'),
          (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe')) | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($bash) { Set-UserEnv 'CLAUDE_CODE_GIT_BASH_PATH' $bash; Ok "Git Bash: $bash" } else { Warn 'Git Bash not found; Claude Code may not start.' }

# 2. Python 3.12 and the course packages, with uv (pinned), exactly as the image installs them.
Say 'Python 3.12 and the lab packages (a few minutes the first time)'
$uv = Find-Exe 'uv' @((Join-Path $LocalBin 'uv.exe'))
if (-not $uv) {
    Invoke-RestMethod "https://astral.sh/uv/$UvVersion/install.ps1" | Invoke-Expression
    Add-UserPath $LocalBin
    $uv = Find-Exe 'uv' @((Join-Path $LocalBin 'uv.exe'))
}
if (-not (Test-Path $VenvPython)) { & $uv venv --python 3.12 $Venv; if ($LASTEXITCODE) { throw 'uv venv failed' } }
$lock = Join-Path $Root 'requirements.lock'
Invoke-WebRequest -Uri $LockUrl -OutFile $lock -UseBasicParsing
& $uv pip install --python $VenvPython --require-hashes -r $lock
if ($LASTEXITCODE) { throw 'Installing the lab packages failed' }
# A Jupyter kernel named for the course, so notebooks can pick it in VS Code or JupyterLab.
& $VenvPython -m ipykernel install --user --name gw-ai-app-sec --display-name 'Python 3 (course)' | Out-Null
Add-UserPath (Join-Path $Venv 'Scripts')
Ok "Python ready: $VenvPython"

# 3. Ollama and the lab model.
Say 'Ollama and the lab model'
$ollama = Find-Ollama
if (-not $ollama) {
    Write-Host '   Downloading the Ollama installer (installs for your account only)...'
    $setup = Join-Path $env:TEMP 'OllamaSetup.exe'
    Invoke-WebRequest -Uri 'https://ollama.com/download/OllamaSetup.exe' -OutFile $setup -UseBasicParsing
    Start-Process -FilePath $setup -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES' -Wait
    $ollama = Find-Ollama
    if (-not $ollama) { throw 'Ollama did not install. Install it from https://ollama.com/download and run this again.' }
    Add-UserPath (Split-Path $ollama)
}
$h = Get-OllamaHost
if (-not (Get-Json "$h/api/version")) {
    Write-Host '   Starting the Ollama server...'
    Start-Process -FilePath $ollama -ArgumentList 'serve' -WindowStyle Hidden
    foreach ($i in 1..20) { if (Get-Json "$h/api/version") { break }; Start-Sleep 1 }
}
if (Get-Json "$h/api/version") { Ok "Ollama running at $h" } else { Warn "Ollama isn't answering at $h. Start the Ollama app, then run: course-check" }
if (-not $SkipModel) {
    & $ollama pull $LabModel
    if ($LASTEXITCODE) { Warn "Model download failed; run later: ollama pull $LabModel" } else { Ok "Model $LabModel ready" }
}

# 4. Claude Code, the container's pinned version, with auto-update off.
Say 'Claude Code'
$claude = Find-Exe 'claude' @((Join-Path $LocalBin 'claude.exe'))
$have = if ($claude) { (& $claude --version 2>$null) -join ' ' } else { '' }
if ($have -notmatch [regex]::Escape($ClaudeVersion)) {
    & ([scriptblock]::Create((Invoke-RestMethod 'https://claude.ai/install.ps1'))) $ClaudeVersion
}
Add-UserPath $LocalBin
Set-UserEnv 'DISABLE_AUTOUPDATER' '1'
Set-UserEnv 'CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS' '1'
Ok 'Claude Code installed'

# 5. VS Code: a current one (per-user if the computer's is too old) and its extensions.
Say 'VS Code and its extensions'
$code = Find-Code
if (-not $code) {
    $old = Find-Exe 'code' @("$env:ProgramFiles\Microsoft VS Code\bin\code.cmd")
    if ($old) { Write-Host "   This computer's VS Code is $(Get-CodeVersion $old), older than $MinVSCode." }
    Write-Host '   Installing a current VS Code for your account only (no admin needed)...'
    $vsSetup = Join-Path $env:TEMP 'VSCodeUserSetup-x64.exe'
    Invoke-WebRequest -Uri 'https://update.code.visualstudio.com/latest/win32-x64-user/stable' -OutFile $vsSetup -UseBasicParsing
    Start-Process -FilePath $vsSetup -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', '/MERGETASKS=!runcode' -Wait
    $code = Find-Code
    if (-not $code) { throw 'Installing VS Code failed. Install the "User Installer, x64" from https://code.visualstudio.com/Download and run this again.' }
}
Ok "VS Code $(Get-CodeVersion $code): $code"
$failed = @()
foreach ($ext in $CourseExtensions) {
    $id = if ($ext -eq 'anthropic.claude-code') { "$ext@$ExtClaude" } else { $ext }
    $out = & $code --install-extension $id --force 2>&1
    if ($LASTEXITCODE -and $ext -eq 'anthropic.claude-code') { $out = & $code --install-extension $ext --force 2>&1 }   # pinned version unavailable: take the latest
    if ($LASTEXITCODE) { $failed += $ext; Write-Host ($out | Out-String).Trim() }
}
if ($failed) { Warn ("These extensions didn't install: " + ($failed -join ', ') + ". Install them in VS Code's Extensions view (Ctrl+Shift+X).") }
else { Ok 'Extensions: Python, Jupyter, Claude Code' }
# A command that always opens this VS Code (the Start menu may also show an older copy):
#   course-code .     opens the current folder
Set-Content -Path (Join-Path $Bin 'course-code.cmd') -Value "@`"$code`" %*" -Encoding ASCII
# ...and a desktop shortcut to it, named for the course so it can't be confused with an older copy.
$codeExe = Join-Path (Split-Path (Split-Path $code)) 'Code.exe'
if (Test-Path $codeExe) {
    $desktop = [Environment]::GetFolderPath('Desktop')   # follows OneDrive if the desktop is redirected
    $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $desktop 'VS Code (AI Applications Security).lnk'))
    $lnk.TargetPath = $codeExe
    $lnk.WorkingDirectory = $UserHome
    $lnk.Description = 'VS Code for the AI Applications Security labs'
    $lnk.Save()
    Ok 'Desktop shortcut: VS Code (AI Applications Security)'
}

# Tell VS Code where the course Python is, in your VS Code user settings on this computer:
# it only looks for Python environments in a few known places, and gw-lab isn't one of them.
# python.venvFolders makes it find gw-lab\venv; defaultInterpreterPath makes it the default.
$vsSettings = Join-Path $env:APPDATA 'Code\User\settings.json'
$vs = $null; $canEdit = $true
if (Test-Path $vsSettings) {
    $raw = Get-Content $vsSettings -Raw
    if ($raw -and $raw.Trim()) { try { $vs = $raw | ConvertFrom-Json } catch { $canEdit = $false } }
}
if ($canEdit) {
    if (-not $vs) { $vs = [pscustomobject]@{} }
    $folders = @()
    if ($vs.PSObject.Properties['python.venvFolders']) { $folders = @($vs.'python.venvFolders') }
    if ($folders -notcontains 'gw-lab') { $folders += 'gw-lab' }
    Set-Prop $vs 'python.venvFolders' $folders
    Set-Prop $vs 'python.defaultInterpreterPath' $VenvPython
    New-Item -ItemType Directory -Force -Path (Split-Path $vsSettings) | Out-Null
    [IO.File]::WriteAllText($vsSettings, ($vs | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    Ok 'VS Code will find the course Python (python.venvFolders)'
} else {
    Warn "Couldn't edit your VS Code settings (comments or a stray comma). In VS Code: Ctrl+Shift+P, Preferences: Open User Settings (JSON), and add these two lines inside the braces (no comma after the last line in the file):"
    Write-Host "     `"python.venvFolders`": [`"gw-lab`"],"
    Write-Host ("     `"python.defaultInterpreterPath`": `"" + ($VenvPython -replace '\\', '\\') + "`",")
}

# 6. The two course commands, for any later terminal: course-check and course-setup-claude.
$self = Join-Path $Root 'course-setup-windows.ps1'
if ($PSCommandPath -and ($PSCommandPath -ne $self)) { Copy-Item $PSCommandPath $self -Force }
$run = '@powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\gw-lab\course-setup-windows.ps1"'
Set-Content -Path (Join-Path $Bin 'course-check.cmd') -Value "$run -Check" -Encoding ASCII
Set-Content -Path (Join-Path $Bin 'course-setup-claude.cmd') -Value "$run -Keys" -Encoding ASCII
Add-UserPath $Bin
# Tells the lab notebooks they're running on this setup, not in the container.
Set-UserEnv 'GW_LAB_SETUP' 'windows'

# 7. Gateway keys (skipped if they're already set; change them later with course-setup-claude).
$settingsPath = Join-Path $ClaudeDir 'settings.json'
$hasKeys = $false
if (Test-Path $settingsPath) { try { $hasKeys = [bool]((Get-Content $settingsPath -Raw | ConvertFrom-Json).env.ANTHROPIC_CUSTOM_HEADERS -match 'x-student-key') } catch { } }
if (-not $hasKeys) { Set-GatewayKeys } else { Ok 'Gateway keys already set (change them with: course-setup-claude)' }

Invoke-Check
Write-Host "`nDone. Close and reopen VS Code (and any terminals) so they see the new settings." -ForegroundColor Cyan
Write-Host 'Then open VS Code from the desktop shortcut "VS Code (AI Applications Security)" (or type: course-code)'
Write-Host 'Open a lab folder (File > Open Folder), open its notebook, and pick the kernel "Python 3 (course)".'
