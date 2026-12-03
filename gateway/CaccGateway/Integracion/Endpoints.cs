using System.Net;
using System.Security.Claims;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace CaccGateway.Integracion;

// Las reglas del negocio que el Deportivo (sin modificar) no conoce y que acá se hacen cumplir antes de que el pedido llegue a su API.
public static class Endpoints
{
    // Roles de ROLES que escriben jugadores / escanean el QR (los mismos que exige la API del Deportivo).
    private static readonly string[] Administradores = ["Administrador (Tesorero)", "Tesorero"];
    private static readonly string[] EscanenQr = ["Administrador (Tesorero)", "Tesorero", "Don QR", "Director Técnico"];

    public static void Mapear(WebApplication app)
    {
        // Listado y ficha: se muestran con el estado de cuota del Administrativo, no con el calculo propio del Deportivo.
        app.MapGet("/api/jugadores", ListadosConEstado.Reenviar).RequireAuthorization();
        app.MapGet("/api/jugadores/{id:int}", ListadosConEstado.Reenviar).RequireAuthorization();
        app.MapGet("/api/categorias/{id:int}/jugadores", ListadosConEstado.Reenviar).RequireAuthorization();
        app.MapPost("/api/jugadores", AltaJugador).RequireAuthorization();
        app.MapDelete("/api/jugadores/{id:int}", BajaJugador).RequireAuthorization();
        app.MapPost("/api/asistencias/verificar-y-registrar", VerificarYRegistrar).RequireAuthorization();
    }

    private static bool Tiene(ClaimsPrincipal usuario, string[] roles) => roles.Any(usuario.IsInRole);

    private static IResult Mensaje(int codigo, string mensaje) => Results.Json(new { message = mensaje }, statusCode: codigo);

    // ---- Alta ----
    // La API del Deportivo, tal cual está, NO puede dar de alta jugadores en la base unificada: su INSERT ... OUTPUT falla con los
    // triggers de auditoría de PERSONAS y no manda el género, que la base exige. Por eso el alta se hace en dos pasos:
    //   1) el Administrativo crea la persona y el jugador (género, categoría, inscripción y cuota con sus reglas);
    //   2) el Deportivo completa sus propios datos (posición, club de origen, apto físico, tutor, ficha) con su PUT de siempre.
    private static readonly string[] Posiciones = ["ARQUERO", "DEFENSOR", "MEDIOCAMPISTA", "VOLANTE", "DELANTERO", "DELANTERA"];

