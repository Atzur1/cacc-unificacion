using System.Text.Json;

namespace CaccGateway;

// El Deportivo se sirve sin modificar, pero varios botones suyos navegan DENTRO de su página hacia su propia pantalla de ingreso
// (/login, al cerrar sesión) y hacia su propia elección de portales (/admin/portales). Esas dos pantallas no existen en la
// unificación: el ingreso y la elección de portales son del Administrativo. Como esa navegación no pasa por el servidor, el gateway
// agrega al servir la página un script chico que manda esas dos rutas al sitio que corresponde. No toca ningún archivo de ellos.
public static class PuenteDeNavegacion
{
    public const string RutaScript = "/__cacc/puente.js";
    private const string Etiqueta = $"<script src=\"{RutaScript}\"></script>";

    // Inserta el script justo antes de cerrar <head>, para que corra antes que la aplicación.
    public static string Inyectar(string html) =>
        html.Contains(RutaScript, StringComparison.Ordinal) ? html
        : html.Contains("</head>", StringComparison.OrdinalIgnoreCase)
            ? html.Replace("</head>", Etiqueta + "</head>", StringComparison.OrdinalIgnoreCase)
            : Etiqueta + html;

    public static string Script(string urlAdministrativo)
    {
        string baseUrl = urlAdministrativo.TrimEnd('/');
        return $$"""
            (function () {
              var LOGIN = {{JsonSerializer.Serialize(baseUrl + "/")}};
              var PORTALES = {{JsonSerializer.Serialize(baseUrl + "/portales")}};
              function destino(url) {
                try {
                  var ruta = new URL(url, location.href).pathname.replace(/\/+$/, '') || '/';
                  if (ruta === '/login') return LOGIN;
                  if (ruta === '/admin/portales' || ruta === '/seleccion-portales') return PORTALES;
                } catch (e) { }
                return null;
              }
              ['pushState', 'replaceState'].forEach(function (metodo) {
                var original = history[metodo];
                history[metodo] = function (estado, titulo, url) {
                  var hacia = url == null ? null : destino(url);
                  if (hacia) { location.assign(hacia); return; }
                  return original.apply(this, arguments);
                };
              });
              var inicial = destino(location.href);
              if (inicial) location.replace(inicial);
            })();
            """;
    }
}
