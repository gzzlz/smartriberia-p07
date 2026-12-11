#!/usr/bin/env bash
# Hito 03 (P07): conectividad de TU VM con el resto del grupo. Se ejecuta DENTRO de tu VM.
# Uso: bash vm/comprobar-red.sh <grupo> <puesto> [--antes|--despues]
#   --antes    (por defecto) antes de unirte: ping a los demás y puertos de cp1 (9345 y 6443).
#   --despues  después de unirte: además comprueba el servicio RKE2 local, sus puertos y la red de Cilium.
# Evidencia (sin colores): ~/evidencias/hito03_red_<fase>_<vm>_<fecha>.txt
set -euo pipefail
export LC_ALL=C PATH="$PATH:/usr/sbin:/sbin:/usr/local/bin:/var/lib/rancher/rke2/bin"
GRUPO_ARG="${1:-}"; PUESTO="${2:-}"; FASE="${3:---antes}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$PUESTO" && "$FASE" =~ ^--(antes|despues)$ ]] || { echo "Uso: bash vm/comprobar-red.sh <1|2|3> <cp1|…|w3> [--antes|--despues]"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; source "$REPO/lib/puesto.sh"
[[ -n "$X" ]] || { echo "Puesto desconocido: $PUESTO"; exit 1; }
FASE="${FASE#--}"
mkdir -p "$HOME/evidencias"
EVID="$HOME/evidencias/hito03_red_${FASE}_${NOMBRE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1

main() {
source "$REPO/lib/ui.sh"
titulo "SmartRiberIA · Hito 03 · Red de $NOMBRE ($FASE de unirse)" "VM: $(hostname) · $(date '+%F %T %Z') · repo $(cat "$REPO/.version" 2>/dev/null || echo '?')"

seccion "1. Identidad"
if [[ "$(hostname)" == "$NOMBRE" ]]; then ok "Hostname $NOMBRE"; else ko "Hostname $(hostname) (esperado $NOMBRE)" "¿Grupo o puesto equivocados?"; fi
comprobar "lan0 con IP $IP" "La IP de aula no es la de tu puesto" bash -c "ip -br addr show lan0 | grep -q ' ${IP}/'"
SYNC="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
if [[ "$SYNC" == yes ]]; then ok "Reloj sincronizado ($(date '+%H:%M:%S'))"; else ko "Reloj NO sincronizado" "Los certificados de RKE2 fallan con la hora mal: espera 1 min y repite"; fi
if [[ -n "${AUSENTES:-}" ]]; then info "Puestos ausentes en este hito (se omiten): $AUSENTES"; fi

seccion "2. Alcance del resto del grupo por la red del aula (ping y nombre)"
TAB="$(printf '%-9s %-16s %-8s %s\n' PUESTO IP PING RTT-MEDIO)"$'\n'
for q in $PRESENTES; do
  [[ "$q" == "$PUESTO" ]] && continue
  ipq="$(ip_de "$q")"; nom="g${GRUPO}-${q}"
  SAL="$(ping -c3 -W1 -q "$ipq" 2>&1 || true)"
  PER="$(grep -oE '[0-9]+% packet loss' <<<"$SAL" | head -1 || true)"
  RTT="$(awk -F'/' '/^rtt/ {print $5" ms"}' <<<"$SAL")"
  if [[ "$PER" == "0% packet loss" ]]; then ok "Ping a $nom ($ipq)"; est="OK"; else ko "Ping a $nom ($ipq): ${PER:-sin respuesta}" "¿VM de $q encendida y con su IP? Pídele que ejecute vm/comprobar-red.sh"; est="KO"; fi
  TAB+="$(printf '%-9s %-16s %-8s %s\n' "$q" "$ipq" "$est" "${RTT:--}")"$'\n'
  R="$(getent hosts "$nom" | awk '{print $1}' | head -1 || true)"
  if [[ "$R" == "$ipq" ]]; then ok "El nombre $nom resuelve a $R"; else ko "El nombre $nom resuelve a '${R:-nada}' (esperado $ipq)" "Revisa /etc/hosts (cloud-init del hito 01)"; fi
done
bloque "Matriz de ping desde $NOMBRE" <<<"${TAB%$'\n'}"

seccion "3. Puertos de cp1 (necesarios para unirse y para operar)"
if [[ "$PUESTO" == cp1 ]]; then
  info "Eres cp1: estos puertos los comprueban los demás desde sus VM"
else
  for pt in 9345 6443; do
    comprobar "g${GRUPO}-cp1:$pt abierto" "cp1: sudo ss -tlnp | grep $pt ; systemctl is-active rke2-server" timeout 3 bash -c "</dev/tcp/$(ip_de cp1)/$pt"
  done
fi

if [[ "$FASE" == despues ]]; then
  seccion "4. Servicio RKE2 local y puertos del nodo"
  if [[ "$ROL" == agent ]]; then SVC=rke2-agent; PUERTOS="10250"; else SVC=rke2-server; PUERTOS="6443 9345 2379 2380 10250"; fi
  comprobar "$SVC activo" "sudo journalctl -u $SVC --no-pager | tail -50" systemctl is-active --quiet "$SVC"
  ESC="$(sudo ss -Htln 2>/dev/null | awk '{print $4}')"
  for pt in $PUERTOS; do
    if grep -qE "[:.]${pt}\$" <<<"$ESC"; then ok "Puerto $pt a la escucha en este nodo"; else ko "Puerto $pt NO escucha" "El servicio no terminó de arrancar: sudo journalctl -u $SVC -n 50"; fi
  done
  VX="$(ip -br link show cilium_vxlan 2>/dev/null || true)"
  if [[ -n "$VX" ]]; then ok "Interfaz cilium_vxlan creada (túnel entre nodos, UDP 8472)"; else aviso "Sin interfaz cilium_vxlan todavía" "Cilium aún no está desplegado en este nodo; espera 1-2 min y repite"; fi
  if ip -br link show cilium_host >/dev/null 2>&1; then ok "Interfaz cilium_host creada"; else aviso "Sin interfaz cilium_host todavía" "Espera 1-2 min y repite"; fi
  CRI=(sudo env CONTAINER_RUNTIME_ENDPOINT=unix:///run/k3s/containerd/containerd.sock /var/lib/rancher/rke2/bin/crictl)
  if "${CRI[@]}" ps 2>/dev/null | grep -q 'cilium-agent.*Running'; then ok "cilium-agent en marcha en este nodo"; else aviso "No se ve cilium-agent con crictl" "Compruébalo desde cp1: kubectl -n kube-system get pods -o wide"; fi
  # Información (no bloqueante): qué compañeros ya tienen kubelet en marcha
  EST=""
  for q in $PRESENTES; do
    [[ "$q" == "$PUESTO" ]] && continue
    if timeout 2 bash -c "</dev/tcp/$(ip_de "$q")/10250" 2>/dev/null; then EST+="$q:kubelet-OK "; else EST+="$q:aún-no-unido "; fi
  done
  info "Kubelet (10250) de los demás: $EST"
fi

resumen || true
(( N_KO == 0 ))
}

set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
