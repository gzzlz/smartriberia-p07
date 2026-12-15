#!/usr/bin/env bash
# Hito 05 (P07): persistencia e integridad con Rook-Ceph. Una fase por paso del enunciado, con sus comprobaciones.
# Uso: bash ~/repo/vm/h05.sh <grupo> <fase> [puesto]
#   previo        Paso 1:   seis nodos Ready, H04 cerrado, etcd sano, registro nodo → VM → PC
#   turno <p>     Paso 2:   luz verde para apagar <p> y añadirle el disco (todos Ready; si es servidor, etcd 3/3)
#   discos        Paso 3:   los seis segundos discos vistos desde cp1 (pod de solo lectura en cada nodo)
#   instalar      Pasos 4-5: Rook (manifiestos oficiales verificados) + CephCluster con los 6 discos + toolbox + pool + StorageClass
#   ceph          Paso 5:   verificación: HEALTH_OK, 3 MON, MGR, 6 OSD up/in uno por host, pool size 3/min 2/host, SC
#   escribir      Pasos 6-8: PVC de 1 GiB, pod en w1, escribe el fichero UNA vez y guarda HASH_A, UID y PV
#   leer          Pasos 9-11: borra solo el pod, espera al desmontaje, pod en w2, lee SIN reescribir y compara
#   evidencias    Entrega:  salidas de Ceph, discos, PVC/PV, hashes y resumen (no borra nada)
#   estado        Solo lectura
# Fases en cualquier servidor: turno, discos, ceph, estado. El resto: solo en cp1.
# Evidencias (sin colores): ~/evidencias/h05/
set -euo pipefail
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin:/usr/local/bin:/var/lib/rancher/rke2/bin"
GRUPO_ARG="${1:-}"; FASE="${2:-}"; ARG3="${3:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
FASES="previo turno discos instalar ceph escribir leer evidencias estado"
[[ "$GRUPO_ARG" =~ ^[123]$ && " $FASES " == *" $FASE "* ]] || { echo "Uso: bash ~/repo/vm/h05.sh <1|2|3> <${FASES// /|}> [puesto]"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"
H="$(hostname)"; PUESTO="${H#"g${GRUPO_ARG}-"}"
source "$REPO/lib/puesto.sh"
K=(kubectl --kubeconfig "$HOME/.kube/config")
P4=(python3 "$REPO/lib/h04.py"); P5=(python3 "$REPO/lib/h05.py")
NS="$H05_NS"; RNS="rook-ceph"; KIT="$HOME/$H05_KIT_DIR"; RDIR="$HOME/rook/$ROOK_VERSION"
EV="$HOME/evidencias/h05"; mkdir -p "$EV" "$KIT"
EVID="$EV/fase_${FASE}${ARG3:+_$ARG3}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1
n() { printf 'g%s-%s' "$GRUPO" "$1"; }
utc() { date -u +%FT%TZ; }
todos() { local q s=""; for q in $PUESTOS; do s+="${q%%:*} "; done; echo "${s% }"; }
x_de()  { local q; for q in $PUESTOS; do [[ "${q%%:*}" == "$1" ]] && echo "${q##*:}"; done; }

kj()    { "${K[@]}" "$@" -o json </dev/null 2>/dev/null || echo '{"items":[]}'; }
nodos() { kj get nodes | "${P4[@]}" nodos || true; }
tb()    { "${K[@]}" -n "$RNS" exec deploy/rook-ceph-tools -- ceph "$@" </dev/null 2>/dev/null; }
cmd_bloque() { bloque "$*" <<<"$("${K[@]}" "$@" </dev/null 2>&1 || true)"; }
# lee líneas OK/KO/AVISO/INFO/DATO de lib/h05.py; DATO clave valor → variable D_<clave>
py_lineas() {
  local e m x pista="${1:-}"
  while IFS=$'\t' read -r e m x; do
    case "$e" in OK) ok "$m" ;; KO) ko "$m" "$pista" ;; AVISO) aviso "$m" ;; INFO) info "$m" ;; DATO) printf -v "D_$m" '%s' "$x" ;; IMG) info "Imagen: $m" ;; esac
  done
}

base() {
  if [[ "${1:-cp1}" == cp1 ]]; then
    [[ "$H" == "$(n cp1)" ]] && ok "Se ejecuta en $(n cp1)" || ko "Esta fase se ejecuta en la VM $(n cp1) (estás en $H)"
  else
    [[ "$ROL" == server* ]] && ok "Se ejecuta en un servidor ($H)" || ko "Ejecuta esto en un servidor (cp1, cp2 o cp3): en $H no hay kubectl"
  fi
  [[ -z "${AUSENTES:-}" ]] && ok "Ningún puesto ausente: el diseño es de seis nodos y seis discos" || ko "g$GRUPO.env aún declara ausentes: $AUSENTES"
  comprobar "API de Kubernetes accesible" "systemctl is-active rke2-server ; ¿existe ~/.kube/config?" "${K[@]}" get --raw=/readyz
  parar_si_ko
}

seis_ready() {   # exactamente los seis, todos Ready; KO por cada problema
  local tab esp vis nn rd tt _x ip
  tab="$(nodos)"; esp="$(for q in $(todos); do n "$q"; echo; done | sort | xargs)"
  vis="$(awk '{print $1}' <<<"$tab" | sort | xargs)"
  [[ "$vis" == "$esp" ]] && ok "Están exactamente los seis nodos del grupo" || ko "Nodos: '$vis' (esperados '$esp')"
  while read -r nn rd tt _x ip; do
    [[ -z "$nn" ]] && continue
    [[ "$rd" == True ]] && ok "$nn Ready ($ip)" || ko "$nn NO está Ready (Ready=$rd)" "Espera a que vuelva antes de apagar otra VM"
  done <<<"$tab"
}

