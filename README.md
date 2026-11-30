# azure-static-cdn-architecture

Arquitectura web estática segura para el dashboard de **StreamMetrics** en Microsoft Azure, con Blob Storage (sitio estático `$web` + contenedor multimedia privado), acceso a imágenes mediante **token SAS** de solo lectura y diseño de distribución por CDN con **Azure Front Door**.

| | |
|---|---|
| **Autor** | Victor Daniel Sainz Preciado |
| **Práctica** | Semana 2 · Almacenamiento, Frontend y CDN en Microsoft Azure |
| **Región** | East US (`eastus`) |
| **Fecha** | 30 de noviembre de 2026 |

> **Nota sobre la CDN.** Azure CDN Standard from Microsoft (classic), el que genera URLs `*.azureedge.net`, ya no permite crear perfiles nuevos (Microsoft lo reemplazó por Azure Front Door Standard/Premium). Al intentar crear Front Door Standard, la suscripción **Free Trial** respondió `Free Trial and Student account is forbidden for Azure Frontdoor resources`. Por eso la CDN quedó documentada como diseño objetivo (script `frontdoor` en `infra/deploy.sh`) y el sitio se sirvió por el endpoint HTTPS del sitio estático. Las evidencias de ambos errores están en [`docs/evidencias`](docs/evidencias).

## 1. Diagrama de arquitectura

![Arquitectura](docs/arquitectura.svg)

```mermaid
flowchart LR
    C[Cliente / navegador] -- "HTTPS (diseño objetivo)" --> AFD["Azure Front Door Standard<br/>HTTPS + caché en el borde"]
    AFD -.-> WEB
    C -- "1. HTTPS: HTML, CSS, JS" --> WEB["stfrontvsainz3011<br/>Static Website ($web)<br/>solo HTTPS · TLS 1.2"]
    C -- "2. HTTPS: imagen + token SAS (sp=r)" --> MEDIA["stmediavsainz3011<br/>contenedor 'media' PRIVADO<br/>acceso anónimo deshabilitado"]
```

Flujo: el navegador descarga `index.html`, `styles.css`, `script.js` y `config.js` desde `$web`. `script.js` construye la URL de cada imagen como `https://stmediavsainz3011.blob.core.windows.net/media/<archivo>?<SAS>`. Sin el token, Storage responde **409 PublicAccessNotPermitted**.

## 2. Estructura del repositorio

```
/
├── index.html            # Dashboard semántico (header, aside, main, footer)
├── styles.css            # Grid para el layout general, Flexbox para componentes
├── script.js             # querySelector + textContent (sin innerHTML ni document.write)
├── config.example.js     # Plantilla; config.js (con el SAS) se genera al desplegar y NO se versiona
├── README.md
├── media/                # Assets que se suben al contenedor privado "media"
│   ├── logo.svg
│   ├── trafico.svg
│   └── topologia.svg
├── infra/
│   └── deploy.sh         # Azure CLI: crear, subir, frontdoor, pruebas, limpiar
└── docs/
    ├── arquitectura.svg
    └── evidencias/       # Capturas de la práctica
```

## 3. Guía de despliegue (Azure CLI en Cloud Shell)

```bash
source infra/deploy.sh
crear      # grupo, 2 cuentas de almacenamiento, contenedor "media" privado y sitio estático
subir      # sube media/, genera SAS de lectura (24 h) -> config.js, sube el frontend a $web
frontdoor  # perfil Front Door Standard + endpoint + origen ($web) + ruta HTTPS (requiere pago por uso)
pruebas    # verificación con curl y openssl
limpiar    # elimina el grupo de recursos completo
```

Comandos principales:

```bash
# Bucket 1 (multimedia) y Bucket 2 (frontend): sin acceso público anónimo, TLS 1.2, solo HTTPS
az storage account create -g rg-streammetrics-cdn -n stmediavsainz3011 -l eastus \
  --sku Standard_LRS --kind StorageV2 --allow-blob-public-access false \
  --min-tls-version TLS1_2 --https-only true
az storage container create --account-name stmediavsainz3011 -n media --public-access off

# Sitio estático en el bucket frontend
az storage blob service-properties update --account-name stfrontvsainz3011 \
  --static-website --index-document index.html --404-document index.html

# Token SAS de servicio: solo lectura, solo HTTPS, expiración acotada
az storage container generate-sas --account-name stmediavsainz3011 -n media \
  --permissions r --expiry 2026-12-01T15:25Z --https-only -o tsv

# Azure Front Door Standard (CDN)
az afd profile create -g rg-streammetrics-cdn --profile-name afd-streammetrics --sku Standard_AzureFrontDoor
az afd endpoint create -g rg-streammetrics-cdn --profile-name afd-streammetrics --endpoint-name streammetrics-vsainz
az afd origin create ... --host-name stfrontvsainz3011.z13.web.core.windows.net --origin-host-header stfrontvsainz3011.z13.web.core.windows.net
az afd route create ... --supported-protocols Http Https --https-redirect Enabled --forwarding-protocol HttpsOnly
```

