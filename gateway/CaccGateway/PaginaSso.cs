using System.Text.Json;

namespace CaccGateway;

// Página mínima que traspasa la sesión del login único al Deportivo (que se sirve sin modificar). Guarda las dos claves que el
// Deportivo ya lee (jwt_token y user_rol) y salta a la pantalla de inicio que corresponde al rol del propio token. No acepta
// destinos fuera del sitio. El token llega en el fragmento (#t=...), que el navegador no manda a ningún servidor ni queda en logs.
public static class PaginaSso
{
    // Pantalla de inicio de cada rol del Deportivo. El administrador entra directo a su inicio (no a la elección de portales
    // propia del Deportivo: la elección de portales es la del login único).
    public static string Html(string destinoLogin) => $$"""
        <!doctype html>
        <html lang="es"><head><meta charset="utf-8"><title>Ingresando…</title><meta name="viewport" content="width=device-width, initial-scale=1"></head>
        <body style="font-family:system-ui,sans-serif;display:grid;place-items:center;height:100vh;margin:0;color:#444">
        <p>Ingresando al Portal Deportivo…</p>
        <script>
        (function () {
          var LOGIN = {{JsonSerializer.Serialize(destinoLogin)}};
          var HOME = {
            'administrador (tesorero)': '/admin', 'tesorero': '/admin',
            'coordinador': '/coordinador', 'médico': '/medico', 'medico': '/medico',
            'director técnico': '/dt', 'director tecnico': '/dt',
            'preparador físico': '/preparador-fisico', 'preparador fisico': '/preparador-fisico',
            'don qr': '/semaforo-qr'
          };
          var ROL_CLAIM = 'http://schemas.microsoft.com/ws/2008/06/identity/claims/role';

          function payload(token) {
            var p = token.split('.')[1];
            if (!p) throw new Error('token');
            p = p.replace(/-/g, '+').replace(/_/g, '/');
            while (p.length % 4) p += '=';
            return JSON.parse(decodeURIComponent(escape(atob(p))));
          }
          // El token trae el rol del portal ("1" = SuperAdmin) y, si corresponde, el del Deportivo por nombre.
          // Se usa el nombre del Deportivo; el SuperAdmin, que no tiene uno propio, entra como administrador.
          function rolDelDeportivo(datos) {
            var r = datos[ROL_CLAIM] || datos.role || datos.rol || [];
            if (!Array.isArray(r)) r = [r];
            var nombre = r.filter(function (x) { return typeof x === 'string' && x && !/^\d+$/.test(x); })[0];
            if (nombre) return nombre;
            return r.indexOf('1') !== -1 ? 'Administrador (Tesorero)' : null;
          }

          var h = new URLSearchParams(location.hash.slice(1));
          var token = h.get('t');
          var to = h.get('to');
          history.replaceState(null, '', location.pathname);
          if (!token) { location.replace(LOGIN); return; }

          var rol;
          try { rol = rolDelDeportivo(payload(token)); } catch (e) { rol = null; }
          var inicio = rol ? HOME[rol.toLowerCase()] : null;
          if (!rol || !inicio) { location.replace(LOGIN + '?sesion=sin-acceso'); return; }

          if (!to || to.charAt(0) !== '/' || to.charAt(1) === '/' || to.indexOf('\\') !== -1) to = inicio;
          try { localStorage.setItem('jwt_token', token); localStorage.setItem('user_rol', rol); }
          catch (e) { location.replace(LOGIN); return; }
          location.replace(to);
        })();
        </script></body></html>
        """;
}
