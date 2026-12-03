<#
  Arma el entorno de prueba de la unificacion desde cero, SIN modificar el codigo de ninguno de los dos portales:
    1. copia el repo del Administrativo (nuestro) y un clon del repo del Deportivo (ellos, tal cual esta) a la carpeta de trabajo,
    2. crea la base de datos de prueba y carga las cuentas de prueba,
    3. escribe la configuracion (clave JWT compartida generada al azar, sin credenciales de correo),
    4. compila las dos APIs y el gateway (y, con -ConFrontends, los dos frontends).
  Con -Iniciar tambien lo levanta todo (Administrativo 5318, Deportivo 5319, gateway 5200 y, con -ConFrontends, el login unico en 4200).

  Uso:
    .\scripts\armar.ps1 -RepoNuestro "C:\...\Sistema Administrativo - CACC" -RepoEllos "C:\...\App-Club-Atletico-Camioneros" -Recrear -ConFrontends -Iniciar

  Requisitos: .NET SDK 9 o superior, sqlcmd y SQL Server local con autenticacion de Windows. Con -ConFrontends, tambien Node 20 o superior.
  La carpeta de trabajo (por defecto ..\trabajo) esta en .gitignore: se puede borrar cuando se quiera.
  Los repos originales NO se tocan: todo ocurre en la carpeta de trabajo y en la base de prueba.
#>
param(
    [Parameter(Mandatory)][string]$RepoNuestro,
    [Parameter(Mandatory)][string]$RepoEllos,
    [string]$Destino = '',
    [string]$Servidor = 'localhost',
    [string]$Base = 'ClubCamionerosUnificadaV2_Prueba',
    [switch]$Recrear,
    [switch]$Iniciar,
    # Compila tambien los dos frontends (para probar en el navegador): el login unico (Angular nuestro) y el del Deportivo (sin modificar).
    [switch]$ConFrontends,
    # Toma la seccion Email (SMTP) del appsettings.Development.json local de -RepoNuestro, para probar que los mails salgan de verdad.
    # Sin esto no hay credenciales de correo y los enlaces solo se escriben en el log.
    [switch]$ConCorreo
)
$ErrorActionPreference = 'Stop'
if (-not $Destino) { $Destino = Join-Path $PSScriptRoot '..\trabajo' }
$raiz = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

function Fallar($m) { Write-Host "ERROR: $m" -ForegroundColor Red; exit 1 }
function Paso($m) { Write-Host "`n== $m" -ForegroundColor Cyan }

# ---- 0. comprobaciones
if (-not (Test-Path (Join-Path $RepoNuestro 'ApiGestion\ApiGestion.csproj'))) { Fallar "No encuentro ApiGestion\ApiGestion.csproj en -RepoNuestro ($RepoNuestro)." }
if (-not (Test-Path (Join-Path $RepoNuestro 'ApiGestion\Controllers\IntegracionIngresosController.cs'))) {
    Fallar "El repo del Administrativo no trae el endpoint de ingresos (IntegracionIngresosController). Usa main despues de aceptar el PR 'Ingreso al club decidido por el Administrativo'."
}
if (-not (Test-Path (Join-Path $RepoEllos 'BackEnd\CACC.API\CACC.API.csproj'))) { Fallar "No encuentro BackEnd\CACC.API\CACC.API.csproj en -RepoEllos ($RepoEllos). Tiene que ser un clon del repo del Deportivo (se usa tal cual)." }
foreach ($c in 'dotnet', 'sqlcmd') { if (-not (Get-Command $c -ErrorAction SilentlyContinue)) { Fallar "Falta '$c' en el PATH." } }
if ($ConFrontends -and -not (Get-Command npm -ErrorAction SilentlyContinue)) { Fallar "Con -ConFrontends hace falta Node (npm) en el PATH." }

$versiones = Get-Content (Join-Path $raiz 'versiones.json') -Raw | ConvertFrom-Json
Write-Host "Versiones con las que se probo -> nuestro: $($versiones.nuestro.commit) | ellos: $($versiones.ellos.commit)"
Write-Host "Del Deportivo se usa el codigo que haya en -RepoEllos, sin cambios: si alguna prueba falla con otra version, esa version cambio un contrato."

New-Item -ItemType Directory -Force $Destino | Out-Null
$Destino = (Resolve-Path $Destino).Path
$marca = Join-Path $Destino '.cacc-unificacion'

