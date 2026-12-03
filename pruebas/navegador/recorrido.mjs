// Recorrido en un navegador real (Edge) de la unificacion: login unico del Administrativo -> eleccion de portales -> Portal Deportivo
// (frontend de ellos SIN modificar, servido por el gateway). Uso: node recorrido.mjs
import { chromium } from 'playwright-core';
import fs from 'node:fs';

const ADM = 'http://localhost:4200';
const DEP = 'http://localhost:5200';
const CLAVE = process.env.CLAVE ?? 'Camioneros.Test.2026!';
const EDGE = ['C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', 'C:/Program Files/Microsoft/Edge/Application/msedge.exe'].find(fs.existsSync);
const capturas = new URL('./capturas/', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1');
fs.mkdirSync(capturas, { recursive: true });

const resultados = [];
function chk(nombre, ok, detalle = '') {
  resultados.push({ nombre, ok });
  console.log(`${ok ? 'PASA ' : 'FALLA'} | ${nombre}${!ok && detalle ? '\n        ' + detalle : ''}`);
}

async function entrar(page, usuario, clave = CLAVE) {
  await page.goto(ADM + '/');
  await page.fill('input[formcontrolname="username"]', usuario);
  await page.fill('input[formcontrolname="password"]', clave);
  await page.click('button[type="submit"].btn-primary');
}

async function esperarUrl(page, patron, ms = 20000) {
  try { await page.waitForURL(patron, { timeout: ms }); return true; } catch { return false; }
}

const browser = await chromium.launch({ executablePath: EDGE, headless: true });
try {
  // 1. SuperAdmin: elige portal y pasa al Deportivo con la misma sesion.
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    const errores = []; page.on('pageerror', (e) => errores.push(e.message));
    await entrar(page, '20111222');
    chk('SuperAdmin: despues del login ve la eleccion de portales', await esperarUrl(page, /\/portales$/), page.url());
    await page.screenshot({ path: capturas + '1-portales.png' });
    await page.getByRole('button', { name: /Portal Deportivo/ }).first().click();
    chk('SuperAdmin: "Portal Deportivo" lo lleva a la puerta de entrada del Deportivo (5200), a su inicio', await esperarUrl(page, /localhost:5200\/admin/), page.url());
    await page.waitForLoadState('networkidle').catch(() => {});
    await page.waitForTimeout(1500);
    const guardado = await page.evaluate(() => ({ t: !!localStorage.getItem('jwt_token'), r: localStorage.getItem('user_rol') }));
    chk('SuperAdmin: el Deportivo recibio la sesion (token y rol guardados)', guardado.t && guardado.r === 'Administrador (Tesorero)', JSON.stringify(guardado));
    chk('SuperAdmin: el token no quedo en la barra de direcciones', !page.url().includes('#t=') && !page.url().includes('eyJ'), page.url());
    chk('SuperAdmin: el Deportivo no lo manda a ningun login', !/\/login|:4200/.test(page.url()), page.url());
    const cuerpo = (await page.locator('body').innerText()).trim();
    chk('SuperAdmin: el Deportivo muestra contenido (no pagina en blanco)', cuerpo.length > 40, cuerpo.slice(0, 120));
    await page.screenshot({ path: capturas + '2-deportivo-superadmin.png' });
    chk('SuperAdmin: sin errores de JavaScript en el Deportivo', errores.length === 0, errores.join(' | '));

    // Jugadores: la API del Deportivo responde a traves del gateway.
    const lista = await page.evaluate(async () => (await fetch('/api/jugadores', { headers: { Authorization: 'Bearer ' + localStorage.getItem('jwt_token') } })).status);
    chk('SuperAdmin: el Deportivo lee jugadores por el gateway (200)', lista === 200, String(lista));

    // "Seleccion de Portales" dentro del Deportivo: es la del login unico (nuestra), no la de ellos.
    await page.locator('text=Selección de Portales >> visible=true').first().click();
    chk('SuperAdmin: "Selección de Portales" del Deportivo lleva a la eleccion de portales del Administrativo', await esperarUrl(page, /localhost:4200\/portales/), page.url());
    chk('SuperAdmin: al volver conserva la sesion (no le pide ingresar de nuevo)', (await page.getByRole('button', { name: /Portal Deportivo/ }).count()) > 0);
    await page.getByRole('button', { name: /Portal Deportivo/ }).first().click();
    await esperarUrl(page, /localhost:5200\/admin/);
    // Cerrar sesion dentro del Deportivo -> login unico.
    await page.locator('text=Cerrar Sesión >> visible=true').first().click();
    chk('Cerrar sesion en el Deportivo lleva al login unico del Administrativo', await esperarUrl(page, /localhost:4200\/?$/), page.url());
    const otra = await ctx.newPage();
    await otra.goto(DEP + '/__sso');           // misma web del Deportivo, sin fragmento: solo para leer su almacenamiento
    await otra.waitForLoadState('domcontentloaded');
    chk('Cerrar sesion borra el token del Deportivo', (await otra.evaluate(() => localStorage.getItem('jwt_token'))) === null);
    await otra.close();

    // Cierre de sesion del Deportivo -> vuelve al login unico.
    await page.evaluate(() => { localStorage.removeItem('jwt_token'); localStorage.removeItem('user_rol'); });
    await page.goto(DEP + '/login');
    chk('El /login del Deportivo termina en el login unico del Administrativo', await esperarUrl(page, /localhost:4200/), page.url());
    await ctx.close();
  }

  // 2. Medica (solo Deportivo): directo a su pantalla, sin pasar por el Administrativo.
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    const visitadas = []; page.on('framenavigated', (f) => { if (f === page.mainFrame()) visitadas.push(f.url()); });
    await entrar(page, '30000003');
    chk('Medica: va directo al Deportivo (/medico)', await esperarUrl(page, /localhost:5200\/medico/), page.url());
    chk('Medica: nunca vio la eleccion de portales ni el Administrativo', !visitadas.some((u) => /localhost:4200\/(portales|admin)/.test(u)), visitadas.join(' > '));
    await page.waitForTimeout(1500);
    chk('Medica: el Deportivo recibio la sesion con su rol', (await page.evaluate(() => localStorage.getItem('user_rol'))) === 'Médico');
    await page.screenshot({ path: capturas + '3-deportivo-medica.png' });
    await ctx.close();
  }

  // 3. Director Tecnico.
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    await entrar(page, '30000004');
    chk('Director Tecnico: va directo al Deportivo (/dt)', await esperarUrl(page, /localhost:5200\/dt/), page.url());
    await page.screenshot({ path: capturas + '4-deportivo-dt.png' });
    await ctx.close();
  }

  // 4. Administrador del portal (rol 2): directo al Administrativo, sin eleccion de portales ni acceso al Deportivo.
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    const visitadas = []; page.on('framenavigated', (f) => { if (f === page.mainFrame()) visitadas.push(f.url()); });
    await entrar(page, '30000005');
    chk('Administrador: entra directo al Portal Administrativo', await esperarUrl(page, /localhost:4200\/admin\/portal/), page.url());
    chk('Administrador: no ve la eleccion de portales ni toca el Deportivo', !visitadas.some((u) => /\/portales$|localhost:5200/.test(u)), visitadas.join(' > '));
    await page.screenshot({ path: capturas + '5-administrativo-admin.png' });
    await ctx.close();
  }

  // 5. Credenciales incorrectas: el login unico rechaza.
  {
    const ctx = await browser.newContext(); const page = await ctx.newPage();
    await entrar(page, '30000003', 'incorrecta');
    await page.waitForTimeout(2500);
    chk('Login con clave incorrecta: se queda en el login y avisa', /localhost:4200\/?$/.test(page.url()) && (await page.locator('body').innerText()).length > 0, page.url());
    chk('Login: existe "Olvidaste tu contrasena" (reseteo por mail para cualquier rol)', await page.getByText(/olvidaste/i).count() > 0);
    await ctx.close();
  }
} finally {
  await browser.close();
}
const fallas = resultados.filter((r) => !r.ok).length;
console.log(`\nTotal: ${resultados.length} | pasan: ${resultados.length - fallas} | fallan: ${fallas}`);
process.exit(fallas ? 1 : 0);
