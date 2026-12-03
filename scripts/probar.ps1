# Banco de pruebas del gateway: con las dos APIs reales (la del Deportivo SIN modificar) y la base de prueba.
# Uso: .\probar-gateway.ps1 [-Administrativo http://localhost:5318] [-Gateway http://localhost:5200] [-Base ClubCamionerosUnificadaV3_Prueba]
param(
    [string]$Administrativo = 'http://localhost:5318',
    [string]$Gateway = 'http://localhost:5200',
    # API del Deportivo, sin pasar por el gateway: solo para comparar lo que mostraria por su cuenta.
    [string]$Deportivo = 'http://localhost:5319',
    [string]$Base = 'ClubCamionerosUnificadaV3_Prueba',
    [string]$Servidor = 'localhost',
    [string]$Clave = 'Camioneros.Test.2026!'
)
Add-Type -AssemblyName System.Net.Http
$A = $Administrativo; $G = $Gateway; $D = $Deportivo
$res = New-Object System.Collections.Generic.List[object]

# Credencial de sistema de la API de integracion (HU-055): la genera armar.ps1 en trabajo\clave-integracion.txt.
$archivoClave = Join-Path $PSScriptRoot '..\trabajo\clave-integracion.txt'
$claveIntegracion = if (Test-Path $archivoClave) { (Get-Content $archivoClave -Raw).Trim() } else { '' }
function Llamar($metodo, $url, $token = $null, $cuerpo = $null) {
    $p = @{ Method = $metodo; Uri = $url; UseBasicParsing = $true; TimeoutSec = 30; MaximumRedirection = 0 }
    $h = @{}
    if ($token) { $h['Authorization'] = "Bearer $token" }
    if ($claveIntegracion -and $url -match '/api/(integracion|estado-deuda)/') { $h['X-Integration-Key'] = $claveIntegracion }
    if ($h.Count) { $p.Headers = $h }
    if ($null -ne $cuerpo) { $p.Body = ($cuerpo | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json' }
    try { $r = Invoke-WebRequest @p -ErrorAction Stop; return @{ s = [int]$r.StatusCode; b = [string]$r.Content; h = $r.Headers } }
    catch {
        $s = 0; $b = ''; $h = $null
        if ($_.Exception.Response) {
            $s = [int]$_.Exception.Response.StatusCode; $h = $_.Exception.Response.Headers
            try { $b = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch {}
        } else { $b = $_.Exception.Message }
        return @{ s = $s; b = $b; h = $h }
    }
}
function Redir($url) {
    $h = New-Object System.Net.Http.HttpClientHandler; $h.AllowAutoRedirect = $false
    $c = New-Object System.Net.Http.HttpClient($h)
    try { $r = $c.GetAsync($url).GetAwaiter().GetResult(); $loc = if ($r.Headers.Location) { $r.Headers.Location.ToString() } else { '' }; return @{ s = [int]$r.StatusCode; loc = $loc } } finally { $c.Dispose() }
}
function SQ($q) { (sqlcmd -S $Servidor -E -C -I -h -1 -W -d $Base -Q "SET NOCOUNT ON; $q") -join ' ; ' }
function Corto($t, $n = 120) { if ($null -eq $t) { return '' }; $t = ([string]$t) -replace '\s+', ' '; $t.Substring(0, [Math]::Min($n, $t.Length)) }
function Chk($grupo, $nombre, $ok, $detalle = '') {
    $res.Add([pscustomobject]@{ G = $grupo; N = $nombre; Ok = [bool]$ok }) | Out-Null
    $e = if ($ok) { 'PASA ' } else { 'FALLA' }
    Write-Host ("{0} | {1} | {2}" -f $e, $grupo, $nombre) -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })
    if (-not $ok -and $detalle) { Write-Host "        $(Corto $detalle 300)" -ForegroundColor DarkYellow }
}
# La API limita los inicios de sesion a 10 por minuto por IP (HTTP 429): si el banco se pasa, espera a que se libere la ventana y reintenta.
function Entrar($dni, $pw = $Clave) {
    for ($intento = 1; $intento -le 5; $intento++) {
        $r = Llamar 'POST' "$A/api/auth/login" $null @{ username = $dni; password = $pw }
        if ($r.s -eq 200) { return ($r.b | ConvertFrom-Json).token }
        if ($r.s -ne 429) { break }
        Write-Host "  (limite de inicios de sesion: espero 20 s y reintento, $intento de 5)" -ForegroundColor DarkYellow
        Start-Sleep 20
    }
    Write-Host "  (login de $dni rechazado: HTTP $($r.s) $(Corto $r.b 160))" -ForegroundColor Yellow
    return $null
}

# DNI nuevos en cada corrida, para no chocar con lo que dejaron las anteriores.
$n = Get-Random -Minimum 100000 -Maximum 999999
$DniA = "41$n"; $DniB = "42$n"; $DniC = "43$n"; $DniTutor = "20$n"; $DniSinGenero = "44$n"; $DniSinCat = "45$n"; $DniD = "46$n"
$T = Entrar '20111222'; $TM = Entrar '30000003'; $TD = Entrar '30000004'

Write-Host '--- 0. Preparacion: aranceles vigentes (sin ellos el Administrativo rechaza cualquier alta)' -ForegroundColor Cyan
$hoy = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'Argentina Standard Time').Date.ToString('yyyy-MM-dd')
foreach ($ar in @(@{ g = 'Masculino'; v = 85000 }, @{ g = 'Femenino'; v = 70000 })) {
    $ya = SQ "SELECT COUNT(*) FROM ARANCELES WHERE genero='$($ar.g)' AND vigente_desde<=CAST(GETDATE() AS date)"
    if ([int]$ya -gt 0) { Chk 'Preparacion' "ya hay un arancel $($ar.g) vigente" $true; continue }
    $s = Llamar 'POST' "$A/api/aranceles/simular" $T @{ genero = $ar.g; tipo = 'absoluto'; valor = $ar.v; vigenteDesde = $hoy }
    $sj = if ($s.s -eq 200) { $s.b | ConvertFrom-Json } else { $null }
    $r = Llamar 'POST' "$A/api/aranceles/programar" $T @{ genero = $ar.g; tipo = 'absoluto'; valor = $ar.v; vigenteDesde = $hoy; huella = [string]$sj.huella; jugadoresConfirmados = [int]$sj.jugadores }
    Chk 'Preparacion' "arancel $($ar.g) programado" ($r.s -eq 200) "HTTP $($r.s) $($r.b)"
}

