#!/usr/bin/env python3
"""Ayudante del hito 04: interpreta el JSON de kubectl y valida el kit del profesor.
Uso (el JSON llega por la entrada estándar salvo en 'kit'):
  h04.py kit <h04-web.yaml> <h04-cliente.yaml> <ns> <etiqueta-nodo>   -> líneas OK|KO|INFO|IMG<TAB>texto
  h04.py nodos     < get nodes -o json      -> nombre ready taints etiqueta_h04 ip
  h04.py pods      < get pods -o json       -> nombre nodo fase listo borrando ip reinicios creado
  h04.py eps       < get endpointslices -o json -> ip listo nodo pod
  h04.py tol       < get pod X -o json      -> clave=segundos ...
  h04.py peticiones <fichero> [T1 T2 T3]    -> resumen del registro del cliente por tramos
"""
import json, sys, collections

def cargar():
    return json.load(sys.stdin)

def nodos():
    for n in cargar().get("items", []):
        st = {c["type"]: c["status"] for c in n.get("status", {}).get("conditions", [])}
        taints = ",".join(f'{t["key"]}:{t["effect"]}' for t in n.get("spec", {}).get("taints", []) or []) or "-"
        lab = n["metadata"].get("labels", {})
        ip = next((a["address"] for a in n.get("status", {}).get("addresses", []) if a["type"] == "InternalIP"), "-")
        print(n["metadata"]["name"], st.get("Ready", "?"), taints, lab.get(ETQ, "-"), ip)

def pods():
    for p in cargar().get("items", []):
        s = p.get("status", {})
        ready = any(c["type"] == "Ready" and c["status"] == "True" for c in s.get("conditions", []) or [])
        rest = sum(c.get("restartCount", 0) for c in s.get("containerStatuses", []) or [])
        print(p["metadata"]["name"], p["spec"].get("nodeName") or "-", s.get("phase", "?"),
              1 if ready else 0, 1 if p["metadata"].get("deletionTimestamp") else 0,
              s.get("podIP") or "-", rest, p["metadata"].get("creationTimestamp", "-"))

def eps():
    for sl in cargar().get("items", []):
        for e in sl.get("endpoints", []) or []:
            ready = (e.get("conditions") or {}).get("ready")
            for ip in e.get("addresses", []):
                print(ip, 1 if ready else 0, e.get("nodeName", "-"), (e.get("targetRef") or {}).get("name", "-"))

def tol():
    p = cargar()
    out = [f'{t.get("key","*")}={t.get("tolerationSeconds","sin_límite")}' for t in p["spec"].get("tolerations", []) or []
           if t.get("effect") == "NoExecute"]
    print(" ".join(out) or "-")