etcd_sano() {   # pods etcd de los tres servidores + salud por etcdctl (si responde)
  local q p r
  for q in cp1 cp2 cp3; do
    r="$("${K[@]}" -n kube-system get pod "etcd-$(n "$q")" -o jsonpath='{.status.phase}/{.status.containerStatuses[0].ready}' </dev/null 2>/dev/null || true)"
    [[ "$r" == Running/true ]] && ok "etcd-$(n "$q") Running y listo" || ko "etcd-$(n "$q"): '${r:-no existe}'" "Con un miembro de etcd caído NO se apaga ningún servidor"
  done
  local C=/var/lib/rancher/rke2/server/tls/etcd   # la imagen de etcd de RKE2 no trae shell: etcdctl se llama directamente
  r="$("${K[@]}" -n kube-system exec "etcd-$H" -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt --cert=$C/server-client.crt --key=$C/server-client.key endpoint health --cluster </dev/null 2>&1 || true)"
  p="$(grep -c 'is healthy' <<<"$r" || true)"
  if (( p == 3 )); then ok "etcdctl: 3 de 3 miembros sanos"; elif grep -q 'is unhealthy' <<<"$r"; then ko "etcdctl: solo $p de 3 miembros sanos" "No se apaga ningún servidor"; else aviso "etcdctl no respondió (se confía en el estado de los pods): ${r:0:120}"; fi
}

# ---------------------------------------------------------------- discos desde cp1 (pods de solo lectura)
D_DEV=""; D_SIZE=""; D_KERNEL=""; D_BRUTO=""; D_LOGICO=""; D_MAXAVAIL=""
TABLA_DISCOS=""
discos_check() {   # comprueba los seis segundos discos; deja la tabla en TABLA_DISCOS
  local q nodo pod s img; img="${H03_IMAGEN:-docker.io/library/busybox:1.36}"
  local SCRIPT; SCRIPT="$(cat "$REPO/lib/disco-secciones.sh")"
  "${K[@]}" create namespace sr-h05-prep </dev/null >/dev/null 2>&1 || true
  for q in $(todos); do
    nodo="$(n "$q")"; pod="disco-$q"
    "${K[@]}" -n sr-h05-prep delete pod "$pod" --ignore-not-found --wait=true </dev/null >/dev/null 2>&1 || true
    python3 - "$nodo" "$pod" "$img" "$SCRIPT" "ceph-g$GRUPO-$q" <<'PY' | "${K[@]}" apply -f - >/dev/null 2>&1 || true
import json, sys
nodo, pod, img, script, serial = sys.argv[1:6]
print(json.dumps({"apiVersion": "v1", "kind": "Pod", "metadata": {"name": pod, "namespace": "sr-h05-prep"},
  "spec": {"nodeName": nodo, "restartPolicy": "Never", "terminationGracePeriodSeconds": 0,
    "containers": [{"name": "c", "image": img, "imagePullPolicy": "IfNotPresent", "securityContext": {"privileged": True},
      "command": ["chroot", "/host", "sh", "-c", script, "sh", serial],
      "volumeMounts": [{"name": "host", "mountPath": "/host", "readOnly": True}]}],
    "volumes": [{"name": "host", "hostPath": {"path": "/"}}]}}))
PY
  done
  TABLA_DISCOS="PUESTO  NODO      DISPOSITIVO   TAMAÑO   QCOW2 EN SU HOST"$'\n'
  for q in $(todos); do
    nodo="$(n "$q")"; pod="disco-$q"; local lim=$(( $(date +%s) + 120 ))
    until s="$("${K[@]}" -n sr-h05-prep get pod "$pod" -o jsonpath='{.status.phase}' </dev/null 2>/dev/null)"; [[ "$s" == Succeeded || "$s" == Failed ]] || (( $(date +%s) >= lim )); do sleep 2; done
    info "Nodo $nodo"
    if [[ "$s" != Succeeded ]]; then ko "$nodo: no se pudo inspeccionar (pod $s)" "kubectl -n sr-h05-prep describe pod $pod"; continue; fi
    D_DEV=""; D_SIZE=""
    py_lineas "Detente: avisa al profesor. No se borra nada para hacerlo encajar" < <("${K[@]}" -n sr-h05-prep logs "$pod" </dev/null 2>/dev/null | "${P5[@]}" disco "ceph-g$GRUPO-$q" "$CEPH_DISCO_GB" auto)
    TABLA_DISCOS+="$(printf '%-7s %-9s %-13s %-8s %s' "$q" "$nodo" "${D_DEV:-?}" "${D_SIZE:-?}" "~/smartriberia/vms/$nodo-ceph.qcow2")"$'\n'
  done
  "${K[@]}" delete namespace sr-h05-prep --wait=false </dev/null >/dev/null 2>&1 || true
}