foreach ($ins in @(@{ g = 'Masculino'; v = 70000 }, @{ g = 'Femenino'; v = 30000 })) {
    $ya = SQ "SELECT COUNT(*) FROM ARANCELES_INSCRIPCION WHERE genero='$($ins.g)' AND vigente_desde<=CAST(GETDATE() AS date)"
    if ([int]$ya -gt 0) { Chk 'Preparacion' "ya hay una inscripcion $($ins.g) vigente" $true; continue }
    $r = Llamar 'POST' "$A/api/enrollmentfees" $T @{ gender = $ins.g; amount = $ins.v; startDate = $hoy }
    Chk 'Preparacion' "inscripcion $($ins.g) programada" ($r.s -eq 201) "HTTP $($r.s) $($r.b)"
}
Write-Host '--- 1. Entrada, login unico y sesion' -ForegroundColor Cyan
$r = Redir "$G/login"; Chk 'Login' '/login del Deportivo manda al login unico' ($r.s -in 301, 302, 307, 308 -and $r.loc -match '/login$') "HTTP $($r.s) $($r.loc)"
$r = Redir "$G/"; Chk 'Login' 'la raiz manda al login unico' ($r.s -in 301, 302, 307, 308 -and $r.loc -match '/login$') "HTTP $($r.s) $($r.loc)"
$r = Llamar 'POST' "$G/api/auth/login" $null @{ email = '20111222'; password = $Clave }; Chk 'Login' 'el login propio del Deportivo queda desactivado (410)' ($r.s -eq 410) "HTTP $($r.s)"
$r = Llamar 'GET' "$G/__sso"; Chk 'Login' 'la pagina que recibe la sesion existe' ($r.s -eq 200 -and $r.b -match 'jwt_token') "HTTP $($r.s)"
$r = Llamar 'GET' "$G/api/jugadores"; Chk 'Sesion' 'sin token no se entra a la API' ($r.s -eq 401) "HTTP $($r.s)"
$r = Llamar 'GET' "$G/api/jugadores" $T; Chk 'Sesion' 'el token del login unico sirve en el Deportivo (SuperAdmin)' ($r.s -eq 200) "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'GET' "$G/api/jugadores" $TM; Chk 'Sesion' 'la medica (solo Deportivo) entra con el mismo token' ($r.s -eq 200) "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'GET' "$G/api/jugadores" $TD; Chk 'Sesion' 'el Director Tecnico entra y ve su alcance' ($r.s -eq 200) "HTTP $($r.s) $(Corto $r.b)"

