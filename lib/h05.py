#!/usr/bin/env python3
"""Ayudante del hito 05. Salida: líneas OK|KO|AVISO|INFO|DATO<TAB>texto (las interpreta el script bash).
  h05.py disco <serial> <GiB> <antes|despues|auto>   < bloque @@LSBLK/@@BYID/@@ROOT/@@RBD/@@KERNEL
  h05.py status <n_osd>        < ceph status -f json
  h05.py osdtree <hosts...>    < ceph osd tree -f json        (un OSD up/in por host esperado)
  h05.py osdmeta <target>      < ceph osd metadata -f json    (cada OSD sobre el disco autorizado)
  h05.py pool <pool>           < JSON {"pools": ls detail, "rules": crush rule dump}
  h05.py df <pool>             < ceph df -f json
  h05.py kit <pvc.yaml> <pod.yaml> <ns> <sc>
"""
import json, sys

def R(e, m): print(f"{e}\t{m}")

def secciones(txt):
    s, cur = {}, None
    for l in txt.splitlines():
        if l.startswith("@@"): cur = l[2:].strip(); s[cur] = []
        elif cur: s[cur].append(l)
    return {k: "\n".join(v).strip() for k, v in s.items()}

def disco(serial, gib, modo):
    s = secciones(sys.stdin.read())
    byid = s.get("BYID", "NO")
    if not byid.startswith("/dev/"):
        R("KO", f"No existe /dev/disk/by-id/virtio-{serial}: el disco no está conectado o no lleva el serial {serial}"); return
    dev = byid.split("/")[-1]
    R("OK", f"/dev/disk/by-id/virtio-{serial} → {byid}")
    R("DATO", f"DEV\t{byid}")
    try: blk = json.loads(s.get("LSBLK", "{}"))["blockdevices"]
    except Exception: R("KO", "No se pudo leer lsblk"); return
    d = next((b for b in blk if b["name"] == dev), None)
    if not d: R("KO", f"lsblk no muestra {dev}"); return
    size = int(d.get("size") or 0); g = size / 2**30
    R("OK" if abs(g - gib) < 0.5 else "KO", f"Tamaño {g:.0f} GiB (esperado {gib} GiB)")
    R("DATO", f"SIZE\t{g:.0f} GiB")
    root = s.get("ROOT", "")
    rootdev = root.split("/")[-1].rstrip("0123456789").rstrip("p") if root.startswith("/dev/") else ""
    es_sistema = bool(rootdev) and (rootdev == dev or any(c["name"] == rootdev.split("/")[-1] for c in d.get("children", []) or []))
    R("KO" if es_sistema else "OK", f"{'ES' if es_sistema else 'No es'} el disco del sistema (/ está en {root})")
    hijos = d.get("children") or []
    fst = d.get("fstype")
    mnt = [m for m in (d.get("mountpoints") or []) if m]
    es_ceph = "ceph" in (fst or "") or (bool(hijos) and all("ceph" in (c.get("name", "") + str(c.get("fstype") or "")) for c in hijos))
    if modo == "auto": modo = "despues" if es_ceph else "antes"
    if modo == "antes":
        R("OK" if not hijos else "KO", "Sin particiones" if not hijos else f"Tiene particiones: {', '.join(c['name'] for c in hijos)} → PARAR, no se borra nada")
        R("OK" if not fst else "KO", "Sin sistema de archivos ni firma" if not fst else f"Tiene firma '{fst}' → PARAR, no se borra nada")
    else:
        info = fst or ", ".join(f"{c['name']}({c.get('fstype') or c.get('type')})" for c in hijos) or "sin firma"
        R("INFO", f"Disco ya en uso por Ceph: {info}")
    R("OK" if not mnt else "KO", "No está montado" if not mnt else f"Montado en {mnt}")
    rbd = s.get("RBD", "NO")
    R("OK" if rbd and rbd != "NO" else "KO", f"Módulo del kernel rbd disponible ({rbd})" if rbd != "NO" else "Falta el módulo rbd en el kernel: Ceph CSI no podrá montar volúmenes")
    R("DATO", f"KERNEL\t{s.get('KERNEL','?')}")

def status(n):
    j = json.load(sys.stdin)
    h = j.get("health", {}).get("status", "?")
    R("OK" if h == "HEALTH_OK" else "KO", f"Salud de Ceph: {h}")
    q = j.get("quorum_names", [])
    R("OK" if len(q) == 3 else "KO", f"MON en quórum: {len(q)} ({', '.join(q)})")
    mg = j.get("mgrmap", {})
    R("OK" if mg.get("available") else "KO", f"MGR activo: {'sí' if mg.get('available') else 'no'} (en espera: {mg.get('num_standbys', '?')})")
    om = j.get("osdmap", {}); om = om.get("osdmap", om)
    t, u, i = om.get("num_osds"), om.get("num_up_osds"), om.get("num_in_osds")
    R("OK" if (t, u, i) == (n, n, n) else "KO", f"OSD: {t} en total, {u} up, {i} in (esperados {n}/{n}/{n})")
    pg = j.get("pgmap", {}); st = {x["state_name"]: x["count"] for x in pg.get("pgs_by_state", [])}
    malos = {k: v for k, v in st.items() if k != "active+clean"}
    R("OK" if not malos else "KO", f"PG: {pg.get('num_pgs','?')} en total, " + ("todos active+clean" if not malos else f"pendientes {malos} (recuperación en curso)"))

