#!/usr/bin/env bash
# HOST · pasos 14-16 · Punto de retorno EN FRÍO de la VM personal (base-limpia).
# Uso: bash host/h7-punto-retorno.sh estado      qué hay guardado (solo lectura)
#      bash host/h7-punto-retorno.sh guardar     crea base-limpia (una sola vez)
#      bash host/h7-punto-retorno.sh restaurar   vuelve el disco a base-limpia
#      bash host/h7-punto-retorno.sh limpiar     borra disk.pre-restauracion.qcow2
# guardar y restaurar apagan la VM de forma ordenada si está encendida (nunca destroy).
# base-limpia contiene el token y los certificados de TU laboratorio: no es una
# plantilla para otros alumnos ni se sube a ningún sitio.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
ui_trampa
exigir_host
MODE=${1:-estado}
[[ $MODE =~ ^(estado|guardar|restaurar|limpiar)$ ]] || fallo "Modo desconocido: $MODE" 'Uso: h7-punto-retorno.sh estado|guardar|restaurar|limpiar'
cargar_config
V=$LAB_CONN
VM=$LAB_VM; DIR=$LAB_DIR; BAK=$DIR/base-limpia; PRE=$DIR/disk.pre-restauracion.qcow2

ui_titulo "SmartRiberIA · punto de retorno de $VM" "Modo: ${MODE^^} · $(date '+%F %T')"

ui_seccion '1. Situación'
virsh -c "$V" dominfo "$VM" >/dev/null 2>&1 || fallo "No existe la VM $VM" 'Créala con host/h5-crear-vm.sh'
ESTADO=$(virsh -c "$V" domstate "$VM")
info "Estado de $VM: $ESTADO"
DISK=$(virsh -c "$V" domblklist "$VM" --details | awk '$3=="vda"{print $4}')
[[ $DISK == "$DIR/disk.qcow2" && -f $DISK ]] && ok "Disco vda = $DISK" || fallo 'El disco de la VM no es el esperado' 'No se toca nada.'
if [[ -f $BAK/SHA256SUMS ]]; then ok "base-limpia existe ($(du -sh "$BAK" | cut -f1))"; else info 'base-limpia todavía no existe'; fi
if [[ -f $PRE ]]; then aviso "Existe $(basename "$PRE") ($(du -sh "$PRE" | cut -f1)): bloquea la próxima restauración (modo limpiar)"; fi

apagar_ordenado() {
  [[ $(virsh -c "$V" domstate "$VM") == 'shut off' ]] && { ok "$VM apagada (shut off)"; return 0; }
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "Apagado ordenado de $VM (ACPI, máx. 2 min)"
  virsh -c "$V" shutdown "$VM" >/dev/null
  for _ in $(seq 1 60); do [[ $(virsh -c "$V" domstate "$VM") == 'shut off' ]] && { ok "$VM apagada (shut off)"; return 0; }; sleep 2; done
  fallo "$VM no se apaga en 2 min" "Entra en la VM y ejecuta: sudo poweroff. No uses destroy salvo que vayas a descartarla."
}
comprobar_disco_y_espacio() {
  ejecutar 'qemu-img check del disco actual' qemu-img check "$DISK"
  local used free
  used=$(du -k "$DISK" | awk '{print $1}'); free=$(df --output=avail -k "$DIR" | tail -1)
  (( free > used + 10*1024*1024 )) && ok "Espacio: copia ~$((used/1024/1024)) GiB · libres $((free/1024/1024)) GiB" || fallo "Espacio insuficiente (~$((used/1024/1024)) GiB + 10 GiB de margen)"
}

case $MODE in
estado)
  if [[ -f $BAK/SHA256SUMS ]]; then
    ejecutar 'Verificación SHA-256 de base-limpia' bash -c "cd '$BAK' && sha256sum -c SHA256SUMS"
  fi
  ui_fin 'ESTADO MOSTRADO (no se ha modificado nada).' 'Revisa los KO.'
  ;;
