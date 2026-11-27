#!/usr/bin/env bash
# HOST · paso 4 · Una vez por PC. Deja los artefactos air-gap de RKE2 v1.36.6+rke2r1 en
#   ~/smartriberia/rke2/v1.36.6+rke2r1   (la misma carpeta que usa H02)
# Uso:  bash host/h3-artefactos.sh                  descarga lo que falte de GitHub (~1,2 GB)
#       bash host/h3-artefactos.sh /ruta/carpeta    importa desde un USB o copia de un compañero
# - Lo que ya está y cuadra con las SHA-256 FIJADAS (lib/artefactos.sh) no se toca.
# - Lo que falta o no cuadra se importa de la carpeta indicada o se descarga.
# - Nada se da por bueno sin verificar: una copia corrupta o manipulada da KO.
set -eEuo pipefail
export LC_ALL=C.UTF-8
KIT_RAIZ=$(cd "$(dirname "$0")/.." && pwd)
source "$KIT_RAIZ/lib/ui.sh"
source "$KIT_RAIZ/lib/lab-config.sh"
source "$KIT_RAIZ/lib/artefactos.sh"
ui_trampa
exigir_host
ORIGEN=${1:-}
[[ -z $ORIGEN || -d $ORIGEN ]] || fallo "La carpeta de origen no existe: $ORIGEN"
[[ -z $ORIGEN ]] || ORIGEN=$(realpath "$ORIGEN")
[[ $ORIGEN != "$RKE2_ART" ]] || ORIGEN=

ui_titulo "SmartRiberIA · artefactos RKE2 $RKE2_VER" "HOST $(hostname) · $(date '+%F %T')"
ui_seccion 'Parámetros'
ui_dato 'Destino' "$RKE2_ART"
ui_dato 'Origen' "${ORIGEN:-github.com/rancher/rke2/releases (oficial)}"
ui_dato 'Verificación' 'SHA-256 fijadas en lib/artefactos.sh'

ui_seccion '1. Comprobaciones'
exigir 'curl disponible' command -v curl
exigir 'sha256sum disponible' command -v sha256sum
mkdir -p "$RKE2_ART"
ok "Carpeta $RKE2_ART"
FREE=$(df --output=avail -k "$RKE2_ART" | tail -1)
(( FREE >= 3*1024*1024 )) && ok "Espacio libre $((FREE/1024/1024)) GiB (mínimo 3)" || fallo 'Menos de 3 GiB libres en HOME'

FALTAN=()
for f in "${RKE2_FICHEROS[@]}"; do
  e=$(rke2_estado "$RKE2_ART" "$f")
  [[ $e == ok || $e == instalador-alternativo ]] || FALTAN+=("$f")
done
if (( ${#FALTAN[@]} == 0 )); then
  info 'Los cinco ficheros ya están: solo se verifican'
elif [[ -z $ORIGEN ]]; then
  if curl -fsI --max-time 15 https://github.com >/dev/null 2>&1; then ok 'Salida a github.com'
  else fallo 'No hay salida a github.com desde este PC' 'Alternativa: copia la carpeta de un compañero en un USB y ejecuta: bash host/h3-artefactos.sh /ruta/a/v1.36.6+rke2r1'; fi
fi

# Limpia descargas .part si el script se interrumpe (Ctrl+C), salvo para reanudar.
trap 'echo; aviso "Interrumpido: al repetir el script la descarga continúa donde se quedó"; exit 130' INT

obtener() {  # obtener <fichero>
  local f=$1 e
  e=$(rke2_estado "$RKE2_ART" "$f")
  case $e in
    ok) ok "$f presente y verificado"; return 0 ;;
    instalador-alternativo) aviso "$f presente con otra versión válida (p. ej. de H02/get.rke2.io): se conserva"; return 0 ;;
    distinto) aviso "$f existe pero su SHA-256 no coincide: se sustituye"; rm -f "$RKE2_ART/$f" ;;
  esac
  if [[ -n $ORIGEN ]]; then
    e=$(rke2_estado "$ORIGEN" "$f")
    if [[ $e == ok || $e == instalador-alternativo ]]; then
      cp "$ORIGEN/$f" "$RKE2_ART/$f.part" && mv "$RKE2_ART/$f.part" "$RKE2_ART/$f"
      ok "$f importado de $ORIGEN y verificado"; return 0
    fi
    aviso "$f no está o no es válido en $ORIGEN: se descarga"
  fi
  printf '  %s[ .. ]%s %s\n' "$C_IN" "$C_0" "Descargando $f"
  # -C - reanuda un .part cortado; --retry reintenta cortes de red.
  if ! curl -fL --retry 3 --retry-delay 5 -C - --progress-bar -o "$RKE2_ART/$f.part" "$(rke2_url "$f")"; then
    fallo "Descarga de $f fallida" "Repite el script: continúa donde se quedó ($f.part)."
  fi
  if [[ $(sha256sum "$RKE2_ART/$f.part" | cut -d' ' -f1) == "${RKE2_SUMA[$f]}" ]]; then
    mv "$RKE2_ART/$f.part" "$RKE2_ART/$f"; ok "$f descargado y SHA-256 correcto"
  else
    rm -f "$RKE2_ART/$f.part"; fallo "SHA-256 de $f NO coincide tras descargar" 'No uses el fichero. Repite el script.'
  fi
}

ui_seccion '2. Paquetes e instalador (SHA-256 fijadas)'
for f in "${RKE2_FICHEROS[@]}"; do obtener "$f"; done
exigir 'install.sh con sintaxis válida (sh -n)' sh -n "$RKE2_ART/install.sh"

ui_seccion '3. Verificación final'
rke2_todos_ok "$RKE2_ART" && ok 'Los cinco ficheros cuadran con las sumas fijadas' || fallo 'Algún fichero no cuadra'
ejecutar 'sha256sum -c con el fichero oficial (tres paquetes)' bash -c "cd '$RKE2_ART' && sha256sum -c --ignore-missing sha256sum-amd64.txt"
rm -f "$RKE2_ART"/*.part
info 'Contenido:'
ls -lh "$RKE2_ART" | atenuar

ui_fin "ARTEFACTOS RKE2 $RKE2_VER LISTOS en $RKE2_ART" 'Revisa los KO.'
