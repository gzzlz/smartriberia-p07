#!/usr/bin/env bash
# VM · pasos 10, 12 y 15 · VM personal, iabd. No genera ni muestra secretos. Requiere ui.sh en ~/lab-kit.
#   - Si quedó el namespace de una prueba anterior interrumpida, lo borra solo si contiene
#     únicamente su pod de prueba (nunca borra nada tuyo).
# Cambios respecto al kit original (ver LEEME.txt):
#   - Comprueba que lan0 (red aislada) tiene la IP fija de la mesa y que coincide con
#     la InternalIP del nodo, y que nat0 tiene IP para salir a Internet.
#   - Traefik como DaemonSet (v1.36) o Deployment, según exista.
#   - Prueba DNS con busybox:1.36 y bucle de fase (no espera 5 min si el pod falla).
#   - Muestra la StorageClass por defecto si ya está instalada.
#   - Tras un arranque espera a la API y a que TODOS los pods estén Ready (no basta
#     con Running), y a que exista la ServiceAccount default del namespace de prueba
#     antes de lanzar el pod (incidencia 15: KO "Pod dns lanzado" a los 27 s de arrancar).
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT=$(cd "$(dirname "$0")" && pwd)
# En la VM ui.sh está junto a los scripts (~/lab-kit); en el repositorio, en ../lib.
if [[ -f $KIT/ui.sh ]]; then source "$KIT/ui.sh"; else source "$KIT/../lib/ui.sh"; fi
ui_trampa
# Guarda: los scripts v* solo se ejecutan DENTRO de la VM personal.
[[ -f /etc/smartriberia-lab.env && $(hostname -s) =~ ^lab-a(0[1-9]|1[0-8])$ ]] || fallo "Este script es de la VM personal lab-aNN y estás en $(hostname -s)" 'Entra antes en la VM: ssh iabd@192.168.210.(100+mesa)'
NAME=$(hostname -s)
export KUBECONFIG=$HOME/.kube/lab-personal.yaml
K=(/usr/local/bin/kubectl --context lab-personal)

ui_titulo "SmartRiberIA · comprobación de $NAME" "Laboratorio personal · $(date '+%F %T')"

esperar() {  # esperar <descripción> <segundos> <comando...>
  local d=$1 t=$2; shift 2
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "Esperando: $d"
  for ((i = 0; i < t; i += 5)); do "$@" >/dev/null 2>&1 && { ok "$d"; return 0; }; sleep 5; done
  fallo "Agotado el plazo: $d" 'Si la VM acaba de arrancar, espera un par de minutos y repite.'
}
no_ready() {  # pods que no han terminado y no están Ready
  "${K[@]}" get pods -A --field-selector=status.phase!=Succeeded \
    -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' |
    awk 'NF && $2!="True"{print $1}'
}
todos_ready() { [[ -z $(no_ready) ]]; }

ui_seccion '1. Identidad y API'
[[ $NAME =~ ^lab-a(0[1-9]|1[0-8])$ ]] && ok "Hostname $NAME" || fallo 'No es una VM personal'
esperar 'API de Kubernetes responde' 180 "${K[@]}" get --raw=/readyz
CTX=$("${K[@]}" config current-context)
[[ $CTX == lab-personal ]] && ok "Contexto $CTX" || fallo "Contexto inesperado: $CTX"
info 'Nodos:'
"${K[@]}" get nodes -o wide | atenuar
[[ $("${K[@]}" get nodes -o name | wc -l) -eq 1 ]] && ok 'Un único nodo en el clúster' || fallo 'Debe haber un único nodo'
exigir "node/$NAME Ready" "${K[@]}" wait --for=condition=Ready "node/$NAME" --timeout=5m
IP_LAN=$(ip -4 -o addr show dev lan0 | awk '{split($4,a,"/"); print a[1]; exit}')
# shellcheck source=/dev/null
[[ -r /etc/smartriberia-lab.env ]] && source /etc/smartriberia-lab.env
if [[ -n ${LAB_IP:-} ]]; then
  [[ $IP_LAN == "$LAB_IP" ]] && ok "lan0 tiene la IP fija de la mesa ${LAB_MESA:-?}: $LAB_IP" || fallo "lan0 tiene $IP_LAN y la IP fija es $LAB_IP"