    private static async Task<IResult> AltaJugador(HttpContext http, IHttpClientFactory fabrica, AdministrativoCliente administrativo,
        ILogger<Program> log, CancellationToken ct)
    {
        if (!Tiene(http.User, Administradores)) return Results.StatusCode(StatusCodes.Status403Forbidden);

        JsonObject? cuerpo;
        try { cuerpo = await JsonNode.ParseAsync(http.Request.Body, cancellationToken: ct) as JsonObject; }
        catch (JsonException) { cuerpo = null; }
        if (cuerpo is null) return Mensaje(400, "El cuerpo del pedido no es válido.");

        string dni = (Texto(cuerpo, "dni") ?? "").Replace(".", "").Replace(" ", "").Trim();
        string nombre = (Texto(cuerpo, "nombre") ?? "").Trim();
        string apellido = (Texto(cuerpo, "apellido") ?? "").Trim();
        string genero = (Texto(cuerpo, "genero") ?? "").Trim();
        string? posicion = Texto(cuerpo, "posicion");

        if (nombre.Length == 0 || dni.Length == 0) return Mensaje(400, "El nombre y el DNI son obligatorios.");
        if (genero.Length == 0) return Mensaje(400, "El género es obligatorio.");
        if (!string.IsNullOrWhiteSpace(posicion) && !Posiciones.Contains(posicion.Trim().ToUpperInvariant()))
            return Mensaje(400, "La posición debe ser Arquero, Defensor, Mediocampista o Delantero.");

        // La categoría viaja como id (en texto, "3"). Que exista lo valida el Administrativo.
        if (!int.TryParse((Texto(cuerpo, "idCategoria") ?? Texto(cuerpo, "categoria"))?.Trim(), out int categoria) || categoria <= 0)
            return Mensaje(400, "La categoría es obligatoria.");
        int? idCategoria = categoria;

        var tutor = cuerpo.FirstOrDefault(p => string.Equals(p.Key, "tutor", StringComparison.OrdinalIgnoreCase)).Value as JsonObject;
        if (tutor is not null && string.Equals(dni, (Texto(tutor, "dni") ?? "").Replace(".", "").Replace(" ", "").Trim(), StringComparison.Ordinal))
            return Mensaje(400, "El jugador no puede ser su propio tutor o responsable.");

        string autorizacion = http.Request.Headers.Authorization.ToString();
        var alta = await administrativo.AltaJugadorAsync(dni, nombre, apellido, genero, Texto(cuerpo, "fechaNacimiento"), idCategoria.Value, autorizacion, ct);
        if (alta.Resultado != ResultadoLlamada.Ok || alta.IdJugador is not int idJugador)
        {
            return alta.Resultado == ResultadoLlamada.NoResponde
                ? Mensaje(503, "El Portal Administrativo no responde. El jugador no se dio de alta; intentá de nuevo en unos minutos.")
                : Mensaje(alta.CodigoHttp is >= 400 and < 600 ? alta.CodigoHttp : 422, alta.Mensaje ?? "El Portal Administrativo rechazó el alta.");
        }

        // El alta del Administrativo es idempotente por DNI: si el jugador ya existía no se crea nada, y no hay que pisar sus datos.
        if (alta.Creado == false) return Mensaje(409, "Ya existe un jugador con ese DNI.");

        // Paso 2: los datos propios del Deportivo. Se le manda su PUT completo, con la categoría ya resuelta.
        var perfil = (JsonObject)cuerpo.DeepClone();
        foreach (var clave in perfil.Select(p => p.Key).Where(k => string.Equals(k, "categoria", StringComparison.OrdinalIgnoreCase)).ToList()) perfil.Remove(clave);
        perfil["idCategoria"] = idCategoria.Value;
        perfil["dni"] = dni;

        using var pedido = new HttpRequestMessage(HttpMethod.Put, $"api/jugadores/{idJugador}")
        {
            Content = new StringContent(perfil.ToJsonString(), System.Text.Encoding.UTF8, "application/json")
        };
        CopiarAutorizacion(http, pedido);
        using var respuesta = await fabrica.CreateClient("deportivo").SendAsync(pedido, ct);
        if (!respuesta.IsSuccessStatusCode)
        {
            string detalle = await respuesta.Content.ReadAsStringAsync(ct);
            log.LogError("Alta del jugador {Id} creada en el Administrativo pero el Deportivo rechazó sus datos ({Codigo}): {Detalle}", idJugador, (int)respuesta.StatusCode, detalle);
            return Results.Json(new
            {
                message = "El jugador se dio de alta, pero no se pudieron guardar todos sus datos deportivos. Completalos desde su ficha.",
                idJugador, dni, nombre, apellido
            }, statusCode: StatusCodes.Status207MultiStatus);
        }

        return Results.Json(new { message = "Jugador creado con éxito.", idJugador, dni, nombre, apellido }, statusCode: StatusCodes.Status201Created);
    }

    private static string? Texto(JsonObject o, string clave) =>
        o.FirstOrDefault(p => string.Equals(p.Key, clave, StringComparison.OrdinalIgnoreCase)).Value?.ToString();

