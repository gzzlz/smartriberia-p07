#!/usr/bin/env bash
# Hito 03 (P07): estado del clúster ampliado + carga de prueba en cada nodo + Service/DNS entre PCs.
# Se ejecuta DENTRO de un servidor (normalmente cp1; también vale cp2 o cp3 una vez unidos).
# Uso: bash vm/comprobar-hito03.sh <grupo> <puesto> <paso> [--conservar]
#   <paso>  paso4  = cp1,cp2                       (tras unir cp2)
#           paso5  = cp1,cp2,cp3                   (tras unir cp3: plano de control completo)
#           paso6  = todos los presentes           (tras unir los agentes)
#           final  = como paso6, y deja la carga de prueba desplegada para las evidencias
#           o una lista, p. ej. cp1,cp2,cp3,w1     (tras unir solo w1, para comprobar de uno en uno)
#   Un nodo que aparezca y NO esté en la lista del paso es un KO (se incorporó fuera de orden).
# Evidencia (sin colores): ~/evidencias/hito03_<paso>_<vm>_<fecha>.txt
set -euo pipefail
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin:/usr/local/bin:/var/lib/rancher/rke2/bin"
GRUPO_ARG="${1:-}"; PUESTO="${2:-}"; PASO="${3:-}"; OPC="${4:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$PUESTO" && -n "$PASO" ]] || { echo "Uso: bash vm/comprobar-hito03.sh <1|2|3> <cp1|cp2|cp3> <paso4|paso5|paso6|final|cp1,cp2,...> [--conservar]"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; source "$REPO/lib/puesto.sh"
[[ -n "$X" ]] || { echo "Puesto desconocido: $PUESTO"; exit 1; }
mkdir -p "$HOME/evidencias"
ETQ="${PASO//,/-}"
EVID="$HOME/evidencias/hito03_${ETQ}_${NOMBRE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1
K=(kubectl --kubeconfig "$HOME/.kube/config")
NS="$H03_NS"

# Nodos esperados en este paso (en orden de puestos)
case "$PASO" in
  paso4) PEDIDOS="cp1 cp2" ;;
  paso5) PEDIDOS="cp1 cp2 cp3" ;;
  paso6|final) PEDIDOS="$PRESENTES" ;;
  *) PEDIDOS="${PASO//,/ }" ;;
esac
ESPERADOS=""; for q in $PUESTOS; do n="${q%%:*}"; [[ " $PEDIDOS " == *" $n "* ]] && ESPERADOS+="$n "; done
ESPERADOS="${ESPERADOS% }"
NEXP=0; NSRV=0; for q in $ESPERADOS; do NEXP=$((NEXP+1)); [[ "$(rol_de "$q")" == server* ]] && NSRV=$((NSRV+1)); done
APPNODE_P="${ESPERADOS##* }"; APPNODE="g${GRUPO}-${APPNODE_P}"   # la app va en el último nodo incorporado

