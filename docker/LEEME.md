# Despliegue con Docker

> **Estado:** los archivos de esta carpeta están escritos y validados (sintaxis del compose, variables, coherencia con los `Dockerfile` de cada repo),
> pero **las imágenes no se construyeron ni se levantaron** porque en la máquina donde se prepararon no hay Docker. La primera corrida real puede
> pedir algún ajuste; el plan de prueba está al final.

## Piezas

| Servicio | De dónde sale | Se publica |
|---|---|---|
| `administrativo-front` | Imagen de **nuestro** repo (nginx + login único). Se construye con `DEPORTIVO_URL` = la dirección pública del gateway. | Sí (`ADMIN_PORT`) |
| `administrativo-api` | Imagen de **nuestro** repo (`ApiGestion/Dockerfile`). | No |
| `deportivo-api` | Imagen del repo de **ellos** (`BackEnd/Dockerfile`), con tag fijo. | **No** |
| `gateway` | Este repo (`gateway.Dockerfile`). Compila el `FrontEnd` de ellos, sin modificarlo, y lo sirve. | Sí (`GATEWAY_PORT`) |

Solo dos puertos son públicos. La API del Deportivo y la del Administrativo no tienen puertos: sin pasar por el gateway nadie llega a las reglas ni se las puede saltear.
El gateway llega a la API del Administrativo **a través del nginx de su frontend** (que ya hace de proxy de confianza: esa API solo acepta HTTPS o un proxy de confianza).

**El frontend del Deportivo no se usa desde su imagen**: su `Dockerfile` copia `dist/proyecto-camioneros`, pero Angular deja los archivos en `dist/proyecto-camioneros/browser`,
así que su imagen de nginx no serviría ninguna página. El gateway lo compila desde el código fuente en el mismo tag que la API.

## Cómo se arma

```powershell
cd docker
copy .env.example .env     # completar (claves distintas por ambiente, nunca subir el .env)
docker compose up -d --build
```

Variables importantes (el detalle está comentado en `.env.example`):
- `JWT_KEY`, `JWT_ISSUER`, `JWT_AUDIENCE`: **iguales** en las tres piezas (el compose las reparte).
- `CREDENTIAL_QR_HMAC_KEY`: la clave con la que se firman las credenciales QR. Tiene que ser la misma que usa el Deportivo para emitirlas; si se deja vacía, ambas APIs usan `JWT_KEY`.
- `INTEGRACION_CLAVE`: credencial de sistema entre el gateway y el Administrativo (`X-Integration-Key`).
- `ADMIN_PUBLIC_URL` / `DEPORTIVO_PUBLIC_URL`: las direcciones públicas. Con HTTPS terminado delante, `PUBLIC_SCHEME=https`.
- `DEPORTIVO_API_IMAGE` y `DEPORTIVO_FRONT_CONTEXT`: **el mismo tag** de su repositorio (imagen de la API y carpeta `FrontEnd` en ese tag).

## Orden de despliegue

1. **Migraciones primero, como paso aparte.** El contenedor de la API del Administrativo arranca con `DatabaseMigrations__Enabled=false`. Para aplicarlas, una vez:
   `APLICAR_MIGRACIONES=true docker compose up administrativo-api` hasta que arranque, y volver a `false`.
   Si el repo de ellos trae scripts SQL nuevos, **no se ejecutan por su cuenta**: se revisan y se convierten en migraciones del Administrativo (el único dueño del esquema).
2. Levantar `administrativo-api` y `administrativo-front`, y después `deportivo-api` y `gateway`.
3. Probar desde afuera: login único → portales → Deportivo (ver el recorrido de `pruebas/navegador`).

## Actualizar a una versión nueva de ellos

1. Tomar el tag nuevo y correr el banco de pruebas contra él (`scripts\probar.ps1`, con ese tag en `-RepoEllos`).
2. Si pasa, cambiar `DEPORTIVO_API_IMAGE` y `DEPORTIVO_FRONT_CONTEXT` al tag nuevo y reconstruir el gateway.
3. Si fallan alertas de contrato (rutas o DTOs), se ajusta el gateway; **no** se les pide parches.

## Plan de prueba de la primera corrida (pendiente)

- `docker compose config` sin errores con el `.env` completo.
- `docker compose build gateway` (compila el frontend de ellos: tarda varios minutos).
- Desde afuera: `GET /healthz` del gateway, `GET /login` redirige al login único, `POST /api/auth/login` del gateway responde 410.
- Con el perfil `db-local` y una base de prueba: correr `scripts\probar.ps1` apuntando a los puertos publicados.
- Confirmar que `deportivo-api` **no** responde desde el host (no tiene puerto publicado).