ceph_ok() {   # verificación completa de Ceph (paso 5)
  local j
  seccion "Pods de rook-ceph"
  cmd_bloque -n "$RNS" get pods -o wide
  local malos; malos="$(kj -n "$RNS" get pods | "${P4[@]}" pods | awk '!(($3=="Running" && $4==1) || $3=="Succeeded") {print $1"("$3")"}' | xargs || true)"
  [[ -z "$malos" ]] && ok "Todos los pods de rook-ceph Running o Completed" || ko "Pods con problemas: $malos" "kubectl -n $RNS describe pod <pod>"
  cmd_bloque -n "$RNS" get cephcluster
  seccion "Estado de Ceph (toolbox)"
  bloque "ceph status" <<<"$(tb status || echo 'la toolbox no responde')"
  j="$(tb status -f json || true)"
  if [[ -z "$j" ]]; then ko "La toolbox no responde" "kubectl -n $RNS rollout status deploy/rook-ceph-tools"; return; fi
  py_lineas "Explícalo y resuélvelo antes de seguir: ceph health detail" < <("${P5[@]}" status 6 <<<"$j")
  grep -q '"HEALTH_OK"' <<<"$j" || bloque "ceph health detail" <<<"$(tb health detail || true)"
  local mons; mons="$(kj -n "$RNS" get pods -l app=rook-ceph-mon | "${P4[@]}" pods | awk '$3=="Running"{print $2}' | sort -u | xargs)"
  [[ "$(wc -w <<<"$mons")" == 3 ]] && ok "Tres MON en tres nodos distintos: $mons" || ko "MON en: '$mons' (esperados 3 nodos distintos)"
  local mgr; mgr="$(kj -n "$RNS" get pods -l app=rook-ceph-mgr | "${P4[@]}" pods | awk '$3=="Running"{print $2}' | xargs)"
  info "MGR en: ${mgr:-ninguno} (uno activo y otro en espera)"
  seccion "OSD: uno por host y sobre el disco autorizado"
  bloque "ceph osd tree" <<<"$(tb osd tree || true)"
  local hs=""; for q in $(todos); do hs+="$(n "$q") "; done
  py_lineas "Cada host debe tener exactamente un OSD up/in" < <(tb osd tree -f json | "${P5[@]}" osdtree $hs)
  py_lineas "Un OSD sobre un disco no autorizado: avisa al profesor" < <(tb osd metadata -f json | "${P5[@]}" osdmeta "$CEPH_TARGET")
  seccion "Pool $CEPH_POOL y capacidad"
  py_lineas "El pool debe ser size 3, min_size 2, dominio host" < <(python3 -c 'import json,sys; print(json.dumps({"pools": json.loads(sys.argv[1] or "[]"), "rules": json.loads(sys.argv[2] or "[]")}))' "$(tb osd pool ls detail -f json || echo '[]')" "$(tb osd crush rule dump -f json || echo '[]')" | "${P5[@]}" pool "$CEPH_POOL")
  bloque "ceph df" <<<"$(tb df || true)"
  py_lineas < <(tb df -f json | "${P5[@]}" df "$CEPH_POOL")
  dato "Capacidad bruta" "${D_BRUTO:-?} (6 OSD × $CEPH_DISCO_GB GiB, menos reservas)"
  dato "Lógica teórica" "${D_LOGICO:-?} (bruta / 3: cada objeto se guarda 3 veces)"
  dato "Disponible en el pool" "${D_MAXAVAIL:-?} (MAX AVAIL que informa Ceph)"
  info "Seis OSD no son seis copias: cada objeto tiene 3 copias en 3 hosts distintos; los 6 OSD aportan capacidad y destinos"
  seccion "StorageClass $CEPH_SC"
  local sc; sc="$("${K[@]}" get storageclass "$CEPH_SC" -o jsonpath='{.provisioner}|{.parameters.pool}|{.reclaimPolicy}|{.volumeBindingMode}' </dev/null 2>/dev/null || true)"
  [[ "$sc" == "rook-ceph.rbd.csi.ceph.com|$CEPH_POOL|Retain|Immediate" ]] && ok "StorageClass $CEPH_SC: provisionador RBD, pool $CEPH_POOL, Retain, Immediate" || ko "StorageClass $CEPH_SC: '${sc:-no existe}'"
}

# ================================================================================ FASES
f_previo() {
  titulo "SmartRiberIA · Hito 05 · previo (paso 1) · g$GRUPO" "Desde $H · $(date '+%F %T %Z') · repo $(cat "$REPO/.version" 2>/dev/null || echo '?')"
  seccion "1. Identidad"; base cp1
  seccion "2. Seis nodos Ready"; seis_ready
  local t; t="$(nodos | awk '$3!="-"{print $1": "$3}' | xargs)"; [[ -z "$t" ]] && ok "Ningún nodo con taints" || ko "Taints: $t"
  seccion "3. H04 terminado"
  "${K[@]}" get namespace p07-h04 </dev/null >/dev/null 2>&1 && aviso "Aún existe el namespace p07-h04" "Si H04 está cerrado y sus evidencias guardadas: bash ~/repo/vm/h04.sh $GRUPO limpiar" || ok "No queda el namespace de H04"
  [[ -z "$(kj get nodes | "${P4[@]}" nodos | awk '$4=="true"')" ]] && ok "Ningún nodo conserva la etiqueta de H04" || aviso "Algún nodo conserva la etiqueta smartriberia/h04-web"
  seccion "4. etcd (necesario antes de apagar servidores)"; etcd_sano
  seccion "5. Punto de partida de Ceph"
  "${K[@]}" get namespace "$RNS" </dev/null >/dev/null 2>&1 && info "El namespace $RNS ya existe (despliegue anterior o en curso)" || ok "Rook-Ceph aún no está instalado"
  seccion "6. Registro nodo → VM → PC (antes de tocar discos)"
  local tab="PUESTO  NODO      IP AULA          GESTIÓN          DISCO NUEVO (en el HOST del alumno)"$'\n' q
  for q in $(todos); do tab+="$(printf '%-7s %-9s %-16s %-16s %s' "$q" "$(n "$q")" "$(ip_de "$q")" "$MGMT_PREFIJO.$((10 + $(x_de "$q")))" "~/smartriberia/vms/$(n "$q")-ceph.qcow2")"$'\n'; done
  bloque "Cada nodo es la VM del PC del alumno de ese puesto" <<<"${tab%$'\n'}"
  info "Orden de discos: $H05_ORDEN_DISCOS (servidores al final, nunca dos a la vez)"
  info "Antes del primer apagado: copia de etcd fuera de la VM → HOST de cp1: bash host/guardar-snapshot.sh $GRUPO"
  resumen && info "Siguiente: bash ~/repo/vm/h05.sh $GRUPO turno ${H05_ORDEN_DISCOS%% *}"
}