main() {
source "$REPO/lib/ui.sh"
source "$REPO/lib/k8s.sh"
titulo "SmartRiberIA · Hito 03 · $PASO · g$GRUPO" "Desde $NOMBRE · $(date '+%F %T %Z') · repo $(cat "$REPO/.version" 2>/dev/null || echo '?')"
dato "Nodos esperados" "$ESPERADOS  ($NEXP nodos, $NSRV servidores)"
[[ -n "${AUSENTES:-}" ]] && dato "Ausentes (no cuentan)" "$AUSENTES"

seccion "0. Comprobaciones previas de esta ejecución"
[[ "$ROL" == server* ]] && ok "Se ejecuta en un servidor ($NOMBRE)" || ko "Este script se ejecuta en un servidor (cp1, cp2 o cp3), no en $NOMBRE"
for q in $PEDIDOS; do presente "$q" || ko "El puesto $q no participa (AUSENTE en g$GRUPO.env) o no existe" "Revisa el paso indicado"; done
[[ " $ESPERADOS " == *" cp1 "* ]] || ko "La lista de nodos debe incluir cp1"
comprobar "API de Kubernetes accesible" "systemctl is-active rke2-server ; ¿existe ~/.kube/config?" "${K[@]}" get --raw=/readyz
parar_si_ko

# --- puerta rápida: ¿están exactamente los nodos de este paso? (falla al instante, sin esperar 5 min) ---
VIST="$("${K[@]}" get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' </dev/null 2>/dev/null || true)"
for v in $VIST; do
  [[ "$v" == "g${GRUPO}-"* && " $ESPERADOS " == *" ${v#"g${GRUPO}-"} "* ]] || ko "Nodo inesperado en el clúster: $v" "Se incorporó fuera de orden o es de otro grupo: NO sigas hasta entender por qué (¿lo esperabas en este paso?)"
done
for q in $ESPERADOS; do
  grep -qx "g${GRUPO}-$q" <<<"$VIST" || ko "g${GRUPO}-$q aún no aparece en el clúster" "En esa VM: sudo journalctl -u rke2-$([[ "$(rol_de "$q")" == agent ]] && echo agent || echo server) -n 50 · y vm/comprobar-red.sh $GRUPO $q --despues"
done
parar_si_ko

# --- esperar a que el sistema esté en su estado final (Ready llega antes que Cilium/CoreDNS) ---
nodos_no_listos() {
  local q n s=""; for q in $ESPERADOS; do n="g${GRUPO}-$q"
    r="$("${K[@]}" get node "$n" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' </dev/null 2>/dev/null || true)"
    [[ "$r" == True ]] || s+="node/$n "; done; printf '%s' "$s"
}
pend_h03() {
  local p r ro ready want
  p="$(nodos_no_listos)$(sistema_pendiente)"
  r="$("${K[@]}" -n kube-system get ds cilium -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}' </dev/null 2>/dev/null || true)"
  [[ "$r" == "$NEXP/$NEXP" ]] || p+="ds/cilium(${r:-?}, esperado $NEXP/$NEXP) "
  if (( NEXP >= 2 )); then
    ro="$("${K[@]}" -n kube-system get deploy cilium-operator -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' </dev/null 2>/dev/null || true)"
    ready="${ro%/*}"; want="${ro#*/}"; [[ -n "$ready" && "$ready" == "$want" ]] || p+="cilium-operator(${ro:-?}) "
  fi
  printf '%s' "$p"
}
PEND="$(pend_h03)"
if [[ -n "$PEND" ]]; then
  info "Esperando hasta 5 min a que el sistema termine de arrancar: $PEND"
  LIM=$(( $(date +%s) + 300 ))
  while [[ -n "$PEND" ]] && (( $(date +%s) < LIM )); do sleep 5; PEND="$(pend_h03)"; done
  if [[ -z "$PEND" ]]; then ok "Sistema listo tras la espera"; else ko "Siguen sin terminar: $PEND" "kubectl -n kube-system get pods -o wide"; fi
fi

# =============================== 1. INVENTARIO ==================================
seccion "1. ENTREGA 1 · Inventario de nodos"
bloque "kubectl get nodes -o wide" <<<"$("${K[@]}" get nodes -o wide </dev/null 2>&1 || true)"
NJ="$("${K[@]}" get nodes -o json </dev/null 2>/dev/null || true)"
declare -A N_READY N_IP N_VER N_CP N_ET N_TAINT N_GRP
VISTOS=""
while IFS='|' read -r nom rd ip ver cp et tt gr; do
  [[ -z "$nom" ]] && continue
  VISTOS+="$nom "; N_READY[$nom]="$rd"; N_IP[$nom]="$ip"; N_VER[$nom]="$ver"; N_CP[$nom]="$cp"; N_ET[$nom]="$et"; N_TAINT[$nom]="$tt"; N_GRP[$nom]="$gr"
done < <(python3 -c '
import json,sys
d=json.load(sys.stdin)
for n in d["items"]:
    m=n["metadata"]; l=m.get("labels",{}); s=n.get("status",{})
    rd=next((c["status"] for c in s.get("conditions",[]) if c["type"]=="Ready"),"?")
    ip=next((a["address"] for a in s.get("addresses",[]) if a["type"]=="InternalIP"),"")
    cp="si" if "node-role.kubernetes.io/control-plane" in l else "no"
    et="si" if "node-role.kubernetes.io/etcd" in l else "no"
    tt=",".join(x["key"]+":"+x.get("effect","") for x in (n.get("spec",{}).get("taints") or [])) or "-"
    print("|".join([m["name"],rd,ip,s.get("nodeInfo",{}).get("kubeletVersion",""),cp,et,tt,l.get("smartriberia/grupo","-")]))
' <<<"$NJ" 2>/dev/null || true)
NVIS=0; for v in $VISTOS; do NVIS=$((NVIS+1)); done
if (( NVIS == NEXP )); then ok "El clúster tiene $NVIS nodos (esperados $NEXP)"; else ko "El clúster tiene $NVIS nodos (esperados $NEXP)" "Esperados: $ESPERADOS · Vistos: $VISTOS"; fi
for q in $ESPERADOS; do
  n="g${GRUPO}-$q"; ipq="$(ip_de "$q")"; r="$(rol_de "$q")"
  if [[ -z "${N_READY[$n]:-}" ]]; then ko "$n no aparece en el clúster" "En $n: sudo journalctl -u rke2-${r/server-init/server} -n 50"; continue; fi
  [[ "${N_READY[$n]}" == True ]] && ok "$n Ready" || ko "$n no está Ready (${N_READY[$n]})" "kubectl describe node $n"
  [[ "${N_IP[$n]}" == "$ipq" ]] && ok "$n InternalIP $ipq (lan0)" || ko "$n InternalIP ${N_IP[$n]} (esperada $ipq)" "node-ip incorrecta en config.yaml de $n"
  [[ "${N_VER[$n]}" == "$RKE2_VERSION" ]] && ok "$n versión ${N_VER[$n]}" || ko "$n versión ${N_VER[$n]} (fijada $RKE2_VERSION)"
  [[ "${N_GRP[$n]}" == "g$GRUPO" ]] && ok "$n etiqueta smartriberia/grupo=g$GRUPO" || ko "$n etiqueta de grupo '${N_GRP[$n]}' (esperada g$GRUPO)" "Nodo de otro grupo"
  if [[ "$r" == server* ]]; then
    [[ "${N_CP[$n]}" == si && "${N_ET[$n]}" == si ]] && ok "$n con funciones control-plane y etcd" || ko "$n sin control-plane/etcd (cp=${N_CP[$n]} etcd=${N_ET[$n]})" "Se unió como agente, no como servidor"
  else
    [[ "${N_CP[$n]}" == no && "${N_ET[$n]}" == no ]] && ok "$n es agente (sin control-plane ni etcd)" || ko "$n tiene funciones de servidor y debía ser agente" "Se instaló rke2-server en vez de rke2-agent"
  fi
  if [[ "${N_TAINT[$n]}" == "-" ]]; then ok "$n sin taints: puede ejecutar aplicaciones"; else ko "$n tiene taints: ${N_TAINT[$n]}" "El diseño no excluye aplicaciones de ningún nodo"; fi
done
info "En los servidores no aparece la etiqueta 'worker', pero SÍ pueden ejecutar aplicaciones (se comprueba en la sección 5)"

# =============================== 2. PLANO DE CONTROL / ETCD =====================
seccion "2. Plano de control y etcd"
PODS="$("${K[@]}" get pods -A -o wide </dev/null 2>/dev/null || true)"
for q in $ESPERADOS; do [[ "$(rol_de "$q")" == server* ]] || continue; n="g${GRUPO}-$q"
  for c in etcd kube-apiserver kube-controller-manager kube-scheduler; do
    comprobar "$c-$n Running" "kubectl -n kube-system describe pod $c-$n" bash -c "awk '\$2==\"$c-$n\" && \$3==\"1/1\" && \$4==\"Running\"' <<<\"\$0\" | grep -q ." "$PODS"
  done
done
case "$NSRV" in
  1) info "1 miembro de etcd: sin tolerancia a fallos" ;;
  2) info "2 miembros de etcd: ambos son necesarios (quórum = 2). No apagues ningún servidor" ;;
  *) info "$NSRV miembros de etcd: el quórum son 2; tolera la caída de 1 (esta prueba NO se hace en este hito)" ;;