fi
IP_K8S=$("${K[@]}" get "node/$NAME" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
[[ $IP_LAN == "$IP_K8S" ]] && ok "IP de lan0 ($IP_LAN) = InternalIP del nodo" || fallo "IP actual $IP_LAN distinta de la registrada en RKE2 ($IP_K8S)"
IP_NAT=$(ip -4 -o addr show dev nat0 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}')
[[ -n $IP_NAT ]] && ok "nat0 con salida NAT: $IP_NAT" || fallo 'nat0 sin IP: no hay salida a Internet'

ui_seccion '2. Componentes del sistema'
if ! todos_ready; then
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" 'Esperando a que todos los pods estén Ready (máx. 5 min; tras arrancar es normal)'
  for _ in $(seq 1 60); do todos_ready && break; sleep 5; done
fi
PEND_READY=$(no_ready)
[[ -z $PEND_READY ]] && ok 'Todos los pods en curso están Ready' || fallo 'Hay pods que no llegan a Ready en 5 min' "kubectl get pods -A" "$PEND_READY"
exigir 'Cilium (ds/cilium)' "${K[@]}" -n kube-system rollout status ds/cilium --timeout=5m
exigir 'Cilium operator (deploy/cilium-operator)' "${K[@]}" -n kube-system rollout status deploy/cilium-operator --timeout=5m
exigir 'CoreDNS (deploy/rke2-coredns-rke2-coredns)' "${K[@]}" -n kube-system rollout status deploy/rke2-coredns-rke2-coredns --timeout=5m
if "${K[@]}" -n kube-system get ds/rke2-traefik >/dev/null 2>&1; then
  exigir 'Traefik (ds/rke2-traefik)' "${K[@]}" -n kube-system rollout status ds/rke2-traefik --timeout=5m
else
  exigir 'Traefik (deploy/rke2-traefik)' "${K[@]}" -n kube-system rollout status deploy/rke2-traefik --timeout=5m
fi
info 'Pods:'
"${K[@]}" get pods -A | atenuar
info 'Estado de Cilium:'
"${K[@]}" -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg status --brief 2>&1 | atenuar
SC=$("${K[@]}" get storageclass --no-headers 2>/dev/null || true)
if [[ -n $SC ]]; then info 'StorageClass:'; atenuar <<<"$SC"; else pend 'Sin StorageClass (local-path se instala en el paso siguiente)'; fi

ui_seccion '3. Pod de prueba y DNS (busybox:1.36)'
NS=lab-comprobacion
if "${K[@]}" get ns "$NS" >/dev/null 2>&1; then
  RESTO=$("${K[@]}" -n "$NS" get all,cm,secret,pvc --no-headers -o name 2>/dev/null | grep -vE '^(pod/dns|configmap/kube-root-ca.crt)$' || true)
  if [[ -z $RESTO ]]; then
    exigir "Namespace $NS de una prueba anterior eliminado (solo tenía su pod)" "${K[@]}" delete ns "$NS" --wait=true --timeout=2m
  else
    fallo "El namespace $NS contiene recursos que no son de la prueba" 'Revísalos: kubectl -n lab-comprobacion get all' "$RESTO"
  fi
fi
exigir "Namespace $NS creado" "${K[@]}" create ns "$NS"
esperar "ServiceAccount default en $NS" 60 "${K[@]}" -n "$NS" get serviceaccount default
exigir 'Pod dns lanzado' "${K[@]}" -n "$NS" run dns --image=busybox:1.36 --restart=Never --command -- sh -c \
  'nslookup kubernetes.default.svc.cluster.local && nslookup deb.debian.org'
printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" 'Esperando a que termine el pod (máx. 5 min, incluye descarga de la imagen)'
FASE=Pending
for _ in $(seq 1 60); do
  FASE=$("${K[@]}" -n "$NS" get pod/dns -o jsonpath='{.status.phase}' 2>/dev/null || echo Pending)
  [[ $FASE == Succeeded || $FASE == Failed ]] && break
  sleep 5
done
info 'Salida del pod:'
"${K[@]}" -n "$NS" logs dns 2>&1 | atenuar || true
if [[ $FASE != Succeeded ]]; then
  fallo "El pod DNS terminó en fase '$FASE'" "Se conserva $NS para diagnosticar: kubectl -n $NS describe pod dns"
fi
ok 'DNS interno (kubernetes.default.svc.cluster.local) y externo (deb.debian.org) resueltos'
exigir "Namespace $NS eliminado" "${K[@]}" delete ns "$NS" --wait=true

ui_fin 'LABORATORIO CORRECTO: nodo Ready, Cilium, CoreDNS, Traefik y DNS desde un pod.' 'Revisa los KO.'
