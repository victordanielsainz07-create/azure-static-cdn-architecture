#!/bin/bash
# Despliegue de la arquitectura web estática segura de StreamMetrics en Azure
# Uso (Azure Cloud Shell, Bash):  source deploy.sh && crear && subir && frontdoor && pruebas
# CDN (Front Door Standard):      frontdoor   <- requiere suscripción de pago por uso; en Free Trial/Student
#                                               Azure responde "Free Trial and Student account is forbidden
#                                               for Azure Frontdoor resources".
# Limpieza:                       limpiar
RG=rg-streammetrics-cdn
LOC=eastus
STM=stmediavsainz3011        # Bucket 1: multimedia (contenedor privado "media")
STW=stfrontvsainz3011        # Bucket 2: frontend (sitio estático $web)
AFD=afd-streammetrics        # Perfil de Azure Front Door Standard (CDN)
EP=streammetrics-vsainz      # Endpoint -> https://<EP>-<hash>.z01.azurefd.net
D=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
t(){ echo; echo "===== $* ====="; }
key(){ az storage account keys list -g $RG -n $1 --query '[0].value' -o tsv; }

crear(){
  t "Grupo de recursos $RG ($LOC)"
  az group create -n $RG -l $LOC --query '{nombre:name,region:location,estado:properties.provisioningState}' -o table
  for S in $STM $STW; do
    t "Cuenta de almacenamiento $S (StorageV2, LRS, sin acceso público a blobs, TLS 1.2, solo HTTPS)"
    az storage account create -g $RG -n $S -l $LOC --sku Standard_LRS --kind StorageV2 \
      --allow-blob-public-access false --min-tls-version TLS1_2 --https-only true \
      --query '{cuenta:name,sku:sku.name,accesoPublicoBlobs:allowBlobPublicAccess,tls:minimumTlsVersion,soloHttps:enableHttpsTrafficOnly}' -o table
  done
  t "Contenedor privado 'media' en $STM"
  az storage container create --account-name $STM --account-key "$(key $STM)" -n media --public-access off -o table
  t "Sitio web estático en $STW (index.html)"
  az storage blob service-properties update --account-name $STW --account-key "$(key $STW)" \
    --static-website --index-document index.html --404-document index.html \
    --query 'staticWebsite' -o table
  WEB=$(az storage account show -g $RG -n $STW --query primaryEndpoints.web -o tsv)
  echo "Endpoint del sitio estático (origen): $WEB"
}

subir(){
  KM=$(key $STM); KW=$(key $STW)
  t "Subir imágenes al contenedor privado 'media'"
  az storage blob upload-batch --account-name $STM --account-key "$KM" -d media -s "$D/media" \
    --content-cache-control "private, max-age=3600" --overwrite --only-show-errors -o none
  az storage blob list --account-name $STM --account-key "$KM" -c media \
    --query '[].{blob:name,bytes:properties.contentLength,tipo:properties.contentSettings.contentType}' -o table
  t "Token SAS de servicio: solo lectura (r), solo HTTPS, expira en 24 h"
  EXP=$(date -u -d '+24 hours' '+%Y-%m-%dT%H:%MZ')
  SAS=$(az storage container generate-sas --account-name $STM --account-key "$KM" -n media \
        --permissions r --expiry $EXP --https-only -o tsv)
  echo "$SAS" > ~/.sas_media; chmod 600 ~/.sas_media
  echo "sp=r (lectura) · spr=https · se=$EXP · firma oculta: sig=***"
  cat > "$D/config.js" <<EOF
window.APP_CONFIG = {
  mediaBase: 'https://$STM.blob.core.windows.net/media',
  sas: '$SAS'
};
EOF
  t "Subir frontend al contenedor \$web de $STW"
  az storage blob upload-batch --account-name $STW --account-key "$KW" -d '$web' -s "$D" \
    --pattern '*.html' --content-cache-control "public, max-age=300" --overwrite --only-show-errors -o none
  az storage blob upload-batch --account-name $STW --account-key "$KW" -d '$web' -s "$D" \
    --pattern '*.css' --content-cache-control "public, max-age=3600" --overwrite --only-show-errors -o none
  az storage blob upload-batch --account-name $STW --account-key "$KW" -d '$web' -s "$D" \
    --pattern 'script.js' --content-cache-control "public, max-age=3600" --overwrite --only-show-errors -o none
  az storage blob upload --account-name $STW --account-key "$KW" -c '$web' -f "$D/config.js" -n config.js \
    --content-cache-control "no-store" --overwrite --only-show-errors -o none
  az storage blob list --account-name $STW --account-key "$KW" -c '$web' \
    --query '[].{blob:name,bytes:properties.contentLength,cache:properties.contentSettings.cacheControl}' -o table
}