esac
# La imagen de etcd de RKE2 no trae shell: etcdctl se invoca directamente (comprobado en g1-cp1 el 2026-12-15)
etcdctl() { local C=/var/lib/rancher/rke2/server/tls/etcd; "${K[@]}" -n kube-system exec "etcd-$NOMBRE" -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$C/server-ca.crt --cert=$C/server-client.crt --key=$C/server-client.key "$@" </dev/null 2>&1; }
ML="$(etcdctl member list -w table || true)"
if grep -q 'started' <<<"$ML"; then
  bloque "etcd: member list" <<<"$ML"
  NM="$(grep -c ' started ' <<<"$ML" || true)"
  [[ "$NM" == "$NSRV" ]] && ok "etcd tiene $NM miembros started (esperados $NSRV)" || ko "etcd tiene $NM miembros started (esperados $NSRV)" "Un servidor no terminó de unirse o sobra uno"
  grep -qE '\| true +\|$' <<<"$ML" && aviso "Algún miembro aparece como learner" "Está sincronizando: repite en 1 minuto"
  EH="$(etcdctl endpoint health --cluster || true)"
  bloque "etcd: endpoint health --cluster" <<<"$EH"
  NH="$(grep -c 'is healthy' <<<"$EH" || true)"
  if grep -q 'unhealthy' <<<"$EH"; then ko "Hay miembros de etcd NO sanos" "Mira el bloque anterior"
  elif [[ "$NH" == "$NSRV" ]]; then ok "etcd sano en $NH de $NSRV miembros"; else ko "etcd sano en $NH de $NSRV miembros"; fi
