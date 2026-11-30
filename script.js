// StreamMetrics — lógica del dashboard
// Reglas de seguridad: se seleccionan nodos con querySelector/querySelectorAll
// y TODO texto dinámico se inserta con .textContent (nunca innerHTML ni document.write).
'use strict';

const CONFIG = window.APP_CONFIG || { mediaBase: '', sas: '' };

// 1) Imágenes del contenedor privado "media" mediante URL + token SAS de solo lectura
function cargarMultimedia() {
  const imagenes = document.querySelectorAll('img[data-media]');
  const estado = document.querySelector('#estado-media');
  let ok = 0;
  let fallos = 0;

  const actualizar = () => {
    estado.textContent = `${ok}/${imagenes.length} cargadas desde Blob privado (SAS)` +
      (fallos ? ` · ${fallos} con error` : '');
  };

  imagenes.forEach((img) => {
    img.addEventListener('load', () => { ok += 1; actualizar(); });
    img.addEventListener('error', () => { fallos += 1; actualizar(); });
    const nombre = encodeURIComponent(img.dataset.media);
    img.src = `${CONFIG.mediaBase}/${nombre}?${CONFIG.sas}`;
  });
}

// 2) Simulación de datos de usuario y métricas (inyección segura con textContent)
const usuarioSimulado = { nombre: 'Victor Sainz', rol: 'Arquitecto Cloud' };

function pintarUsuario() {
  document.querySelector('#usuario').textContent = `${usuarioSimulado.nombre} (${usuarioSimulado.rol})`;
}

function aleatorio(min, max) {
  return Math.round(min + Math.random() * (max - min));
}

function pintarMetricas() {
  const datos = {
    usuarios: aleatorio(1200, 1500).toLocaleString('es-MX'),
    rps: aleatorio(300, 450).toLocaleString('es-MX'),
    latencia: `${aleatorio(38, 70)} ms`,
    errores: `${(Math.random() * 0.4).toFixed(2)} %`,
  };
  document.querySelectorAll('[data-metric]').forEach((nodo) => {
    nodo.textContent = datos[nodo.dataset.metric];
  });
  document.querySelector('#actualizado').textContent = new Date().toLocaleTimeString('es-MX');
}

// 3) Prueba de XSS: la entrada del usuario se muestra como texto plano
function configurarPruebaXss() {
  const formulario = document.querySelector('#form-xss');
  const entrada = document.querySelector('#entrada');
  const salida = document.querySelector('#salida');
  const ataque = document.querySelector('#btn-ataque');

  formulario.addEventListener('submit', (evento) => {
    evento.preventDefault();
    salida.textContent = entrada.value;
  });

  ataque.addEventListener('click', () => {
    const cargaMaliciosa = "<script>alert('xss')</script><img src=x onerror=alert(1)>";
    entrada.value = cargaMaliciosa;
    salida.textContent = cargaMaliciosa;
    console.info('[XSS] Carga inyectada con textContent; nodos hijos creados:', salida.children.length);
  });
}

document.addEventListener('DOMContentLoaded', () => {
  pintarUsuario();
  pintarMetricas();
  cargarMultimedia();
  configurarPruebaXss();
  setInterval(pintarMetricas, 3000);
});
