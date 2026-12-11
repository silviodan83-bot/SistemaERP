# Aplica todas as migrações do zero (2x para provar idempotência) num container isolado erp-p3-test e roda p1 + p3.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$cname = 'erp-p3-test'
docker rm -f $cname 2>$null | Out-Null
docker run -d --name $cname -e POSTGRES_PASSWORD=pw postgres:15 | Out-Null
try {
  for ($i=0; $i -lt 30; $i++) {
    docker exec $cname pg_isready -U postgres 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep 1
  }
  Start-Sleep 2
  function Run($file, [switch]$SingleTx) {
    Write-Host "== $([IO.Path]::GetFileName($file))"
    $args = @('exec', '-i', $cname, 'psql', '-U', 'postgres', '-q', '-v', 'ON_ERROR_STOP=1')
    if ($SingleTx) { $args += '-1' }
    Get-Content $file -Raw -Encoding UTF8 | & docker @args
    if ($LASTEXITCODE -ne 0) { throw "falhou: $file" }
  }
  Run "$root\supabase\tests\_stub_auth.sql"
  $migs = Get-ChildItem "$root\supabase\migrations\*.sql" | Where-Object { $_.Name -match '^(00\d|010)_' } | Sort-Object Name
  foreach ($m in $migs) { Run $m.FullName -SingleTx }
  Write-Host "== Reaplicando migracoes 000..010 (idempotencia)"
  foreach ($m in $migs) { Run $m.FullName -SingleTx }
  Run "$root\supabase\tests\p1_isolamento.sql"
  Run "$root\supabase\tests\p3_financeiro.sql"
} finally {
  docker rm -f $cname 2>$null | Out-Null
}