def kit(web, cli, ns, etq):
    import yaml
    res = []
    R = lambda e, m: res.append(f"{e}\t{m}")
    try:
        dw = [d for d in yaml.safe_load_all(open(web)) if d]
        dc = [d for d in yaml.safe_load_all(open(cli)) if d]
    except Exception as ex:
        R("KO", f"El kit no es YAML válido: {ex}"); print("\n".join(res)); return
    by = lambda docs, k, n: next((d for d in docs if d.get("kind") == k and d["metadata"].get("name") == n), None)
    dep, svc = by(dw, "Deployment", "web"), by(dw, "Service", "web")
    if not dep: R("KO", "h04-web.yaml no contiene el Deployment 'web'")
    if not svc: R("KO", "h04-web.yaml no contiene el Service 'web'")
    if dep:
        dns = dep["metadata"].get("namespace")
        R("OK" if dns == ns else "KO", f"Deployment web en el namespace {dns} (esperado {ns})")
        rep = dep["spec"].get("replicas")
        R("OK" if rep == 3 else "KO", f"Réplicas: {rep} (esperadas 3)")
        tpl = dep["spec"]["template"]; ps = tpl["spec"]
        lab = tpl["metadata"].get("labels", {})
        R("OK" if lab.get("app") == "h04-web" else "KO", f"Pods con la etiqueta app={lab.get('app')} (esperada h04-web)")
        aff = ps.get("affinity", {}) or {}
        anti = (aff.get("podAntiAffinity") or {}).get("requiredDuringSchedulingIgnoredDuringExecution") or []
        anti_ok = any(t.get("topologyKey") == "kubernetes.io/hostname" for t in anti)
        R("OK" if anti_ok else "KO", "Anti-afinidad OBLIGATORIA por nodo (kubernetes.io/hostname)" if anti_ok
          else "Falta anti-afinidad obligatoria por nodo: dos réplicas podrían caer en el mismo PC")
        sel = (ps.get("nodeSelector") or {}).get(etq)
        na = json.dumps(aff.get("nodeAffinity") or {})
        R("OK" if (sel or etq in na) else "KO", f"Destinos limitados por la etiqueta de nodo {etq}")
        cs = ps.get("containers", [])
        rp = all(c.get("readinessProbe") for c in cs)
        R("OK" if rp else "AVISO", "readinessProbe en el contenedor web" if rp else "Sin readinessProbe: el Service podría enviar tráfico a un pod que aún no responde")
        env = json.dumps([c.get("env", []) for c in cs])
        R("OK" if "spec.nodeName" in env and "metadata.name" in env else "AVISO", "La respuesta incluye pod y nodo (Downward API: metadata.name y spec.nodeName)")
        tol_ = [t for t in ps.get("tolerations", []) or [] if t.get("effect") == "NoExecute"]
        R("INFO", "El manifiesto no fija tolerancias NoExecute: se aplican las de por defecto (300 s)" if not tol_
          else "El manifiesto fija tolerancias NoExecute propias: " + ", ".join(f'{t.get("key")}={t.get("tolerationSeconds")}' for t in tol_))
        for c in cs: R("IMG", f'{c["image"]}\tweb')
    if svc:
        R("OK" if (svc["spec"].get("selector") or {}).get("app") == "h04-web" else "KO", "El Service web selecciona app=h04-web")
        t = svc["spec"].get("type", "ClusterIP")
        R("OK" if t == "ClusterIP" else "KO", f"Service de tipo {t} (el enunciado pide ClusterIP, sin publicación externa)")
    pod = by(dc, "Pod", "cliente")
    if not pod: R("KO", "h04-cliente.yaml no contiene el Pod 'cliente'")
    else:
        txt = open(cli).read()
        R("OK" if "__CP1__" in txt else "KO", "El cliente tiene el marcador __CP1__ (se sustituye por gN-cp1)")
        R("OK" if pod["metadata"].get("namespace") == ns else "KO", f"Cliente en el namespace {pod['metadata'].get('namespace')}")
        R("OK" if "http://web" in txt else "AVISO", "El cliente pide por el nombre del Service (http://web)")
        for c in pod["spec"].get("containers", []): R("IMG", f'{c["image"]}\tcliente')
    for d in dw + dc:
        if d.get("kind") in ("PersistentVolumeClaim", "Ingress", "NetworkPolicy", "CiliumNetworkPolicy") or \
           (d.get("kind") == "Service" and d["spec"].get("type") in ("NodePort", "LoadBalancer")):
            R("KO", f"El kit incluye {d['kind']} {d['metadata'].get('name')}: fuera del alcance del hito")
    print("\n".join(res))

def peticiones(fich, marcas):
    """Cada línea del cliente empieza por la hora UTC ISO; contiene nodo=... o ERROR."""
    T = [m for m in marcas if m and m != "-"]
    tramos = ["antes de T1", "T1-T2", "T2-T3", "después de T3"][:len(T) + 1]
    cnt = collections.OrderedDict((t, collections.Counter()) for t in tramos)
    total = collections.Counter(); primero = ultimo = None; errores = []
    for l in open(fich, errors="replace"):
        l = l.strip()
        if not l: continue
        ts = l.split()[0]
        i = sum(1 for m in T if ts >= m)
        tr = tramos[min(i, len(tramos) - 1)]
        if "ERROR" in l: k = "ERROR"; errores.append(l)
        elif "nodo=" in l: k = l.split("nodo=")[1].split()[0]
        else: k = "otra"
        cnt[tr][k] += 1; total[k] += 1
        primero = primero or ts; ultimo = ts
    print(f"Peticiones registradas: {sum(total.values())}  (de {primero} a {ultimo})")
    print(f"{'TRAMO':<15} {'TOTAL':>5} {'ERROR':>5}  RESPUESTAS POR NODO")
    for tr, c in cnt.items():
        nod = " ".join(f"{k}={v}" for k, v in sorted(c.items()) if k not in ("ERROR",))
        print(f"{tr:<15} {sum(c.values()):>5} {c['ERROR']:>5}  {nod or '-'}")
    if errores:
        print("Primeros errores observados:"); [print("  " + e) for e in errores[:5]]
    else:
        print("No se observaron errores en las peticiones registradas.")

if __name__ == "__main__":
    a = sys.argv[1:]
    ETQ = "smartriberia/h04-web"
    if not a: print(__doc__); sys.exit(1)
    if a[0] == "kit": ETQ = a[4]; kit(a[1], a[2], a[3], a[4])
    elif a[0] == "peticiones": peticiones(a[1], a[2:])
    else: {"nodos": nodos, "pods": pods, "eps": eps, "tol": tol}[a[0]]()
