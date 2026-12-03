using System.Net;
using System.Text;
using CaccGateway;
using CaccGateway.Integracion;
using CaccGateway.Seguridad;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.Extensions.FileProviders;
using Microsoft.Extensions.Options;
using Microsoft.IdentityModel.Tokens;
using Yarp.ReverseProxy.Configuration;

// Puerta de entrada del Portal Deportivo. El Deportivo se sirve SIN modificar; todo lo que conecta los dos sistemas vive acá:
//  - el login es el del Administrativo (acá se redirige y se recibe la sesión en /__sso);
//  - la sesión se revalida contra la base en cada pedido (revocación de acceso);
//  - alta, baja y QR de jugadores pasan por las reglas del Administrativo (género/categoría, baja lógica, deuda).
var builder = WebApplication.CreateBuilder(args);
var configuracion = builder.Configuration;

builder.Services.Configure<GatewayOptions>(configuracion.GetSection(GatewayOptions.Seccion));
var opciones = configuracion.GetSection(GatewayOptions.Seccion).Get<GatewayOptions>() ?? new GatewayOptions();

string clave = configuracion["JwtSettings:Key"] ?? throw new InvalidOperationException("Falta JwtSettings:Key.");
if (Encoding.UTF8.GetByteCount(clave) < 32) throw new InvalidOperationException("JwtSettings:Key debe tener al menos 32 caracteres.");

builder.Services.AddMemoryCache();
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton<SesionVigente>();

builder.Services.AddHttpClient<AdministrativoCliente>(c =>
{
    c.BaseAddress = new Uri(opciones.AdministrativoApiUrl.TrimEnd('/') + "/");
    c.Timeout = TimeSpan.FromSeconds(Math.Max(1, opciones.TimeoutAdministrativoSegundos));
});
builder.Services.AddHttpClient("deportivo", c =>
{
    c.BaseAddress = new Uri(opciones.DeportivoApiUrl.TrimEnd('/') + "/");
    c.Timeout = TimeSpan.FromSeconds(30);
});

builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme).AddJwtBearer(o =>
{
    o.RequireHttpsMetadata = false;
    o.MapInboundClaims = true; // el rol llega como ClaimTypes.Role, igual que en las dos APIs
    o.TokenValidationParameters = new TokenValidationParameters
    {
        ValidateIssuer = true, ValidateAudience = true, ValidateLifetime = true, ValidateIssuerSigningKey = true,
        ValidIssuer = configuracion["JwtSettings:Issuer"],
        ValidAudience = configuracion["JwtSettings:Audience"],
        IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(clave)),
        ClockSkew = TimeSpan.Zero
    };
    o.Events = new JwtBearerEvents
    {
        OnTokenValidated = async contexto =>
        {
            var p = contexto.Principal;
            if (!int.TryParse(p?.FindFirst("idUsuario")?.Value, out int id)
                || !int.TryParse(p?.FindFirst("rol_portal")?.Value, out int rol)
                || !int.TryParse(p?.FindFirst("tokenVersion")?.Value, out int version))
            {
                contexto.Fail("Token inválido.");
                return;
            }
            var sesiones = contexto.HttpContext.RequestServices.GetRequiredService<SesionVigente>();
            if (!await sesiones.EsVigenteAsync(id, rol, version, contexto.HttpContext.RequestAborted))
                contexto.Fail("Usuario inactivo o permisos revocados.");
        }
    };
});
builder.Services.AddAuthorization();

// Todo lo que no tiene una regla propia pasa tal cual a la API del Deportivo.
builder.Services.AddReverseProxy().LoadFromMemory(
    [new RouteConfig { RouteId = "deportivo-api", ClusterId = "deportivo", AuthorizationPolicy = "default", Match = new RouteMatch { Path = "/api/{**resto}" } }],
    [new ClusterConfig
    {
        ClusterId = "deportivo",
        Destinations = new Dictionary<string, DestinationConfig> { ["api"] = new() { Address = opciones.DeportivoApiUrl.TrimEnd('/') + "/" } }
    }]);

var app = builder.Build();

app.UseAuthentication();
app.UseAuthorization();

// Su login queda desactivado: hay un solo login, el del Administrativo.
app.MapMethods("/api/auth/{**resto}", ["GET", "POST", "PUT", "DELETE"], () =>
    Results.Json(new { message = "El inicio de sesión es único: ingresá desde el Portal Administrativo." }, statusCode: 410));

// Para el healthcheck del contenedor: no toca la base ni a ninguna de las dos APIs.
app.MapGet("/healthz", () => Results.Text("ok"));

Endpoints.Mapear(app);

string destinoLogin = opciones.AdministrativoFrontUrl.TrimEnd('/') + "/login";
app.MapGet("/", () => Results.Redirect(destinoLogin));
app.MapGet("/login", () => Results.Redirect(destinoLogin));

// Recibe la sesión del login único. El token viaja en el fragmento (#), que el navegador no manda a ningún servidor ni queda en logs.
app.MapGet("/__sso", () => Results.Content(PaginaSso.Html(destinoLogin), "text/html; charset=utf-8"));

app.MapReverseProxy();

if (!string.IsNullOrWhiteSpace(opciones.CarpetaFrontendDeportivo))
{
    string carpeta = Path.GetFullPath(opciones.CarpetaFrontendDeportivo, app.Environment.ContentRootPath);
    if (Directory.Exists(carpeta))
    {
        var archivos = new PhysicalFileProvider(carpeta);
        string indexHtml = PuenteDeNavegacion.Inyectar(File.ReadAllText(Path.Combine(carpeta, "index.html")));
        app.MapGet(PuenteDeNavegacion.RutaScript, () => Results.Content(PuenteDeNavegacion.Script(opciones.AdministrativoFrontUrl), "application/javascript; charset=utf-8"));
        // index.html lo sirve el gateway con el puente de navegacion agregado; el resto de los archivos, tal cual.
        app.UseStaticFiles(new StaticFileOptions { FileProvider = archivos });
        app.MapFallback(async ctx =>
        {
            if (ctx.Request.Path.StartsWithSegments("/api")) { ctx.Response.StatusCode = StatusCodes.Status404NotFound; return; }
            ctx.Response.ContentType = "text/html; charset=utf-8";
            await ctx.Response.WriteAsync(indexHtml);
        });
    }
    else
    {
        app.Logger.LogWarning("No existe la carpeta del FrontEnd del Deportivo: {Carpeta}. Se sirve solo la API.", carpeta);
    }
}

app.Run();

public partial class Program;
