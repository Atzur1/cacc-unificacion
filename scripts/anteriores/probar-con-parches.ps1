<#
  Corre todas las pruebas contra las dos APIs ya levantadas (scripts\iniciar.ps1) y la base de prueba.
  Resultado de cada comprobacion:
    PASA  = funciona
    FALLA = error nuestro o de la base: hay que arreglarlo
    GAP   = problema CONOCIDO del codigo del otro equipo (ver docs\hallazgos-otro-equipo.md). No cuenta como falla;
            cuando el otro equipo aplique su parche, el GAP pasa solo a PASA.
  Termina con codigo 1 si hubo alguna FALLA.
#>
param(
    [string]$Servidor = 'localhost',
    [string]$Base = 'ClubCamionerosUnificadaV2_Prueba',
    [string]$Destino = '',
    [string]$Administrativo = 'http://localhost:5318',
    [string]$Deportivo = 'http://localhost:5319'
)
$ErrorActionPreference = 'Continue'
$raiz = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $Destino) { $Destino = Join-Path $PSScriptRoot '..\trabajo' }
$Destino = (Resolve-Path $Destino).Path
$A = $Administrativo; $B = $Deportivo; $PW = 'Camioneros.Test.2026!'
# Credencial de sistema de la API de integracion (HU-055). La genera armar.ps1 en trabajo\clave-integracion.txt y se pasa a las
# dos APIs por VARIABLE DE ENTORNO: en Development los user-secrets del Administrativo pisan appsettings.Development.json.
# Si el Administrativo todavia no exige la credencial, la variable simplemente se ignora.
$archivoClave = Join-Path $Destino 'clave-integracion.txt'
if (Test-Path $archivoClave) {
    $claveIntegracion = (Get-Content $archivoClave -Raw).Trim()
    $env:Integracion__ClienteDeportivo__Clave = $claveIntegracion
    $env:AdministrativoApi__ClaveIntegracion = $claveIntegracion
}
$res = New-Object System.Collections.Generic.List[object]