    // ---- Baja: siempre lógica y la registra el Administrativo (HU-057). El borrado físico del Deportivo nunca se ejecuta. ----
    private static async Task<IResult> BajaJugador(int id, HttpContext http, AdministrativoCliente administrativo, TimeProvider reloj, CancellationToken ct)
    {
        if (!Tiene(http.User, Administradores)) return Results.StatusCode(StatusCodes.Status403Forbidden);

        var hoy = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(reloj.GetUtcNow(), FechaDelClub).DateTime);
        var resultado = await administrativo.DarDeBajaAsync(id, hoy, http.Request.Headers.Authorization.ToString(), ct);
        return resultado.Resultado switch
        {
            ResultadoLlamada.Ok => Results.Json(new { message = "Jugador dado de baja correctamente." }),
            ResultadoLlamada.Rechazada when resultado.CodigoHttp == 404 => Mensaje(404, $"Jugador con ID {id} no encontrado."),
            ResultadoLlamada.Rechazada => Mensaje(resultado.CodigoHttp is 401 or 403 ? resultado.CodigoHttp : 422, resultado.Mensaje ?? "No se pudo registrar la baja."),
            _ => Mensaje(503, "El Portal Administrativo no responde. La baja no se registró; intentá de nuevo en unos minutos.")
        };
    }

    private static readonly TimeZoneInfo FechaDelClub = BuscarZona();

    private static TimeZoneInfo BuscarZona()
    {
        foreach (var id in new[] { "Argentina Standard Time", "America/Argentina/Buenos_Aires" })
        {
            try { return TimeZoneInfo.FindSystemTimeZoneById(id); } catch (TimeZoneNotFoundException) { }
        }
        return TimeZoneInfo.CreateCustomTimeZone("ART", TimeSpan.FromHours(-3), "ART", "ART");
    }

    // ---- QR / DNI: lo decide el Administrativo (deuda, baja, personal); el gateway traduce su respuesta a la forma que lee el Deportivo. ----
    public sealed record AsistenciaPedido(string? Dni, string? MetodoRegistro, string? Observaciones);

    private static async Task<IResult> VerificarYRegistrar(AsistenciaPedido? pedido, HttpContext http, AdministrativoCliente administrativo, CancellationToken ct)
    {
        if (!Tiene(http.User, EscanenQr)) return Results.StatusCode(StatusCodes.Status403Forbidden);
        if (pedido is null || string.IsNullOrWhiteSpace(pedido.Dni)) return Mensaje(400, "El DNI es obligatorio.");

        var r = await administrativo.RegistrarIngresoAsync(pedido.Dni.Trim(), pedido.MetodoRegistro, pedido.Observaciones, http.Request.Headers.Authorization.ToString(), ct);
        if (r.Resultado == ResultadoLlamada.NoResponde)
            return Mensaje(503, "No se pudo verificar la deuda con el Portal Administrativo. Ingreso no registrado.");
        if (r.Resultado == ResultadoLlamada.Rechazada)
        {
            return r.CodigoHttp is 401 or 403
                ? Mensaje(r.CodigoHttp, "El Portal Administrativo no reconoce esta sesión. Volvé a iniciar sesión.")
                : Mensaje(r.CodigoHttp is >= 400 and < 600 ? r.CodigoHttp : 422, r.Mensaje ?? "No se pudo registrar el ingreso.");
        }

        var j = r.Cuerpo!;
        string estado = j["estado"]?.GetValue<string>() ?? "";
        // El Deportivo muestra el aviso segun "cuotasVencidas"; se informa el equivalente al estado, nunca montos reales.
        int cuotas = estado switch { "" or "habilitado" => 0, "solo_entrenamientos" => 1, _ => 2 };
        return Results.Json(new
        {
            accesoPermitido = j["accesoPermitido"]?.GetValue<bool>() ?? false,
            estadoAcceso = j["estadoAcceso"]?.GetValue<string>() ?? "",
            estadoRegistro = j["estadoRegistro"]?.GetValue<string>() ?? "",
            asistenciaRegistrada = j["asistenciaRegistrada"]?.GetValue<bool>() ?? false,
            yaRegistrada = j["yaRegistrada"]?.GetValue<bool>() ?? false,
            mensaje = j["mensaje"]?.GetValue<string>() ?? "",
            estado = estado.Length == 0 ? null : estado,
            deudaTotal = 0m,
            cuotasVencidas = cuotas
        });
    }

    internal static void CopiarAutorizacion(HttpContext http, HttpRequestMessage pedido)
    {
        string autorizacion = http.Request.Headers.Authorization.ToString();
        if (!string.IsNullOrWhiteSpace(autorizacion) && System.Net.Http.Headers.AuthenticationHeaderValue.TryParse(autorizacion, out var valor))
            pedido.Headers.Authorization = valor;
    }
}