Cabeceras de caché asignadas al subir: `index.html` → `public, max-age=300`; `styles.css` y `script.js` → `public, max-age=3600`; `config.js` → `no-store` (contiene el SAS); imágenes → `private, max-age=3600`.

## 4. Justificación técnica

### CSS Grid vs Flexbox
- **Grid (bidimensional)** define el esqueleto de la página en `.layout`: `grid-template-columns: 240px 1fr` y `grid-template-areas` con `header`, `sidebar`, `content` y `footer`. Las filas y columnas se resuelven en una sola pasada de layout y la reorganización responsiva (<820 px) se hace cambiando solo las áreas, sin tocar el HTML.
- **Flexbox (unidimensional)** alinea elementos en una sola dirección: barra de navegación y marca (`.header`, `.nav`, `.brand`), lista de estado del sidebar y tarjetas de métricas (`.cards` con `flex: 1 1 180px` y `flex-wrap`), además del formulario de prueba XSS.
- Las gráficas usan una subcuadrícula de 2 columnas (`.panels`) que pasa a 1 columna en móvil.

### Mitigación de XSS
- Todos los nodos se obtienen con `document.querySelector()` / `querySelectorAll()`.
- Todo texto dinámico (usuario, métricas, hora, estado de multimedia y la entrada del formulario) se inserta con **`.textContent`**, que crea un nodo de texto: el navegador nunca interpreta etiquetas ni atributos de evento. No se usa `innerHTML`, `outerHTML`, `insertAdjacentHTML` ni `document.write()`.
- Las URLs de imágenes se construyen con `encodeURIComponent` y se asignan a `img.src` (atributo, no HTML).
- Defensa en profundidad: **Content-Security-Policy** en `index.html` (`script-src 'self'`, `object-src 'none'`, `img-src 'self' https://*.blob.core.windows.net`), que bloquearía scripts en línea aunque llegaran a inyectarse. Las imágenes son SVG cargados con `<img>`, contexto en el que el navegador no ejecuta scripts.

### Seguridad del almacenamiento
- `allowBlobPublicAccess=false` en **ambas** cuentas: ningún contenedor puede volverse público, ni siquiera por error.
- El contenedor `media` es privado y solo se lee con un SAS de servicio con `sp=r` (lectura), `spr=https` y expiración de 24 h. El SAS no se versiona en Git (`config.js` está en `.gitignore`).
- Las cuentas exigen HTTPS y TLS 1.2 mínimo.

## 5. Pruebas de verificación

| # | Prueba | Resultado |
|---|---|---|
| 1 | Blob `media/topologia.svg` sin token (anónimo) | **HTTP 409 `PublicAccessNotPermitted`** |
| 2 | Mismo Blob con token SAS (`sp=r`, `spr=https`) | **HTTP 200** `image/svg+xml`, 2 263 bytes |
| 3 | `$web/index.html` por la URL genérica de Blob | **HTTP 409 `PublicAccessNotPermitted`** |
| 4 | Sitio estático por `http://` | **HTTP 400 `AccountRequiresHttps`** |
| 5 | `styles.css` por HTTPS | HTTP 200 · `Cache-Control: public, max-age=3600` · `ETag` |
| 6 | Certificado TLS del sitio | `CN=*.web.core.windows.net`, emitido por Microsoft TLS G2 RSA CA OCSP 16 |
| 7 | Inyección `<script>alert('xss')</script><img src=x onerror=alert(1)>` | Se muestra como texto; 0 elementos hijo creados; sin ejecución |
| 8 | Dashboard en el navegador | 3/3 imágenes cargadas desde el Blob privado con SAS |
| 9 | Front Door / CDN clásico | No disponibles en la suscripción Free Trial (ver Nota) |

La prueba de `X-Cache` (`TCP_MISS` → `TCP_HIT`) queda incluida en `pruebas` y se ejecuta automáticamente cuando el endpoint de Front Door existe.

Capturas: [`docs/evidencias`](docs/evidencias).

## 6. Preguntas de análisis técnico

