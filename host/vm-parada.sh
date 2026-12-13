#!/usr/bin/env bash
# Hito 04, pasos 8 y 10 (solo el HOST que aloja la VM de la parada, w1): apagado ORDENADO y arranque de esa VM.
# Uso: bash host/vm-parada.sh <grupo> <puesto> parar|arrancar
# Se niega con cualquier puesto distinto de H04_PARADA (w1). Nunca usa 'destroy' ni 'drain'.
# Evidencia (sin colores): ~/smartriberia/evidencias/h04_<accion>_<vm>_<fecha>.txt  (marcas T0 y T3 del HOST, en UTC)
set -euo pipefail
export LC_ALL=C
GRUPO_ARG="${1:-}"; PUESTO="${2:-}"; ACC="${3:-}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
SR_HOME="${SR_HOME:-$HOME/smartriberia}"
[[ "$GRUPO_ARG" =~ ^[123]$ && -n "$PUESTO" && "$ACC" =~ ^(parar|arrancar)$ ]] || { echo "Uso: bash host/vm-parada.sh <1|2|3> <puesto> parar|arrancar"; exit 1; }
source "$REPO/grupos/comun.env"; source "$REPO/grupos/g${GRUPO_ARG}.env"; source "$REPO/lib/puesto.sh"
V=(virsh -c qemu:///system)
mkdir -p "$SR_HOME/evidencias"
EVID="$SR_HOME/evidencias/h04_${ACC}_${NOMBRE}_$(date +%Y%m%d_%H%M%S).txt"
[[ -t 1 ]] && export FORCE_COLOR=1
utc() { date -u +%FT%TZ; }
estado() { "${V[@]}" domstate "$NOMBRE" 2>/dev/null | head -1 || echo "?"; }

main() {
source "$REPO/lib/ui.sh"
titulo "SmartRiberIA · Hito 04 · $ACC $NOMBRE" "Host: $(hostname) · $(date '+%F %T %Z') · $(utc)"
seccion "1. Comprobaciones"
[[ "$PUESTO" == "$H04_PARADA" ]] && ok "Puesto $PUESTO: es la VM acordada para la parada" || ko "Solo se apaga/arranca g${GRUPO}-$H04_PARADA en este hito (pediste $PUESTO)" "No se apaga el PC, cp1, cp2, cp3, otros agentes ni el laboratorio personal"
command -v virsh >/dev/null && ok "virsh disponible" || ko "No está virsh en este PC" "¿Es el PC que aloja $NOMBRE?"
parar_si_ko
"${V[@]}" dominfo "$NOMBRE" >/dev/null 2>&1 && ok "La VM $NOMBRE existe en ESTE PC" || ko "$NOMBRE no existe en este PC" "Ejecútalo en el PC del alumno de $H04_PARADA"
parar_si_ko
local st; st="$(estado)"; dato "Estado actual" "$st"
if [[ "$ACC" == parar ]]; then
  [[ "$st" == running ]] && ok "$NOMBRE está encendida" || { ko "$NOMBRE no está encendida ($st)"; parar_si_ko; }
  seccion "2. Confirmación"
  info "Con el profesor presente y cp1 vigilando (h04.sh $GRUPO vigilar)."
  local r; read -r -p "  Escribe el nombre de la VM para apagarla ($NOMBRE): " r
  [[ "$r" == "$NOMBRE" ]] && ok "Confirmado" || { ko "No coincide ('$r'): no se apaga nada"; parar_si_ko; }
  seccion "3. Parada ordenada (virsh shutdown)"
  local t0 tf ant="" lim; t0="$(utc)"
  "${V[@]}" shutdown "$NOMBRE" >/dev/null && ok "T0 · $t0 · orden de apagado enviada" || { ko "virsh shutdown falló"; parar_si_ko; }
  lim=$(( $(date +%s) + 240 ))
  while (( $(date +%s) < lim )); do
    st="$(estado)"; [[ "$st" != "$ant" ]] && { info "$(utc) · estado: $st"; ant="$st"; }
    [[ "$st" == "shut off" ]] && break; sleep 2
  done
  tf="$(utc)"
  if [[ "$st" == "shut off" ]]; then ok "T0 · $tf · $NOMBRE consta apagada ($(( $(date -ud "$tf" +%s) - $(date -ud "$t0" +%s) )) s)"
  else ko "$NOMBRE no se ha apagado en 4 min (estado: $st)" "Avisa al profesor. NO uses 'virsh destroy': el enunciado pide una parada ordenada"; fi
  dato "Para el informe" "T0 inicio=$t0 · apagada=$tf"
  resumen && info "No la arranques hasta que cp1 haya registrado T2 (o el profesor lo indique): luego bash host/vm-parada.sh $GRUPO $PUESTO arrancar"
else
  [[ "$st" == "shut off" ]] && ok "$NOMBRE está apagada" || { ko "$NOMBRE no está apagada ($st)"; parar_si_ko; }
  seccion "2. Arranque (virsh start)"
  local ts; ts="$(utc)"
  "${V[@]}" start "$NOMBRE" >/dev/null && ok "$ts · arranque enviado" || { ko "virsh start falló"; parar_si_ko; }
  local lim=$(( $(date +%s) + 180 ))
  until ping -c1 -W1 "$MGMT_VM_IP" >/dev/null 2>&1 || (( $(date +%s) >= lim )); do sleep 2; done
  ping -c1 -W1 "$MGMT_VM_IP" >/dev/null 2>&1 && ok "$(utc) · $NOMBRE responde por la red de gestión ($MGMT_VM_IP)" || aviso "$NOMBRE aún no responde a ping por gestión" "Puede tardar más en arrancar; cp1 espera hasta 10 min a que esté Ready"
  resumen && info "T3 (vuelve a Ready) lo registra cp1. Siguiente en cp1: bash ~/repo/vm/h04.sh $GRUPO recuperar"
fi
}

set +e
main 2>&1 | tee "$EVID.raw"; RC=${PIPESTATUS[0]}
sed 's/\x1b\[[0-9;]*m//g' "$EVID.raw" > "$EVID" && rm -f "$EVID.raw"
echo "  • Evidencia guardada en: $EVID"
exit "$RC"
