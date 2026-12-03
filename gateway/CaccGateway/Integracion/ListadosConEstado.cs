using System.Text.Json.Nodes;

namespace CaccGateway.Integracion;

// El Deportivo (sin modificar) toma el estado de cuota de cada jugador de VISTA_ESTADO_DEUDA, una vista de la base que reproduce en SQL las
// reglas del Administrativo (es un puente transitorio: la fuente única de la deuda es la API del Administrativo, la misma que decide el
// ingreso por QR). Hoy los dos coinciden; para que el listado nunca se desvíe si una regla cambia solo del lado de la API, el gateway
// reemplaza ese campo por el de la API, en el listado y en la ficha. El resto de la respuesta se deja tal cual.
//
// Además: el Deportivo nunca filtra por JUGADORES.activo, así que un jugador dado de baja (baja lógica del Administrativo) seguiría figurando en
// sus listados como si estuviera al día. En los listados (no en la ficha) el gateway lo oculta.
public static class ListadosConEstado
{
    public const string SinVerificar = "SIN VERIFICAR";

    // Los textos que el Deportivo ya sabe pintar (verde, amarillo y rojo). Un estado desconocido o la baja no se disfrazan de "al día".
    public static string Texto(string? estado) => estado switch
    {
        "habilitado" => "AL DÍA",
        "solo_entrenamientos" => "PENDIENTE",
        "inhabilitado" => "INHABILITADO",
        "baja" => "BAJA",
        _ => SinVerificar
    };

    public static async Task<IResult> Reenviar(HttpContext http, IHttpClientFactory fabrica, AdministrativoCliente administrativo, ILogger<Program> log, CancellationToken ct)
    {
        using var pedido = new HttpRequestMessage(HttpMethod.Get, "api" + http.Request.Path.Value![4..] + http.Request.QueryString);
        Endpoints.CopiarAutorizacion(http, pedido);
        using var respuesta = await fabrica.CreateClient("deportivo").SendAsync(pedido, ct);
        string cuerpo = await respuesta.Content.ReadAsStringAsync(ct);
        string tipo = respuesta.Content.Headers.ContentType?.ToString() ?? "application/json";
        int codigo = (int)respuesta.StatusCode;
        if (!respuesta.IsSuccessStatusCode) return Results.Content(cuerpo, tipo, statusCode: codigo);

        JsonNode? json;
        try { json = JsonNode.Parse(cuerpo); } catch (System.Text.Json.JsonException) { return Results.Content(cuerpo, tipo, statusCode: codigo); }

        var jugadores = new List<JsonObject>();
        if (json is JsonArray lista) jugadores.AddRange(lista.OfType<JsonObject>());
        else if (json is JsonObject uno) jugadores.Add(uno);
        jugadores.RemoveAll(j => j["dni"] is null);
        if (jugadores.Count == 0) return Results.Content(cuerpo, tipo, statusCode: codigo);

        var dnis = jugadores.Select(j => Normalizar(j["dni"]!.ToString())).Where(d => d.Length > 0).Distinct().ToList();
        var estados = await administrativo.EstadoPorLoteAsync(dnis, http.Request.Headers.Authorization.ToString(), ct);
        // Si el Administrativo no responde, el listado conserva el valor de la vista: es una pantalla informativa y no tiene por que dejar de
        // funcionar. (El ingreso por QR es otra cosa: ahi sin respuesta no entra nadie.)
        if (estados is null)
        {
            log.LogWarning("No se pudo consultar el estado de cuota al Administrativo: el listado conserva el valor del Deportivo.");
            return Results.Content(cuerpo, tipo, statusCode: codigo);
        }

        foreach (var j in jugadores)
        {
            string dni = Normalizar(j["dni"]!.ToString());
            // Un DNI que el Administrativo no devuelve (no es un jugador de su alcance) conserva lo del Deportivo.
            if (!estados.TryGetValue(dni, out var estado)) continue;
            // El plantel por categoria no trae este campo: no se agrega donde el Deportivo no lo esperaba.
            if (j.ContainsKey("estadoCuota")) j["estadoCuota"] = Texto(estado);
            // Dado de baja: en un listado no figura. La ficha (un solo jugador) se muestra con estado BAJA.
            if (estado == "baja" && json is JsonArray arreglo) arreglo.Remove(j);
        }
        return Results.Content(json!.ToJsonString(), "application/json; charset=utf-8", statusCode: codigo);
    }

    private static string Normalizar(string dni) => new(dni.Where(char.IsDigit).ToArray());
}
