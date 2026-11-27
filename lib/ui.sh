# shellcheck shell=bash
# ui.sh - salida visual común del kit del laboratorio personal SmartRiberIA
# Uso: source "$KIT/ui.sh"
# Colores activados por defecto (también con | tee). NO_COLOR=1 los desactiva.
# Para leer un .txt de evidencia con colores: less -R fichero.txt

if [[ -z ${NO_COLOR:-} ]]; then
  C_OK=$'\e[1;32m'; C_KO=$'\e[1;31m'; C_AV=$'\e[1;33m'; C_IN=$'\e[1;36m'
  C_PE=$'\e[1;35m'; C_TI=$'\e[1;34m'; C_B=$'\e[1m'; C_D=$'\e[2m'; C_0=$'\e[0m'
else
  C_OK=; C_KO=; C_AV=; C_IN=; C_PE=; C_TI=; C_B=; C_D=; C_0=
fi
N_OK=0; N_KO=0; N_AV=0; N_PE=0

# Relleno por caracteres (no por bytes) para que tildes y '·' no descuadren.
_relleno() { printf '%*s' "$(( $1 > 0 ? $1 : 0 ))" ''; }

ui_titulo() {  # ui_titulo "Título" "Subtítulo"
  local t=$1 s=${2:-} w
  w=${#t}; (( ${#s} > w )) && w=${#s}
  local linea; linea=$(printf '═%.0s' $(seq 1 $((w + 4))))
  printf '\n%s╔%s╗%s\n' "$C_TI" "$linea" "$C_0"
  printf '%s║%s  %s%s%s%s  %s║%s\n' "$C_TI" "$C_0" "$C_B" "$t" "$C_0" "$(_relleno $((w - ${#t})))" "$C_TI" "$C_0"
  [[ -n $s ]] && printf '%s║%s  %s%s  %s║%s\n' "$C_TI" "$C_0" "$s" "$(_relleno $((w - ${#s})))" "$C_TI" "$C_0"
  printf '%s╚%s╝%s\n' "$C_TI" "$linea" "$C_0"
}
ui_seccion() { printf '\n%s%s▶ %s%s\n' "$C_B" "$C_TI" "$1" "$C_0"; }
ui_dato()    { printf '  %s%s %s\n' "$1" "$(_relleno $((22 - ${#1})))" "$2"; }
ok()    { printf '  %s[ OK ]%s %s\n' "$C_OK" "$C_0" "$1"; N_OK=$((N_OK + 1)); }
ko()    { printf '  %s[ KO ]%s %s\n' "$C_KO" "$C_0" "$1"; N_KO=$((N_KO + 1)); }
aviso() { printf '  %s[AVISO]%s %s\n' "$C_AV" "$C_0" "$1"; N_AV=$((N_AV + 1)); }
pend()  { printf '  %s[ -- ]%s %s\n' "$C_PE" "$C_0" "$1"; N_PE=$((N_PE + 1)); }
info()  { printf '  %s[INFO]%s %s\n' "$C_IN" "$C_0" "$1"; }
atenuar() { sed "s/^/         ${C_D}/; s/\$/${C_0}/"; }

# comprobar: anota OK/KO y sigue.  exigir: con KO se detiene.
# En caso de KO muestran las últimas líneas de la salida del comando (causa del fallo).
comprobar() { local d=$1 out; shift
  if out=$("$@" 2>&1); then ok "$d"; else ko "$d"; [[ -n $out ]] && tail -n 15 <<<"$out" | atenuar; fi; }
exigir() { local d=$1 out; shift
  if out=$("$@" 2>&1); then ok "$d"; else fallo "$d" '' "$out"; fi; }

# ejecutar: lanza un comando mostrando su salida atenuada; si falla, se detiene.
ejecutar() {
  local d=$1; shift
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "$d"
  if "$@" 2>&1 | atenuar; then ok "$d"; else fallo "$d"; fi
}

ui_resumen() {
  ui_seccion 'Resultado'
  printf '  %s%d OK%s · %s%d KO%s · %s%d avisos%s' "$C_OK" "$N_OK" "$C_0" "$C_KO" "$N_KO" "$C_0" "$C_AV" "$N_AV" "$C_0"
  (( N_PE > 0 )) && printf ' · %s%d pendientes%s' "$C_PE" "$N_PE" "$C_0"
  printf '\n'
}
# ui_fin "mensaje si 0 KO" "mensaje si hay KO"  -> sale con 0 o 1
ui_fin() {
  ui_resumen
  if (( N_KO == 0 )); then printf '  %s%s%s\n\n' "$C_OK" "$1" "$C_0"; exit 0
  else printf '  %s%s%s\n\n' "$C_KO" "$2" "$C_0"; exit 1; fi
}
fallo() {  # fallo "mensaje" ["pista"] ["salida del comando"]
  ko "$1"
  [[ -n ${3:-} ]] && tail -n 15 <<<"$3" | atenuar
  [[ -n ${2:-} ]] && info "$2"
  ui_resumen
  printf '  %sDETENIDO: corrige el KO antes de repetir.%s\n\n' "$C_KO" "$C_0"
  exit 1
}
# Captura errores no previstos en scripts con set -eE.
ui_trampa() { trap 'fallo "Error inesperado en la línea $LINENO: $BASH_COMMAND"' ERR; }