function Call($m, $url, $tok, $body) {
    $h = @{}; if ($tok) { $h['Authorization'] = "Bearer $tok" }
    # Las llamadas directas a la API de integracion llevan la credencial de sistema, como las del Deportivo (HU-055).
    if ($claveIntegracion -and $url -match '/api/(integracion/|estado-deuda)') { $h['X-Integration-Key'] = $claveIntegracion }
    try {
        $p = @{ Method = $m; Uri = $url; Headers = $h; UseBasicParsing = $true; TimeoutSec = 90 }
        if ($body) { $p.Body = ($body | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json; charset=utf-8' }
        $r = Invoke-WebRequest @p; return @{ s = [int]$r.StatusCode; b = [string]$r.Content }
    } catch {
        $s = 0; $b = ''
        if ($_.Exception.Response) { $s = [int]$_.Exception.Response.StatusCode; try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $b = $sr.ReadToEnd() } catch {} } else { $b = $_.Exception.Message }
        return @{ s = $s; b = $b }
    }
}
function SQ($q) { (sqlcmd -S $Servidor -E -C -I -h -1 -W -f 65001 -d $Base -Q "SET NOCOUNT ON; $q") -join ' ; ' }
function Corto($t, $n = 110) { if ($null -eq $t) { return '' }; $t = [string]$t; $t.Substring(0, [Math]::Min($n, $t.Length)) -replace '\s+', ' ' }
function Chk($g, $n, $ok, $d) { $res.Add([pscustomobject]@{ T = 'PASA'; G = $g; N = $n; Ok = [bool]$ok }) | Out-Null; $e = if ($ok) { 'PASA ' } else { 'FALLA' }; if (-not $ok) { $res[$res.Count - 1].T = 'FALLA' }; Write-Host ("{0} | {1} | {2} | {3}" -f $e, $g, $n, (Corto $d)) -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' }) }
function Gap($g, $n, $ok, $d) { $t = if ($ok) { 'PASA' } else { 'GAP' }; $res.Add([pscustomobject]@{ T = $t; G = $g; N = $n; Ok = [bool]$ok }) | Out-Null; $e = if ($ok) { 'PASA ' } else { 'GAP  ' }; Write-Host ("{0} | {1} | {2} | {3}" -f $e, $g, $n, (Corto $d)) -ForegroundColor $(if ($ok) { 'Green' } else { 'Yellow' }) }
function Login($dni, $clave = $PW) { $r = Call 'POST' "$A/api/auth/login" $null @{ username = $dni; password = $clave }; if ($r.s -eq 200) { return ($r.b | ConvertFrom-Json).token }; return $null }
function ReiniciarNuestro {
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'ApiGestion\.(csproj|dll|exe)' -and $_.Name -match '^(dotnet|ApiGestion)(\.exe)?$' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep 3
    $env:ASPNETCORE_ENVIRONMENT = 'Development'
    Start-Process dotnet -ArgumentList "run --project `"$Destino\nuestro\ApiGestion\ApiGestion.csproj`" --no-build --urls $A" -RedirectStandardOutput "$Destino\log_nuestro.txt" -RedirectStandardError "$Destino\log_nuestro_err.txt" -WindowStyle Hidden
    $limite = (Get-Date).AddSeconds(90)
    do { Start-Sleep 2; $listo = (Test-Path "$Destino\log_nuestro.txt") -and ((Get-Content "$Destino\log_nuestro.txt" -Raw -ErrorAction SilentlyContinue) -match 'Cuotas del mes') } while (-not $listo -and (Get-Date) -lt $limite)
}

# Las pruebas de la base consumen ids de las secuencias (los datos se revierten, los numeros no): se las deja en el maximo + 1.
function Secuencias {
    $mp = [int](SQ "SELECT ISNULL(MAX(PK_id_pago),0)+1 FROM PAGOS"); $mj = [int](SQ "SELECT ISNULL(MAX(PK_id_jugador),0)+1 FROM JUGADORES")
    sqlcmd -S $Servidor -E -C -I -d $Base -Q "ALTER SEQUENCE dbo.SEQ_PAGOS RESTART WITH $mp; ALTER SEQUENCE dbo.SEQ_JUGADORES RESTART WITH $mj;" | Out-Null
}
# ---- fechas del club (hora argentina)
$hoy = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'Argentina Standard Time').Date
$ultimo = if ($hoy.Day -ge 10) { Get-Date -Year $hoy.Year -Month $hoy.Month -Day 1 } else { (Get-Date -Year $hoy.Year -Month $hoy.Month -Day 1).AddMonths(-1) }
$ultimo = $ultimo.Date                    # ultimo periodo cuya cuota ya se emite
$p1 = $ultimo.AddMonths(-1); $p2 = $ultimo.AddMonths(-2)   # siempre vencidos hoy
$f = { param($d) $d.ToString('yyyy-MM-dd') }
Write-Host "Hoy (Argentina): $(& $f $hoy). Ultimo periodo emitible: $(& $f $ultimo). Periodos vencidos de prueba: $(& $f $p1) y $(& $f $p2).`n"

# ================= 0. LA BASE (con datos de prueba que se revierten)
Write-Host '--- 0. La base' -ForegroundColor Cyan
Secuencias
$salida = sqlcmd -S $Servidor -E -C -I -h -1 -W -f 65001 -d $Base -i (Join-Path $raiz 'pruebas\base-de-datos.sql') 2>&1
$fallos = @($salida | Where-Object { $_ -match 'FALLO|^Msg ' })
$oks = @($salida | Where-Object { $_ -match '^T\d+b? ok|^T\d' }).Count
Chk 'Base' 'restricciones, secuencias, historial de permanencias, vista de deuda y auditoria' ($fallos.Count -eq 0 -and $oks -ge 10 -and (($salida -join " ") -match "deuda=200000\.0+ vencidas=2")) "$oks verificaciones; $($fallos.Count) errores $($fallos -join ' ')"
Secuencias

# ================= 1. LOGIN UNICO Y PERMISOS
Write-Host '--- 1. Login unico y permisos' -ForegroundColor Cyan
$T = Login '20111222'; $TM = Login '30000003'; $TD = Login '30000004'
Chk 'Login' 'SuperAdmin entra por DNI' ($null -ne $T) ''
Chk 'Login' 'Medica (solo Deportivo) tambien entra con el mismo login' ($null -ne $TM) ''
Chk 'Login' 'Director Tecnico (solo Deportivo) entra' ($null -ne $TD) ''
$r = Call 'POST' "$A/api/auth/login" $null @{ username = '20111222'; password = 'incorrecta' }; Chk 'Login' 'contrasena incorrecta rechazada' ($r.s -eq 401) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/usuarios/candidatos" $T; Chk 'Permisos' 'SuperAdmin ve los candidatos a habilitar (Ana)' ($r.s -eq 200 -and $r.b -match 'Administrativa') "HTTP $($r.s) $($r.b)"
$r = Call 'GET' "$B/api/categorias" $T; Chk 'Permisos' 'el Deportivo acepta el token del Administrativo' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/usuarios/candidatos" $TM; Chk 'Permisos' 'la Medica NO entra al Administrativo' ($r.s -eq 403) "HTTP $($r.s)"
$r = Call 'GET' "$B/api/categorias" $TM; Chk 'Permisos' 'la Medica SI lee en el Deportivo' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'POST' "$B/api/jugadores" $TM @{ dni = '41999999'; nombre = 'X'; apellido = 'Y'; categoria = '3' }; Chk 'Permisos' 'la Medica no puede dar altas' ($r.s -eq 403) "HTTP $($r.s)"
$r = Call 'GET' "$B/api/categorias/3/jugadores" $TD; Chk 'Permisos' 'el DT lee su categoria' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'GET' "$B/api/categorias/5/jugadores" $TD; Chk 'Permisos' 'el DT no lee otra categoria' ($r.s -in 401, 403) "HTTP $($r.s)"

# ================= 2. FLUJO ENTRE LOS DOS SISTEMAS
Write-Host '--- 2. Flujo: alta en el Deportivo -> cuota y cobro en el Administrativo -> QR' -ForegroundColor Cyan
$s = Call 'POST' "$A/api/aranceles/simular" $T @{ genero = 'Masculino'; tipo = 'absoluto'; valor = 85000; vigenteDesde = (& $f $hoy) }; $sj = if ($s.s -eq 200) { $s.b | ConvertFrom-Json } else { $null }
$r = Call 'POST' "$A/api/aranceles/programar" $T @{ genero = 'Masculino'; tipo = 'absoluto'; valor = 85000; vigenteDesde = (& $f $hoy); huella = [string]$sj.huella; jugadoresConfirmados = [int]$sj.jugadores }; Chk 'Flujo' 'arancel masculino programado' ($r.s -eq 200) "HTTP $($r.s) $($r.b)"
$s = Call 'POST' "$A/api/aranceles/simular" $T @{ genero = 'Femenino'; tipo = 'absoluto'; valor = 70000; vigenteDesde = (& $f $hoy) }; $sj = if ($s.s -eq 200) { $s.b | ConvertFrom-Json } else { $null }
$r = Call 'POST' "$A/api/aranceles/programar" $T @{ genero = 'Femenino'; tipo = 'absoluto'; valor = 70000; vigenteDesde = (& $f $hoy); huella = [string]$sj.huella; jugadoresConfirmados = [int]$sj.jugadores }; Chk 'Flujo' 'arancel femenino programado' ($r.s -eq 200) "HTTP $($r.s)"
$alta = @{ dni = '41000001'; nombre = 'Juan'; apellido = 'Perez'; fechaNacimiento = '2010-05-05'; genero = 'Masculino'; categoria = '3'; posicion = 'Delantero'; clubOrigen = 'Club X'; aptoFisico = $true
    tutor = @{ dni = '20000001'; nombre = 'Marta'; apellido = 'Perez'; telefono = '3511234567'; email = 'marta@ejemplo.com'; parentesco = 'Madre' } }
$r = Call 'POST' "$B/api/jugadores" $T $alta; Chk 'Flujo' 'el Deportivo da de alta un jugador con tutor' ($r.s -in 200, 201) "HTTP $($r.s) $($r.b)"
$id = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona = j.FK_id_persona WHERE p.dni = '41000001'")
Chk 'Flujo' 'quedan creados jugador, historial de permanencia y vinculo con el tutor' ($id -gt 0 -and (SQ "SELECT CAST((SELECT COUNT(*) FROM JUGADORES_PERIODOS WHERE FK_id_jugador=$id) AS varchar)+'/'+CAST((SELECT COUNT(*) FROM JUGADORES_RESPONSABLES WHERE FK_id_jugador=$id) AS varchar)") -eq '1/1') "jugador #$id"
$r = Call 'GET' "$A/api/players/search?term=41000001" $T; Chk 'Flujo' 'el Administrativo encuentra al jugador cargado por el Deportivo' ($r.s -eq 200 -and $r.b -match 'Perez') "HTTP $($r.s)"
Chk 'Flujo' 'el alta del Deportivo guarda el genero y la categoria' ((SQ "SELECT genero+'/'+CAST(FK_id_categoria AS varchar) FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000001'") -eq 'Masculino/3') ''
# Genero y categoria son obligatorios: el servidor del Deportivo los exige (y la base los rechaza si faltan, venga de donde venga).
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000010'; nombre = 'Sin'; apellido = 'Genero'; fechaNacimiento = '2012-01-01'; categoria = '3' }; Chk 'Obligatorios' 'el Deportivo rechaza un alta sin genero' ($r.s -eq 400) "HTTP $($r.s) $($r.b)"
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000011'; nombre = 'Sin'; apellido = 'Categoria'; fechaNacimiento = '2012-01-01'; genero = 'Masculino' }; Chk 'Obligatorios' 'el Deportivo rechaza un alta sin categoria' ($r.s -eq 400) "HTTP $($r.s) $($r.b)"
Chk 'Obligatorios' 'ninguna de las altas incompletas dejo una persona o un jugador en la base' ((SQ "SELECT COUNT(*) FROM PERSONAS WHERE dni IN ('41000010','41000011')") -eq '0') ''
$antesDelGenerador = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id AND concepto='Cuota' AND fecha_vencimiento='$(& $f $ultimo)' AND estado=0 AND monto_final=85000")
if ($hoy.Day -ge 10) { Chk 'Cargos' 'el alta del Deportivo genera la cuota del mes al instante, sin esperar al generador' ($antesDelGenerador -eq 1) "cuotas=$antesDelGenerador" }
else { Chk 'Cargos' 'antes del dia 10 el alta no genera la cuota del mes (la recibe con la generacion mensual)' ($antesDelGenerador -eq 0) "cuotas=$antesDelGenerador" }
ReiniciarNuestro   # el generador de cuotas corre al iniciar y cada 6 horas
$T = Login '20111222'
$cuotas = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id AND concepto='Cuota' AND fecha_vencimiento='$(& $f $ultimo)' AND estado=0 AND monto_final=85000")
if ($hoy.Day -ge 10) { Chk 'Flujo' 'el generador emite la cuota del mes ($85.000) del jugador cargado por el Deportivo' ($cuotas -eq 1) "cuotas=$cuotas" }
else { Chk 'Flujo' 'antes del dia 10 no se emite la cuota del mes en curso (regla del club)' ($cuotas -eq 0) "cuotas=$cuotas" }
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json
Chk 'QR' 'al dia: acceso permitido y asistencia registrada' ($r.s -eq 200 -and $j.accesoPermitido -and $j.estado -eq 'habilitado' -and $j.asistenciaRegistrada) "estado=$($j.estado) $($j.mensaje)"
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json; Chk 'QR' 'segundo escaneo del dia: ya registrada' ($j.yaRegistrada) $j.mensaje
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($id,85000,85000,'$(& $f $p1)',0,'Cuota'),($id,85000,85000,'$(& $f $p2)',0,'Cuota')" | Out-Null
SQ "DELETE FROM ASISTENCIAS WHERE FK_id_jugador=$id" | Out-Null
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json
Chk 'QR' '2 cuotas vencidas: inhabilitado, acceso denegado' ($j.estado -eq 'inhabilitado' -and -not $j.accesoPermitido) "estado=$($j.estado) $($j.mensaje)"
$idPago = [int](SQ "SELECT PK_id_pago FROM PAGOS WHERE FK_id_jugador=$id AND fecha_vencimiento='$(& $f $p2)' AND estado=0")
$r = Call 'POST' "$A/api/pagos/cobro" $T @{ idJugador = $id; idsPago = @($idPago); metodoPago = 'Efectivo' }; Chk 'Flujo' 'se cobra la cuota mas vieja en el Administrativo' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json
Chk 'QR' 'tras el cobro queda 1 vencida: permitido (solo entrenamientos)' ($j.estado -eq 'solo_entrenamientos' -and $j.accesoPermitido) "estado=$($j.estado) $($j.mensaje)"
# Deudas y Morosidad muestra el estado que calcula el backend: el mismo que informa la API de integracion (HU-028)
$rEstado = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $T; $estadoApi = if ($rEstado.s -eq 200) { ($rEstado.b | ConvertFrom-Json).estado } else { $null }
$rCuentas = Call 'GET' "$A/api/pagos/player-accounts?onlyDebtors=true" $T; $cuenta = if ($rCuentas.s -eq 200) { @($rCuentas.b | ConvertFrom-Json) | Where-Object { $_.playerId -eq $id } | Select-Object -First 1 } else { $null }
$rPend = Call 'GET' "$A/api/pagos/pendientes" $T; $pend = if ($rPend.s -eq 200) { @($rPend.b | ConvertFrom-Json) | Where-Object { $_.idJugador -eq $id } | Select-Object -First 1 } else { $null }
Chk 'Estado deportivo' 'la pantalla (cuentas de jugadores) muestra el mismo estado que la API de integracion' ($estadoApi -eq 'solo_entrenamientos' -and $cuenta.sportStatus -eq $estadoApi) "api=$estadoApi pantalla=$($cuenta.sportStatus)"
Chk 'Estado deportivo' 'la pantalla (pendientes de cobro) muestra el mismo estado que la API de integracion' ($pend.estadoDeportivo -eq $estadoApi) "api=$estadoApi pendientes=$($pend.estadoDeportivo)"
Chk 'QR' 'la respuesta del QR no lleva montos ni cuotas (privacidad)' ((($j.PSObject.Properties.Name -join ',') -notmatch 'deuda|cuota|monto|importe|saldo') -and ($j.PSObject.Properties.Value | Where-Object { $_ -is [decimal] -or $_ -is [double] -or $_ -is [int] }).Count -eq 0) ($j.PSObject.Properties.Name -join ',')
$r = Call 'POST' "$A/api/jugadores/$id/baja" $T @{ fecha = (& $f $hoy) }; Chk 'Flujo' 'baja del jugador desde el Administrativo' ($r.s -eq 200) "HTTP $($r.s)"
Chk 'Flujo' 'la baja marca activo=0 y cierra el periodo de permanencia' ((SQ "SELECT CAST(activo AS varchar)+'/'+CAST((SELECT COUNT(*) FROM JUGADORES_PERIODOS WHERE FK_id_jugador=$id AND fecha_baja IS NOT NULL) AS varchar) FROM JUGADORES WHERE PK_id_jugador=$id") -eq '0/1') ''
$r = Call 'GET' "$B/api/jugadores" $T; Chk 'Bajas' 'el listado del Deportivo no muestra a los jugadores dados de baja' ($r.b -notmatch '41000001') "HTTP $($r.s)"
SQ "DELETE FROM ASISTENCIAS WHERE FK_id_jugador=$id" | Out-Null
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json; Chk 'Bajas' 'el QR no deja entrar a un jugador dado de baja' (-not $j.accesoPermitido) "accesoPermitido=$($j.accesoPermitido) $($j.mensaje)"
$r = Call 'POST' "$A/api/jugadores/$id/reactivar" $T; Chk 'Flujo' 'reingreso desde el Administrativo' ($r.s -eq 200) "HTTP $($r.s)"
Chk 'Flujo' 'el reingreso abre un periodo nuevo y conserva el anterior' ((SQ "SELECT CAST((SELECT COUNT(*) FROM JUGADORES_PERIODOS WHERE FK_id_jugador=$id) AS varchar)+'/'+CAST((SELECT COUNT(*) FROM JUGADORES_PERIODOS WHERE FK_id_jugador=$id AND fecha_baja IS NULL) AS varchar)") -eq '2/1') ''
Chk 'Auditoria' 'lo que escribe el Deportivo queda con responsable' ([int](SQ "SELECT COUNT(*) FROM AUDITORIA_CAMBIOS WHERE entidad='JUGADORES' AND accion='INSERT' AND id_entidad='$id' AND id_usuario IS NOT NULL") -ge 1) 'alta de jugador por el Deportivo'
Chk 'Auditoria' 'lo que escribe el Administrativo queda con responsable' ([int](SQ "SELECT COUNT(*) FROM AUDITORIA_CAMBIOS WHERE entidad='PAGOS' AND accion='UPDATE' AND id_usuario IS NOT NULL") -ge 1) 'cobro'

# ================= 2b. API DE ESTADO DE DEUDA (la fuente que el Deportivo va a consultar)
Write-Host '--- 2b. API de estado de deuda' -ForegroundColor Cyan
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $T; $e = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'EstadoDeuda' 'consulta por DNI' ($r.s -eq 200 -and $e.estado -eq 'solo_entrenamientos' -and $e.accesoPermitido) "HTTP $($r.s) $($r.b)"
$vista = SQ "SELECT CAST(cantidad_cuotas_vencidas AS varchar)+'/'+CAST(CAST(deuda_total AS int) AS varchar) FROM VISTA_ESTADO_DEUDA WHERE FK_id_jugador=$id"
Chk 'EstadoDeuda' 'la API coincide con la vista provisoria (mismo estado, sin exponer el calculo)' ($null -ne $e -and ($e.estado -eq $(if ([int]($vista -split '/')[0] -ge 2) { 'inhabilitado' } elseif ([int]($vista -split '/')[0] -eq 1) { 'solo_entrenamientos' } else { 'habilitado' }))) "API=$($e.estado) vista=$vista"
Chk 'EstadoDeuda' 'la respuesta solo trae el estado: ni montos ni cuotas' ((($e.PSObject.Properties.Name | Sort-Object) -join ',') -eq 'accesoPermitido,dni,estado,fechaBaja,idJugador') ((($e.PSObject.Properties.Name | Sort-Object) -join ','))
$r = Call 'GET' "$A/api/estado-deuda/dni/41000001" $T; Chk 'EstadoDeuda' 'la ruta anterior (sin version) sigue funcionando como alias' ($r.s -eq 200 -and $r.b -match 'solo_entrenamientos') "HTTP $($r.s)"
$r = Call 'GET' "$A/swagger/integracion-v1/swagger.json" $null; Chk 'Contrato' 'el contrato OpenAPI v1 esta publicado y solo trae las rutas de integracion' ($r.s -eq 200 -and $r.b -match 'integracion/v1/estado-deuda/dni' -and $r.b -notmatch '/api/pagos' -and $r.b -match 'bearer') "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41.000.001" $T; Chk 'EstadoDeuda' 'acepta el DNI con puntos' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/10000001" $T; Chk 'EstadoDeuda' 'DNI que no es de un jugador: 404' ($r.s -eq 404) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/abc" $T; Chk 'EstadoDeuda' 'DNI invalido: 400' ($r.s -eq 400) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/integracion/v1/estado-deuda/lote" $T @{ dnis = @('41.000.001', '10000001', 'xx') }; $l = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'EstadoDeuda' 'consulta por lote separa encontrados y no encontrados' ($r.s -eq 200 -and @($l.items).Count -eq 1 -and @($l.noEncontrados).Count -eq 2) "HTTP $($r.s) $($r.b)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $null; Chk 'EstadoDeuda' 'sin token: 401' ($r.s -eq 401) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $TM; Chk 'EstadoDeuda' 'la Medica (solo Deportivo) puede consultar con su token' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $TD; Chk 'EstadoDeuda' 'el DT de la categoria del jugador (3) puede consultar' ($r.s -eq 200) "HTTP $($r.s)"
# ================= 2c. INSCRIPCION POR GENERO (las mujeres hoy no pagan; el club puede empezar a cobrarla)
Write-Host '--- 2c. Inscripcion por genero' -ForegroundColor Cyan
$alta = { param($dni, $genero) Call 'POST' "$A/api/players" $T @{ firstName = 'Prueba'; lastName = "Insc$dni"; dni = $dni; birthDate = '2012-03-03'; gender = $genero; categoryId = 3 } }
$r = & $alta '42000001' 'Masculino'; Chk 'Inscripcion' 'sin arancel masculino vigente no hay alta de varones' ($r.s -ge 400 -and $r.s -lt 500) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/enrollmentfees" $T @{ gender = 'Masculino'; amount = 70000; startDate = (& $f $hoy) }; Chk 'Inscripcion' 'se programa la inscripcion masculina' ($r.s -eq 201) "HTTP $($r.s) $($r.b)"
$r = & $alta '42000002' 'Femenino'; $j = if ($r.s -eq 201) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Inscripcion' 'una mujer sin arancel femenino se da de alta sin inscripcion' ($r.s -eq 201 -and $null -eq $j.enrollmentFeeAmount) "HTTP $($r.s) inscripcion=$($j.enrollmentFeeAmount)"
$r = Call 'POST' "$A/api/enrollmentfees" $T @{ gender = 'Femenino'; amount = 30000; startDate = (& $f $hoy) }; Chk 'Inscripcion' 'el mismo dia se programa tambien la femenina (cada genero tiene su historia)' ($r.s -eq 201) "HTTP $($r.s) $($r.b)"
$r = Call 'POST' "$A/api/enrollmentfees" $T @{ gender = 'Femenino'; amount = 31000; startDate = (& $f $hoy) }; Chk 'Inscripcion' 'no se repite un arancel del mismo genero el mismo dia' ($r.s -eq 400) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/enrollmentfees" $T @{ amount = 31000; startDate = (& $f $hoy.AddDays(1)) }; Chk 'Inscripcion' 'el genero es obligatorio' ($r.s -eq 400) "HTTP $($r.s)"
$r = & $alta '42000003' 'Femenino'; $j = if ($r.s -eq 201) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Inscripcion' 'con arancel femenino vigente, la alta de una mujer paga la inscripcion femenina ($30.000)' ($r.s -eq 201 -and $j.enrollmentFeeAmount -eq 30000) "HTTP $($r.s) inscripcion=$($j.enrollmentFeeAmount)"
$r = & $alta '42000004' 'Masculino'; $j = if ($r.s -eq 201) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Inscripcion' 'la alta de un varon sigue pagando la inscripcion masculina ($70.000)' ($r.s -eq 201 -and $j.enrollmentFeeAmount -eq 70000) "HTTP $($r.s) inscripcion=$($j.enrollmentFeeAmount)"
$r = Call 'GET' "$A/api/enrollmentfees" $T; $lista = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { @() }
Chk 'Inscripcion' 'el historial trae el genero de cada arancel' ($r.s -eq 200 -and @($lista | Where-Object { $_.gender -eq 'Femenino' }).Count -ge 1 -and @($lista | Where-Object { $_.gender -eq 'Masculino' }).Count -ge 1) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/enrollmentfees/current?gender=Femenino" $T; Chk 'Inscripcion' 'consulta del arancel vigente por genero' ($r.s -eq 200 -and ($r.b | ConvertFrom-Json).amount -eq 30000) "HTTP $($r.s)"
# $0 = deja de cobrarse: se programa para manana y hoy sigue vigente el de $30.000
$r = Call 'POST' "$A/api/enrollmentfees" $T @{ gender = 'Femenino'; amount = 0; startDate = (& $f $hoy.AddDays(1)) }; Chk 'Inscripcion' 'se puede programar $0 (ese genero deja de pagar inscripcion)' ($r.s -eq 201) "HTTP $($r.s) $($r.b)"
# --- Altas desde el Deportivo: el Administrativo genera la inscripcion y la cuota (opcion A del contrato v1)
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000020'; nombre = 'Cargos'; apellido = 'Varon'; fechaNacimiento = '2012-03-03'; genero = 'Masculino'; categoria = '3'; posicion = 'Defensor' }; $cv = if ($r.s -eq 201) { $r.b | ConvertFrom-Json } else { $null }
$idV = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000020'")
Chk 'Cargos' 'el alta de un varon desde el Deportivo genera su inscripcion masculina ($70.000)' ($r.s -eq 201 -and $cv.cargosGenerados -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idV AND concepto='Inscripcion' AND estado=0 AND monto_final=70000") -eq 1) "HTTP $($r.s)"
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000021'; nombre = 'Cargos'; apellido = 'Mujer'; fechaNacimiento = '2012-03-04'; genero = 'Femenino'; categoria = '3'; posicion = 'Defensor' }
$idM = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000021'")
Chk 'Cargos' 'el alta de una mujer desde el Deportivo genera la inscripcion femenina vigente ($30.000)' ($r.s -eq 201 -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idM AND concepto='Inscripcion' AND estado=0 AND monto_final=30000") -eq 1) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/integracion/v1/jugadores/$idV/cargos-alta" $T; $x = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Cargos' 'avisar dos veces no duplica nada' ($r.s -eq 200 -and -not $x.inscripcionGenerada -and -not $x.cuotaGenerada -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idV AND concepto='Inscripcion'") -eq 1 -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idV AND concepto='Cuota'") -le 1) "HTTP $($r.s) $($r.b)"
Chk 'Cargos' 'la respuesta dice solo si se genero cada cargo, nunca montos' ((($x.PSObject.Properties.Name | Sort-Object) -join ',') -eq 'cuotaGenerada,idJugador,inscripcionGenerada') (($x.PSObject.Properties.Name | Sort-Object) -join ',')
$r = Call 'POST' "$A/api/integracion/v1/jugadores/$idV/cargos-alta" $TM; Chk 'Cargos' 'la Medica no puede pedir cargos de alta: 403' ($r.s -eq 403) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/integracion/v1/jugadores/999999/cargos-alta" $T; Chk 'Cargos' 'un jugador que no existe: 404 con mensaje (no confundible con una ruta inexistente)' ($r.s -eq 404 -and $r.b -match 'mensaje') "HTTP $($r.s) $($r.b)"
$r = Call 'POST' "$A/api/integracion/v1/jugadores/$idV/cargos-alta" $null; Chk 'Cargos' 'sin token: 401' ($r.s -eq 401) "HTTP $($r.s)"
# --- Nombres y apellidos: los dos portales los guardan igual (primera letra de cada palabra en mayuscula), vengan como vengan
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000022'; nombre = 'LUCIA DE LOS ANGELES'; apellido = 'gomez'; fechaNacimiento = '2012-03-05'; genero = 'Femenino'; categoria = '3'; posicion = 'Defensor' }
Chk 'Nombres' 'el Deportivo guarda "LUCIA DE LOS ANGELES" / "gomez" como "Lucia de los Angeles" / "Gomez"' ($r.s -eq 201 -and (SQ "SELECT nombre+'/'+apellido FROM PERSONAS WHERE dni='41000022'") -eq 'Lucia de los Angeles/Gomez') (SQ "SELECT nombre+'/'+apellido FROM PERSONAS WHERE dni='41000022'")
$r = Call 'POST' "$A/api/players" $T @{ firstName = 'JUAN CARLOS'; lastName = 'mcdonald-PEREZ'; dni = '42000005'; birthDate = '2012-03-03'; gender = 'Masculino'; categoryId = 3 }
Chk 'Nombres' 'el Administrativo guarda "JUAN CARLOS" / "mcdonald-PEREZ" como "Juan Carlos" / "McDonald-Perez"' ($r.s -eq 201 -and (SQ "SELECT nombre+'/'+apellido FROM PERSONAS WHERE dni='42000005'") -eq 'Juan Carlos/McDonald-Perez') (SQ "SELECT nombre+'/'+apellido FROM PERSONAS WHERE dni='42000005'")
# --- Inscripcion programada: quien entro con la inscripcion ya cargada y todavia no la tiene, la paga el dia que rige (la genera el proceso automatico)
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000023'; nombre = 'Programada'; apellido = 'Mujer'; fechaNacimiento = '2012-03-06'; genero = 'Femenino'; categoria = '3'; posicion = 'Defensor' }
$idP = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000023'")
$idA = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000021'")
# Se simula que entro cuando la inscripcion todavia no tenia efecto: sin inscripcion, alta 3 dias atras y la inscripcion vigente cargada hace 10 dias.
SQ "DELETE FROM PAGOS WHERE FK_id_jugador=$idP AND concepto='Inscripcion'; UPDATE JUGADORES SET fecha_alta='$(& $f $hoy.AddDays(-3))' WHERE PK_id_jugador=$idP; UPDATE JUGADORES SET fecha_alta='$(& $f $hoy.AddDays(-30))' WHERE PK_id_jugador=$idA; DELETE FROM PAGOS WHERE FK_id_jugador=$idA AND concepto='Inscripcion'; UPDATE ac SET fecha_utc = DATEADD(DAY,-10,fecha_utc) FROM AUDITORIA_CAMBIOS ac WHERE ac.entidad=N'ARANCELES_INSCRIPCION' AND ac.accion='INSERT' AND ac.id_entidad IN (SELECT CONVERT(NVARCHAR(128),PK_id_arancel_inscripcion) FROM ARANCELES_INSCRIPCION WHERE genero='Femenino' AND monto=30000)" | Out-Null
ReiniciarNuestro   # el proceso automatico corre al iniciar
$T = Login '20111222'; Start-Sleep 2
Chk 'Inscripcion programada' 'quien entro con la inscripcion ya cargada recibe la inscripcion femenina ($30.000) pendiente' ([int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idP AND concepto='Inscripcion' AND estado=0 AND monto_final=30000 AND fecha_vencimiento='$(& $f $hoy)'") -eq 1) ''
Chk 'Inscripcion programada' 'quien ya estaba antes de que se cargara la inscripcion no recibe ningun cobro' ([int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idA AND concepto='Inscripcion'") -eq 0) ''
ReiniciarNuestro
$T = Login '20111222'; Start-Sleep 2
Chk 'Inscripcion programada' 'repetir el proceso no duplica la inscripcion' ([int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idP AND concepto='Inscripcion'") -eq 1) ''
# --- Inscripcion ANUAL: cada jugador activo recibe la siguiente al cumplirse el anio de la anterior (su anio empieza el dia de su alta)
$altaVaron = { param($dni, $nombre) Call 'POST' "$B/api/jugadores" $T @{ dni = $dni; nombre = $nombre; apellido = 'Anual'; fechaNacimiento = '2012-03-07'; genero = 'Masculino'; categoria = '3'; posicion = 'Defensor' } }
foreach ($par in @(@('41000024', 'Renueva'), @('41000025', 'DeBaja'), @('41000026', 'Vuelve'), @('41000027', 'Tarde'))) { [void](& $altaVaron $par[0] $par[1]) }
$ids = @{}
foreach ($dni in '41000024', '41000025', '41000026', '41000027') { $ids[$dni] = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$dni'") }
$inscr = { param($dni) [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$($ids[$dni]) AND concepto='Inscripcion'") }
Chk 'Inscripcion anual' 'cada alta nueva recibe su inscripcion del primer anio' ((& $inscr '41000024') -eq 1 -and (& $inscr '41000027') -eq 1) ''
# Se simula que pasaron un poco mas de 12 meses (los dos primeros) y mas de 13 (el ultimo): el arancel masculino rige desde hace mucho.
$hace368 = & $f $hoy.AddDays(-368); $hace400 = & $f $hoy.AddDays(-400)
SQ "UPDATE ARANCELES_INSCRIPCION SET vigente_desde='$(& $f $hoy.AddDays(-2000))' WHERE genero='Masculino' AND monto=70000; UPDATE JUGADORES SET fecha_alta='$hace368' WHERE PK_id_jugador IN ($($ids['41000024']),$($ids['41000025'])); UPDATE PAGOS SET fecha_vencimiento='$hace368' WHERE concepto='Inscripcion' AND FK_id_jugador IN ($($ids['41000024']),$($ids['41000025'])); UPDATE JUGADORES SET fecha_alta='$hace400' WHERE PK_id_jugador=$($ids['41000027']); UPDATE PAGOS SET fecha_vencimiento='$hace400' WHERE concepto='Inscripcion' AND FK_id_jugador=$($ids['41000027'])" | Out-Null
# Quien se da de baja no recibe la siguiente; el que vuelve dentro del anio no la paga de nuevo; el que vuelve despues de terminado el anio empieza uno nuevo.
foreach ($dni in '41000025', '41000026', '41000027') { [void](Call 'POST' "$A/api/jugadores/$($ids[$dni])/baja" $T @{ fecha = (& $f $hoy) }) }
$r = Call 'POST' "$A/api/jugadores/$($ids['41000026'])/reactivar" $T; Chk 'Inscripcion anual' 'el reingreso dentro del anio no genera otra inscripcion' ($r.s -eq 200 -and (& $inscr '41000026') -eq 1) "HTTP $($r.s) inscripciones=$(& $inscr '41000026')"
$r = Call 'POST' "$A/api/jugadores/$($ids['41000027'])/reactivar" $T; Chk 'Inscripcion anual' 'el reingreso despues de terminado el anio empieza uno nuevo (vence hoy, con el arancel vigente)' ($r.s -eq 200 -and (& $inscr '41000027') -eq 2 -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$($ids['41000027']) AND concepto='Inscripcion' AND estado=0 AND monto_final=70000 AND fecha_vencimiento='$(& $f $hoy)'") -eq 1) "HTTP $($r.s) inscripciones=$(& $inscr '41000027')"
ReiniciarNuestro   # el proceso automatico corre al iniciar
$T = Login '20111222'; Start-Sleep 2
Chk 'Inscripcion anual' 'al cumplirse el anio se emite la siguiente al jugador activo (vence el aniversario, con el arancel vigente)' ((& $inscr '41000024') -eq 2 -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$($ids['41000024']) AND concepto='Inscripcion' AND estado=0 AND monto_final=70000 AND fecha_vencimiento='$(& $f $hoy.AddDays(-3))'") -eq 1) "inscripciones=$(& $inscr '41000024')"
Chk 'Inscripcion anual' 'quien esta de baja no recibe la siguiente' ((& $inscr '41000025') -eq 1) "inscripciones=$(& $inscr '41000025')"
ReiniciarNuestro
$T = Login '20111222'; Start-Sleep 2
Chk 'Inscripcion anual' 'repetir el proceso no duplica nada' ((& $inscr '41000024') -eq 2 -and (& $inscr '41000026') -eq 1 -and (& $inscr '41000027') -eq 2) ''
# El jugador con dos anios pendientes paga primero el mas viejo, como las cuotas.
$r = Call 'GET' "$A/api/players/$($ids['41000024'])/enrollment" $T; $e1 = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Inscripcion anual' 'la inscripcion que se muestra y se cobra es la del anio mas viejo con saldo' ($r.s -eq 200 -and $e1.dueDate -eq $hace368) "dueDate=$($e1.dueDate)"
$r = Call 'POST' "$A/api/players/$($ids['41000024'])/enrollment/payments" $T @{ amount = 70000; paymentMethod = 'Efectivo' }; Chk 'Inscripcion anual' 'se cobra la inscripcion del anio mas viejo' ($r.s -eq 201) "HTTP $($r.s) $($r.b)"
$r = Call 'GET' "$A/api/players/$($ids['41000024'])/enrollment" $T; $e2 = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Inscripcion anual' 'despues queda pendiente la del anio siguiente' ($r.s -eq 200 -and $e2.dueDate -eq (& $f $hoy.AddDays(-3)) -and $e2.pendingBalance -eq 70000) "dueDate=$($e2.dueDate) saldo=$($e2.pendingBalance)"
# ================= 3. BARRIDO DE LECTURAS DEL ADMINISTRATIVO
Write-Host '--- 3. Barrido de lecturas del Administrativo' -ForegroundColor Cyan
$rutas = @('/api/aranceles/historial', '/api/aranceles/resumen', '/api/auditoria/cambios', '/api/categorias', '/api/cuotas-faltantes', '/api/estadisticas/resumen-general', '/api/enrollmentfees',
    '/api/jugadores', "/api/jugadores/$id", "/api/jugadores/$id/historial-pagos", '/api/pagos/resumen', '/api/pagos/pendientes', '/api/pagos/player-accounts', "/api/pagos/deuda-por-categoria?anio=$($hoy.Year)",
    '/api/pagos/recientes', '/api/pagos/resumen-hoy', '/api/pagos/registrados', "/api/pagos/deuda/$id", "/api/pagos/cuotas/$id", "/api/pagos/jugador/$id/estado-de-cuenta", '/api/players/search?term=Perez',
    '/api/players/discounts', '/api/players/discounts/all', '/api/players/discounts/types', "/api/players/$id/discounts", "/api/players/$id/discount/first-period",
    '/api/usuarios/candidatos', '/api/usuarios/habilitados', '/api/usuarios/deshabilitados', '/api/reportes/deudores/csv', '/api/reportes/deudores/pdf', '/api/reportes/pagos-recientes/csv',
    '/api/reportes/pagos-recientes/pdf', '/api/reportes/becados/csv', '/api/reportes/becados/pdf', '/api/reportes/aranceles/csv', '/api/reportes/aranceles/pdf')
$malas = @(); foreach ($u in $rutas) { $r = Call 'GET' "$A$u" $T; if ($r.s -ne 200) { $malas += "HTTP $($r.s) $u" } }
Chk 'Lecturas' "$($rutas.Count) lecturas del Administrativo responden bien" ($malas.Count -eq 0) ($malas -join ' | ')
$r = Call 'GET' "$A/api/auditoria/cambios" $T; Chk 'Lecturas' 'la auditoria muestra nombre y DNI del operador (desde PERSONAS)' ($r.b -match '"userDni":"20111222"') ''

# ================= 4. HABILITAR UNA CUENTA NUEVA
Write-Host '--- 4. Habilitar una cuenta nueva (Ana)' -ForegroundColor Cyan
$ana = [int](SQ "SELECT PK_id_usuario FROM USUARIOS WHERE email='ana.prueba@ejemplo.com'")
$r = Call 'POST' "$A/api/usuarios/$ana/habilitar" $T @{ email = 'ana.prueba@ejemplo.com'; rolPortal = 2 }; Chk 'Cuentas' 'el SuperAdmin habilita a Ana como Administradora' ($r.s -eq 200) "HTTP $($r.s)"
Start-Sleep 2
$linea = (Select-String -Path "$Destino\log_nuestro.txt" -Pattern 'token=' -ErrorAction SilentlyContinue | Select-Object -Last 1).Line
$tk = if ($linea) { [regex]::Match($linea, 'token=(\S+)').Groups[1].Value } else { '' }
Chk 'Cuentas' 'se genera el enlace de activacion' ($tk.Length -gt 20) ''
$r = Call 'POST' "$A/api/auth/account-access/complete" $null @{ token = $tk; password = 'Ana-Camioneros-7731' }; Chk 'Cuentas' 'la politica rechaza una clave con el nombre de la persona' ($r.s -eq 400) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/auth/account-access/complete" $null @{ token = $tk; password = 'Tribuna-Norte-7731' }; Chk 'Cuentas' 'Ana crea su contrasena con el enlace' ($r.s -eq 200) "HTTP $($r.s)"
$TA = Login '30000002' 'Tribuna-Norte-7731'; Chk 'Cuentas' 'Ana entra por DNI' ($null -ne $TA) ''
$r = Call 'GET' "$A/api/pagos/resumen" $TA; Chk 'Cuentas' 'Ana (rol 2) trabaja en el Administrativo' ($r.s -eq 200) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/auditoria/cambios" $TA; Chk 'Cuentas' 'Ana no ve Auditoria (solo SuperAdmin)' ($r.s -eq 403) "HTTP $($r.s)"
$r = Call 'GET' "$B/api/jugadores" $TA; Chk 'Cuentas' 'Ana (solo Administrativo) no entra al Deportivo' ($r.s -in 401, 403) "HTTP $($r.s)"
$r = Call 'POST' "$A/api/enrollmentfees" $TA @{ gender = 'Femenino'; amount = 1; startDate = (& $f $hoy.AddDays(5)) }; Chk 'Inscripcion' 'el Administrador (rol 2) no programa aranceles de inscripcion: 403' ($r.s -eq 403) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000001" $TA; Chk 'EstadoDeuda' 'el Administrador (rol 2) no consulta el estado deportivo: 403' ($r.s -eq 403) "HTTP $($r.s)"
$claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($TA.Split('.')[1].Replace('-', '+').Replace('_', '/') + ('=' * ((4 - $TA.Split('.')[1].Length % 4) % 4)))))
Chk 'Cuentas' 'el token del Administrador (rol 2) no lleva permisos del Deportivo' ($claims -notmatch '"id_rol"') (Corto $claims 80)

# ================= 6. PARCHE DEFINITIVO DEL DEPORTIVO
Write-Host '--- 6. Deportivo: parche definitivo' -ForegroundColor Cyan
$T = Login '20111222'
function DetenerNuestro { Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'ApiGestion\.(csproj|dll|exe)' -and $_.Name -match '^(dotnet|ApiGestion)(\.exe)?$' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }; Start-Sleep 3 }
function EstadoCuotaListado($tok) { $r = Call 'GET' "$B/api/jugadores" $tok; if ($r.s -ne 200) { return "HTTP $($r.s)" }; foreach ($i in ($r.b | ConvertFrom-Json)) { if ($i.dni -eq '41000001') { return [string]$i.estadoCuota } }; return 'no figura' }
Chk 'Deportivo' 'el listado muestra el estado de cuota que informa el Administrativo' ((EstadoCuotaListado $T) -eq 'SOLO ENTRENAMIENTOS') (EstadoCuotaListado $T)
$r = Call 'GET' "$B/api/jugadores/$id" $T; Chk 'Deportivo' 'la ficha del jugador tambien' ($r.s -eq 200 -and ($r.b | ConvertFrom-Json).estadoCuota -eq 'SOLO ENTRENAMIENTOS') "HTTP $($r.s)"
$edicion = @{ nombre = 'Juan'; apellido = 'Perez'; dni = '41000001'; fechaNacimiento = '2010-05-05' }
$r = Call 'PUT' "$B/api/jugadores/$id" $T ($edicion + @{ genero = 'Otro' }); Chk 'Obligatorios' 'editar un jugador con un genero invalido: 400' ($r.s -eq 400) "HTTP $($r.s) $($r.b)"
$r = Call 'PUT' "$B/api/jugadores/$id" $T $edicion; Chk 'Obligatorios' 'editar un jugador sin tocar el genero lo conserva' ($r.s -eq 200 -and (SQ "SELECT p.genero FROM PERSONAS p JOIN JUGADORES j ON j.FK_id_persona=p.PK_id_persona WHERE j.PK_id_jugador=$id") -eq 'Masculino') "HTTP $($r.s) $($r.b)"
Chk 'Auditoria' 'una edicion hecha por el Deportivo queda con responsable' ([int](SQ "SELECT COUNT(*) FROM AUDITORIA_CAMBIOS WHERE entidad='PERSONAS' AND accion='UPDATE' AND id_usuario IS NOT NULL") -ge 1) ''
$r = Call 'DELETE' "$B/api/categorias/3" $T; Chk 'Categorias' 'una categoria con jugadores no se borra: 409' ($r.s -eq 409 -and $r.b -match 'jugador') "HTTP $($r.s) $($r.b)"
Chk 'Categorias' 'la categoria sigue existiendo y el jugador conserva la suya' ((SQ "SELECT CAST(FK_id_categoria AS varchar) FROM JUGADORES WHERE PK_id_jugador=$id") -eq '3') ''
$r = Call 'POST' "$B/api/auth/login" $null @{ email = '20111222'; password = $PW }; Chk 'Login' 'el login propio del Deportivo esta apagado: 410' ($r.s -eq 410) "HTTP $($r.s)"
SQ "DELETE FROM ASISTENCIAS WHERE FK_id_jugador=$id" | Out-Null
DetenerNuestro
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'QR' 'si el Administrativo no responde, no pasa nadie (503) y no se registra asistencia' ($r.s -eq 503 -and [int](SQ "SELECT COUNT(*) FROM ASISTENCIAS WHERE FK_id_jugador=$id") -eq 0) "HTTP $($r.s) $($r.b)"
Chk 'Deportivo' 'sin el Administrativo el listado sigue funcionando y marca SIN VERIFICAR' ((EstadoCuotaListado $T) -eq 'SIN VERIFICAR') (EstadoCuotaListado $T)
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '10000001' }; Chk 'QR' 'sin el Administrativo, un DNI que no es de un jugador tampoco pasa' ($r.s -in 422, 503) "HTTP $($r.s)"
$r = Call 'POST' "$B/api/jugadores" $T @{ dni = '41000030'; nombre = 'Sin'; apellido = 'Conexion'; fechaNacimiento = '2012-02-02'; genero = 'Masculino'; categoria = '3'; posicion = 'Defensor' }; $cc = if ($r.s -eq 201) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Cargos' 'si el Administrativo no responde, el alta del Deportivo igual queda hecha y avisa que los cargos quedaron pendientes' ($r.s -eq 201 -and $cc.cargosGenerados -eq $false -and $cc.avisoCargos -match 'primer pago' -and [int](SQ "SELECT COUNT(*) FROM PERSONAS WHERE dni='41000030'") -eq 1) "HTTP $($r.s) $($r.b)"
ReiniciarNuestro
$T = Login '20111222'
$idCaida = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='41000030'")
$r = Call 'POST' "$A/api/integracion/v1/jugadores/$idCaida/cargos-alta" $T
$cuotasCaida = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idCaida AND concepto='Cuota'"); $inscCaida = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idCaida AND concepto='Inscripcion'")
Chk 'Cargos' 'cuando el Administrativo vuelve, los cargos pendientes se completan sin duplicar (la cuota puede haberla emitido ya el generador)' ($r.s -eq 200 -and $inscCaida -eq 1 -and $cuotasCaida -eq $(if ($hoy.Day -ge 10) { 1 } else { 0 })) "HTTP $($r.s) cuotas=$cuotasCaida inscripcion=$inscCaida"
$pagosAntes = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id")
$r = Call 'DELETE' "$B/api/jugadores/$id" $T; Chk 'Bajas' 'borrar un jugador desde el Deportivo es una baja logica' ($r.s -eq 200) "HTTP $($r.s) $($r.b)"
Chk 'Bajas' 'se conservan la persona, los pagos y el historial' ((SQ "SELECT CAST((SELECT COUNT(*) FROM PERSONAS WHERE dni='41000001') AS varchar)+'/'+CAST((SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id) AS varchar)+'/'+CAST(activo AS varchar) FROM JUGADORES WHERE PK_id_jugador=$id") -eq "1/$pagosAntes/0") "pagos=$pagosAntes"
Chk 'Bajas' 'la baja cierra el periodo de permanencia' ((SQ "SELECT COUNT(*) FROM JUGADORES_PERIODOS WHERE FK_id_jugador=$id AND fecha_baja IS NULL") -eq '0') ''
Chk 'Auditoria' 'la baja hecha por el Deportivo queda con responsable (SCRUM-756)' ((SQ "SELECT CAST(COUNT(*) AS varchar)+'/'+CAST(SUM(CASE WHEN id_usuario IS NULL THEN 1 ELSE 0 END) AS varchar) FROM AUDITORIA_CAMBIOS WHERE entidad='JUGADORES' AND id_entidad='$id' AND accion='UPDATE'") -match '^[1-9]\d*/0$') (SQ "SELECT CAST(COUNT(*) AS varchar)+'/'+CAST(SUM(CASE WHEN id_usuario IS NULL THEN 1 ELSE 0 END) AS varchar) FROM AUDITORIA_CAMBIOS WHERE entidad='JUGADORES' AND id_entidad='$id' AND accion='UPDATE'")
Chk 'Bajas' 'el jugador dado de baja ya no figura en el listado ni en su ficha' ((EstadoCuotaListado $T) -eq 'no figura' -and (Call 'GET' "$B/api/jugadores/$id" $T).s -eq 404) ''
$r = Call 'POST' "$B/api/asistencias/verificar-y-registrar" $T @{ dni = '41000001' }; $j = $r.b | ConvertFrom-Json; Chk 'Bajas' 'y el QR no lo deja entrar' ($r.s -eq 200 -and -not $j.accesoPermitido) "HTTP $($r.s) $($r.b)"
$r = Call 'POST' "$A/api/jugadores/$id/reactivar" $T; Chk 'Bajas' 'el Administrativo lo puede reincorporar con su historial' ($r.s -eq 200 -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id") -eq $pagosAntes) "HTTP $($r.s)"
# Borrar un jugador que debe algo (el alta ya le genero su inscripcion y su cuota): es baja logica y la deuda no se toca
$altaConDeuda = @{ dni = '41000040'; nombre = 'Alta'; apellido = 'ConDeuda'; fechaNacimiento = '2012-03-03'; genero = 'Masculino'; categoria = '3'; posicion = 'Defensor' }
$r = Call 'POST' "$B/api/jugadores" $T $altaConDeuda; $idDeuda = if ($r.s -eq 201) { [int](($r.b | ConvertFrom-Json).idJugador) } else { 0 }
# Una cuota FUTURA sin pagar (por ejemplo, emitida por adelantado): la baja la quita, y solo esa; la deuda hasta el mes en curso queda
$mesSig = (Get-Date -Year $hoy.Year -Month $hoy.Month -Day 1).AddMonths(1).Date
SQ "INSERT INTO PAGOS (FK_id_jugador, monto_base, monto_final, fecha_vencimiento, estado, concepto) VALUES ($idDeuda, 85000, 85000, '$(& $f $mesSig)', 0, 'Cuota')" | Out-Null
$deudaAnterior = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idDeuda AND fecha_vencimiento < '$(& $f $mesSig)'")
$r = Call 'DELETE' "$B/api/jugadores/$idDeuda" $T; $bajaDeuda = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Bajas' 'borrar un alta que ya tiene deuda (hasta el mes en curso) es baja logica y no borra esa deuda' ($deudaAnterior -ge 1 -and $r.s -eq 200 -and $bajaDeuda.eliminado -eq $false -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idDeuda AND fecha_vencimiento < '$(& $f $mesSig)'") -eq $deudaAnterior -and [int](SQ "SELECT COUNT(*) FROM PERSONAS WHERE dni='41000040'") -eq 1) "HTTP $($r.s) deuda=$deudaAnterior $($r.b)"
Chk 'Bajas' 'la baja desde el Deportivo le pide al Administrativo quitar la cuota futura sin pagar (y solo esa)' ([string]::IsNullOrEmpty($bajaDeuda.avisoBaja) -and [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$idDeuda AND fecha_vencimiento >= '$(& $f $mesSig)'") -eq 0) "quitadas=$($bajaDeuda.cuotasFuturasQuitadas) aviso=$($bajaDeuda.avisoBaja)"
# Un alta cargada por error antes de que existiera ningun arancel (sin cuotas, pagos ni historial) se borra por completo y su DNI queda libre
$altaError = @{ dni = '41000041'; nombre = 'Alta'; apellido = 'Equivocada'; fechaNacimiento = '2012-03-03'; genero = 'Masculino'; categoria = '3'; posicion = 'Defensor' }
$r = Call 'POST' "$B/api/jugadores" $T $altaError; $idError = if ($r.s -eq 201) { [int](($r.b | ConvertFrom-Json).idJugador) } else { 0 }
SQ "DELETE FROM PAGOS WHERE FK_id_jugador=$idError" | Out-Null   # simula un alta hecha cuando todavia no habia aranceles cargados
$r = Call 'DELETE' "$B/api/jugadores/$idError" $T; Chk 'Bajas' 'borrar un alta sin cuotas ni pagos ni historial la elimina por completo' ($r.s -eq 200 -and ($r.b | ConvertFrom-Json).eliminado -eq $true) "HTTP $($r.s) $($r.b)"
Chk 'Bajas' 'no queda ni la persona ni el jugador' ((SQ "SELECT CAST((SELECT COUNT(*) FROM PERSONAS WHERE dni='41000041') AS varchar)+'/'+CAST((SELECT COUNT(*) FROM JUGADORES WHERE PK_id_jugador=$idError) AS varchar)") -eq '0/0') ''
$r = Call 'POST' "$B/api/jugadores" $T $altaError; Chk 'Bajas' 'y el mismo DNI se puede dar de alta de nuevo' ($r.s -eq 201) "HTTP $($r.s) $($r.b)"

# ================= 7. ESTADO DEPORTIVO (HU-062): becas, inscripcion y alta sin cuota
# Cada caso usa un jugador propio dado de alta desde el Deportivo; se le quitan los cargos que genero el alta para
# dejar solo los del caso. El estado se mira en las dos puntas: la API de integracion y el listado del Deportivo.
Write-Host '--- 7. Estado deportivo: becas, inscripcion y alta sin cuota' -ForegroundColor Cyan
$T = Login '20111222'
function AltaDeportivo($dni, $apellido) {
    $r = Call 'POST' "$B/api/jugadores" $T @{ dni = $dni; nombre = 'Caso'; apellido = $apellido; fechaNacimiento = '2011-03-03'; genero = 'Masculino'; categoria = '3'; posicion = 'Volante' }
    $idCaso = [int](SQ "SELECT ISNULL((SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$dni'),0)")
    return @{ s = $r.s; id = $idCaso }
}
function SinCargos($idCaso) { SQ "DELETE FROM PAGOS WHERE FK_id_jugador=$idCaso" | Out-Null }
function EstadoApi($dni) { $r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/$dni" $T; if ($r.s -ne 200) { return "HTTP $($r.s)" }; return [string]($r.b | ConvertFrom-Json).estado }
function EstadoListadoDe($dni) { $r = Call 'GET' "$B/api/jugadores" $T; if ($r.s -ne 200) { return "HTTP $($r.s)" }; foreach ($i in ($r.b | ConvertFrom-Json)) { if ($i.dni -eq $dni) { return [string]$i.estadoCuota } }; return 'no figura' }
$alDia = '^AL D.A$'   # "AL DIA" con acento: se compara sin depender de la codificacion del script

# Beca: la cuota vencida quedo en $0 por la bonificacion. No hay nada que pagar, asi que esta al dia.
$caso = AltaDeportivo '41000050' 'Becado'
Chk 'EstadoDeportivo' 'alta del jugador del caso beca' (($caso.s -in @(200, 201)) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),85000,0,'$(& $f $p1)',0,'Cuota')" | Out-Null
Chk 'EstadoDeportivo' 'con una beca que deja la cuota en $0, la API lo informa habilitado' ((EstadoApi '41000050') -eq 'habilitado') (EstadoApi '41000050')
Chk 'EstadoDeportivo' 'y el listado del Deportivo lo muestra AL DIA' ((EstadoListadoDe '41000050') -match $alDia) (EstadoListadoDe '41000050')

# Inscripcion: una inscripcion vencida e impaga es deuda, pero no cuenta para el estado deportivo (solo las cuotas, HU-033).
$caso = AltaDeportivo '41000051' 'Inscripto'
Chk 'EstadoDeportivo' 'alta del jugador del caso inscripcion' (($caso.s -in @(200, 201)) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),30000,30000,'$(& $f $p2)',0,'Inscripcion')" | Out-Null
Chk 'EstadoDeportivo' 'una inscripcion vencida e impaga no lo inhabilita: la API lo informa habilitado' ((EstadoApi '41000051') -eq 'habilitado') (EstadoApi '41000051')
Chk 'EstadoDeportivo' 'y el listado del Deportivo lo muestra AL DIA' ((EstadoListadoDe '41000051') -match $alDia) (EstadoListadoDe '41000051')
$cuotasCaso = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$($caso.id) AND concepto='Cuota'")
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),85000,85000,'$(& $f $p1)',0,'Cuota')" | Out-Null
Chk 'EstadoDeportivo' 'con la inscripcion impaga y 1 cuota vencida queda en solo entrenamientos (no suma 2)' ($cuotasCaso -eq 0 -and (EstadoApi '41000051') -eq 'solo_entrenamientos') "API=$(EstadoApi '41000051')"

# Alta reciente sin ninguna cuota generada todavia: el estado tiene que estar definido y sin error en las dos puntas.
$caso = AltaDeportivo '41000052' 'Nuevo'
Chk 'EstadoDeportivo' 'alta del jugador recien llegado' (($caso.s -in @(200, 201)) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
$r = Call 'GET' "$A/api/integracion/v1/estado-deuda/dni/41000052" $T; $e = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'EstadoDeportivo' 'sin cuotas todavia, la API responde 200 con estado habilitado' ($r.s -eq 200 -and $e.estado -eq 'habilitado' -and $e.accesoPermitido) "HTTP $($r.s) $($r.b)"
$r = Call 'GET' "$B/api/jugadores/$($caso.id)" $T; $ficha = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'EstadoDeportivo' 'y la ficha del Deportivo lo muestra AL DIA, sin error' ($r.s -eq 200 -and [string]$ficha.estadoCuota -match $alDia) "HTTP $($r.s) estado=$($ficha.estadoCuota)"

# ================= 5. CIERRE DE SESION
Write-Host '--- 5. Cierre de sesion' -ForegroundColor Cyan
$TM = Login '30000003'
$r = Call 'POST' "$A/api/auth/logout" $TM; Chk 'Sesion' 'logout en el Administrativo' ($r.s -eq 204) "HTTP $($r.s)"
$r = Call 'GET' "$A/api/categorias" $TM; Chk 'Sesion' 'el token ya no sirve en el Administrativo' ($r.s -eq 401) "HTTP $($r.s)"
$r = Call 'GET' "$B/api/categorias" $TM; Chk 'Sesion' 'el token tampoco sirve en el Deportivo' ($r.s -eq 401) "HTTP $($r.s)"

# ================= RESUMEN
$pasa = @($res | Where-Object T -eq 'PASA').Count; $falla = @($res | Where-Object T -eq 'FALLA').Count; $gap = @($res | Where-Object T -eq 'GAP').Count
Write-Host "`n=== RESUMEN: $pasa PASAN | $falla FALLAN | $gap GAP (pendientes del otro equipo)" -ForegroundColor $(if ($falla) { 'Red' } else { 'Green' })
$res | ForEach-Object { "{0,-5} | {1} | {2}" -f $_.T, $_.G, $_.N } | Set-Content "$Destino\resultado.txt" -Encoding UTF8
if ($falla) { exit 1 }
