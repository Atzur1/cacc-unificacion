> **REEMPLAZADO (diciembre de 2026).** Este documento describe la forma anterior de la unificación (parches al código del Deportivo). Lo vigente está en [`arquitectura.md`](arquitectura.md). Se conserva solo como historia.

﻿# Unificación de diciembre de 2026

Estado al 1/12/2026. Reemplaza a `parche-deportivo.md` (que describe la versión del 15/10).

## De dónde partimos

| | Versión |
|---|---|
| Deportivo (ellos) | `main` de `NejoCHZ/App-Club-Atletico-Camioneros`, commit `4b2e9df` del 18/11/2026 |
| Nuestra adaptación | rama `feat/base-unificada` del fork (PR #22), que ya había incorporado su `main` hasta `31e9431` (3/11) |
| Administrativo (nosotros) | `main` de `Sistema-Administrativo---CACC`, commit `d97afd2` (6/11) |

Faltaban dos commits de ellos: `f7bf206` (datos físicos y médicos del jugador) y `4b2e9df` (integridad de categorías, partidos, DNI y staff;
historial de asistencia). La fusión se hizo de tres vías (base `31e9431`, lo nuestro `8a26d78`, lo suyo `4b2e9df`): 112 archivos, 14 con conflictos reales.

## Qué se resolvió y cómo

| Tema | Decisión |
|---|---|
| QR del **Staff** (novedad de ellos) | El personal activo entra por QR **sin consultar deuda** (no tiene cuotas). El jugador sigue consultando el estado a nuestra API. Un DNI que sea de un jugador y de un miembro del staff a la vez se rechaza (422). |
| Respuesta del QR | Una sola forma (`IngresoAsistenciaResponseDto`): `accesoPermitido`, `estadoAcceso`, `estadoRegistro` (`REGISTRADA` / `YA_REGISTRADA` / `NO_REGISTRADA`), `verificado`, `estado`, `mensaje`. **Sin montos ni cantidad de cuotas** (contrato v1). Se descartaron `deudaTotal` y `cuotasVencidas` que había agregado el Deportivo. |
| Rol del Director Técnico en el QR | Puede escanear (como pidieron ellos). Nuestra API de estado le devuelve solo jugadores de sus categorías. |
| **Preparador Físico** | Es un rol propio (como en ellos), con las mismas capacidades que el DT: solo sus categorías. Antes nuestro parche lo trataba como DT. |
| Altas de tutores | Ahora usan `OUTPUT INSERTED` (ellos corrigieron lo que antes les parcheábamos), sin ids a mano. |
| Baja de jugador | Sigue siendo baja lógica y se le pide al Administrativo (HU-057). Ellos mantienen un `DELETE` físico en su DAO antiguo, que el Deportivo no usa. |
| Género y categoría | Obligatorios en el alta (400 en el servidor, regla en la base). |
| DNI duplicado | Ahora hay dos controles que se complementan: el de ellos (409 por DNI ya cargado) y el nuestro (género/categoría). |
| Conexiones | Todas se abren con `OpenAuditadaAsync` (incluidas las funciones nuevas de ellos) para que la auditoría tenga responsable. Hay una prueba que lo exige. |
| Login | Sin cambios: login único en el Administrativo. Se descartó la prueba de formulario de login de ellos (el Deportivo no tiene login). Se conservó su arreglo de `returnUrl` (rechaza `//sitio`). |

## Base de datos

Ellos agregaron restricciones de integridad (scripts 001 y 003 a 009). Se integraron en **una migración nuestra**:
`database/migrations/V20261201_01__integridad_deportiva.sql` (un solo lote, sin `GO`, idempotente, validada contra las reglas del runner).
Agrega: posiciones normalizadas, un registro de staff por usuario, nombres de categoría únicos y normalizados, asignaciones staff-categoría
completas y únicas, una ficha médica por jugador y un responsable por jugador, partidos únicos y minutos entre 0 y 120.
Si hay datos que violan una regla, se detiene con un mensaje y no cambia nada. **Antes de aplicarla en una base con datos reales** hay que ver
la regla "un solo responsable por jugador": confirmarla con el club (es una restricción de ellos).

El script de creación (`ClubCamioneros_unificada_crear_base.sql`) **no** se tocó: es una foto anterior al 18/10 y el resto de las migraciones
las aplica la API al arrancar, así que la nueva se aplica sola después de las anteriores.

## Pruebas

| | Resultado |
|---|---|
| Backend del Deportivo (`dotnet test`) | 197 de 197 |
| Frontend del Deportivo (`ng test`) | 174 de 174, y `ng build` correcto |
| Banco de integración (`scripts/probar.ps1`) | **134 de 134** (dos APIs reales y base nueva), corrida del 1/12/2026 |

El banco de integración tenía 8 fallas **que ya tenía antes de esta fusión** (se corrió contra el PR #22 sin fusionar y dio lo mismo). Eran del guion, no del
sistema: programaba aranceles sin el paso de impacto (HU-106), consultaba la ruta sin versión sin la credencial de sistema (HU-055), esperaba un
campo `cuotasFuturasQuitadas` que ningún código devuelve, y reutilizaba un DNI que una sección anterior deja como baja lógica. Se corrigió el guion.

## Cómo se arma y se prueba

```powershell
cd cacc-unificacion
.\scripts\armar.ps1 -RepoNuestro <ruta a nuestro repo> -RepoEllos <ruta a su repo, main 4b2e9df> -Base ClubCamionerosUnificadaV3_Prueba -Recrear
.\scripts\iniciar.ps1
.\scripts\probar.ps1 -Base ClubCamionerosUnificadaV3_Prueba
```

Si `-RepoEllos` es un clon de su `main` sin adaptar, `armar.ps1` aplica `parches/ellos-unificado-sobre-4b2e9df-backend.patch`. Para aplicar los parches
a mano (BackEnd y FrontEnd) usá `parches\aplicar-parche.ps1`. El de FrontEnd borra cuatro archivos (la pantalla de login propia, su prueba y el selector de portales).

## Pendiente (decisiones)

1. **Que acepten el cambio.** El PR #22 del fork está en conflicto con su `main`. Conviene cerrarlo y abrir uno nuevo con el parche de este documento.
2. **Sus 300 archivos de compilación** (`.test-output/`) siguen versionados en su repo: pedirles que los saquen.
3. **Producción:** clave JWT nueva y compartida, SMTP, base, CORS y URLs. Sin cambios respecto de lo ya acordado.
4. **El FrontEnd no se probó en navegador** con esta versión: solo pruebas unitarias y compilación. Falta una pasada manual (login único, selector de portales,
   QR de jugador y de staff, historial de asistencia).

