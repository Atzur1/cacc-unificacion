# cacc-unificacion

Todo lo que une el **Portal Administrativo** (este equipo) con el **Portal Deportivo** (el otro equipo) para que funcionen como un solo sistema
sobre **una base de datos única**.

El código del Deportivo **se usa tal cual lo publican**: no se le aplican parches. Este repo **no contiene el código de ninguno de los dos sistemas**:
guarda la puerta de entrada que los conecta y lo necesario para armarlos, desplegarlos y probarlos. Empezar por [`docs/arquitectura.md`](docs/arquitectura.md).

| Carpeta | Qué hay |
|---|---|
| `gateway/` | La puerta de entrada del Deportivo (.NET 9 + YARP): login único, entrega de sesión, alta/baja/QR por las reglas del Administrativo. |
| `docker/` | `docker-compose.yml`, `.env.example` y el `Dockerfile` del gateway. Ver [`docker/LEEME.md`](docker/LEEME.md). |
| `scripts/` | `armar.ps1`, `iniciar.ps1`, `detener.ps1`, `probar.ps1`, `pruebas-del-proyecto.ps1`. (`anteriores/` = la forma vieja con parches.) |
| `pruebas/` | Cuentas de prueba, `navegador/` (recorrido en Edge real) y pruebas de la base. |
| `base-de-datos/` | Script que crea la base unificada vacía (catálogos) y su contrato. |
| `docs/` | `arquitectura.md` es el documento vigente. El resto es análisis e historia (ver abajo). |
| `parches/` | **Ya no se usa.** Solo historia en `anteriores/`. |
| `versiones.json` | Con qué versión de cada repo se probó. |

## Probar todo en una máquina (desde cero)

Requisitos: .NET SDK 9 o superior, `sqlcmd`, SQL Server local con autenticación de Windows, Node 20 o superior (para los frontends).

1. Tener el repo del Administrativo **con `main` actualizado** (debe incluir el PR "Ingreso al club decidido por el Administrativo") y un clon del repo del Deportivo, sin cambios.
2. Armar y levantar (copia los repos a `trabajo/`, crea la base de prueba, compila y arranca; **no modifica** ninguno de tus repos):
   ```powershell
   .\scripts\armar.ps1 -RepoNuestro "C:\ruta\Sistema Administrativo - CACC" -RepoEllos "C:\ruta\App-Club-Atletico-Camioneros" -Recrear -ConFrontends -Iniciar
   ```
   Con SQL Express: agregá `-Servidor 'localhost\SQLEXPRESS'` (y `-Servidor` también en `probar.ps1`). Sin `-ConFrontends` no se compilan los frontends
   (alcanza para probar las APIs y el gateway).
3. Probar:
   ```powershell
   .\scripts\probar.ps1 -Base ClubCamionerosUnificadaV2_Prueba          # APIs + gateway (56 comprobaciones)
   cd pruebas\navegador; npm ci; node recorrido.mjs                      # navegador real (Edge): login, portales, Deportivo
   ```
   Esperá un minuto entre una y otra: la API limita los inicios de sesión a 10 por minuto por IP.
4. Entrar a mano: <http://localhost:4200> (login único). Frenar todo: `.\scripts\detener.ps1`.

Puertos: login único 4200 · Administrativo 5318 · Deportivo (interno) 5319 · **gateway 5200**.

Las pruebas del proyecto del Administrativo contra la base unificada:
```powershell
.\scripts\pruebas-del-proyecto.ps1 -RepoNuestro "C:\ruta\Sistema Administrativo - CACC"
```
(Una prueba de Reportes —`FixtureCeroUnaVariasFilas`— necesita al menos un jugador cargado en la base de pruebas y falla si no hay ninguno: no es de la unificación.)

## Cuentas de prueba (clave `Camioneros.Test.2026!`)

| DNI | Quién | Adónde entra |
|---|---|---|
| 20111222 | SuperAdmin | Elección de portales → Administrativo o Deportivo |
| 30000005 | Administrador (rol de portal 2) | Directo al Administrativo; no entra al Deportivo |
| 30000003 | Médica | Directo al Deportivo (`/medico`) |
| 30000004 | Director Técnico (categoría 3) | Directo al Deportivo (`/dt`) |
| 30000002 | Administrativa sin acceso aún | Se habilita en las pruebas del Administrativo |

## Despliegue

Ambos equipos publican en su GitLab y se despliega con contenedores: ver [`docker/LEEME.md`](docker/LEEME.md) (qué se construye dónde, variables, orden de
despliegue, fijar un tag por versión). **Antes de producción**: clave JWT nueva y compartida, SMTP, base, CORS/URLs públicas.

## Documentos viejos en `docs/`

`unificacion-diciembre-2026.md`, `parche-deportivo.md` y `anterior-README-con-parches.md` describen la forma anterior (con parches): quedan solo como historia.
`analisis-unificacion.md`, `decisiones.md`, `hallazgos-otro-equipo.md` y `api-estado-deuda.md` siguen siendo útiles como contexto (algunos hallazgos se
resuelven ahora en el gateway). Las guías en PDF/HTML son de la versión anterior.