else
  aviso "No se pudo consultar etcd con etcdctl (salida: $(head -c 120 <<<"$ML" | tr '\n' ' '))" "No bloquea: los pods etcd-* Running ya se han comprobado arriba"
fi

# =============================== 3. CILIUM ======================================
seccion "3. Red Cilium"
R="$("${K[@]}" -n kube-system get ds cilium -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}' </dev/null 2>/dev/null || true)"
[[ "$R" == "$NEXP/$NEXP" ]] && ok "DaemonSet cilium: $R (un agente por nodo)" || ko "DaemonSet cilium: ${R:-?} (esperado $NEXP/$NEXP)" "kubectl -n kube-system get pods -o wide | grep cilium"
RO="$("${K[@]}" -n kube-system get deploy cilium-operator -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' </dev/null 2>/dev/null || true)"
if (( NEXP >= 2 )); then
  [[ "${RO%/*}" == "${RO#*/}" && -n "${RO%/*}" ]] && ok "cilium-operator: $RO réplicas listas (la 2.ª ya tiene dónde ir)" || ko "cilium-operator: ${RO:-?}" "Debería estar completo con 2 o más nodos"
else info "cilium-operator: ${RO:-?} (con 1 nodo la 2.ª réplica queda Pending: es lo esperado)"; fi
CP_ESTADO=""
while read -r cpod cnode; do
  [[ -z "$cpod" ]] && continue
  ST="$("${K[@]}" -n kube-system exec "$cpod" -c cilium-agent -- cilium-dbg status --brief </dev/null 2>&1 | head -1 || true)"
  [[ "$ST" == OK* ]] && ok "cilium-dbg status OK en $cnode" || ko "cilium-dbg status en $cnode: ${ST:-sin respuesta}" "kubectl -n kube-system exec $cpod -c cilium-agent -- cilium-dbg status"
  CP_ESTADO+="$cpod $cnode"$'\n'
