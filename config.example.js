// Plantilla. config.js se genera en el despliegue (ver deploy.sh) y NO se versiona,
// porque contiene un token SAS temporal.
window.APP_CONFIG = {
  mediaBase: 'https://<cuenta-media>.blob.core.windows.net/media',
  sas: '<token-sas-de-solo-lectura>'
};
