#!/usr/bin/env bash
# VM · paso 11 · SOLO DENTRO DE LA VM lab-aNN, usuario iabd. Requiere ui.sh en ~/lab-kit.
# Instala local-path-provisioner v0.0.37 como StorageClass por defecto y lo
# prueba con una PVC real (escribir, leer, borrar y comprobar que el PV se libera).
# Decisión D3: se instala ANTES de guardar base-limpia para que cada restauración
# lo conserve. No es Ceph: los volúmenes son carpetas del disco de esta VM.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT=$(cd "$(dirname "$0")" && pwd)
# En la VM ui.sh está junto a los scripts (~/lab-kit); en el repositorio, en ../lib.
if [[ -f $KIT/ui.sh ]]; then source "$KIT/ui.sh"; else source "$KIT/../lib/ui.sh"; fi
ui_trampa
# Guarda: los scripts v* solo se ejecutan DENTRO de la VM personal.
[[ -f /etc/smartriberia-lab.env && $(hostname -s) =~ ^lab-a(0[1-9]|1[0-8])$ ]] || fallo "Este script es de la VM personal lab-aNN y estás en $(hostname -s)" 'Entra antes en la VM: ssh iabd@192.168.210.(100+mesa)'
VER=v0.0.37
URL=https://raw.githubusercontent.com/rancher/local-path-provisioner/$VER/deploy/local-path-storage.yaml
MAN=$KIT/local-path-storage-$VER.yaml
HELPER=docker.io/library/busybox:1.36
NAME=$(hostname -s)
export KUBECONFIG=$HOME/.kube/lab-personal.yaml
K=(/usr/local/bin/kubectl --context lab-personal)
NS=lab-pvc-prueba
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

ui_titulo "SmartRiberIA · local-path-provisioner en $NAME" "Versión $VER · StorageClass por defecto · $(date '+%F %T')"
ui_seccion 'Parámetros'
ui_dato 'Manifiesto' "$URL"
ui_dato 'Copia local' "$MAN"
ui_dato 'Datos de volúmenes' '/opt/local-path-provisioner (disco de la VM)'
ui_dato 'Imagen auxiliar' "$HELPER (fijada; el manifiesto no fija versión)"

ui_seccion '1. Estado previo'
[[ $NAME =~ ^lab-a(0[1-9]|1[0-8])$ ]] && ok "VM personal $NAME" || fallo 'No es una VM personal'
[[ $("${K[@]}" config current-context) == lab-personal ]] && ok 'Contexto lab-personal' || fallo 'Contexto inesperado'
exigir "node/$NAME Ready" "${K[@]}" wait --for=condition=Ready "node/$NAME" --timeout=2m
if "${K[@]}" get storageclass local-path >/dev/null 2>&1 || "${K[@]}" get ns local-path-storage >/dev/null 2>&1; then
  fallo 'local-path ya está instalado' 'No se reinstala. Revisa: kubectl get sc; kubectl -n local-path-storage get all'
fi
ok 'local-path no está instalado'
if "${K[@]}" get ns "$NS" >/dev/null 2>&1; then
  RESTO=$("${K[@]}" -n "$NS" get all,cm,secret,pvc --no-headers -o name 2>/dev/null | grep -vE '^(pod/escritor|persistentvolumeclaim/datos|configmap/kube-root-ca.crt)$' || true)
  [[ -z $RESTO ]] || fallo "El namespace $NS contiene recursos que no son de la prueba" "kubectl -n $NS get all" "$RESTO"
  exigir "Namespace $NS de una prueba anterior eliminado" "${K[@]}" delete ns "$NS" --wait=true --timeout=3m
fi
ok "Namespace de prueba $NS libre"

ui_seccion '2. Manifiesto de la versión fijada'
if [[ -s $MAN ]]; then
  info "Se reutiliza la copia local existente $(basename "$MAN")"
else
  exigir "Descarga de $VER desde GitHub" curl -fsSL --max-time 30 -o "$MAN" "$URL"
fi
grep -q "rancher/local-path-provisioner:$VER" "$MAN" && ok "El manifiesto usa la imagen rancher/local-path-provisioner:$VER" || fallo "El manifiesto no referencia la imagen $VER"
# La imagen auxiliar (helperPod) crea y borra las carpetas de cada volumen.
HRE='^([[:space:]]+image: )(docker\.io/library/)?busybox(:latest)?[[:space:]]*$'
if grep -Eq "$HRE" "$MAN"; then
  sed -E -i "s#$HRE#\\1$HELPER#" "$MAN"
  ok "Imagen auxiliar fijada a $HELPER (estaba sin versión)"
