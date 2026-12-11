param(
    [Parameter(Position = 0)]
    [ValidateSet("init", "start", "stop", "status", "reset")]
    [string]$Command = "status"
)

$ErrorActionPreference = "Stop"

foreach ($dir in @("C:\Program Files\Docker\Docker\resources\bin", "C:\Program Files\nodejs")) {
    if ((Test-Path $dir) -and ($env:Path -notlike "*$dir*")) {
        $env:Path += ";$dir"
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $repoRoot
try {
    switch ($Command) {
        "init" {
            if (-not (Test-Path "supabase\config.toml")) {
                npx --yes supabase init
            } else {
                Write-Host "supabase\config.toml ja existe."
            }
        }
        "start" {
            if (-not (Test-Path "supabase\config.toml")) {
                npx --yes supabase init
            }
            npx --yes supabase start
        }
        "stop" {
            npx --yes supabase stop
        }
        "status" {
            npx --yes supabase status
        }
        "reset" {
            npx --yes supabase db reset
        }
    }
} finally {
    Pop-Location
}