done < <("${K[@]}" -n kube-system get pods -l k8s-app=cilium -o jsonpath='{range .items[*]}{.metadata.name} {.spec.nodeName}{"\n"}{end}' </dev/null 2>/dev/null || true)
CPOD="$(awk -v n="$NOMBRE" '$2==n {print $1}' <<<"$CP_ESTADO" | head -1 || true)"
if [[ -n "$CPOD" ]]; then
  CH="$("${K[@]}" -n kube-system exec "$CPOD" -c cilium-agent -- cilium-dbg status --verbose </dev/null 2>&1 | grep -E 'Cluster health' | head -1 || true)"
  if [[ "$CH" =~ ([0-9]+)/([0-9]+)\ reachable ]]; then
    [[ "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "${BASH_REMATCH[1]}" == "$NEXP" ]] && ok "Cilium ve a los $NEXP nodos alcanzables entre sí (Cluster health ${BASH_REMATCH[1]}/${BASH_REMATCH[2]})" || ko "Cilium: Cluster health ${BASH_REMATCH[1]}/${BASH_REMATCH[2]} (esperado $NEXP/$NEXP)" "Fallo de red entre PCs: puerto UDP 8472 (VXLAN) o 4240 bloqueado"
  else aviso "No se pudo leer 'Cluster health' de cilium-dbg" "No bloquea: la conectividad se prueba con pods en la sección 6"; fi
fi
comprobar "CoreDNS disponible" "kubectl -n kube-system get deploy rke2-coredns-rke2-coredns" bash -c "[[ \$(${K[*]} -n kube-system get deploy rke2-coredns-rke2-coredns -o jsonpath='{.status.availableReplicas}') -ge 1 ]]"
for d in hubble-relay hubble-ui; do
  comprobar "Deployment $d disponible" "kubectl -n kube-system get deploy $d" bash -c "[[ \$(${K[*]} -n kube-system get deploy $d -o jsonpath='{.status.availableReplicas}') -ge 1 ]]"
done
MALOS="$(awk 'NR>1 && $4 ~ /CrashLoopBackOff|Error|ImagePull|ErrImage|CreateContainer/' <<<"$PODS")"
[[ -z "$MALOS" ]] && ok "Ningún pod del sistema en error" || ko "Pods en error: $(awk '{print $2}' <<<"$MALOS" | tr '\n' ' ')" "kubectl -n kube-system describe pod <nombre>"

# =============================== 4. CARGA DE PRUEBA =============================
seccion "4. Despliegue de la carga de prueba (un pod por nodo + app + clientes)"
info "Carga propia de este repositorio. Si el profesor facilita la suya, se aplica además de esta."
"${K[@]}" delete ns "$NS" --ignore-not-found --wait=true --timeout=120s </dev/null >/dev/null 2>&1 || true
MAN="$(mktemp)"
cat > "$MAN" <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: __NS__
---
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: sr-nodo
  namespace: __NS__
spec:
  selector:
    matchLabels: {app: sr-nodo}
  template:
    metadata:
      labels: {app: sr-nodo}
    spec:
      containers:
        - name: web
          image: __IMG__
          command: ["sh", "-c"]
          args:
            - |
              mkdir -p /www
              echo "app=sr-nodo pod=$HOSTNAME node=$NODE_NAME" > /www/index.html
              exec httpd -f -p 8080 -h /www
          env:
            - name: NODE_NAME
              valueFrom: {fieldRef: {fieldPath: spec.nodeName}}
          ports: [{containerPort: 8080}]
          readinessProbe: {tcpSocket: {port: 8080}, periodSeconds: 3}
          resources: {requests: {cpu: 10m, memory: 16Mi}}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: sr-app
  namespace: __NS__
spec:
  replicas: 1
  selector:
    matchLabels: {app: sr-app}
  template:
    metadata:
      labels: {app: sr-app}
    spec:
      nodeSelector: {kubernetes.io/hostname: __APPNODE__}
      containers:
        - name: web
          image: __IMG__
          command: ["sh", "-c"]
          args:
            - |
              mkdir -p /www
              echo "app=sr-app pod=$HOSTNAME node=$NODE_NAME" > /www/index.html
              exec httpd -f -p 8080 -h /www
          env:
            - name: NODE_NAME
              valueFrom: {fieldRef: {fieldPath: spec.nodeName}}
          ports: [{containerPort: 8080}]
          readinessProbe: {tcpSocket: {port: 8080}, periodSeconds: 3}
          resources: {requests: {cpu: 10m, memory: 16Mi}}
---
apiVersion: v1
kind: Service
metadata:
  name: sr-app
  namespace: __NS__
spec:
  selector: {app: sr-app}
  ports: [{port: 80, targetPort: 8080}]
YAML
CLIENTES=""
for q in $ESPERADOS; do
  [[ "$q" == "$APPNODE_P" ]] && continue
  CLIENTES+="$q "
  cat >> "$MAN" <<'YAML'
---
apiVersion: v1
kind: Pod
metadata:
  name: sr-cliente-__Q__
  namespace: __NS__
  labels: {app: sr-cliente}
spec:
  restartPolicy: Never
  nodeSelector: {kubernetes.io/hostname: g__G__-__Q__}
  containers:
    - name: c
      image: __IMG__
      command: ["sh", "-c"]
      args:
        - |
          nslookup sr-app.__NS__.svc.cluster.local >/dev/null 2>&1 && echo DNS_OK
          echo "RESPUESTA: $(wget -q -T 10 -O - http://sr-app.__NS__.svc.cluster.local/)"
      resources: {requests: {cpu: 10m, memory: 16Mi}}
YAML
  sed -i "s/__Q__/$q/g" "$MAN"
done
sed -i -e "s/__NS__/$NS/g" -e "s#__IMG__#$H03_IMAGEN#g" -e "s/__APPNODE__/$APPNODE/g" -e "s/__G__/$GRUPO/g" "$MAN"
if python3 -c "import yaml,sys; list(yaml.safe_load_all(open(sys.argv[1])))" "$MAN" 2>/dev/null; then ok "Manifiesto de prueba generado (YAML válido)"; else aviso "No se validó el YAML del manifiesto (python3-yaml)"; fi
if "${K[@]}" apply -f "$MAN" </dev/null >/dev/null 2>&1; then ok "Carga aplicada en el espacio de nombres $NS"; else ko "No se pudo aplicar la carga" "kubectl apply -f $MAN"; fi
cp "$MAN" "$HOME/evidencias/hito03_carga_${NOMBRE}.yaml" 2>/dev/null || true; rm -f "$MAN"
info "App en $APPNODE · clientes en: $CLIENTES· un pod 'sr-nodo' en cada nodo"
info "Esperando a que arranquen los pods (máx. 4 min; descargan busybox de Docker Hub)…"
"${K[@]}" -n "$NS" rollout status ds/sr-nodo --timeout=240s </dev/null >/dev/null 2>&1 && ok "DaemonSet sr-nodo desplegado" || ko "DaemonSet sr-nodo sin completar" "kubectl -n $NS get pods -o wide ; kubectl -n $NS describe pod <pod>"
"${K[@]}" -n "$NS" rollout status deploy/sr-app --timeout=240s </dev/null >/dev/null 2>&1 && ok "Deployment sr-app desplegado en $APPNODE" || ko "Deployment sr-app sin completar" "kubectl -n $NS describe pod -l app=sr-app"

# =============================== 5. UN POD POR NODO =============================
seccion "5. ENTREGA 2 · Relación pod ↔ nodo (¿se ejecutan aplicaciones en cada nodo?)"
bloque "kubectl -n $NS get pods -o wide" <<<"$("${K[@]}" -n "$NS" get pods -o wide </dev/null 2>&1 || true)"
PJ="$("${K[@]}" -n "$NS" get pods -l app=sr-nodo -o json </dev/null 2>/dev/null || true)"
declare -A P_POD P_IP
while IFS='|' read -r pn nd pip ph; do
  [[ -z "$pn" ]] && continue; P_POD[$nd]="$pn"; P_IP[$nd]="$pip"; [[ "$ph" == Running ]] || ko "Pod $pn en fase $ph"
done < <(python3 -c '
import json,sys
for p in json.load(sys.stdin)["items"]:
    print("|".join([p["metadata"]["name"],p["spec"].get("nodeName",""),p["status"].get("podIP",""),p["status"].get("phase","")]))
' <<<"$PJ" 2>/dev/null || true)
TAB="$(printf '%-8s %-10s %-24s %-15s %s\n' PUESTO NODO POD IP-POD IP-NODO)"$'\n'
for q in $ESPERADOS; do
  n="g${GRUPO}-$q"
  if [[ -n "${P_POD[$n]:-}" ]]; then
    ok "Pod de aplicación en $n: ${P_POD[$n]} (${P_IP[$n]})"
    [[ "${P_IP[$n]%.*.*}" == "${POD_CIDR%.*.*}" ]] || ko "IP del pod ${P_IP[$n]} fuera de $POD_CIDR" "IPAM no usa el cluster-cidr del grupo"
  else ko "No hay pod de aplicación en $n" "¿Cilium/kubelet de $n? kubectl -n $NS describe ds sr-nodo"; fi
  TAB+="$(printf '%-8s %-10s %-24s %-15s %s\n' "$q" "$n" "${P_POD[$n]:--}" "${P_IP[$n]:--}" "$(ip_de "$q")")"$'\n'
done
bloque "Relación puesto → pod (cada nodo es el PC de un alumno)" <<<"${TAB%$'\n'}"

# =============================== 6. SERVICE + DNS ENTRE PCs =====================
seccion "6. ENTREGA 3 · Petición por nombre de Service entre pods de PCs distintos"
APPPOD="$("${K[@]}" -n "$NS" get pod -l app=sr-app -o jsonpath='{.items[0].metadata.name}' </dev/null 2>/dev/null || true)"
APPNODO_REAL="$("${K[@]}" -n "$NS" get pod "$APPPOD" -o jsonpath='{.spec.nodeName}' </dev/null 2>/dev/null || true)"
[[ "$APPNODO_REAL" == "$APPNODE" ]] && ok "Pod de la aplicación $APPPOD ubicado de verdad en $APPNODO_REAL" || ko "El pod de la app está en '${APPNODO_REAL:-?}' (esperado $APPNODE)"
SVC_IP="$("${K[@]}" -n "$NS" get svc sr-app -o jsonpath='{.spec.clusterIP}' </dev/null 2>/dev/null || true)"
[[ "${SVC_IP%.*.*}" == "${SVC_CIDR%.*.*}" ]] && ok "Service sr-app.$NS = $SVC_IP (dentro de $SVC_CIDR)" || ko "ClusterIP del Service '${SVC_IP:-?}' fuera de $SVC_CIDR"
TAB="$(printf '%-24s %-10s %-4s %-44s %s\n' CLIENTE NODO-CLI DNS RESPUESTA-DEL-SERVICE ¿OTRO-PC)"$'\n'
for q in $CLIENTES; do
  c="sr-cliente-$q"
  "${K[@]}" -n "$NS" wait pod/"$c" --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s </dev/null >/dev/null 2>&1 || true
  FASE="$("${K[@]}" -n "$NS" get pod "$c" -o jsonpath='{.status.phase}' </dev/null 2>/dev/null || true)"
  CNODO="$("${K[@]}" -n "$NS" get pod "$c" -o jsonpath='{.spec.nodeName}' </dev/null 2>/dev/null || true)"
  LOG="$("${K[@]}" -n "$NS" logs "$c" </dev/null 2>&1 || true)"
  RESP="$(grep -E '^RESPUESTA:' <<<"$LOG" | head -1 | sed 's/^RESPUESTA: //' || true)"
  DNSOK="no"; grep -q '^DNS_OK' <<<"$LOG" && DNSOK="si"
  OTRO="no"; [[ -n "$CNODO" && "$CNODO" != "$APPNODO_REAL" ]] && OTRO="si"
  if [[ "$FASE" != Succeeded ]]; then ko "Cliente $c en fase '${FASE:-?}' (nodo ${CNODO:-?})" "kubectl -n $NS describe pod $c"
  else
    [[ "$DNSOK" == si ]] && ok "$c ($CNODO) resuelve sr-app.$NS.svc.cluster.local con CoreDNS" || ko "$c no resuelve el nombre del Service" "kubectl -n kube-system logs -l k8s-app=kube-dns"
    if [[ "$RESP" == *"node=$APPNODO_REAL"* ]]; then ok "$c ($CNODO) → sr-app ($APPNODO_REAL): $RESP"; else ko "$c: respuesta inesperada '${RESP:-vacía}'" "Falla el Service o el túnel entre $CNODO y $APPNODO_REAL (puerto UDP 8472)"; fi
    [[ "$OTRO" == si ]] && ok "$c y la app están en PCs distintos ($CNODO ≠ $APPNODO_REAL)" || ko "$c y la app están en el MISMO nodo: la prueba no vale"
  fi
  TAB+="$(printf '%-24s %-10s %-4s %-44s %s\n' "$c" "${CNODO:--}" "$DNSOK" "${RESP:--}" "$OTRO")"$'\n'
done
if [[ -z "$CLIENTES" ]]; then info "Solo hay un nodo en este paso: no hay prueba entre PCs"; fi
bloque "Cliente → Service sr-app.$NS.svc.cluster.local (ClusterIP $SVC_IP)" <<<"${TAB%$'\n'}"

seccion "7. Malla pod → pod entre todos los nodos (túnel de Cilium)"
FALLOS=0; TAB=""
for src in $ESPERADOS; do
  ns="g${GRUPO}-$src"; sp="${P_POD[$ns]:-}"; [[ -z "$sp" ]] && continue
  FILA="$(printf '%-8s' "$src")"
  for dst in $ESPERADOS; do
    nd="g${GRUPO}-$dst"
    if [[ "$src" == "$dst" ]]; then FILA+="$(printf '%-6s' '-')"; continue; fi
    dip="${P_IP[$nd]:-}"
    OUT="$("${K[@]}" -n "$NS" exec "$sp" -- wget -q -T 5 -O - "http://$dip:8080/" </dev/null 2>&1 || true)"
    if [[ "$OUT" == *"node=$nd"* ]]; then FILA+="$(printf '%-6s' OK)"; else FILA+="$(printf '%-6s' KO)"; FALLOS=$((FALLOS+1)); ko "$ns → $nd ($dip): sin respuesta" "Túnel/puertos entre esos dos PCs: vm/comprobar-red.sh --despues en ambos"; fi
  done
  TAB+="$FILA"$'\n'
done
CAB="$(printf '%-8s' 'desde\a')"; for dst in $ESPERADOS; do CAB+="$(printf '%-6s' "$dst")"; done
bloque "HTTP de cada pod a la IP del pod de cada otro nodo" <<<"$CAB"$'\n'"${TAB%$'\n'}"
(( FALLOS == 0 )) && ok "Todos los pares de nodos se comunican pod a pod"

seccion "8. Flujo observado con Hubble (informativo)"
HPOD="$("${K[@]}" -n kube-system get pods -l k8s-app=cilium --field-selector "spec.nodeName=$APPNODE" -o name </dev/null 2>/dev/null | head -1 || true)"
if [[ -n "$HPOD" && -n "$APPPOD" ]]; then
  HO="$("${K[@]}" -n kube-system exec "$HPOD" -c cilium-agent -- hubble observe --pod "$NS/$APPPOD" --last 12 </dev/null 2>&1 || true)"
  bloque "hubble observe --pod $NS/$APPPOD (agente de Cilium en $APPNODE)" <<<"$HO"
else info "Sin agente de Cilium localizable en $APPNODE"; fi

if [[ "$PASO" == final || "$OPC" == "--conservar" ]]; then
  info "La carga de prueba SE CONSERVA en el espacio de nombres $NS (para mostrar Hubble). Para borrarla: kubectl delete ns $NS"
else
  "${K[@]}" delete ns "$NS" --wait=false </dev/null >/dev/null 2>&1 || true
  info "Carga de prueba eliminada ($NS)"
fi

resumen || true
if (( N_KO == 0 )); then
  case "$PASO" in
    paso4) info "Siguiente: luz verde a ${C_N}cp3${C_0} (comprobar antes: vm/comprobar-red.sh $GRUPO cp3 --antes)" ;;
    paso5) info "Siguiente: luz verde al primer agente (w1)" ;;
    final) info "Hito completo para los nodos presentes: ${C_N}${ESPERADOS}${C_0}" ;;
    *)     info "Siguiente: el siguiente puesto del orden acordado" ;;
  esac
else info "NO des luz verde al siguiente nodo hasta resolver los KO"; fi
(( N_KO == 0 ))
}

set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