Write-Host '--- 2. Alta de jugador' -ForegroundColor Cyan
$alta = @{ dni = $DniA; nombre = 'Gate'; apellido = 'Way'; fechaNacimiento = '2010-05-05'; genero = 'Masculino'; categoria = '3'; posicion = 'Delantero'; clubOrigen = 'Club X'; aptoFisico = $true
    tutor = @{ dni = $DniTutor; nombre = 'Marta'; apellido = 'Way'; telefono = '3511234567'; email = 'marta.gw@ejemplo.com'; parentesco = 'Madre' } }
$sinGenero = $alta.Clone(); $sinGenero.Remove('genero'); $sinGenero.dni = $DniSinGenero
$sinCat = $alta.Clone(); $sinCat.Remove('categoria'); $sinCat.dni = $DniSinCat
$r = Llamar 'POST' "$G/api/jugadores" $T $sinGenero; Chk 'Alta' 'sin genero: 400 antes de llegar al Deportivo' ($r.s -eq 400) "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'POST' "$G/api/jugadores" $T $sinCat; Chk 'Alta' 'sin categoria: 400 antes de llegar al Deportivo' ($r.s -eq 400) "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'POST' "$G/api/jugadores" $TM $alta; Chk 'Alta' 'la medica no puede dar de alta (403)' ($r.s -eq 403) "HTTP $($r.s)"
$r = Llamar 'POST' "$G/api/jugadores" $T $alta; Chk 'Alta' 'alta completa (201)' ($r.s -in 200, 201) "HTTP $($r.s) $(Corto $r.b 300)"
$id = [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$DniA'")
Chk 'Alta' 'quedo el jugador con genero y categoria' ((SQ "SELECT p.genero+'/'+CAST(j.FK_id_categoria AS varchar) FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$DniA'") -eq 'Masculino/3') "id=$id"
Chk 'Alta' 'quedo el tutor vinculado' ((SQ "SELECT COUNT(*) FROM JUGADORES_RESPONSABLES WHERE FK_id_jugador=$id") -eq '1') ''
Chk 'Alta' 'el Administrativo le genero inscripcion y cuota' ([int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$id") -ge 1) ''

Write-Host '--- 3. QR / DNI: decide el Administrativo' -ForegroundColor Cyan
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniA; metodoRegistro = 'DNI_MANUAL' }
$j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'QR' 'jugador al dia: entra y se registra' ($r.s -eq 200 -and $j.accesoPermitido -and $j.estadoRegistro -eq 'REGISTRADA') "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniA; metodoRegistro = 'DNI_MANUAL' }
$j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'QR' 'segundo ingreso del dia: YA_REGISTRADA' ($r.s -eq 200 -and $j.estadoRegistro -eq 'YA_REGISTRADA') "HTTP $($r.s) $(Corto $r.b)"
Chk 'QR' 'la respuesta no trae montos' ($r.b -notmatch '"deudaTotal":[1-9]') ''
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = '99999999'; metodoRegistro = 'DNI_MANUAL' }; Chk 'QR' 'DNI desconocido: 422' ($r.s -eq 422) "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = 'basura'; metodoRegistro = 'QR' }; Chk 'QR' 'credencial QR invalida: 400' ($r.s -eq 400) "HTTP $($r.s)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $TM @{ dni = $DniA; metodoRegistro = 'DNI_MANUAL' }; Chk 'QR' 'la medica no escanea (403)' ($r.s -eq 403) "HTTP $($r.s)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = '30000004'; metodoRegistro = 'DNI_MANUAL' }
$j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'QR' 'el staff entra sin consulta de deuda' ($r.s -eq 200 -and $j.accesoPermitido) "HTTP $($r.s) $(Corto $r.b)"

Write-Host '--- 3b. Deuda: el Administrativo decide' -ForegroundColor Cyan
function AltaSimple($dni, $cat = '3') { $x = Llamar 'POST' "$G/api/jugadores" $T @{ dni = $dni; nombre = 'Deuda'; apellido = "Prueba$dni"; fechaNacimiento = '2011-03-03'; genero = 'Masculino'; categoria = $cat }; return [int](SQ "SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$dni'") }
function CuotasVencidas($idJ, $cuantas) { for ($i = 1; $i -le $cuantas; $i++) { SQ "INSERT INTO PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($idJ,85000,85000,DATEADD(month,-$i,'2026-11-10'),0,'Cuota')" | Out-Null } }
$idB = AltaSimple $DniB; CuotasVencidas $idB 2
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniB; metodoRegistro = 'DNI_MANUAL' }
$j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Deuda' 'con 2 cuotas vencidas se deniega y NO se registra' ($r.s -eq 200 -and -not $j.accesoPermitido -and $j.estadoRegistro -eq 'NO_REGISTRADA') "HTTP $($r.s) $(Corto $r.b)"
Chk 'Deuda' 'no queda asistencia anotada para el denegado' ((SQ "SELECT COUNT(*) FROM ASISTENCIAS WHERE FK_id_jugador=$idB") -eq '0') ''
$idC = AltaSimple $DniC; CuotasVencidas $idC 1
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniC; metodoRegistro = 'DNI_MANUAL' }
$j = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Deuda' 'con 1 cuota vencida entra (solo entrenamientos) con aviso' ($r.s -eq 200 -and $j.accesoPermitido -and $j.estado -eq 'solo_entrenamientos' -and $j.mensaje -match 'deuda') "HTTP $($r.s) $(Corto $r.b)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $TD @{ dni = $DniC; metodoRegistro = 'DNI_MANUAL' }; Chk 'Deuda' 'el Director Tecnico escanea a un jugador de su categoria' ($r.s -eq 200) "HTTP $($r.s) $(Corto $r.b)"
$idD = AltaSimple $DniD '5'
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $TD @{ dni = $DniD; metodoRegistro = 'DNI_MANUAL' }; Chk 'Deuda' 'el Director Tecnico NO escanea a un jugador de otra categoria' ($r.s -eq 422) "HTTP $($r.s) $(Corto $r.b)"

