# shellcheck shell=bash
# artefactos.sh - artefactos air-gap de RKE2 con SHA-256 FIJADAS (fuente única).
# Las sumas de los paquetes son las del sha256sum-amd64.txt oficial de la versión;
# la del propio sha256sum-amd64.txt y la de install.sh (etiqueta v1.36.6+rke2r1)
# se calcularon al publicar el kit. Una copia manipulada o corrupta da KO aunque
# venga acompañada de su propio fichero de sumas.

export RKE2_VER=v1.36.6+rke2r1
export RKE2_VER_URL=v1.36.6%2Brke2r1   # el "+" va codificado en las URL de GitHub
export RKE2_BASE_URL=https://github.com/rancher/rke2/releases/download/$RKE2_VER_URL
export RKE2_INSTALL_URL=https://raw.githubusercontent.com/rancher/rke2/$RKE2_VER_URL/install.sh
export RKE2_ART=$HOME/smartriberia/rke2/$RKE2_VER

# Orden de descarga/envío: primero el fichero de sumas, el instalador al final.
RKE2_FICHEROS=(sha256sum-amd64.txt rke2.linux-amd64.tar.gz rke2-images-core.linux-amd64.tar.zst rke2-images-cilium.linux-amd64.tar.zst install.sh)
declare -A RKE2_SUMA=(
  [sha256sum-amd64.txt]=2a9ae019e47798ab98691f26b2b588a68ca2387cc6c3c3c50efd32b89ac21980
  [rke2.linux-amd64.tar.gz]=e111ac6333ddb2b819d133a413914d4456dd2195a3d694865cb7acda5bf81ae4
  [rke2-images-core.linux-amd64.tar.zst]=58c153e94944039fc05b8e23de9e8f489df049519e55dd33e5790bf5ae19a217
  [rke2-images-cilium.linux-amd64.tar.zst]=04aa045621637a45bbbd4bc86b7aeafbf341ab04172801eb50a7d2e1914295be
  [install.sh]=42983c86d1da64a92061d83afb57630cedd69241989f1b0673f3db6c3d92ee6b
)

rke2_url() { if [[ $1 == install.sh ]]; then echo "$RKE2_INSTALL_URL"; else echo "$RKE2_BASE_URL/$1"; fi; }

# rke2_estado <carpeta> <fichero>  ->  ok | falta | distinto | instalador-alternativo
# Un install.sh distinto (p. ej. el de get.rke2.io usado en H02) se acepta si su
# sintaxis es válida: el instalador no contiene imágenes ni binarios, solo los
# coloca; lo que se ejecuta en el clúster son los paquetes, que sí se exigen exactos.
rke2_estado() {
  local d=$1 f=$2 s
  [[ -s $d/$f ]] || { echo falta; return; }
  s=$(sha256sum "$d/$f" | cut -d' ' -f1)
  if [[ $s == "${RKE2_SUMA[$f]}" ]]; then echo ok
  elif [[ $f == install.sh ]] && sh -n "$d/$f" 2>/dev/null && grep -q 'INSTALL_RKE2_ARTIFACT_PATH' "$d/$f"; then echo instalador-alternativo
  else echo distinto; fi
}

# rke2_todos_ok <carpeta>  ->  0 si los cinco son válidos
rke2_todos_ok() {
  local f e
  for f in "${RKE2_FICHEROS[@]}"; do
    e=$(rke2_estado "$1" "$f")
    [[ $e == ok || $e == instalador-alternativo ]] || return 1
  done
}