def osdtree(hosts):
    j = json.load(sys.stdin); N = {n["id"]: n for n in j.get("nodes", [])}
    vistos = {}
    for n in j.get("nodes", []):
        if n.get("type") == "host":
            osds = [N[c] for c in n.get("children", []) if c in N]
            vistos[n["name"]] = osds
            ups = sum(1 for o in osds if o.get("status") == "up" and float(o.get("reweight", 0)) > 0)
            R("OK" if len(osds) == 1 and ups == 1 else "KO", f"Host {n['name']}: {len(osds)} OSD ({', '.join(o['name'] + ' ' + o.get('status','?') for o in osds)})")
    for h in hosts:
        if h not in vistos: R("KO", f"El host {h} no tiene OSD")

def osdmeta(target):
    for o in json.load(sys.stdin):
        dev = o.get("bluestore_bdev_dev_node") or o.get("devices", "?")
        ok = target in str(o.get("devices", "")) or str(dev).endswith(target)
        R("OK" if ok else "KO", f"osd.{o.get('id')} en {o.get('hostname')}: dispositivo {dev}" + ("" if ok else f" (¡no es el autorizado {target}!)"))

def pool(nombre):
    j = json.load(sys.stdin)
    p = next((x for x in j["pools"] if x.get("pool_name") == nombre), None)
    if not p: R("KO", f"No existe el pool {nombre}"); return
    R("OK" if p.get("size") == 3 else "KO", f"Pool {nombre}: size {p.get('size')} (esperado 3)")
    R("OK" if p.get("min_size") == 2 else "KO", f"Pool {nombre}: min_size {p.get('min_size')} (esperado 2)")
    rule = next((r for r in j["rules"] if r.get("rule_id") == p.get("crush_rule")), {})
    tipos = [s.get("type") for s in rule.get("steps", []) if "choose" in s.get("op", "")]
    R("OK" if "host" in tipos else "KO", f"Regla CRUSH '{rule.get('rule_name','?')}': dominio de fallo {', '.join(t for t in tipos if t) or '?'} (esperado host)")

def df(nombre):
    j = json.load(sys.stdin); st = j.get("stats", {}); G = 2**30
    tot = st.get("total_bytes", 0)
    R("DATO", f"BRUTO\t{tot/G:.0f} GiB")
    R("DATO", f"LOGICO\t{tot/3/G:.0f} GiB")
    p = next((x for x in j.get("pools", []) if x.get("name") == nombre), None)
    if p: R("DATO", f"MAXAVAIL\t{p['stats'].get('max_avail',0)/G:.0f} GiB")

def kit(pvc, pod, ns, sc):
    import yaml
    try:
        dv = [d for d in yaml.safe_load_all(open(pvc)) if d]; dp = [d for d in yaml.safe_load_all(open(pod)) if d]
    except Exception as ex: R("KO", f"El kit no es YAML válido: {ex}"); return
    c = next((d for d in dv if d.get("kind") == "PersistentVolumeClaim"), None)
    if not c: R("KO", "h05-pvc.yaml no contiene un PersistentVolumeClaim")
    else:
        m, s = c["metadata"], c["spec"]
        R("OK" if m.get("name") == "datos" else "KO", f"PVC '{m.get('name')}' (esperado datos)")
        R("OK" if m.get("namespace") == ns else "KO", f"PVC en el namespace {m.get('namespace')} (esperado {ns})")
        R("OK" if s.get("storageClassName") == sc else "KO", f"StorageClass {s.get('storageClassName')} (esperada {sc})")
        req = (s.get("resources") or {}).get("requests", {}).get("storage")
        R("OK" if req == "1Gi" else "AVISO", f"Tamaño pedido: {req} (enunciado: 1 GiB)")
        R("OK" if s.get("accessModes") == ["ReadWriteOnce"] else "AVISO", f"Modo de acceso: {s.get('accessModes')} (enunciado: ReadWriteOnce)")
    p = next((d for d in dp if d.get("kind") == "Pod"), None)
    if not p: R("KO", "h05-pod.yaml no contiene un Pod")
    else:
        txt = open(pod).read()
        R("OK" if p["metadata"].get("name") == "prueba-datos" else "KO", f"Pod '{p['metadata'].get('name')}' (esperado prueba-datos)")
        R("OK" if "__NODO__" in txt else "KO", "El pod tiene el marcador __NODO__")
        vols = p["spec"].get("volumes", []) or []
        cl = [v for v in vols if (v.get("persistentVolumeClaim") or {}).get("claimName") == "datos"]
        R("OK" if cl else "KO", "El pod monta el PVC datos")
        mts = [m for c_ in p["spec"].get("containers", []) for m in c_.get("volumeMounts", []) or []]
        R("OK" if any(m.get("mountPath") == "/datos" for m in mts) else "KO", "Montado en /datos")
        for c_ in p["spec"].get("containers", []): R("IMG", c_["image"])

if __name__ == "__main__":
    a = sys.argv[1:]
    if not a: print(__doc__); sys.exit(1)
    try:
        if a[0] == "disco": disco(a[1], int(a[2]), a[3])
        elif a[0] == "status": status(int(a[1]))
        elif a[0] == "osdtree": osdtree(a[1:])
        elif a[0] == "osdmeta": osdmeta(a[1])
        elif a[0] == "pool": pool(a[1])
        elif a[0] == "df": df(a[1])
        elif a[0] == "kit": kit(*a[1:5])
    except Exception as ex:
        R("AVISO" if a[0] in ("df", "kit") else "KO", f"No se pudo interpretar la salida ({a[0]}): {type(ex).__name__}: {ex}")