Write-Host '--- 3c. Estado deportivo (HU-062): becas, inscripcion impaga y alta sin cuota' -ForegroundColor Cyan
# Cada caso usa un jugador propio dado de alta por el gateway; se le quitan los cargos que genero el alta para dejar solo los del caso.
# El estado se mira en la API de integracion (la misma que usa el QR). El listado y la ficha del Deportivo calculan su propio estado
# con su codigo, que no se modifica: ya no se comparan aca.
$hoyClub = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'Argentina Standard Time').Date
$ultimo = if ($hoyClub.Day -ge 10) { Get-Date -Year $hoyClub.Year -Month $hoyClub.Month -Day 1 } else { (Get-Date -Year $hoyClub.Year -Month $hoyClub.Month -Day 1).AddMonths(-1) }
$ultimo = $ultimo.Date                                        # ultimo periodo cuya cuota ya se emite
$p1 = $ultimo.AddMonths(-1); $p2 = $ultimo.AddMonths(-2)      # siempre vencidos hoy
$f = { param($d) $d.ToString('yyyy-MM-dd') }
function AltaCaso($dni, $apellido) {
    $r = Llamar 'POST' "$G/api/jugadores" $T @{ dni = $dni; nombre = 'Caso'; apellido = $apellido; fechaNacimiento = '2011-03-03'; genero = 'Masculino'; categoria = '3'; posicion = 'Volante' }
    $idCaso = [int](SQ "SELECT ISNULL((SELECT j.PK_id_jugador FROM JUGADORES j JOIN PERSONAS p ON p.PK_id_persona=j.FK_id_persona WHERE p.dni='$dni'),0)")
    return @{ s = $r.s; id = $idCaso }
}
function SinCargos($idCaso) { SQ "DELETE FROM PAGOS WHERE FK_id_jugador=$idCaso" | Out-Null }
function EstadoApi($dni) { $r = Llamar 'GET' "$A/api/integracion/v1/estado-deuda/dni/$dni" $T; if ($r.s -ne 200) { return "HTTP $($r.s)" }; return [string]($r.b | ConvertFrom-Json).estado }
$DniBeca = "47$n"; $DniInsc = "48$n"; $DniNuevo = "49$n"