else
  aviso 'La imagen auxiliar no es busybox sin versión: se deja como viene'
fi
info 'Imágenes del manifiesto:'
grep -E '^[[:space:]]+image:' "$MAN" | sed 's/^ *//' | atenuar
(cd "$KIT" && sha256sum "$(basename "$MAN")" > "$(basename "$MAN").sha256")
ok "SHA-256 guardado en $(basename "$MAN").sha256: $(cut -c1-16 "$MAN.sha256")..."

ui_seccion '3. Instalación'
ejecutar 'kubectl apply del manifiesto' "${K[@]}" apply -f "$MAN"
ejecutar 'rollout deploy/local-path-provisioner' "${K[@]}" -n local-path-storage rollout status deploy/local-path-provisioner --timeout=5m
exigir 'local-path marcada como StorageClass por defecto' "${K[@]}" patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
DEF=$("${K[@]}" get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}')
[[ $DEF == local-path ]] && ok 'Única StorageClass por defecto: local-path' || fallo "StorageClass por defecto inesperada: '$DEF'"
info 'StorageClass:'
"${K[@]}" get sc | atenuar

ui_seccion '4. Prueba con una PVC (sin indicar StorageClass: usa la de por defecto)'
cat > "$TMP/prueba.yaml" <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: datos
  namespace: $NS
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: escritor
  namespace: $NS
spec:
  restartPolicy: Never
  containers:
    - name: escritor
      image: $HELPER
      command: [sh, -c, 'echo "$NAME $(date -Iseconds)" > /datos/prueba.txt && cat /datos/prueba.txt && ls -l /datos']
      volumeMounts:
        - name: datos
          mountPath: /datos
  volumes:
    - name: datos
      persistentVolumeClaim:
        claimName: datos
EOF
exigir "Namespace $NS" "${K[@]}" create ns "$NS"
exigir 'PVC datos (1Gi) y pod escritor creados' "${K[@]}" apply -f "$TMP/prueba.yaml"
printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" 'Esperando al pod (la PVC queda Pending hasta que el pod la usa: WaitForFirstConsumer)'
FASE=Pending
for _ in $(seq 1 60); do
  FASE=$("${K[@]}" -n "$NS" get pod/escritor -o jsonpath='{.status.phase}' 2>/dev/null || echo Pending)
  [[ $FASE == Succeeded || $FASE == Failed ]] && break
  sleep 5
done
info 'Salida del pod:'
"${K[@]}" -n "$NS" logs escritor 2>&1 | atenuar || true
[[ $FASE == Succeeded ]] || fallo "El pod terminó en fase '$FASE'" "Se conserva $NS: kubectl -n $NS describe pod escritor; kubectl -n $NS describe pvc datos"
ok 'El pod escribió y leyó /datos/prueba.txt'
[[ $("${K[@]}" -n "$NS" get pvc datos -o jsonpath='{.status.phase}') == Bound ]] && ok 'PVC datos en estado Bound' || fallo 'La PVC no está Bound'
PV=$("${K[@]}" -n "$NS" get pvc datos -o jsonpath='{.spec.volumeName}')
RUTA=$("${K[@]}" get pv "$PV" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')
ok "PV $PV creado automáticamente"
info "Carpeta real en la VM: $RUTA"
sudo test -f "$RUTA/prueba.txt" && ok "El fichero existe en el disco de la VM: $RUTA/prueba.txt" || fallo 'No se encuentra el fichero en la carpeta del PV'

ui_seccion '5. Limpieza (reclaimPolicy Delete: el PV y su carpeta deben desaparecer)'
exigir "Namespace $NS eliminado" "${K[@]}" delete ns "$NS" --wait=true --timeout=3m
LIBRE=no
for _ in $(seq 1 24); do "${K[@]}" get pv "$PV" >/dev/null 2>&1 || { LIBRE=yes; break; }; sleep 5; done
[[ $LIBRE == yes ]] && ok "PV $PV eliminado" || fallo "El PV $PV sigue existiendo" "kubectl get pv $PV; kubectl -n local-path-storage logs deploy/local-path-provisioner"
sleep 5
sudo test -e "$RUTA" && aviso "La carpeta $RUTA aún existe (el helper la borra en segundo plano)" || ok 'Carpeta del volumen borrada del disco'

ui_fin "LOCAL-PATH $VER LISTO como StorageClass por defecto." 'Revisa los KO.'