# ---- 1. frenar todo y limpiar la carpeta de trabajo (solo si es nuestra)
& (Join-Path $PSScriptRoot 'detener.ps1') | Out-Null
if ((Get-ChildItem $Destino -Force | Measure-Object).Count -gt 0 -and -not (Test-Path $marca)) { Fallar "La carpeta $Destino no esta vacia y no es de este repo. Elegi otra con -Destino." }
Paso "Copiando los repos a $Destino"
foreach ($d in 'nuestro', 'ellos') { $p = Join-Path $Destino $d; if (Test-Path $p) { Remove-Item $p -Recurse -Force } }
Set-Content $marca 'carpeta de trabajo de cacc-unificacion (se puede borrar)'

function Copiar($origen, $destino, $extraXD = @()) {
    robocopy $origen $destino /E /XD bin obj node_modules .git .vs .angular dist .test-output @extraXD /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { Fallar "robocopy fallo copiando $origen" }
}
$n = Join-Path $Destino 'nuestro'
foreach ($d in 'ApiGestion', 'DaoLibrary', 'ServiceLibrary', 'EntityLibrary') { Copiar (Join-Path $RepoNuestro $d) (Join-Path $n $d) }
Copiar (Join-Path $RepoNuestro 'database\migrations') (Join-Path $n 'database\migrations')
foreach ($f in 'SistemaCamionerosBackend.slnx', 'global.json') { Copy-Item (Join-Path $RepoNuestro $f) $n -Force }
# el proyecto incrusta esta imagen del frontend en los correos
New-Item -ItemType Directory -Force (Join-Path $n 'frontend-cacc\public') | Out-Null
Copy-Item (Join-Path $RepoNuestro 'frontend-cacc\public\cacc-email-header.jpg') (Join-Path $n 'frontend-cacc\public') -Force
Remove-Item (Join-Path $n 'ApiGestion\appsettings.Development.json') -Force -ErrorAction SilentlyContinue   # trae credenciales reales
Copiar (Join-Path $RepoEllos 'BackEnd') (Join-Path $Destino 'ellos\BackEnd')
if ($ConFrontends) {
    Copiar (Join-Path $RepoNuestro 'frontend-cacc') (Join-Path $n 'frontend-cacc')
    Copiar (Join-Path $RepoEllos 'FrontEnd') (Join-Path $Destino 'ellos\FrontEnd')
}

# ---- 2. configuracion (clave JWT compartida, aleatoria por armado)
Paso "Escribiendo la configuracion"
$bytes = New-Object byte[] 48; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$clave = [Convert]::ToBase64String($bytes)
$cadena = "Server=$Servidor;Database=$Base;Trusted_Connection=True;TrustServerCertificate=True;"
$cfgNuestro = @{
    Jwt = @{ Key = $clave; Issuer = 'CACC-Unificado'; Audience = 'CACC-Unificado' }
    ConnectionStrings = @{ ConexionSQL = $cadena }
    Email = @{ PublicBaseUrl = 'http://localhost:4200'; LogResetLink = $true }
}
if ($ConCorreo) {
    $origen = Join-Path $RepoNuestro 'ApiGestion\appsettings.Development.json'
    if (-not (Test-Path $origen)) { Fallar "Con -ConCorreo hace falta $origen (tu configuracion local de desarrollo, con la seccion Email)." }
    $correo = (Get-Content $origen -Raw | ConvertFrom-Json).Email
    if (-not $correo -or -not $correo.SmtpHost) { Fallar "El appsettings.Development.json local no tiene la seccion Email con SmtpHost." }
    $email = @{}
    foreach ($campo in $correo.PSObject.Properties) { $email[$campo.Name] = $campo.Value }
    $email['PublicBaseUrl'] = 'http://localhost:4200'
    $email['LogResetLink'] = $false  # con true la API NO envia: solo escribe el enlace en el log (modo sin correo)
    $cfgNuestro.Email = $email
}
Set-Content (Join-Path $n 'ApiGestion\appsettings.Development.json') ($cfgNuestro | ConvertTo-Json -Depth 5) -Encoding UTF8
# La API del Deportivo solo necesita la base y la misma clave: no sabe nada del Administrativo (de eso se ocupa el gateway).
Set-Content (Join-Path $Destino 'ellos\BackEnd\CACC.API\appsettings.Development.json') (@{
    JwtSettings = @{ Key = $clave; Issuer = 'CACC-Unificado'; Audience = 'CACC-Unificado'; ExpirationMinutes = '60' }
    ConnectionStrings = @{ DefaultConnection = $cadena }
} | ConvertTo-Json -Depth 5) -Encoding UTF8
# Credencial de sistema entre el gateway y el Administrativo (HU-055): una clave al azar por armado, en la carpeta de trabajo (no se sube a git).
$bytesIntegracion = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytesIntegracion)
Set-Content (Join-Path $Destino 'clave-integracion.txt') ([Convert]::ToBase64String($bytesIntegracion)) -Encoding ASCII
# Lo que necesita el gateway (iniciar.ps1 lo pasa por variables de entorno).
Set-Content (Join-Path $Destino 'config-gateway.json') (@{ Jwt = $clave; Issuer = 'CACC-Unificado'; Audience = 'CACC-Unificado'; Conexion = $cadena } | ConvertTo-Json) -Encoding ASCII
if ($ConCorreo) { Write-Host "  Con correo real: la API envia los mails por SMTP con tu configuracion local (los enlaces tambien quedan en el log)." }
else { Write-Host "  Sin credenciales de correo: los enlaces de activacion se escriben en el log de la API." }

