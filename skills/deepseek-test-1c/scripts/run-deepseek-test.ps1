param(
    [string]$PromptFile,
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [string[]]$AddDir = @(),
    [string]$Model = 'deepseek-flash',
    [ValidateSet('off', 'low', 'high', 'max')][string]$Effort = 'max',
    [string]$TestpilotExe,
    [string]$TestpilotEnv,
    [switch]$Probe
)
# Runs a 1C functional test through DeepSeek Harness (dsh headless) + MCP 1c-testpilot.
# Output in WorkDir: status.txt (START / PREFLIGHT / TESTPILOT_CALLS / EXIT), events.jsonl, stderr.log,
# last_message.md, prompt.full.md, testpilot.patch.yml. Keep this file ASCII-only (PowerShell 5.1 reads it as ANSI).
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
$skillDir = Split-Path -Parent $PSScriptRoot
$dsh = Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd'
# 1c-testpilot location: parameter -> env TESTPILOT_EXE / TESTPILOT_ENV -> [mcp_servers.1c-testpilot] in
# ~/.codex/config.toml -> %USERPROFILE%\.local\bin\1c-testpilot.exe
$tpExe = $TestpilotExe; $tpEnv = $TestpilotEnv
if (-not $tpExe) { $tpExe = $env:TESTPILOT_EXE }
if (-not $tpEnv) { $tpEnv = $env:TESTPILOT_ENV }
$codexCfg = Join-Path $env:USERPROFILE '.codex\config.toml'
if ((-not $tpExe -or -not $tpEnv) -and (Test-Path $codexCfg)) {
    $toml = [IO.File]::ReadAllText($codexCfg)
    $m = [regex]::Match($toml, '(?ms)^\[mcp_servers\.1c-testpilot\]\s*$(.*?)(?=^\[)')
    if (-not $m.Success) { $m = [regex]::Match($toml, '(?ms)^\[mcp_servers\.1c-testpilot\]\s*$(.*)') }
    if ($m.Success) {
        $sec = $m.Groups[1].Value
        $c = [regex]::Match($sec, '(?m)^\s*command\s*=\s*["'']([^"'']+)["'']')
        if (-not $tpExe -and $c.Success) { $tpExe = $c.Groups[1].Value }
        $a = [regex]::Match($sec, '--env-file["'']\s*,\s*["'']([^"'']+)["'']')
        if (-not $tpEnv -and $a.Success) { $tpEnv = $a.Groups[1].Value }
    }
}
if (-not $tpExe) { $tpExe = Join-Path $env:USERPROFILE '.local\bin\1c-testpilot.exe' }
$tpExe = $tpExe -replace '\\', '/'
if ($tpEnv) { $tpEnv = $tpEnv -replace '\\', '/' }

New-Item -ItemType Directory -Force $WorkDir | Out-Null
$WorkDir = (Resolve-Path $WorkDir).Path
$status = Join-Path $WorkDir 'status.txt'
function Write-Status([string]$line) { [IO.File]::AppendAllText($status, $line + "`r`n", $utf8) }
[IO.File]::WriteAllText($status, "START $(Get-Date -Format s)`r`n", $utf8)

function Stop-Preflight([string]$why) { Write-Status "PREFLIGHT FAIL $why"; Write-Status 'EXIT 2'; Write-Output "PREFLIGHT FAIL $why"; exit 2 }
if ($WorkDir -match '~\d') { Stop-Preflight "WorkDir is a short 8.3 path: $WorkDir" }
if (-not (Test-Path $dsh)) { Stop-Preflight "DeepSeek Harness CLI not found: $dsh" }
if (-not (Test-Path $tpExe)) { Stop-Preflight "1c-testpilot not found: $tpExe" }
if (-not $Probe -and -not $PromptFile) { Stop-Preflight 'PromptFile is required without -Probe' }
if ($PromptFile -and -not (Test-Path $PromptFile)) { Stop-Preflight "PromptFile not found: $PromptFile" }

if ($tpEnv -and -not (Test-Path $tpEnv)) { Stop-Preflight "1c-testpilot env file not found: $tpEnv" }
$tpArgs = if ($tpEnv) { "'--env-file', '$tpEnv'" } else { '' }
Write-Status "TESTPILOT $tpExe ENV $tpEnv"

# Patch overlay: account login (headless disables it), model, MCP server. User profiles stay untouched.
$patch = @"
- id: authorization
  disabled: false
- id: deepseek-account
  disabled: false
- id: credentials
  disabled: false
- id: agent-default-model
  config:
    provider: deepseek-account
    model: $Model
    reasoningEffort: $Effort
- insert:
    - id: mcp-testpilot
      name: '@deepseek-ai/dsh-mcp-client'
      config:
        serverName: 1c-testpilot
        transport: stdio
        command: '$tpExe'
        args: [$tpArgs]
        env:
          TC1C_TRANSPORT: stdio
        toolCallTimeoutMs: 600000
        startupTimeoutMs: 120000
"@
$patchFile = Join-Path $WorkDir 'testpilot.patch.yml'
[IO.File]::WriteAllText($patchFile, $patch, $utf8)

$preamble = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'preamble.md'), $utf8)
if ($Probe) {
    $task = 'Call mcp__1c-testpilot__tc_session with action="list_profiles", print the raw answer and stop. Do nothing else.'
    $full = $task
} else {
    $full = $preamble + "`r`n" + [IO.File]::ReadAllText((Resolve-Path $PromptFile).Path, $utf8)
}
$promptOut = Join-Path $WorkDir 'prompt.full.md'
[IO.File]::WriteAllText($promptOut, $full, $utf8)

$argList = @('--profile', 'headless', '--patch', "`"$patchFile`"", '--approval-policy', 'never', '--json')
foreach ($d in $AddDir) { $argList += @('--add-dir', "`"$((Resolve-Path $d).Path)`"") }
$argList += '-'

$events = Join-Path $WorkDir 'events.jsonl'
$stderr = Join-Path $WorkDir 'stderr.log'
Write-Status "MODEL $Model EFFORT $Effort"
$p = Start-Process -FilePath $dsh -ArgumentList $argList -WorkingDirectory $WorkDir -NoNewWindow -PassThru `
    -RedirectStandardInput $promptOut -RedirectStandardOutput $events -RedirectStandardError $stderr
$null = $p.Handle  # without this ExitCode stays empty for Start-Process -PassThru
Write-Status "PID $($p.Id)"
$p.WaitForExit()
$code = $p.ExitCode

$calls = 0; $final = ''
foreach ($l in [IO.File]::ReadAllLines($events, $utf8)) {
    if (-not $l.Trim()) { continue }
    try { $e = $l | ConvertFrom-Json } catch { continue }
    if ($e.type -eq 'tool_call' -and "$($e.tool)" -like 'mcp__1c-testpilot__*') { $calls++ }
    if ($e.type -eq 'final') { $final = "$($e.text)" }
}
[IO.File]::WriteAllText((Join-Path $WorkDir 'last_message.md'), $final, $utf8)
Write-Status "TESTPILOT_CALLS $calls"
Write-Status "EXIT $code $(Get-Date -Format s)"
Write-Output "EXIT $code TESTPILOT_CALLS $calls"
exit $code
