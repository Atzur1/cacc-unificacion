// Ejecuta el script de la pagina /__sso del gateway con un navegador simulado y muestra a donde manda y que guarda.
// Uso: node sso-simular.js <archivo-con-el-html> "<fragmento>"   (por ejemplo "t=<token>&to=/admin/registro-personas")
const fs = require('fs');
const [, , archivo, fragmento = ''] = process.argv;
const html = fs.readFileSync(archivo, 'utf8');
const script = /<script>([\s\S]*?)<\/script>/.exec(html)[1];

const almacen = {};
const salida = { replace: null, storage: almacen, barraLimpiada: false };
const contexto = {
  location: { hash: '#' + fragmento, pathname: '/__sso', replace: (url) => { salida.replace = url; } },
  history: { replaceState: () => { salida.barraLimpiada = true; } },
  localStorage: { setItem: (k, v) => { almacen[k] = v; } },
  atob: (s) => Buffer.from(s, 'base64').toString('binary'),
  escape, decodeURIComponent, URLSearchParams, JSON,
};
new Function(...Object.keys(contexto), script)(...Object.values(contexto));
if (almacen.jwt_token) almacen.jwt_token = '(token guardado)';
console.log(JSON.stringify(salida));