f_turno() {
  local p="$ARG3"
  titulo "SmartRiberIA · Hito 05 · turno de disco: $p · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base servidor
  [[ " $(todos) " == *" $p "* ]] && ok "Puesto $p" || { ko "Indica el puesto: bash ~/repo/vm/h05.sh $GRUPO turno <$(todos | tr ' ' '|')>"; parar_si_ko; }
  [[ "$p" == "$PUESTO" ]] && aviso "Vas a apagar la VM desde la que compruebas" "Mientras $H esté apagada, las comprobaciones se hacen desde otro servidor (p. ej. cp2)"
  seccion "2. Todos los nodos Ready (ninguna otra VM apagada)"; seis_ready
  if [[ "$p" == cp* ]]; then seccion "3. Servidor: el quórum de etcd debe estar completo"; etcd_sano; fi
  if "${K[@]}" get namespace "$RNS" </dev/null >/dev/null 2>&1; then aviso "Rook-Ceph ya está instalado" "Con OSD activos, apagar un nodo pone Ceph en recuperación: hazlo solo si el profesor lo indica"; fi
  if resumen; then
    info "${C_N}LUZ VERDE${C_0} para $(n "$p"): en SU host → bash host/disco-ceph.sh $GRUPO $p"
    local sig; sig="$(tr ' ' '\n' <<<"$H05_ORDEN_DISCOS" | awk -v p="$p" 'f{print; exit} $0==p{f=1}')"
    [[ -n "$sig" ]] && info "Cuando $(n "$p") vuelva: bash ~/repo/vm/h05.sh $GRUPO turno $sig" || info "Era el último: cuando vuelva, bash ~/repo/vm/h05.sh $GRUPO discos"
  else info "NO apagues $(n "$p") hasta resolver los KO"; return 1; fi
}

f_discos() {
  titulo "SmartRiberIA · Hito 05 · discos (paso 3) · g$GRUPO" "Desde $H · $(date '+%F %T %Z') · solo lectura"
  seccion "1. Punto de partida"; base servidor; seis_ready; parar_si_ko
  seccion "2. Segundo disco de cada nodo (pod de solo lectura; no escribe en el disco)"
  discos_check
  bloque "Registro de los seis discos (para la entrega)" <<<"${TABLA_DISCOS%$'\n'}"
  resumen && info "Con los seis discos autorizados por el profesor: bash ~/repo/vm/h05.sh $GRUPO instalar"
}