# Beca: la cuota vencida quedo en $0 por la bonificacion. No hay nada que pagar, asi que esta al dia.
$caso = AltaCaso $DniBeca 'Becado'; $idBeca = $caso.id
Chk 'EstadoDeportivo' 'alta del jugador del caso beca' (($caso.s -in 200, 201) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),85000,0,'$(& $f $p1)',0,'Cuota')" | Out-Null
Chk 'EstadoDeportivo' 'con una beca que deja la cuota en $0, la API lo informa habilitado' ((EstadoApi $DniBeca) -eq 'habilitado') (EstadoApi $DniBeca)
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniBeca; metodoRegistro = 'DNI_MANUAL' }
Chk 'EstadoDeportivo' 'y el QR lo deja entrar' ($r.s -eq 200 -and ($r.b | ConvertFrom-Json).accesoPermitido) "HTTP $($r.s) $(Corto $r.b)"

# Inscripcion: una inscripcion vencida e impaga es deuda, pero no cuenta para el estado deportivo (solo las cuotas, HU-033).
$caso = AltaCaso $DniInsc 'Inscripto'
Chk 'EstadoDeportivo' 'alta del jugador del caso inscripcion' (($caso.s -in 200, 201) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),30000,30000,'$(& $f $p2)',0,'Inscripcion')" | Out-Null
Chk 'EstadoDeportivo' 'una inscripcion vencida e impaga no lo inhabilita: la API lo informa habilitado' ((EstadoApi $DniInsc) -eq 'habilitado') (EstadoApi $DniInsc)
$cuotasCaso = [int](SQ "SELECT COUNT(*) FROM PAGOS WHERE FK_id_jugador=$($caso.id) AND concepto='Cuota'")
SQ "INSERT PAGOS(FK_id_jugador,monto_base,monto_final,fecha_vencimiento,estado,concepto) VALUES ($($caso.id),85000,85000,'$(& $f $p1)',0,'Cuota')" | Out-Null
Chk 'EstadoDeportivo' 'con la inscripcion impaga y 1 cuota vencida queda en solo entrenamientos (no suma 2)' ($cuotasCaso -eq 0 -and (EstadoApi $DniInsc) -eq 'solo_entrenamientos') "API=$(EstadoApi $DniInsc)"

# Alta reciente sin ninguna cuota generada todavia: el estado tiene que estar definido y sin error.
$caso = AltaCaso $DniNuevo 'Nuevo'
Chk 'EstadoDeportivo' 'alta del jugador recien llegado' (($caso.s -in 200, 201) -and $caso.id -gt 0) "HTTP $($caso.s)"
SinCargos $caso.id
$r = Llamar 'GET' "$A/api/integracion/v1/estado-deuda/dni/$DniNuevo" $T; $e = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'EstadoDeportivo' 'sin cuotas todavia, la API responde 200 con estado habilitado' ($r.s -eq 200 -and $e.estado -eq 'habilitado' -and $e.accesoPermitido) "HTTP $($r.s) $(Corto $r.b)"

