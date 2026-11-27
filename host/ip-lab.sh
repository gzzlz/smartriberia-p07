#!/usr/bin/env bash
# HOST. Comprueba que lab-aNN responde en su IP FIJA de lan0 (192.168.210.(100 + mesa)) y la
# imprime en stdout; los mensajes van a stderr, así que se puede usar $(...).
# Uso: bash host/ip-lab.sh             comprueba una vez
#      bash host/ip-lab.sh --esperar   espera hasta 5 min (arranque)
# Identidad desde ~/smartriberia-lab-system/lab.env (LAB_ID y LAB_MESA).
set -uo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
exigir_host >&2
cargar_config >&2
V=$LAB_CONN

comprobar_ip() {
  local agente
  agente=$(virsh -c "$V" domifaddr "$LAB_VM" --source agent --interface lan0 2>/dev/null |
           awk '$3=="ipv4"{split($4,a,"/"); print a[1]; exit}')
  if [[ -n $agente && $agente != "$LAB_IP" ]]; then
    ko "El agente QEMU indica $agente, pero la IP fija de la mesa $LAB_MESA es $LAB_IP" >&2
    exit 1
  fi
  if ping -c1 -W1 "$LAB_IP" >/dev/null 2>&1; then
    echo "$LAB_IP"
    if [[ -n $agente ]]; then ok "$LAB_VM responde en $LAB_IP (confirmado por el agente QEMU)" >&2
    else ok "$LAB_VM responde en $LAB_IP (ping)" >&2; fi
    return 0
  fi
  return 1
}

if [[ ${1:-} == --esperar ]]; then
  info "Esperando a que $LAB_VM responda en $LAB_IP (máx. 5 min)..." >&2
  for _ in $(seq 1 60); do comprobar_ip && exit 0; sleep 5; done
  ko "$LAB_VM no responde en $LAB_IP tras 5 min. Revisa: virsh -c $V console $LAB_VM" >&2
  exit 1
fi
comprobar_ip || { ko "$LAB_VM no responde en $LAB_IP (¿está arrancada?)" >&2; exit 1; }