f_instalar() {
  titulo "SmartRiberIA · Hito 05 · instalar Rook $ROOK_VERSION + Ceph (pasos 4-5) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1; seis_ready
  local f; for f in $ROOK_FICHEROS; do
    [[ -s "$RDIR/$f" ]] && (cd "$RDIR" && grep " $f\$" "$REPO/rook/${ROOK_VERSION}.sha256" | sha256sum -c --quiet - 2>/dev/null) \
      && ok "$f de Rook $ROOK_VERSION con el SHA-256 fijado" || ko "Falta $RDIR/$f o su SHA-256 no coincide" "En el HOST de cp1: bash host/descargar-rook.sh $GRUPO"
  done
  parar_si_ko
  seccion "2. Los seis discos autorizados"
  discos_check
  bloque "Discos que usará Ceph (y solo estos)" <<<"${TABLA_DISCOS%$'\n'}"
  parar_si_ko
  seccion "3. Operador de Rook y operador de CSI"
  "${K[@]}" apply --server-side -f "$RDIR/crds.yaml" -f "$RDIR/common.yaml" -f "$RDIR/csi-operator.yaml" </dev/null >/dev/null && ok "CRD, permisos comunes y operador CSI aplicados" || { ko "No se pudieron aplicar crds/common/csi-operator"; parar_si_ko; }
  "${K[@]}" apply --server-side -f "$RDIR/operator.yaml" </dev/null >/dev/null && ok "Operador de Rook aplicado" || { ko "No se pudo aplicar operator.yaml"; parar_si_ko; }
  local d; for d in rook-ceph-operator ceph-csi-controller-manager; do
    "${K[@]}" -n "$RNS" rollout status "deploy/$d" --timeout=10m </dev/null >/dev/null 2>&1 && ok "deploy/$d disponible" || ko "deploy/$d no arrancó en 10 min" "kubectl -n $RNS describe deploy $d"
  done
  parar_si_ko
  seccion "4. CephCluster: tres MON, MGR y un OSD por cada disco autorizado"
  local CL="$KIT/ceph-cluster-g$GRUPO.yaml"
  {
    cat <<EOF
# Generado por vm/h05.sh (SmartRiberIA H05, g$GRUPO). Basado en deploy/examples/cluster.yaml de Rook $ROOK_VERSION.
# Cambios: selección explícita de nodos y discos (useAllNodes/useAllDevices: false), un disco por nodo por su id estable.
apiVersion: ceph.rook.io/v1
kind: CephCluster
metadata:
  name: rook-ceph
  namespace: rook-ceph
spec:
  cephVersion:
    image: $CEPH_IMAGE
    allowUnsupported: false
  security:
    cephx:
      csi:
        keyType: aes
  dataDirHostPath: /var/lib/rook        # datos de MON y configuración: en el disco del sistema, NO en el OSD
  skipUpgradeChecks: false
  continueUpgradeAfterChecksEvenIfNotHealthy: false
  waitTimeoutForHealthyOSDInMinutes: 10
  mon:
    count: 3
    allowMultiplePerNode: false         # tres MON en tres nodos distintos
  mgr:
    count: 2
    allowMultiplePerNode: false
    modules:
      - name: rook
        enabled: false
  dashboard:
    enabled: true
    ssl: true
  monitoring:
    enabled: false
  network:
    connections:
      requireMsgr2: true
  crashCollector:
    disable: false
  priorityClassNames:
    mon: system-node-critical
    osd: system-node-critical
    mgr: system-cluster-critical
  disruptionManagement:
    managePodBudgets: true
    osdMaintenanceTimeout: 30
  storage:
    useAllNodes: false
    useAllDevices: false
    nodes:
EOF
    for q in $(todos); do printf '      - name: %s\n        devices:\n          - name: /dev/disk/by-id/virtio-ceph-g%s-%s\n' "$(n "$q")" "$GRUPO" "$q"; done
  } > "$CL"
  python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "$CL" && ok "Generado $CL (6 nodos, 6 discos)" || { ko "El manifiesto generado no es YAML válido"; parar_si_ko; }
  "${K[@]}" apply -f "$CL" </dev/null >/dev/null && ok "CephCluster aplicado" || { ko "No se pudo aplicar $CL"; parar_si_ko; }
  info "Esperando a que el clúster quede listo (máx. 40 min: se descarga la imagen de Ceph en cada nodo)…"
  local lim=$(( $(date +%s) + 2400 )) fase="" salud="" nosd=0 ant=""
  while (( $(date +%s) < lim )); do
    fase="$("${K[@]}" -n "$RNS" get cephcluster rook-ceph -o jsonpath='{.status.phase}' </dev/null 2>/dev/null || true)"
    salud="$("${K[@]}" -n "$RNS" get cephcluster rook-ceph -o jsonpath='{.status.ceph.health}' </dev/null 2>/dev/null || true)"
    nosd="$(kj -n "$RNS" get pods -l app=rook-ceph-osd | "${P4[@]}" pods | awk '$3=="Running" && $4==1' | wc -l)"
    local linea="fase=${fase:-?} salud=${salud:-?} OSD listos=$nosd/6"
    [[ "$linea" != "$ant" ]] && { info "$(utc) · $linea"; ant="$linea"; }
    [[ "$fase" == Ready && "$nosd" == 6 ]] && break
    sleep 15
  done
  [[ "$fase" == Ready && "$nosd" == 6 ]] && ok "CephCluster Ready con 6 OSD" || { ko "El clúster no quedó listo en 40 min ($ant)" "kubectl -n $RNS logs deploy/rook-ceph-operator --tail=50 ; kubectl -n $RNS get pods -o wide"; parar_si_ko; }
  seccion "5. Toolbox, pool y StorageClass"
  sed "s#image: quay.io/ceph/ceph:.*#image: $CEPH_IMAGE#" "$RDIR/toolbox.yaml" > "$KIT/toolbox.yaml"
  grep -q "image: $CEPH_IMAGE" "$KIT/toolbox.yaml" && ok "Toolbox con la imagen fijada ($CEPH_IMAGE)" || aviso "No se pudo fijar la imagen de la toolbox"
  "${K[@]}" apply -f "$KIT/toolbox.yaml" </dev/null >/dev/null && "${K[@]}" -n "$RNS" rollout status deploy/rook-ceph-tools --timeout=5m </dev/null >/dev/null 2>&1 && ok "Toolbox rook-ceph-tools lista" || ko "La toolbox no arrancó"
  "${K[@]}" apply -f "$REPO/rook/almacenamiento.yaml" </dev/null >/dev/null && ok "Pool $CEPH_POOL y StorageClass $CEPH_SC aplicados" || ko "No se pudo aplicar rook/almacenamiento.yaml"
  lim=$(( $(date +%s) + 600 ))
  until [[ "$("${K[@]}" -n "$RNS" get cephblockpool "$CEPH_POOL" -o jsonpath='{.status.phase}' </dev/null 2>/dev/null)" == Ready ]] || (( $(date +%s) >= lim )); do sleep 5; done
  [[ "$("${K[@]}" -n "$RNS" get cephblockpool "$CEPH_POOL" -o jsonpath='{.status.phase}' </dev/null 2>/dev/null)" == Ready ]] && ok "Pool $CEPH_POOL Ready" || ko "El pool $CEPH_POOL no quedó Ready en 10 min"
  info "Esperando a que todos los PG queden active+clean y la salud sea HEALTH_OK (máx. 10 min)…"
  lim=$(( $(date +%s) + 600 ))
  until tb health 2>/dev/null | grep -q '^HEALTH_OK' || (( $(date +%s) >= lim )); do sleep 10; done
  parar_si_ko
  ceph_ok
  resumen && info "Siguiente: cada alumno comprueba su OSD (bash ~/repo/vm/h05.sh $GRUPO ceph desde un servidor) · HOST de cp1: bash host/kit-h05.sh $GRUPO <zip>"
}