Write-Host '--- 3d. Listado y ficha del Deportivo: el estado de cuota es el del Administrativo' -ForegroundColor Cyan
# El Deportivo toma el estado de VISTA_ESTADO_DEUDA (una vista de la base que copia las reglas del Administrativo); el gateway lo reemplaza
# por el de la API. Hoy tienen que coincidir: si una prueba falla aca, la vista y las reglas de la API se desviaron.
function EstadoEnListado($token, $base, $dni) {
    $r = Llamar 'GET' "$base/api/jugadores" $token
    if ($r.s -ne 200) { return "HTTP $($r.s)" }
    foreach ($i in ($r.b | ConvertFrom-Json)) { if ($i.dni -eq $dni) { return [string]$i.estadoCuota } }
    return 'no figura'
}
$casos = @(
    @{ n = 'con beca (cuota en $0)'; dni = $DniBeca; esperado = 'AL D.A' },
    @{ n = 'inscripcion impaga + 1 cuota vencida (solo entrenamientos)'; dni = $DniInsc; esperado = '^PENDIENTE$' },
    @{ n = 'con 2 cuotas vencidas'; dni = $DniB; esperado = '^INHABILITADO$' }
)
foreach ($caso in $casos) {
    $porGateway = EstadoEnListado $T $G $caso.dni
    $directo = EstadoEnListado $T $D $caso.dni
    Chk 'Listado' "$($caso.n): el listado por el gateway muestra el estado del Administrativo" ($porGateway -match $caso.esperado) "gateway=$porGateway"
    Chk 'Listado' "$($caso.n): coincide con lo que muestra el Deportivo por su cuenta (la vista)" ($porGateway -eq $directo) "gateway=$porGateway directo=$directo"
}
$r = Llamar 'GET' "$G/api/jugadores/$idBeca" $T; $ficha = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Listado' 'la ficha tambien muestra el estado del Administrativo' ($r.s -eq 200 -and [string]$ficha.estadoCuota -match 'AL D.A') "HTTP $($r.s) estado=$($ficha.estadoCuota)"
Chk 'Listado' 'el resto de la ficha llega intacto (nombre, DNI, categoria)' ($ficha.dni -eq $DniBeca -and $ficha.nombre -eq 'Caso' -and $ficha.idCategoria -eq 3) "dni=$($ficha.dni) nombre=$($ficha.nombre) categoria=$($ficha.idCategoria)"
$r = Llamar 'GET' "$G/api/jugadores" $TD
$lista = if ($r.s -eq 200) { @($r.b | ConvertFrom-Json) } else { @() }
Chk 'Listado' 'el Director Tecnico ve solo su categoria' ($r.s -eq 200 -and $lista.Count -gt 0 -and @($lista | Where-Object { $_.idCategoria -ne 3 }).Count -eq 0) "HTTP $($r.s) jugadores=$($lista.Count)"
$r = Llamar 'GET' "$G/api/jugadores/999999" $T; Chk 'Listado' 'una ficha inexistente sigue siendo 404' ($r.s -eq 404) "HTTP $($r.s)"

Write-Host '--- 4. Baja' -ForegroundColor Cyan
$r = Llamar 'DELETE' "$G/api/jugadores/$id" $TM; Chk 'Baja' 'la medica no puede dar de baja (403)' ($r.s -eq 403) "HTTP $($r.s)"
$r = Llamar 'DELETE' "$G/api/jugadores/$id" $T; Chk 'Baja' 'la baja se registra (200)' ($r.s -eq 200) "HTTP $($r.s) $(Corto $r.b)"
Chk 'Baja' 'es baja logica: el jugador sigue en la base, inactivo y con fecha' ((SQ "SELECT CAST(activo AS varchar)+'/'+CASE WHEN fecha_baja IS NULL THEN 'sinfecha' ELSE 'confecha' END FROM JUGADORES WHERE PK_id_jugador=$id") -eq '0/confecha') ''
$r = Llamar 'DELETE' "$G/api/jugadores/999999" $T; Chk 'Baja' 'jugador inexistente: 404' ($r.s -eq 404) "HTTP $($r.s) $(Corto $r.b)"
# Un jugador dado de baja no debe figurar en los listados. El Deportivo sin modificar no filtra por "activo", asi que sin el gateway seguiria apareciendo.
$estadoBaja = EstadoEnListado $T $G $DniA
$directoBaja = EstadoEnListado $T $D $DniA
Chk 'Listado' 'el Deportivo por su cuenta sigue mostrando al jugador dado de baja (por eso el gateway lo oculta)' ($directoBaja -match 'AL D.A') "directo=$directoBaja"
Chk 'Listado' 'por el gateway el jugador dado de baja no figura en el listado' ($estadoBaja -eq 'no figura') "gateway=$estadoBaja"
$r = Llamar 'GET' "$G/api/categorias/3/jugadores" $T
Chk 'Listado' 'ni en el plantel de su categoria' ($r.s -eq 200 -and $r.b -notmatch $DniA) "HTTP $($r.s)"
$r = Llamar 'GET' "$D/api/categorias/3/jugadores" $T
Chk 'Listado' 'aunque el plantel del Deportivo por su cuenta si lo incluye' ($r.s -eq 200 -and $r.b -match $DniA) "HTTP $($r.s)"
$r = Llamar 'GET' "$G/api/jugadores/$id" $T; $fichaBaja = if ($r.s -eq 200) { $r.b | ConvertFrom-Json } else { $null }
Chk 'Listado' 'la ficha de un dado de baja sigue disponible y dice BAJA' ($r.s -eq 200 -and [string]$fichaBaja.estadoCuota -eq 'BAJA') "HTTP $($r.s) estado=$($fichaBaja.estadoCuota)"
$r = Llamar 'POST' "$G/api/asistencias/verificar-y-registrar" $T @{ dni = $DniA; metodoRegistro = 'DNI_MANUAL' }; Chk 'QR' 'jugador dado de baja ya no entra (422)' ($r.s -eq 422) "HTTP $($r.s) $(Corto $r.b)"