**1. Equivalente de OAC en Azure.** El mecanismo recomendado es **Azure Front Door Premium con Private Link hacia la cuenta de almacenamiento**: Front Door crea un *private endpoint* administrado hacia el Blob, el dueño de la cuenta aprueba la conexión y después se deshabilita el acceso de red público de la cuenta (`publicNetworkAccess=Disabled`). Así el origen solo es alcanzable desde la red privada de Front Door, igual que OAC restringe un bucket S3 a CloudFront. El firewall de Storage no admite la etiqueta de servicio `AzureFrontDoor.Backend`, por lo que filtrar por IP no es una alternativa práctica. Sin Premium, la alternativa es la usada aquí: contenedor privado + SAS de lectura con expiración corta.

**2. `styles.css` actualizado pero el usuario ve el diseño antiguo.** Los nodos de borde guardaron la versión anterior y la siguen sirviendo hasta que vence su TTL (`Cache-Control: max-age=3600` o la regla de caché de la ruta); la petición nunca llega al origen. Procedimientos estándar: (a) **purgar** el contenido en el borde (`az afd endpoint purge --content-paths '/styles.css'` o `'/*'`) y (b) **versionar los archivos (cache busting)**: nombre con hash (`styles.3f9a1c.css`) o parámetro `?v=` con la ruta configurada para incluir la cadena de consulta en la clave de caché, de modo que cada despliegue genere una URL nueva e `index.html` con TTL corto apunte a ella.

**3. Grid para el layout y Flexbox para componentes (Reflow/Repaint).** Grid resuelve filas y columnas a la vez en un solo contexto de formato: el tamaño de cada área se calcula a partir de las pistas definidas y no depende de medir recursivamente a los hijos. Anidar varios Flexbox para simular una cuadrícula obliga al navegador a medir el contenido de cada nivel para decidir el tamaño del nivel superior (el algoritmo flex puede maquetar un hijo más de una vez), y un cambio de contenido profundo invalida el layout de todos los ancestros flex. Con Grid el árbol es más plano, el cambio dentro de una tarjeta queda contenido en su área (menos reflow) y el repaint se limita a esa región. Flexbox sigue siendo ideal dentro de cada componente porque solo distribuye en un eje.

## 7. Reflexión y evaluación de decisiones

**1. Decisión con mayor impacto en seguridad.** Deshabilitar el acceso anónimo a Blob **a nivel de cuenta** (`allowBlobPublicAccess=false`). Es un control preventivo que no depende de configurar bien cada contenedor: aunque alguien cree un contenedor nuevo, no puede hacerse público. Combinado con SAS de solo lectura, solo HTTPS y con expiración, el acceso a los assets queda acotado en permisos y en tiempo. En el frontend, el uso exclusivo de `textContent` más CSP elimina la clase de vulnerabilidad XSS basada en inyección de HTML.

**2. De 1 000 a 10 000 000 de solicitudes diarias.** Blob Storage y Front Door cobran por uso (almacenamiento, operaciones, transferencia de datos y, en Front Door, una cuota base mensual), por lo que el costo crece de forma aproximadamente lineal con el tráfico y no requiere aprovisionar capacidad: Azure escala automáticamente. Con CDN, la mayoría de las solicitudes se atienden desde la caché del borde, así que las operaciones contra Storage casi no crecen y la latencia baja. Con VMs Nginx/Apache el costo es por hora de cómputo aunque no haya tráfico; para 10 M diarias haría falta escalar horizontalmente (varias VMs, balanceador, conjuntos de escalado), parchear el SO y monitorear, lo que añade costo fijo y operativo. Para contenido estático, el modelo serverless suele ser más barato y más simple a partir de tráfico moderado.

**3. IaC y CI/CD en un entorno industrial.**
- **Bicep o Terraform** (`azurerm_storage_account`, `azurerm_cdn_frontdoor_profile/endpoint/origin/route`) con módulos reutilizables, parámetros por entorno (dev/prod), `what-if`/`plan` en cada pull request y estado remoto en un Storage con bloqueo.
- **GitHub Actions**: autenticación con `azure/login` mediante OIDC (federated credentials, sin secretos de larga duración); jobs de calidad (HTML/CSS lint, ESLint con regla `no-unsanitized` que prohíbe `innerHTML`); despliegue con `az storage blob sync` hacia `$web`; generación del SAS o, mejor, origen privado con Front Door Premium; y `az afd endpoint purge` al final.
- Protección de la rama `main`, revisiones obligatorias y entornos de GitHub con aprobación manual para producción.

## 8. Costos y limpieza

Recursos creados: 2 cuentas StorageV2 LRS con unos pocos KB de datos durante ~1 hora. El costo quedó dentro del crédito gratuito de la suscripción. Al terminar se ejecutó `limpiar` (`az group delete`) y se verificó que el grupo ya no existe.