f_ceph() {
  titulo "SmartRiberIA · Hito 05 · ceph (paso 5) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base servidor
  "${K[@]}" get namespace "$RNS" </dev/null >/dev/null 2>&1 || { ko "Rook-Ceph no está instalado" "bash ~/repo/vm/h05.sh $GRUPO instalar"; parar_si_ko; }
  ceph_ok
  resumen
}

kit_ok() {
  local f; for f in h05-pvc.yaml h05-pod.yaml; do [[ -s "$KIT/$f" ]] && ok "Kit: $KIT/$f" || ko "Falta $KIT/$f" "En el HOST de cp1: bash host/kit-h05.sh $GRUPO ~/Descargas/SmartRiberIA_P07_Hito05_Kit.zip"; done
  parar_si_ko
  py_lineas "El kit no coincide con el enunciado: avisa al profesor" < <("${P5[@]}" kit "$KIT/h05-pvc.yaml" "$KIT/h05-pod.yaml" "$NS" "$CEPH_SC")
}
pod_en() {   # pod_en <puesto>: genera, aplica y espera el pod en ese nodo
  local nodo; nodo="$(n "$1")"
  sed "s/__NODO__/$nodo/g" "$KIT/h05-pod.yaml" > "$KIT/h05-pod-grupo.yaml"
  grep -q '__NODO__' "$KIT/h05-pod-grupo.yaml" && { ko "Queda __NODO__ sin sustituir"; return; }
  "${K[@]}" apply -f "$KIT/h05-pod-grupo.yaml" </dev/null >/dev/null && ok "Pod prueba-datos aplicado para $nodo" || { ko "No se pudo aplicar el pod"; return; }
  if "${K[@]}" -n "$NS" wait --for=condition=Ready pod/prueba-datos --timeout=10m </dev/null >/dev/null 2>&1; then ok "prueba-datos Ready"
  else ko "prueba-datos no está Ready en 10 min" "kubectl -n $NS describe pod prueba-datos ; kubectl -n $NS get events --sort-by=.lastTimestamp (Multi-Attach: esperar, no forzar)"; return; fi
  local en; en="$("${K[@]}" -n "$NS" get pod prueba-datos -o jsonpath='{.spec.nodeName}' </dev/null)"
  [[ "$en" == "$nodo" ]] && ok "El pod corre en $en" || ko "El pod corre en $en (esperado $nodo)"
}
pvc_id() { "${K[@]}" -n "$NS" get pvc datos -o jsonpath='{.metadata.uid}|{.spec.volumeName}|{.status.phase}' </dev/null 2>/dev/null || true; }
ceph_salud() { local h; h="$(tb health 2>/dev/null | head -1 || true)"; [[ "$h" == HEALTH_OK* ]] && ok "Ceph sano (HEALTH_OK)" || ko "Ceph no está sano: ${h:-sin respuesta}" "bash ~/repo/vm/h05.sh $GRUPO ceph"; }

f_escribir() {
  titulo "SmartRiberIA · Hito 05 · escribir en $(n "$H05_ESCRIBE") (pasos 6-8) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  [[ -s "$EV/hash_a.txt" ]] && { ko "El fichero ya se escribió ($EV/hash_a.txt)" "No se reescribe: sigue con 'leer'"; parar_si_ko; }
  "${K[@]}" get storageclass "$CEPH_SC" </dev/null >/dev/null 2>&1 && ok "StorageClass $CEPH_SC existe" || ko "No existe la StorageClass $CEPH_SC" "Primero: instalar y ceph"
  ceph_salud
  if "${K[@]}" get namespace "$NS" </dev/null >/dev/null 2>&1; then ko "El namespace $NS ya existe" "Revisad su contenido (kubectl -n $NS get all,pvc) antes de reutilizarlo"; else ok "El namespace $NS aún no existe (lo esperado)"; fi
  kit_ok; parar_si_ko
  seccion "2. PVC de 1 GiB (paso 7)"
  "${K[@]}" apply -f "$KIT/h05-pvc.yaml" </dev/null >/dev/null && ok "h05-pvc.yaml aplicado" || { ko "No se pudo aplicar el PVC"; parar_si_ko; }
  local lim=$(( $(date +%s) + 300 ))
  until [[ "$(pvc_id | cut -d'|' -f3)" == Bound ]] || (( $(date +%s) >= lim )); do sleep 3; done
  [[ "$(pvc_id | cut -d'|' -f3)" == Bound ]] && ok "PVC datos Bound" || { ko "PVC datos no está Bound en 5 min" "kubectl -n $NS describe pvc datos (StorageClass, CSI, pool o capacidad)"; parar_si_ko; }
  pod_en "$H05_ESCRIBE"; parar_si_ko
  cmd_bloque -n "$NS" get pods -o wide
  cmd_bloque -n "$NS" get pvc datos -o wide
  seccion "3. Escribir el fichero UNA sola vez (paso 8)"
  if "${K[@]}" -n "$NS" exec prueba-datos -- test -e /datos/hito05.txt </dev/null 2>/dev/null; then ko "/datos/hito05.txt YA existe: no se sobrescribe" "Avisa al profesor: el volumen no es nuevo"; parar_si_ko; fi
  "${K[@]}" -n "$NS" exec prueba-datos -- sh -c 'printf "SmartRiberIA Hito 05 persistencia\n" > /datos/hito05.txt; sync' </dev/null && ok "Escrito /datos/hito05.txt" || { ko "No se pudo escribir"; parar_si_ko; }
  local cont hash id; cont="$("${K[@]}" -n "$NS" exec prueba-datos -- cat /datos/hito05.txt </dev/null)"
  HASH_A="$("${K[@]}" -n "$NS" exec prueba-datos -- sha256sum /datos/hito05.txt </dev/null)"
  hash="${HASH_A%% *}"; id="$(pvc_id)"
  dato "Contenido" "$cont"; dato "HASH_A" "$HASH_A"
  [[ "$hash" =~ ^[0-9a-f]{64}$ ]] && ok "SHA-256 no vacío" || ko "SHA-256 vacío o mal formado: '$HASH_A'"
  dato "UID del PVC" "${id%%|*}"; dato "PV" "$(cut -d'|' -f2 <<<"$id")"
  cmd_bloque -n "$NS" get pvc datos -o custom-columns=PVC:.metadata.name,UID:.metadata.uid,PV:.spec.volumeName
  if (( N_KO == 0 )); then
    printf 'FECHA=%s\nNODO=%s\nCONTENIDO=%s\nHASH_A=%s\nPVC_UID=%s\nPV=%s\n' "$(utc)" "$(n "$H05_ESCRIBE")" "$cont" "$HASH_A" "${id%%|*}" "$(cut -d'|' -f2 <<<"$id")" > "$EV/hash_a.txt"
    ok "Guardado $EV/hash_a.txt (HASH_A no depende de que el terminal siga abierto)"
  fi
  resumen && info "Siguiente: bash ~/repo/vm/h05.sh $GRUPO leer   (w1 y w2 lo verifican)"
}