# ---- 3. base de datos
Paso "Creando la base $Base en $Servidor"
$existe = (sqlcmd -S $Servidor -E -C -h -1 -W -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name = N'$Base'") -join ''
if ($existe.Trim() -ne '0') {
    if (-not $Recrear) { Fallar "La base $Base ya existe. Usa -Recrear para borrarla y volver a crearla (es solo de prueba)." }
    sqlcmd -S $Servidor -E -C -b -Q "ALTER DATABASE [$Base] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$Base];"
    if ($LASTEXITCODE -ne 0) { Fallar "No pude borrar $Base." }
}
$sql = [IO.File]::ReadAllText((Join-Path $raiz 'base-de-datos\ClubCamioneros_unificada_v2_crear_base.sql')).Replace('ClubCamionerosUnificadaV2', $Base)
$tmp = Join-Path $Destino 'crear_base.sql'; [IO.File]::WriteAllText($tmp, $sql, (New-Object Text.UTF8Encoding($false)))
sqlcmd -S $Servidor -E -C -b -f 65001 -i $tmp | Out-Null
if ($LASTEXITCODE -ne 0) { Fallar "Fallo el script de la base." }
sqlcmd -S $Servidor -E -C -I -b -f 65001 -d $Base -i (Join-Path $raiz 'pruebas\seed_cuentas_prueba.sql') | Out-Null
if ($LASTEXITCODE -ne 0) { Fallar "Fallo la carga de las cuentas de prueba." }
Write-Host "  Base creada, con los catalogos y las cuentas de prueba. Las migraciones posteriores las aplica la API del Administrativo al arrancar."

# ---- 4. compilar
# Ejecuta un comando de consola (dotnet, npm, npx) sin que sus avisos por stderr corten el script; devuelve su codigo de salida.
function Correr($carpeta, [scriptblock]$comando) {
    Push-Location $carpeta
    try { $anterior = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; & $comando 2>&1 | Out-Null; return $LASTEXITCODE }
    finally { $ErrorActionPreference = $anterior; Pop-Location }
}
Paso "Compilando"
$piezas = @(
    @{ N = 'API del Administrativo'; C = $n; B = { dotnet build ApiGestion\ApiGestion.csproj -v q --nologo } },
    @{ N = 'API del Deportivo (sin modificar)'; C = (Join-Path $Destino 'ellos\BackEnd'); B = { dotnet build CACC.API\CACC.API.csproj -v q --nologo } },
    @{ N = 'Gateway'; C = (Join-Path $raiz 'gateway\CaccGateway'); B = { dotnet build -v q --nologo } }
)
foreach ($pieza in $piezas) {
    if ((Correr $pieza.C $pieza.B) -ne 0) { Fallar "No compilo: $($pieza.N)." }
    Write-Host "  OK  $($pieza.N)"
}
if ($ConFrontends) {
    Paso "Compilando el frontend del Deportivo (sin modificar) y preparando el del Administrativo"
    $dep = Join-Path $Destino 'ellos\FrontEnd'
    if ((Correr $dep { npm ci --no-audit --no-fund }) -ne 0) { Fallar "Fallo npm ci en el frontend del Deportivo." }
    if ((Correr $dep { npx ng build }) -ne 0) { Fallar "No compilo el frontend del Deportivo." }
    Write-Host "  OK  Frontend del Deportivo (sin modificar)"
    if ((Correr (Join-Path $n 'frontend-cacc') { npm ci --no-audit --no-fund }) -ne 0) { Fallar "Fallo npm ci en el frontend del Administrativo." }
    Write-Host "  OK  Frontend del Administrativo (dependencias)"
}

if ($Iniciar) { & (Join-Path $PSScriptRoot 'iniciar.ps1') -Destino $Destino -ConFrontends:$ConFrontends }
else { Write-Host "`nListo. Para levantar todo: .\scripts\iniciar.ps1$(if ($ConFrontends) { ' -ConFrontends' })   |   para probar: .\scripts\probar.ps1" -ForegroundColor Green }