guardar)
  ui_seccion '2. Guardar base-limpia'
  [[ ! -e $BAK ]] && ok 'No existe base-limpia previa' || fallo 'Ya existe base-limpia' 'Se conserva a propósito: solo se guarda una vez.'
  apagar_ordenado
  comprobar_disco_y_espacio
  mkdir "$BAK"
  trap 'rc=$?; if (( rc != 0 )) && [[ ! -f "$BAK/SHA256SUMS" ]]; then rm -rf -- "$BAK"; info "Guardado incompleto: se ha borrado base-limpia"; fi' EXIT
  ejecutar 'Copia del disco (qemu-img convert)' qemu-img convert -f qcow2 -O qcow2 "$DISK" "$BAK/disk.qcow2"
  virsh -c "$V" dumpxml "$VM" > "$BAK/domain.xml"
  ok 'XML de la VM guardado (domain.xml)'
  ejecutar 'Sumas SHA-256 (SHA256SUMS)' bash -c "cd '$BAK' && sha256sum disk.qcow2 domain.xml > SHA256SUMS.tmp && mv SHA256SUMS.tmp SHA256SUMS && cat SHA256SUMS"
  chmod 700 "$BAK"; chmod 600 "$BAK"/*
  info 'Contenido de base-limpia:'
  du -h "$BAK"/* | atenuar
  ui_fin 'BASE GUARDADA. Es solo tuya: no la uses para crear otros alumnos/nodos.' 'Revisa los KO.'
  ;;
restaurar)
  ui_seccion '2. Restaurar base-limpia'
  exigir 'Existe base-limpia/SHA256SUMS' test -f "$BAK/SHA256SUMS"
  [[ ! -e $PRE ]] && ok 'No hay copia pre-restauración previa' || fallo "Ya existe $(basename "$PRE")" "Revísala y bórrala con: bash $KIT_RAIZ/host/h7-punto-retorno.sh limpiar"
  ejecutar 'Verificación SHA-256 de la copia' bash -c "cd '$BAK' && sha256sum -c SHA256SUMS"
  aviso "Se apagará $VM (si está encendida) y se reemplazará SOLO su disco. Lo hecho después de la base dejará de estar en la VM."
  [[ -t 0 ]] || fallo 'Hace falta una terminal interactiva para confirmar'
  read -r -p "  Escribe RESTAURAR-$VM: " CONFIRM || true
  [[ $CONFIRM == "RESTAURAR-$VM" ]] && ok 'Confirmación correcta' || fallo 'Confirmación incorrecta: cancelado, no se ha tocado nada'
  apagar_ordenado
  comprobar_disco_y_espacio
  trap 'rm -f -- "$DIR/disk.restaurado.qcow2"' EXIT
  ejecutar 'Copia de base-limpia a disk.restaurado.qcow2' qemu-img convert -f qcow2 -O qcow2 "$BAK/disk.qcow2" "$DIR/disk.restaurado.qcow2"
  ejecutar 'qemu-img check de la copia restaurada' qemu-img check "$DIR/disk.restaurado.qcow2"
  mv "$DISK" "$PRE"
  mv "$DIR/disk.restaurado.qcow2" "$DISK"
  ok "Disco sustituido (el anterior queda como $(basename "$PRE"))"
  exigir 'ACL u:libvirt-qemu:rw sobre el disco restaurado' setfacl -m u:libvirt-qemu:rw "$DISK"
  info "Siguiente: virsh -c $V start $VM ; bash $KIT_RAIZ/host/h6-enviar-a-vm.sh --solo-scripts ; en la VM: bash ~/lab-kit/v2-comprobar.sh"
  info "Cuando todo esté bien: bash $KIT_RAIZ/host/h7-punto-retorno.sh limpiar"
  ui_fin 'RESTAURADO.' 'Revisa los KO.'
  ;;
limpiar)
  ui_seccion '2. Borrar el disco previo a la restauración'
  [[ -f $PRE ]] || { info "No existe $(basename "$PRE"): nada que limpiar"; ui_fin 'NADA QUE LIMPIAR.' 'Revisa los KO.'; }
  [[ -t 0 ]] || fallo 'Hace falta una terminal interactiva para confirmar'
  read -r -p "  Se borrará $(basename "$PRE") ($(du -sh "$PRE" | cut -f1)). Escribe s para confirmar: " R || true
  [[ ${R,,} == s ]] || fallo 'Cancelado: no se ha borrado nada'
  rm -f -- "$PRE"
  ok "Borrado $(basename "$PRE")"
  ui_fin 'LIMPIO: ya puedes volver a restaurar cuando quieras.' 'Revisa los KO.'
  ;;
esac
