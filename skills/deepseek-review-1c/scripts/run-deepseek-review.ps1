param(
    [Parameter(Mandatory = $true)][string]$WorkDir,
    [Parameter(Mandatory = $true)][string]$PromptFile,
    [string]$OutFile,
    [string]$Model = 'deepseek-flash',
    [ValidateSet('off', 'low', 'high', 'max')][string]$Effort = 'high',
    [int]$TimeoutSec = 1800
)
# Read-only code review of 1C sources by DeepSeek Harness (dsh headless, DeepSeek account login).
# The agent may read any file, but the sandbox denies every write. The final answer goes to OutFile.
# Output in WorkDir: _review.md (default OutFile), _events.jsonl, _stderr.log, _account.patch.yml.
# Keep this file ASCII-only (PowerShell 5.1 reads it as ANSI).
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
$dsh = Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd'
if (-not (Test-Path $dsh)) { Write-Output "DeepSeek Harness CLI not found: $dsh"; exit 2 }
if (-not (Test-Path $PromptFile)) { Write-Output "PromptFile not found: $PromptFile"; exit 2 }
New-Item -ItemType Directory -Force $WorkDir | Out-Null
$WorkDir = (Resolve-Path $WorkDir).Path
if ($WorkDir -match '~\d') { Write-Output "WorkDir is a short 8.3 path: $WorkDir"; exit 2 }
if (-not $OutFile) { $OutFile = Join-Path $WorkDir '_review.md' }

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
"@
$patchFile = Join-Path $WorkDir '_account.patch.yml'
[IO.File]::WriteAllText($patchFile, $patch, $utf8)

# stdin must be UTF-8: re-encode the prompt (it may carry a BOM or come from another editor)
$promptIn = Join-Path $WorkDir '_prompt.stdin.md'
[IO.File]::WriteAllText($promptIn, [IO.File]::ReadAllText((Resolve-Path $PromptFile).Path, $utf8), $utf8)

$events = Join-Path $WorkDir '_events.jsonl'
$stderr = Join-Path $WorkDir '_stderr.log'
$argList = @('--profile', 'headless', '--patch', "`"$patchFile`"", '--permission-mode', 'read-only',
    '--approval-policy', 'never', '--json', '-')
$t0 = Get-Date
$p = Start-Process -FilePath $dsh -ArgumentList $argList -WorkingDirectory $WorkDir -NoNewWindow -PassThru `
    -RedirectStandardInput $promptIn -RedirectStandardOutput $events -RedirectStandardError $stderr
$null = $p.Handle  # without this ExitCode stays empty for Start-Process -PassThru
if (-not $p.WaitForExit($TimeoutSec * 1000)) {
    & taskkill.exe /T /F /PID $p.Id | Out-Null
    Write-Output "TIMEOUT after $TimeoutSec s, process tree killed"
    $code = 124
} else { $code = $p.ExitCode }

$final = ''; $reads = 0
if (Test-Path $events) {
    foreach ($l in [IO.File]::ReadAllLines($events, $utf8)) {
        if (-not $l.Trim()) { continue }
        try { $e = $l | ConvertFrom-Json } catch { continue }
        if ($e.type -eq 'tool_call') { $reads++ }
        if ($e.type -eq 'final') { $final = "$($e.text)" }
    }
}
$sec = [int]((Get-Date) - $t0).TotalSeconds
if (-not $final.Trim()) {
    Write-Output "NO ANSWER (exit $code, $sec s, tool calls $reads). stderr tail:"
    if (Test-Path $stderr) { Get-Content -Encoding UTF8 $stderr -Tail 20 }
    if ($code -eq 0) { $code = 3 }
    exit $code
}
[IO.File]::WriteAllText($OutFile, $final, $utf8)
Write-Output "OK exit $code, $sec s, tool calls $reads, answer: $OutFile"
exit $code
