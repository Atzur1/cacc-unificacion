namespace CaccGateway;

// Sección "Gateway" de appsettings. Las claves (JWT, credencial de integración) se configuran por entorno, nunca en el repositorio.
public sealed class GatewayOptions
{
    public const string Seccion = "Gateway";

    // Dónde vive el login único (Portal Administrativo). Ahí se manda a quien llega sin sesión al Deportivo.
    public string AdministrativoFrontUrl { get; set; } = "http://localhost:4200";

    // API del Administrativo: fuente única de la deuda y de las bajas.
    public string AdministrativoApiUrl { get; set; } = "http://localhost:5118";

    // API del Deportivo, sin modificar. Solo el gateway debe poder llegar a ella.
    public string DeportivoApiUrl { get; set; } = "http://localhost:5191";

    // Compilado del FrontEnd del Deportivo, sin modificar.
    public string CarpetaFrontendDeportivo { get; set; } = string.Empty;

    // Credencial de sistema de la API de integración (X-Integration-Key).
    public string ClaveIntegracion { get; set; } = string.Empty;

    public int TimeoutAdministrativoSegundos { get; set; } = 3;

    // Cuánto se recuerda que una sesión sigue vigente antes de volver a mirar la base (revocación casi inmediata).
    public int CacheSesionSegundos { get; set; } = 10;
}
