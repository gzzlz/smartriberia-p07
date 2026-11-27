#!/usr/bin/env bash
# HOST · paso 2 · Configura la identidad del laboratorio en ~/smartriberia-lab-system/lab.env
# Uso:  bash host/h1-configurar.sh              (pregunta ID y mesa)
#       bash host/h1-configurar.sh a07 18       (sin preguntas; pide confirmación)
#       bash host/h1-configurar.sh a07 18 --si  (sin preguntas ni confirmación)
# No crea nada más que lab.env. Si ya hay una VM creada con otra identidad, se niega:
# la IP y la MAC quedan grabadas en la VM al crearla (cloud-init, node-ip, certificados).
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
ui_trampa
exigir_host

NUEVO_ID=${1:-}; NUEVA_MESA=${2:-}; SIN_CONFIRMAR=${3:-}

ui_titulo 'SmartRiberIA · configuración del laboratorio personal' "HOST $(hostname) · kit $LAB_VERSION_KIT · $(date '+%F %T')"

ui_seccion '1. Configuración actual'
if [[ -f $LAB_ENV ]]; then
  ACT_ID=$(bash -c "source '$LAB_ENV' >/dev/null 2>&1; echo \${LAB_ID:-}")
  ACT_MESA=$(bash -c "source '$LAB_ENV' >/dev/null 2>&1; echo \${LAB_MESA:-}")
  info "Ya existe $LAB_ENV: LAB_ID=${ACT_ID:-?} · LAB_MESA=${ACT_MESA:-?}"
else
  ACT_ID=; ACT_MESA=
  info 'Todavía no hay lab.env: se va a crear'
fi

ui_seccion '2. Datos del alumno'
preguntar() {  # preguntar <texto> <validador> -> imprime el valor
  local v
  for _ in 1 2 3; do
    read -r -p "  $1: " v || true
    if "$2" "$v"; then echo "$v"; return 0; fi
    printf '  %s[ KO ]%s Valor no válido: %s\n' "$C_KO" "$C_0" "${v:-vacío}" >&2
  done
  return 1
}
if [[ -z $NUEVO_ID ]]; then
  [[ -t 0 ]] || fallo 'Sin terminal interactiva: pasa los valores como argumentos' 'bash host/h1-configurar.sh a07 18'
  NUEVO_ID=$(preguntar 'ID asignado por el profesor (a01 ... a18)' id_valido) || fallo 'ID no válido tras 3 intentos'
fi
id_valido "$NUEVO_ID" && ok "LAB_ID=$NUEVO_ID" || fallo "ID no válido: '$NUEVO_ID'" 'Formato a01 ... a18 (minúscula).'
if [[ -z $NUEVA_MESA ]]; then
  [[ -t 0 ]] || fallo 'Sin terminal interactiva: pasa los valores como argumentos' 'bash host/h1-configurar.sh a07 18'
  NUEVA_MESA=$(preguntar 'Número de tu mesa del aula (1 ... 99)' mesa_valida) || fallo 'Mesa no válida tras 3 intentos'
fi
mesa_valida "$NUEVA_MESA" && ok "LAB_MESA=$((10#$NUEVA_MESA))" || fallo "Mesa no válida: '$NUEVA_MESA'" 'Número entre 1 y 99.'

LAB_ID=$NUEVO_ID; LAB_MESA=$NUEVA_MESA; derivar

ui_seccion '3. Coherencia con lo que ya existe'
# Identidad con la que se creó la VM (la escribe h5-crear-vm.sh).
if [[ -f $LAB_DIR/identidad ]]; then
  VM_MESA=$(awk -F= '$1=="LAB_MESA"{print $2}' "$LAB_DIR/identidad")
  if [[ $VM_MESA == "$LAB_MESA" ]]; then ok "$LAB_VM ya existe y se creó con la mesa $LAB_MESA: coherente"
  else fallo "$LAB_VM se creó con la mesa $VM_MESA, no con la $LAB_MESA" "Para cambiar de mesa hay que recrearla: bash $KIT_RAIZ/host/h8-borrar-vm.sh"; fi
elif virsh -c "$LAB_CONN" dominfo "$LAB_VM" >/dev/null 2>&1; then
  aviso "$LAB_VM existe pero no tiene fichero de identidad (creada con un kit anterior). Comprueba que su IP es $LAB_IP"
else
  ok "No existe aún $LAB_VM"
fi
if [[ -n $ACT_ID && $ACT_ID != "$LAB_ID" ]] && virsh -c "$LAB_CONN" dominfo "lab-$ACT_ID" >/dev/null 2>&1; then
  fallo "Ya tienes la VM lab-$ACT_ID creada con el ID anterior" "Una sola VM personal por PC. Bórrala antes: bash $KIT_RAIZ/host/h8-borrar-vm.sh"
fi
ok 'Sin conflictos con VMs existentes'

ui_seccion '4. Resumen de lo que se va a usar'
ui_dato 'VM / hostname' "$LAB_VM"
ui_dato 'Carpeta' "$LAB_DIR"
ui_dato 'lan0 (IP fija)' "$LAB_IP/24 en la red $LAB_RED_AISLADA"
ui_dato 'nat0 (Internet)' "DHCP en la red $LAB_RED_NAT"
ui_dato 'MAC nat0 / lan0' "$LAB_MAC_NAT / $LAB_MAC_LAN"
if [[ $SIN_CONFIRMAR != --si ]]; then
  [[ -t 0 ]] || fallo 'Sin terminal interactiva: añade --si para confirmar' "bash host/h1-configurar.sh $LAB_ID $LAB_MESA --si"
  read -r -p "  ¿Son correctos? Escribe s para guardar: " R || true
  [[ ${R,,} == s ]] || fallo 'Cancelado: no se ha guardado nada'
fi

mkdir -p "$LAB_RAIZ"
cat > "$LAB_ENV.tmp" <<EOF
# Identidad del laboratorio personal SmartRiberIA (creado por h1-configurar.sh)
# No se edita a mano: vuelve a ejecutar h1-configurar.sh.
export LAB_ID=$LAB_ID
export LAB_MESA=$LAB_MESA
EOF
chmod 644 "$LAB_ENV.tmp" && mv "$LAB_ENV.tmp" "$LAB_ENV"
ok "Guardado $LAB_ENV"

ui_fin "CONFIGURACIÓN GUARDADA: $LAB_VM · mesa $LAB_MESA · $LAB_IP" 'Revisa los KO.'