f_leer() {
  titulo "SmartRiberIA · Hito 05 · leer en $(n "$H05_LEE") (pasos 9-11) · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  [[ -s "$EV/hash_a.txt" ]] && ok "Existe la evidencia del primer hash ($EV/hash_a.txt)" || { ko "Falta $EV/hash_a.txt" "Primero: escribir"; parar_si_ko; }
  local HA UA PVA; HA="$(sed -n 's/^HASH_A=//p' "$EV/hash_a.txt")"; UA="$(sed -n 's/^PVC_UID=//p' "$EV/hash_a.txt")"; PVA="$(sed -n 's/^PV=//p' "$EV/hash_a.txt")"
  dato "HASH_A" "$HA"; dato "PVC / PV" "$UA / $PVA"
  local en; en="$("${K[@]}" -n "$NS" get pod prueba-datos -o jsonpath='{.spec.nodeName}' </dev/null 2>/dev/null || true)"
  seccion "2. Eliminar solo el pod (paso 9)"
  if [[ "$en" == "$(n "$H05_ESCRIBE")" ]]; then
    "${K[@]}" -n "$NS" delete pod prueba-datos --wait=true --timeout=5m </dev/null && ok "Pod de $(n "$H05_ESCRIBE") eliminado (sin forzar)" || { ko "El pod no terminó de borrarse" "Esperad; no se fuerza"; parar_si_ko; }
  elif [[ "$en" == "$(n "$H05_LEE")" ]]; then info "El pod ya está en $(n "$H05_LEE"): se continúa con la lectura"
  elif [[ -z "$en" ]]; then info "No hay pod: ya se había eliminado"
  else ko "El pod está en $en (inesperado)"; parar_si_ko; fi
  local id; id="$(pvc_id)"
  [[ "$(cut -d'|' -f3 <<<"$id")" == Bound ]] && ok "El PVC datos sigue Bound" || ko "El PVC datos no está Bound ('$id')"
  if [[ "$en" != "$(n "$H05_LEE")" ]]; then
    info "Esperando a que el volumen se desconecte de $(n "$H05_ESCRIBE") (máx. 5 min; no se fuerza)…"
    local lim=$(( $(date +%s) + 300 )) va
    while :; do
      va="$(kj get volumeattachments | python3 -c 'import json,sys; pv=sys.argv[1]; print(" ".join(v["spec"]["nodeName"] for v in json.load(sys.stdin)["items"] if v["spec"]["source"].get("persistentVolumeName")==pv))' "$PVA" 2>/dev/null || true)"
      [[ -z "$va" ]] && break; (( $(date +%s) >= lim )) && break; sleep 3
    done
    [[ -z "$va" ]] && ok "Volumen desmontado y desconectado del nodo anterior" || { ko "El volumen sigue conectado a: $va" "Esperad y repetid 'leer'; no forzar la desconexión"; parar_si_ko; }
    seccion "3. Recrear el pod en $(n "$H05_LEE") (paso 10)"
    pod_en "$H05_LEE"; parar_si_ko
  fi
  cmd_bloque -n "$NS" get pods -o wide
  seccion "4. Leer SIN reescribir y comparar"
  local cont; cont="$("${K[@]}" -n "$NS" exec prueba-datos -- cat /datos/hito05.txt </dev/null 2>&1 || true)"
  dato "Contenido" "$cont"
  HASH_B="$("${K[@]}" -n "$NS" exec prueba-datos -- sha256sum /datos/hito05.txt </dev/null 2>/dev/null || true)"
  dato "HASH_B" "${HASH_B:-(vacío)}"
  if [[ -n "$HA" && "$HA" == "$HASH_B" ]]; then ok "HASH COINCIDE"; else ko "Los hashes NO coinciden (o alguno está vacío): no es un éxito" "No se reescribe nada: describe pod/pvc y avisa"; fi
  seccion "5. Mismo volumen y Ceph sano (paso 11)"
  cmd_bloque -n "$NS" get pvc datos -o custom-columns=PVC:.metadata.name,UID:.metadata.uid,PV:.spec.volumeName
  id="$(pvc_id)"
  [[ "${id%%|*}" == "$UA" ]] && ok "Mismo UID del PVC ($UA)" || ko "UID del PVC distinto: ${id%%|*} (antes $UA)"
  [[ "$(cut -d'|' -f2 <<<"$id")" == "$PVA" ]] && ok "Mismo PV ($PVA)" || ko "PV distinto: $(cut -d'|' -f2 <<<"$id") (antes $PVA)"
  ceph_salud
  bloque "ceph status" <<<"$(tb status || true)"
  if (( N_KO == 0 )); then
    printf 'FECHA=%s\nNODO=%s\nCONTENIDO=%s\nHASH_B=%s\nPVC_UID=%s\nPV=%s\nRESULTADO=HASH COINCIDE\n' "$(utc)" "$(n "$H05_LEE")" "$cont" "$HASH_B" "${id%%|*}" "$(cut -d'|' -f2 <<<"$id")" > "$EV/hash_b.txt"
    ok "Guardado $EV/hash_b.txt"
    info "El pod cambió de nodo; los datos siguen en Ceph. La ubicación del pod no fija dónde están las réplicas."
  fi
  resumen && info "Siguiente: bash ~/repo/vm/h05.sh $GRUPO evidencias   (NO se limpia: Ceph, pool, SC y PVC se conservan)"
}

