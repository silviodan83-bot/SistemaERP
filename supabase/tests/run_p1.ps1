# Aplica todas as migrações do zero num Postgres descartável e roda os testes P1.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
docker rm -f erp-p1-test 2>$null | Out-Null
docker run -d --name erp-p1-test -e POSTGRES_PASSWORD=pw postgres:15 | Out-Null
for ($i=0; $i -lt 30; $i++) { docker exec erp-p1-test pg_isready -U postgres 2>$null | Out-Null; if ($LASTEXITCODE -eq 0) { break }; Start-Sleep 1 }
Start-Sleep 2
function Run($file) {
  Write-Host "== $([IO.Path]::GetFileName($file))"
  Get-Content $file -Raw -Encoding UTF8 | docker exec -i erp-p1-test psql -U postgres -q -v ON_ERROR_STOP=1
  if ($LASTEXITCODE -ne 0) { throw "falhou: $file" }
}
Run "$root\supabase\tests\_stub_auth.sql"
Get-ChildItem "$root\supabase\migrations\*.sql" | Sort-Object Name | ForEach-Object { Run $_.FullName }
Write-Host "== Reaplicando todas as migracoes (teste de idempotencia)"
Get-ChildItem "$root\supabase\migrations\*.sql" | Sort-Object Name | ForEach-Object { Run $_.FullName }
Run "$root\supabase\tests\p1_isolamento.sql"
docker rm -f erp-p1-test | Out-Null