Write-Host '--- 5. Revocacion de acceso' -ForegroundColor Cyan
$TX = Entrar '30000003'
$r = Llamar 'GET' "$G/api/jugadores" $TX; Chk 'Revocacion' 'la medica entra' ($r.s -eq 200) "HTTP $($r.s)"
SQ "UPDATE USUARIOS SET token_version = token_version + 1 WHERE PK_id_usuario = (SELECT u.PK_id_usuario FROM USUARIOS u JOIN PERSONAS p ON p.PK_id_persona=u.FK_id_persona WHERE p.dni='30000003')" | Out-Null
Start-Sleep 12
$r = Llamar 'GET' "$G/api/jugadores" $TX; Chk 'Revocacion' 'al revocarle el acceso, el mismo token deja de servir en el Deportivo' ($r.s -eq 401) "HTTP $($r.s)"

Write-Host '--- 6. Traspaso de sesion al Deportivo (pagina /__sso, ejecutada con un navegador simulado)' -ForegroundColor Cyan
$htmlSso = Join-Path $env:TEMP 'sso-gateway.html'
[IO.File]::WriteAllText($htmlSso, (Llamar 'GET' "$G/__sso").b, (New-Object Text.UTF8Encoding($false)))
function Sso($fragmento) { (node (Join-Path $PSScriptRoot 'sso-simular.js') $htmlSso $fragmento) | ConvertFrom-Json }
$TMn = Entrar '30000003'; $TAdm = Entrar '30000005'; $TDn = Entrar '30000004'
$o = Sso "t=$T";   Chk 'SSO' 'SuperAdmin entra al inicio del Deportivo (/admin), no a la eleccion propia de ellos' ($o.replace -eq '/admin' -and $o.storage.user_rol -eq 'Administrador (Tesorero)') (($o | ConvertTo-Json -Compress))
$o = Sso "t=$T&to=/admin/registro-personas"; Chk 'SSO' 'SuperAdmin puede ir directo a Registro de personas' ($o.replace -eq '/admin/registro-personas') (($o | ConvertTo-Json -Compress))
$o = Sso "t=$TMn"; Chk 'SSO' 'la medica va directo a su pantalla (/medico)' ($o.replace -eq '/medico' -and $o.storage.user_rol -like 'M?dico') (($o | ConvertTo-Json -Compress))
$o = Sso "t=$TDn"; Chk 'SSO' 'el Director Tecnico va directo a /dt' ($o.replace -eq '/dt') (($o | ConvertTo-Json -Compress))
$o = Sso "t=$TAdm"; Chk 'SSO' 'el Administrador del portal (rol 2) NO entra al Deportivo y no se guarda nada' ($o.replace -match 'sesion=sin-acceso' -and -not $o.storage.jwt_token) (($o | ConvertTo-Json -Compress))
$o = Sso "t=$T&to=//sitio-ajeno.com"; Chk 'SSO' 'un destino fuera del sitio (//...) se ignora' ($o.replace -eq '/admin') (($o | ConvertTo-Json -Compress))
$o = Sso "t=$T&to=https://sitio-ajeno.com"; Chk 'SSO' 'un destino con otro dominio se ignora' ($o.replace -eq '/admin') (($o | ConvertTo-Json -Compress))
$o = Sso ""; Chk 'SSO' 'sin token vuelve al login unico' ($o.replace -match '/login$' -and -not $o.storage.jwt_token) (($o | ConvertTo-Json -Compress))
$o = Sso "t=basura.basura.basura"; Chk 'SSO' 'un token ilegible no se guarda' (-not $o.storage.jwt_token) (($o | ConvertTo-Json -Compress))
$o = Sso "t=$T"; Chk 'SSO' 'el token se borra de la barra de direcciones' ($o.barraLimpiada) ''

$fallas = @($res | Where-Object { -not $_.Ok }).Count
Write-Host ("`nTotal: {0} | pasan: {1} | fallan: {2}" -f $res.Count, ($res.Count - $fallas), $fallas) -ForegroundColor $(if ($fallas) { 'Red' } else { 'Green' })
exit ([int]($fallas -gt 0))

