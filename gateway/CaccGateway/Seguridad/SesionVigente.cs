using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Options;

namespace CaccGateway.Seguridad;

// El API del Deportivo valida la firma del token pero no sabe si la cuenta se desactivó o si le revocaron el permiso: eso lo guarda
// el Administrativo en USUARIOS.token_version. El gateway hace esa comprobación (la misma que hace la API del Administrativo) en
// cada pedido, con un cache muy corto, para que una baja de acceso corte la sesión también en el Deportivo.
public sealed class SesionVigente
{
    private readonly string _conexion;
    private readonly IMemoryCache _cache;
    private readonly TimeSpan _vigencia;

    public SesionVigente(IConfiguration configuracion, IMemoryCache cache, IOptions<GatewayOptions> opciones)
    {
        _conexion = configuracion.GetConnectionString("DefaultConnection")
            ?? throw new InvalidOperationException("Falta ConnectionStrings:DefaultConnection.");
        _cache = cache;
        _vigencia = TimeSpan.FromSeconds(Math.Max(0, opciones.Value.CacheSesionSegundos));
    }

    public async Task<bool> EsVigenteAsync(int idUsuario, int rolPortal, int tokenVersion, CancellationToken ct)
    {
        string clave = $"sesion:{idUsuario}:{rolPortal}:{tokenVersion}";
        if (_vigencia > TimeSpan.Zero && _cache.TryGetValue(clave, out bool vigente)) return vigente;

        const string sql = @"SELECT 1 FROM USUARIOS
            WHERE PK_id_usuario = @id AND activo = 1 AND token_version = @version
              AND ((@rol = 0) OR (rol_portal = @rol AND acceso_portal = 1))";
        await using var conexion = new SqlConnection(_conexion);
        await conexion.OpenAsync(ct);
        await using var comando = new SqlCommand(sql, conexion);
        comando.Parameters.Add("@id", System.Data.SqlDbType.Int).Value = idUsuario;
        comando.Parameters.Add("@rol", System.Data.SqlDbType.Int).Value = rolPortal;
        comando.Parameters.Add("@version", System.Data.SqlDbType.Int).Value = tokenVersion;
        bool resultado = await comando.ExecuteScalarAsync(ct) is not null;

        if (_vigencia > TimeSpan.Zero) _cache.Set(clave, resultado, _vigencia);
        return resultado;
    }
}
