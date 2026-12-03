<#
  Levanta las piezas de la unificacion desde la carpeta de trabajo (ver armar.ps1):
    - API del Administrativo ........ http://localhost:5318
    - API del Deportivo (sin modificar) http://localhost:5319   (en un ambiente real no se publica: solo la usa el gateway)
    - Gateway (puerta del Deportivo) . http://localhost:5200
    - Con -ConFrontends: login unico y Portal Administrativo en http://localhost:4200
  Los logs quedan en la carpeta de trabajo (log_nuestro.txt, log_ellos.txt, log_gateway.txt, log_front.txt).
#>
param([string]$Destino = '', [switch]$ConFrontends)
if (-not $Destino) { $Destino = Join-Path $PSScriptRoot '..\trabajo' }
$Destino = (Resolve-Path $Destino).Path
$raiz = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$cfg = Get-Content (Join-Path $Destino 'config-gateway.json') -Raw | ConvertFrom-Json
$claveIntegracion = (Get-Content (Join-Path $Destino 'clave-integracion.txt') -Raw).Trim()
$dist = Join-Path $Destino 'ellos\FrontEnd\dist'
$carpetaFront = if (Test-Path $dist) { (Get-ChildItem $dist -Directory | Select-Object -First 1 | ForEach-Object { Join-Path $_.FullName 'browser' }) } else { '' }

& (Join-Path $PSScriptRoot 'detener.ps1') | Out-Null
$env:ASPNETCORE_ENVIRONMENT = 'Development'

# Administrativo. La credencial de sistema va por variable de entorno: en Development los user-secrets pisarian el appsettings.
$env:Integracion__ClienteDeportivo__Clave = $claveIntegracion
Start-Process dotnet -ArgumentList "run --project `"$Destino\nuestro\ApiGestion\ApiGestion.csproj`" --no-build --urls http://localhost:5318" `
    -RedirectStandardOutput "$Destino\log_nuestro.txt" -RedirectStandardError "$Destino\log_nuestro_err.txt" -WindowStyle Hidden
Remove-Item Env:\Integracion__ClienteDeportivo__Clave

# Deportivo, tal cual.
Start-Process dotnet -ArgumentList "run --project `"$Destino\ellos\BackEnd\CACC.API\CACC.API.csproj`" --no-build --urls http://localhost:5319" `
    -RedirectStandardOutput "$Destino\log_ellos.txt" -RedirectStandardError "$Destino\log_ellos_err.txt" -WindowStyle Hidden

# Gateway.
$env:JwtSettings__Key = $cfg.Jwt; $env:JwtSettings__Issuer = $cfg.Issuer; $env:JwtSettings__Audience = $cfg.Audience
$env:ConnectionStrings__DefaultConnection = $cfg.Conexion
$env:Gateway__AdministrativoApiUrl = 'http://localhost:5318'; $env:Gateway__DeportivoApiUrl = 'http://localhost:5319'
$env:Gateway__AdministrativoFrontUrl = 'http://localhost:4200'
$env:Gateway__ClaveIntegracion = $claveIntegracion
$env:Gateway__CarpetaFrontendDeportivo = $carpetaFront
Start-Process dotnet -ArgumentList "run --project `"$raiz\gateway\CaccGateway\CaccGateway.csproj`" --no-build --urls http://localhost:5200" `
    -RedirectStandardOutput "$Destino\log_gateway.txt" -RedirectStandardError "$Destino\log_gateway_err.txt" -WindowStyle Hidden
foreach ($v in 'JwtSettings__Key', 'JwtSettings__Issuer', 'JwtSettings__Audience', 'ConnectionStrings__DefaultConnection', 'Gateway__AdministrativoApiUrl', 'Gateway__DeportivoApiUrl', 'Gateway__AdministrativoFrontUrl', 'Gateway__ClaveIntegracion', 'Gateway__CarpetaFrontendDeportivo') { Remove-Item "Env:\$v" -ErrorAction SilentlyContinue }

$puertos = @(5318, 5319, 5200)
if ($ConFrontends) {
    # El login unico (Angular) con su proxy a la API del Administrativo de esta carpeta de trabajo.
    $proxy = Join-Path $Destino 'proxy.json'
    Set-Content $proxy '{ "/api": { "target": "http://localhost:5318", "changeOrigin": true } }' -Encoding ASCII
    Start-Process cmd -ArgumentList '/c', "npx ng serve --port 4200 --proxy-config `"$proxy`"" -WorkingDirectory "$Destino\nuestro\frontend-cacc" `
        -RedirectStandardOutput "$Destino\log_front.txt" -RedirectStandardError "$Destino\log_front_err.txt" -WindowStyle Hidden
    $puertos += 4200
}

Write-Host 'Esperando que arranquen...'
$limite = (Get-Date).AddSeconds(150)
do { Start-Sleep 2; $p = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in $puertos } | Select-Object -ExpandProperty LocalPort -Unique) } while ($p.Count -lt $puertos.Count -and (Get-Date) -lt $limite)
if ($p.Count -lt $puertos.Count) { Write-Host "No levantaron todas las piezas (abiertos: $($p -join ', '); esperados: $($puertos -join ', ')). Mira los logs en $Destino." -ForegroundColor Red; exit 1 }
Write-Host 'Administrativo: http://localhost:5318   |   Deportivo (interno): http://localhost:5319   |   Gateway: http://localhost:5200' -ForegroundColor Green
if ($ConFrontends) { Write-Host 'Entrar por el login unico: http://localhost:4200' -ForegroundColor Green }