frontdoor(){
  WEBH=$(az storage account show -g $RG -n $STW --query primaryEndpoints.web -o tsv | sed 's#https://##; s#/$##')
  t "Registrar proveedor Microsoft.Cdn"
  az provider register --namespace Microsoft.Cdn --wait && echo "Microsoft.Cdn registrado"
  t "Perfil Azure Front Door Standard (CDN) $AFD"
  az afd profile create -g $RG --profile-name $AFD --sku Standard_AzureFrontDoor \
    --query '{perfil:name,sku:sku.name,estado:provisioningState}' -o table
  t "Endpoint $EP"
  az afd endpoint create -g $RG --profile-name $AFD --endpoint-name $EP --enabled-state Enabled \
    --query '{endpoint:name,host:hostName,estado:provisioningState}' -o table
  t "Grupo de origen y origen: $WEBH"
  az afd origin-group create -g $RG --profile-name $AFD --origin-group-name og-web \
    --probe-request-type HEAD --probe-protocol Https --probe-interval-in-seconds 120 --probe-path / \
    --sample-size 4 --successful-samples-required 3 --additional-latency-in-milliseconds 50 -o none
  az afd origin create -g $RG --profile-name $AFD --origin-group-name og-web --origin-name web-estatico \
    --host-name $WEBH --origin-host-header $WEBH --http-port 80 --https-port 443 \
    --priority 1 --weight 1000 --enabled-state Enabled --enforce-certificate-name-check true \
    --query '{origen:name,host:hostName,hostHeader:originHostHeader}' -o table
  t "Ruta: solo HTTPS hacia el origen, redirección HTTP->HTTPS, caché y compresión"
  az afd route create -g $RG --profile-name $AFD --endpoint-name $EP --route-name ruta-web \
    --origin-group og-web --supported-protocols Http Https --https-redirect Enabled \
    --forwarding-protocol HttpsOnly --link-to-default-domain Enabled --patterns-to-match '/*' \
    --enable-caching true --query-string-caching-behavior IgnoreQueryString \
    --enable-compression true --content-types-to-compress text/html text/css application/javascript image/svg+xml \
    --query '{ruta:name,protocolos:supportedProtocols,redireccionHttps:httpsRedirect,haciaOrigen:forwardingProtocol,estado:provisioningState}' -o table
  HOST=$(az afd endpoint show -g $RG --profile-name $AFD --endpoint-name $EP --query hostName -o tsv)
  echo "URL pública: https://$HOST"; echo "$HOST" > ~/.afd_host
}

pruebas(){
  WEB=$(az storage account show -g $RG -n $STW --query primaryEndpoints.web -o tsv); H=${WEB#https://}; H=${H%/}
  KM=$(key $STM)
  SAS=$(az storage container generate-sas --account-name $STM --account-key "$KM" -n media --permissions r \
        --expiry $(date -u -d '+3 hours' '+%Y-%m-%dT%H:%MZ') --https-only -o tsv)
  B=https://$STM.blob.core.windows.net/media/topologia.svg
  t "1) Blob privado SIN token (anónimo)"
  curl -s -o /tmp/r -w 'HTTP %{http_code}\n' $B; grep -o '<Code>[^<]*' /tmp/r
  t "2) Mismo Blob CON token SAS (sp=r, spr=https)"
  curl -s -o /dev/null -w 'HTTP %{http_code}  %{content_type}  %{size_download} bytes\n' "$B?$SAS"
  t "3) Contenedor \$web por URL genérica de Blob (anónimo)"
  curl -s -o /tmp/r -w 'HTTP %{http_code}\n' "https://$STW.blob.core.windows.net/\$web/index.html"; grep -o '<Code>[^<]*' /tmp/r
  t "4) Sitio estático por HTTP (sin cifrar)"
  curl -s -o /tmp/r -w 'HTTP %{http_code}\n' http://$H/; head -c 160 /tmp/r; echo
  t "5) Sitio estático por HTTPS: cabeceras de styles.css"
  curl -sI https://$H/styles.css | grep -iE '^(HTTP|cache-control|content-type|etag|last-modified)' | tr -d '\r'
  t "6) Certificado TLS"
  echo | openssl s_client -connect $H:443 -servername $H 2>/dev/null | openssl x509 -noout -subject -issuer -enddate
  if [ -f ~/.afd_host ]; then
    HOST=$(cat ~/.afd_host)
    t "7) Front Door: cabeceras de caché (X-Cache TCP_MISS -> TCP_HIT)"
    for i in 1 2 3; do curl -sI https://$HOST/styles.css | grep -iE '^(HTTP|cache-control|x-cache)' | tr -d '\r'; echo --; sleep 1; done
  fi
  echo "URL: https://$H/"
}

limpiar(){
  t "Eliminar grupo de recursos $RG (cuentas de almacenamiento y Front Door)"
  az group delete -n $RG --yes && echo "Grupo eliminado"
  rm -f ~/.sas_media ~/.afd_host "$D/config.js"
  t "Verificación"
  az group exists -n $RG
  az resource list --query "length(@)" -o tsv
}
