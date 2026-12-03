using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Extensions.Options;

namespace CaccGateway.Integracion;

public enum ResultadoLlamada { Ok, Rechazada, NoResponde }

public sealed record RespuestaLlamada(ResultadoLlamada Resultado, int CodigoHttp = 0, string? Mensaje = null, int? IdJugador = null, bool? Creado = null, JsonObject? Cuerpo = null);

// Único lugar desde donde el gateway le habla a la API del Administrativo (contrato de integración v1). Reenvía el token del
// usuario (es el mismo en los dos portales) y la credencial de sistema X-Integration-Key, que no se escribe en los logs.
// Las decisiones (deuda, género y categoría, baja) las toma esa API; el gateway solo traduce.
public sealed class AdministrativoCliente
{
    public const string CabeceraClave = "X-Integration-Key";
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    private readonly HttpClient _http;
    private readonly string _clave;
    private readonly ILogger<AdministrativoCliente> _logger;

    public AdministrativoCliente(HttpClient http, IOptions<GatewayOptions> opciones, ILogger<AdministrativoCliente> logger)
    {
        _http = http;
        _clave = opciones.Value.ClaveIntegracion?.Trim() ?? string.Empty;
        _logger = logger;
    }

    // Ingreso al club (QR o DNI). El Administrativo consulta la deuda y registra la asistencia; acá llega su resultado.
    public Task<RespuestaLlamada> RegistrarIngresoAsync(string dni, string? metodoRegistro, string? observaciones, string? autorizacion, CancellationToken ct) =>
        EnviarAsync(HttpMethod.Post, "api/integracion/v1/ingresos", autorizacion,
            JsonSerializer.Serialize(new { dni, metodoRegistro, observaciones }, Json), ct);

    // Alta del jugador con las reglas del Administrativo (género, categoría, inscripción y cuota del mes). Idempotente por DNI.
    public Task<RespuestaLlamada> AltaJugadorAsync(string dni, string nombre, string apellido, string genero, string? fechaNacimiento,
        int idCategoria, string? autorizacion, CancellationToken ct) =>
        EnviarAsync(HttpMethod.Post, "api/integracion/v1/jugadores", autorizacion,
            JsonSerializer.Serialize(new { dni, nombre, apellido, genero, fechaNacimiento, idCategoria }, Json), ct);

    // Estado de muchos jugadores a la vez (para los listados). Devuelve null si el Administrativo no responde o responde algo que no es suyo;
    // los DNI que no son de un jugador de su alcance simplemente no figuran. Nunca hay montos: solo el estado.
    public async Task<Dictionary<string, string>?> EstadoPorLoteAsync(IReadOnlyCollection<string> dnis, string? autorizacion, CancellationToken ct)
    {
        var resultado = new Dictionary<string, string>();
        const int maximoPorPedido = 500;
        foreach (var tanda in dnis.Chunk(maximoPorPedido))
        {
            var r = await EnviarAsync(HttpMethod.Post, "api/integracion/v1/estado-deuda/lote", autorizacion,
                JsonSerializer.Serialize(new { dnis = tanda }, Json), ct);
            if (r.Resultado != ResultadoLlamada.Ok || r.Cuerpo?["items"] is not JsonArray items) return null;
            foreach (var item in items)
            {
                string? dni = item?["dni"]?.GetValue<string>(), estado = item?["estado"]?.GetValue<string>();
                if (dni is not null && estado is not null) resultado[dni] = estado;
            }
        }
        return resultado;
    }

    // Baja lógica (HU-057): la registra el Administrativo con su origen y responsable; no se borra nada.
    public Task<RespuestaLlamada> DarDeBajaAsync(int idJugador, DateOnly fecha, string? autorizacion, CancellationToken ct) =>
        EnviarAsync(HttpMethod.Post, $"api/integracion/v1/jugadores/{idJugador}/baja", autorizacion,
            JsonSerializer.Serialize(new { fechaBaja = fecha.ToString("yyyy-MM-dd") }), ct);

    private async Task<RespuestaLlamada> EnviarAsync(HttpMethod metodo, string ruta, string? autorizacion, string? cuerpo, CancellationToken ct)
    {
        using var pedido = new HttpRequestMessage(metodo, ruta);
        if (_clave.Length > 0) pedido.Headers.TryAddWithoutValidation(CabeceraClave, _clave);
        if (!string.IsNullOrWhiteSpace(autorizacion) && AuthenticationHeaderValue.TryParse(autorizacion, out var valor))
            pedido.Headers.Authorization = valor;
        if (cuerpo is not null) pedido.Content = new StringContent(cuerpo, Encoding.UTF8, "application/json");
        try
        {
            using var respuesta = await _http.SendAsync(pedido, ct);
            int codigo = (int)respuesta.StatusCode;
            JsonObject? json = await LeerObjetoAsync(respuesta, ct);

            if (respuesta.IsSuccessStatusCode)
            {
                // Un 200 que no trae el JSON del Administrativo (por ejemplo, la pagina de un proxy) no es una respuesta suya.
                if (json is null) return new RespuestaLlamada(ResultadoLlamada.NoResponde, codigo);
                int? id = json["idJugador"]?.GetValue<int>();
                bool? creado = json["creado"]?.GetValue<bool>();
                return new RespuestaLlamada(ResultadoLlamada.Ok, codigo, IdJugador: id, Creado: creado, Cuerpo: json);
            }

            string? mensaje = json?["mensaje"]?.GetValue<string>();
            // 409 en la baja: ya figura dado de baja. Para el Deportivo es lo mismo que haberlo logrado.
            if (codigo == 409 && mensaje is not null && ruta.EndsWith("/baja", StringComparison.Ordinal))
                return new RespuestaLlamada(ResultadoLlamada.Ok, codigo, mensaje);
            // 4xx con mensaje: el Administrativo entendio el pedido y dijo que no corresponde. Un 404 vacio es una ruta inexistente.
            if (codigo is 401 or 403 || (codigo is >= 400 and < 500 && mensaje is not null))
                return new RespuestaLlamada(ResultadoLlamada.Rechazada, codigo, mensaje ?? "Sin permiso en el Portal Administrativo.");

            _logger.LogWarning("El Administrativo respondió {Codigo} en {Ruta}.", codigo, ruta);
            return new RespuestaLlamada(ResultadoLlamada.NoResponde, codigo);
        }
        catch (Exception ex) when (!ct.IsCancellationRequested && ex is HttpRequestException or TaskCanceledException or JsonException or NotSupportedException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "No se pudo llamar al Administrativo ({Ruta}).", ruta);
            return new RespuestaLlamada(ResultadoLlamada.NoResponde);
        }
    }

    private static async Task<JsonObject?> LeerObjetoAsync(HttpResponseMessage respuesta, CancellationToken ct)
    {
        try { return await JsonNode.ParseAsync(await respuesta.Content.ReadAsStreamAsync(ct), cancellationToken: ct) as JsonObject; }
        catch (JsonException) { return null; }
    }
}
