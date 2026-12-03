# Arquitectura de la unificación

Estado: diciembre de 2026. **Reemplaza** a `unificacion-diciembre-2026.md` y `parche-deportivo.md`, que describen la forma anterior
(aplicar parches al código del Deportivo).

## La decisión

El código del Portal Deportivo **se usa tal cual lo publica su equipo**: no se le aplican parches ni se le mandan cambios. Todo lo que
conecta los dos sistemas vive en dos lugares: el repo del Administrativo (las reglas) y este repo (la puerta de entrada, `gateway/`).

```
                       ┌──────────────────────────────────────────────┐
   usuario ──────────► │ Login único + Portal Administrativo (Angular)│──► API del Administrativo ──┐
                       └──────────────────────────────────────────────┘          ▲                   │
                                                                                  │ deuda, altas,     │
   usuario ──► GATEWAY ──► Frontend del Deportivo (sin modificar, lo sirve el gateway)               │ bajas, ingresos   ├──► Base única
                 │                                                                │                   │    (SQL Server)
                 └────────► API del Deportivo (sin modificar; sin puertos públicos)────────────────────┘
```

| Qué | Cómo |
|---|---|
| **Login** | Uno solo: el del Administrativo (seguridad, bloqueo por intentos y **recuperar contraseña por mail para cualquier rol**). El login propio del Deportivo queda desactivado (`/api/auth/*` → 410). |
| **Adónde va cada rol** | SuperAdmin → elección de portales. Administrador (rol de portal 2) → directo al Administrativo, no puede entrar al Deportivo. Cualquier otro rol (Director Técnico, Médico, Coordinador, Preparador Físico, Don QR) → directo a su pantalla del Deportivo. |
| **Pasar al Deportivo** | El Administrativo entrega la sesión a `/__sso#t=<token>` del gateway; esa página guarda las dos claves que el Deportivo ya lee y manda a cada rol a su inicio. El token viaja en el fragmento (`#`): no llega a ningún servidor ni a los logs. |
| **Quién decide** | La **API del Administrativo**: deuda, altas, bajas e ingresos. El gateway solo reenvía y traduce. |
| **Sesión revocada** | El gateway revalida en cada pedido (cache de 10 s) que la cuenta siga activa y con el permiso: la API del Deportivo no lo hace. |
| **Base de datos** | Una sola. El único dueño del esquema es el runner de migraciones del Administrativo. |

## Qué intercepta el gateway (todo lo demás pasa tal cual a la API del Deportivo)

| Ruta | Qué hace |
|---|---|
| `GET /`, `GET /login` | Redirige al login único. |
| `/api/auth/*` | 410: el inicio de sesión es único. |
| `GET /__sso` | Recibe la sesión del login único y manda al rol a su pantalla. |
| `GET /api/jugadores`, `GET /api/jugadores/{id}`, `GET /api/categorias/{id}/jugadores` | Reenvía la respuesta del Deportivo con dos retoques. (1) `estadoCuota` pasa a ser el de la API del Administrativo (`AL DÍA`, `PENDIENTE` = solo entrenamientos, `INHABILITADO`, `BAJA`): el Deportivo lo toma de `VISTA_ESTADO_DEUDA`, una vista de la base que copia las reglas del Administrativo y que hoy coincide, pero es un puente transitorio. (2) **Los jugadores dados de baja no figuran en los listados**: el Deportivo nunca filtra por `activo` y los seguiría mostrando como "al día". La ficha de un dado de baja sigue disponible y dice `BAJA`. Si el Administrativo no responde, el listado conserva lo del Deportivo (y los dados de baja vuelven a verse). |
| `POST /api/jugadores` | Exige género y categoría (400). Alta en **dos pasos**: (1) la API del Administrativo crea persona y jugador con inscripción y cuota; (2) el `PUT` del Deportivo, sin modificar, completa club, posición, apto físico y tutor. Si el segundo paso falla, responde **207**: el jugador existe y hay que completar su ficha. Un DNI que ya es de un jugador responde 409. |
| `DELETE /api/jugadores/{id}` | Nunca llega al borrado físico del Deportivo: se registra una **baja lógica** en el Administrativo (HU-057). |
| `POST /api/asistencias/verificar-y-registrar` | Lo resuelve la API del Administrativo (`/api/integracion/v1/ingresos`): valida la firma del QR, consulta la deuda y registra la asistencia solo si el jugador puede entrar. Sin respuesta del Administrativo → 503 y nadie entra. El personal (staff) entra sin consulta de deuda. La respuesta trae el estado, nunca montos. |
| Páginas del Deportivo | Se inyecta un script (`/__cacc/puente.js`) que manda "Selección de portales" y "Cerrar sesión" (que navegan dentro de su página) al selector y al login del Administrativo. No modifica ningún archivo de ellos. |

