<#
.SYNOPSIS
  Course setup for Windows computers where you can't use the course container
  (for example the GW lab computers: no admin rights, no Docker, no WSL).

.DESCRIPTION
  Installs, for your Windows account only (no admin rights needed):
    - Python 3.12 with the same pinned packages as the course container (via uv);
    - Ollama (if missing) and the lab model, qwen3:4b-instruct;
    - Claude Code (the container's pinned version) and Git, which Claude Code needs on Windows;
    - a course copy of VS Code (portable, in gw-lab\vscode) with the extensions the labs use
      (Claude Code, Python, Jupyter) and the course settings (Copilot and VS Code's built-in AI
      features off, autosave on, the course Python). Your own VS Code, if you have one, is not
      changed, and a desktop shortcut opens the course copy;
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

# The course VS Code: a portable copy in gw-lab\vscode. Its "data" folder holds its own
# settings and extensions, so it never touches (and isn't changed by) any other VS Code here.
$CodeDir      = Join-Path $Root 'vscode'
$CodeCmd      = Join-Path $CodeDir 'bin\code.cmd'
$CodeExe      = Join-Path $CodeDir 'Code.exe'
$CodeSettings = Join-Path $CodeDir 'data\user-data\User\settings.json'
function Get-CodeVersion {
    try { return [version]((& $CodeCmd --version 2>$null | Select-Object -First 1).Trim()) } catch { return $null }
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

    if (Test-Path $CodeCmd) {
        $have = @(& $CodeCmd --list-extensions 2>$null)
        $missing = $CourseExtensions | Where-Object { $have -notcontains $_ }
        if ($missing) { Warn ("Course VS Code $(Get-CodeVersion) is missing extensions: " + ($missing -join ', ') + '. Run the setup again.') }
        else { Ok "Course VS Code $(Get-CodeVersion) with the course extensions (desktop shortcut, or: course-code .)" }
        $cs = $null; try { $cs = Get-Content $CodeSettings -Raw | ConvertFrom-Json } catch { }
        if ($cs -and $cs.'chat.disableAIFeatures') { Ok 'Copilot and built-in AI features off in the course VS Code' }
        else { Warn 'Course VS Code settings missing or changed. Run the setup again.' }
    } else { Warn 'Course VS Code not installed. Run the setup.' }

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

# 5. The course VS Code: portable, current, with the course extensions and settings.
Say 'Course VS Code (separate from any VS Code you already use)'
if (-not (Test-Path $CodeExe)) {
    Write-Host '   Downloading VS Code (portable zip, about 150 MB)...'
    $zip = Join-Path $env:TEMP 'VSCode-win32-x64.zip'
    Invoke-WebRequest -Uri 'https://update.code.visualstudio.com/latest/win32-x64-archive/stable' -OutFile $zip -UseBasicParsing
    New-Item -ItemType Directory -Force -Path $CodeDir | Out-Null
    # Windows' own tar unpacks this zip much faster than Expand-Archive.
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (Test-Path $tar) { & $tar -xf $zip -C $CodeDir } else { Expand-Archive -Path $zip -DestinationPath $CodeDir -Force }
    Remove-Item $zip -ErrorAction SilentlyContinue
    if (-not (Test-Path $CodeExe)) { throw "Unpacking VS Code failed. Delete $CodeDir and run this again." }
}
# The data folder turns on portable mode: settings and extensions live inside gw-lab\vscode.
New-Item -ItemType Directory -Force -Path (Split-Path $CodeSettings) | Out-Null
Ok "Course VS Code $(Get-CodeVersion): $CodeDir"

# Its settings, owned by this script (rerunning it puts them back if changed).
$cs = $null
if (Test-Path $CodeSettings) { try { $cs = Get-Content $CodeSettings -Raw | ConvertFrom-Json } catch { $cs = $null } }
if (-not $cs) { $cs = [pscustomobject]@{} }
Set-Prop $cs 'chat.disableAIFeatures' $true            # Copilot and VS Code's built-in AI off: labs use Claude Code
Set-Prop $cs 'extensions.ignoreRecommendations' $true  # no prompts to install Copilot or other extensions
Set-Prop $cs 'files.autoSave' 'afterDelay'
Set-Prop $cs 'files.autoSaveDelay' 1000
Set-Prop $cs 'python.venvFolders' @('gw-lab')          # find the course Python...
Set-Prop $cs 'python.defaultInterpreterPath' $VenvPython   # ...and use it by default
Set-Prop $cs 'claudeCode.environmentVariables' @([pscustomobject]@{ name = 'CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS'; value = '1' })
[IO.File]::WriteAllText($CodeSettings, ($cs | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
Ok 'Settings: Copilot and built-in AI off, autosave on, course Python'

$failed = @()
foreach ($ext in $CourseExtensions) {
    $id = if ($ext -eq 'anthropic.claude-code') { "$ext@$ExtClaude" } else { $ext }
    $out = & $CodeCmd --install-extension $id --force 2>&1
    if ($LASTEXITCODE -and $ext -eq 'anthropic.claude-code') { $out = & $CodeCmd --install-extension $ext --force 2>&1 }   # pinned version unavailable: take the latest
    if ($LASTEXITCODE) { $failed += $ext; Write-Host ($out | Out-String).Trim() }
}
if ($failed) { Warn ("These extensions didn't install: " + ($failed -join ', ') + ". Install them in the course VS Code's Extensions view (Ctrl+Shift+X).") }
else { Ok 'Extensions: Python, Jupyter, Claude Code' }

# A command that opens the course VS Code (course-code . opens the current folder)...
Set-Content -Path (Join-Path $Bin 'course-code.cmd') -Value "@`"$CodeCmd`" %*" -Encoding ASCII
# ...and a desktop shortcut, named for the course so it can't be confused with another VS Code.
$desktop = [Environment]::GetFolderPath('Desktop')   # follows OneDrive if the desktop is redirected
$lnk = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $desktop 'VS Code (AI Applications Security).lnk'))
$lnk.TargetPath = $CodeExe
$lnk.WorkingDirectory = $UserHome
$lnk.Description = 'VS Code for the AI Applications Security labs'
$lnk.Save()
Ok 'Desktop shortcut: VS Code (AI Applications Security)'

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
Write-Host "`nDone. Close and reopen any terminals so they see the new settings." -ForegroundColor Cyan
Write-Host 'For labs, open VS Code from the desktop shortcut "VS Code (AI Applications Security)" (or type: course-code).'
Write-Host 'It is separate from any other VS Code on this computer, which keeps its own settings.'
Write-Host 'Open a lab folder (File > Open Folder), open its notebook, and pick the kernel "Python 3 (course)".'