f_evidencias() {
  titulo "SmartRiberIA · Hito 05 · evidencias · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  seccion "1. Punto de partida"; base cp1
  seccion "2. Ceph"
  { tb status; echo; tb osd tree; echo; tb df; echo; tb osd pool ls detail; } > "$EV/ceph-final.txt" 2>&1 && ok "ceph-final.txt (status, osd tree, df, pool detail)"
  "${K[@]}" -n "$RNS" get pods -o wide > "$EV/rook-pods.txt" </dev/null 2>&1 && ok "rook-pods.txt"
  "${K[@]}" -n "$RNS" get cephcluster,cephblockpool > "$EV/rook-recursos.txt" </dev/null 2>&1; "${K[@]}" get storageclass "$CEPH_SC" -o yaml >> "$EV/rook-recursos.txt" </dev/null 2>&1 && ok "rook-recursos.txt (CephCluster, pool, StorageClass)"
  cp -f "$KIT/ceph-cluster-g$GRUPO.yaml" "$EV/" 2>/dev/null && ok "ceph-cluster-g$GRUPO.yaml (selección explícita de discos)" || aviso "No se encontró el manifiesto del CephCluster"
  seccion "3. Discos"
  discos_check
  printf '%s' "$TABLA_DISCOS" > "$EV/discos.txt" && ok "discos.txt (nodo, dispositivo, tamaño, qcow2)"
  seccion "4. Persistencia"
  { "${K[@]}" -n "$NS" get pvc datos -o wide; echo; "${K[@]}" get pv -o wide; echo; "${K[@]}" -n "$NS" get pods -o wide; } > "$EV/pvc-pv-final.txt" </dev/null 2>&1 && ok "pvc-pv-final.txt"
  "${K[@]}" -n "$NS" get events --sort-by=.lastTimestamp > "$EV/eventos.txt" </dev/null 2>&1 && ok "eventos.txt"
  local f; for f in hash_a.txt hash_b.txt; do [[ -s "$EV/$f" ]] && ok "$f presente" || ko "Falta $f"; done
  if [[ -s "$EV/hash_a.txt" && -s "$EV/hash_b.txt" ]]; then
    local a b; a="$(sed -n 's/^HASH_A=//p' "$EV/hash_a.txt")"; b="$(sed -n 's/^HASH_B=//p' "$EV/hash_b.txt")"
    [[ -n "$a" && "$a" == "$b" ]] && ok "HASH_A = HASH_B en las evidencias" || ko "Las evidencias no muestran hashes iguales"
  fi
  seccion "5. Sin secretos"
  local s=""; [[ -s "$HOME/.smartriberia/token" ]] && s="$(grep -rlF -f "$HOME/.smartriberia/token" "$EV" 2>/dev/null | xargs || true)"
  s+="$(grep -rlE 'AQ[A-Za-z0-9+/]{38}==' "$EV" 2>/dev/null | xargs || true)"
  [[ -z "$s" ]] && ok "Ninguna evidencia contiene el token del grupo ni claves de Ceph" || ko "Posible secreto en: $s"
  bloque "Ficheros en $EV" <<<"$(ls -la "$EV")"
  info "No se limpia nada: se conservan Ceph, discos, pool, StorageClass, PVC y fichero (enunciado). Borrar $NS eliminaría el PVC."
  resumen && info "HOST de cp1: scp -r iabd@${MGMT_PREFIJO}.11:evidencias/h05 ~/smartriberia/evidencias/"
}

f_estado() {
  titulo "SmartRiberIA · Hito 05 · estado · g$GRUPO" "Desde $H · $(date '+%F %T %Z')"
  cmd_bloque get nodes -o wide
  "${K[@]}" get namespace "$RNS" </dev/null >/dev/null 2>&1 && { cmd_bloque -n "$RNS" get cephcluster; bloque "ceph status" <<<"$(tb status || echo 'sin toolbox')"; } || info "Rook-Ceph no instalado"
  "${K[@]}" get namespace "$NS" </dev/null >/dev/null 2>&1 && cmd_bloque -n "$NS" get pvc,pods -o wide || info "No existe $NS"
}

main() { source "$REPO/lib/ui.sh"; "f_$FASE"; }
set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