## Por qué el alta pasa por el Administrativo

La API del Deportivo, tal cual está, **no puede dar de alta jugadores en la base unificada**: su `INSERT … OUTPUT` falla con los triggers de
auditoría de `PERSONAS`, y no manda el género, que la base exige. Si algún día lo arreglan, el paso 1 puede dejar de ser necesario.

## Protecciones en la base (aplican aunque alguien se salte el gateway)

- `V20261202_01`: un jugador **no se borra** desde una conexión que no declare su origen. La baja es siempre lógica. Nuestra anulación de altas (el único
  borrado físico permitido) declara su origen y sigue funcionando.
- `V20261201_01`: las restricciones de integridad del Deportivo (una ficha médica y un responsable por jugador, partidos únicos, minutos entre 0 y 120…).
  **Antes de aplicarla en una base con datos reales, confirmar con el club la regla "un solo responsable por jugador"**: si algún dato la viola, se detiene sin cambiar nada.
- Género y categoría obligatorios para los jugadores: ya los exige la base.

## Qué reemplaza a los parches

| Antes (parche al Deportivo) | Ahora |
|---|---|
| Login del Deportivo sustituido por la recepción de `#sso=` | Gateway: `/__sso` + redirección del login |
| El QR consultaba la deuda desde su API | API del Administrativo (`/api/integracion/v1/ingresos`) |
| Género y categoría obligatorios en su alta | Gateway (400) + la base |
| Baja vía Administrativo con respaldo de borrado local | Gateway → baja lógica; el borrado físico queda bloqueado en la base |
| Revocación de sesión (`tokenVersion`) en su API | Gateway |
| Rol Preparador Físico, `OUTPUT INSERTED`, conexiones auditadas | No hace falta: no se toca su código (ver "Límites") |

## Límites conocidos

1. **Auditoría.** Lo que escribe la API del Deportivo directamente (fichas médicas, tutores, categorías, staff…) queda en `AUDITORIA_CAMBIOS`
   **sin usuario ni sistema de origen**, porque su código no los informa a la base. Lo que pasa por el Administrativo (alta, baja, ingresos) sí queda con
   usuario y origen. Se decidió que solo importa la auditoría del Administrativo.
2. **La API del Deportivo no puede estar expuesta.** Las reglas se cumplen solo si todo pasa por el gateway: en producción esa API no publica puertos
   (ver `docker/`).
3. **Docker no se probó en esta máquina** (no hay Docker instalado): `docker/` está escrito y validado, pero las imágenes no se construyeron. Ver `docker/LEEME.md`.
4. **Reseteo de contraseña por mail:** el enlace existe para todos los roles, pero no se probó el envío real (hace falta SMTP).
5. **Inicios de sesión:** la API limita a **10 por minuto por IP** (HTTP 429). Al correr varias pruebas seguidas conviene esperar un minuto; `probar.ps1` reintenta solo.
6. **Versiones del Deportivo:** si publican un cambio de ruta o de DTO, el gateway lo nota recién al probarlo. Por eso se fija un tag por versión y se corre el banco antes de actualizar.

## Pruebas

| Prueba | Qué cubre | Cuántas |
|---|---|---|
| `scripts\probar.ps1` | Con las APIs y el gateway reales: login único, alta, QR y deuda, estado deportivo (HU-062), baja, revocación, traspaso de sesión | 71 |
| `pruebas\navegador\recorrido.mjs` | En Edge real: SuperAdmin elige portal y pasa al Deportivo, médica y DT entran directo, Administrador no toca el Deportivo, cerrar sesión, selección de portales | 21 |
| `ApiGestion.Tests` (repo del Administrativo) | Incluye 29 pruebas del endpoint de ingresos y del QR | 1074 |
| `ng test` (repo del Administrativo) | Frontend del Administrativo | 778 |

Cómo correrlas: ver el `README.md`.

## Cosas del Deportivo que conviene pedirles más adelante (opcional, sin urgencia)

El gateway las resuelve, pero un cambio chico de su lado las resolvería en el origen y simplificaría el gateway:
1. **Filtrar `j.activo = 1`** en sus consultas de jugadores (`JugadorDao` y `CategoriaDao`). Hoy los dados de baja siguen apareciendo en sus listados, en el plantel de cada categoría, en las búsquedas y en sus contadores (el gateway solo cubre el listado general y el plantel).
2. **Informar usuario y sistema a la base** al abrir cada conexión (`sp_set_session_context`): hoy lo que escribe su API queda en la auditoría sin responsable.
3. **Revalidar la sesión** (`token_version`) en su API, y **no usar `OUTPUT` sin `INTO`** en las altas (falla con los triggers de auditoría de nuestra base).