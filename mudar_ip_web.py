#!/usr/bin/env python3
"""Mudar IP - interface gráfica no navegador (sem tkinter, sem instalar nada).

Roda um servidor local (só em 127.0.0.1) e abre a página no navegador.
Windows: usa netsh (execute como Administrador).
Linux:   usa nmcli, connmanctl ou o comando 'ip' (execute como root).
Duas placas wifi ao mesmo tempo: cada uma com sua rede, IP e prioridade (metric).
"""
import ipaddress
import json
import os
import platform
import re
import secrets
import shutil
import subprocess
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

SISTEMA = platform.system()
HOST, PORT = "127.0.0.1", 8765
TOKEN = secrets.token_hex(16)
MODOS = {}  # modo aplicado nesta sessão, por interface


def executar(cmd, tolerar=False):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 and not tolerar:
        raise RuntimeError((r.stderr or r.stdout).strip() or "Erro desconhecido")
    return r.stdout


def tem(cmd):
    return SISTEMA != "Windows" and shutil.which(cmd) is not None


def tem_nmcli():
    return tem("nmcli")


def listar_interfaces():
    itens = []
    if SISTEMA == "Windows":
        saida = executar(["netsh", "interface", "show", "interface"])
        for linha in saida.splitlines()[3:]:
            partes = linha.split(None, 3)
            if len(partes) == 4:
                itens.append({"label": partes[3], "id": partes[3], "dev": partes[3]})
    elif tem_nmcli():
        saida = executar(["nmcli", "-t", "-f", "NAME,DEVICE", "con", "show", "--active"])
        for linha in saida.splitlines():
            nome, _, disp = linha.rpartition(":")
            nome = nome.replace("\\:", ":")
            if disp:
                itens.append({"label": f"{disp} ({nome})", "id": nome, "dev": disp})
        ativos = {i["dev"] for i in itens}
        for linha in executar(["nmcli", "-t", "-f", "DEVICE,TYPE", "dev"], True).splitlines():
            disp, _, tipo = linha.partition(":")
            if tipo == "wifi" and disp not in ativos:
                itens.append({"label": f"{disp} (sem conexão)", "id": disp, "dev": disp})
    else:
        saida = executar(["ip", "-o", "link", "show"])
        for linha in saida.splitlines():
            partes = linha.split(":")
            if len(partes) > 1:
                disp = partes[1].strip().split("@")[0]
                if disp != "lo":
                    itens.append({"label": disp, "id": disp, "dev": disp})
    return itens


def modo_atual(dev, ident):
    """Descobre se a interface está em 'dhcp' ou 'manual' ('' se não souber)."""
    if dev in MODOS:
        return MODOS[dev]
    try:
        if SISTEMA == "Windows":
            saida = executar(["netsh", "interface", "ip", "show", "config", f"name={ident}"], True)
            for linha in saida.splitlines():
                if "dhcp" in linha.lower():
                    v = linha.split(":")[-1].strip().lower()
                    return "dhcp" if v in ("yes", "sim") else "manual"
            return ""
        if tem_nmcli():
            m = executar(["nmcli", "-g", "ipv4.method", "con", "show", ident], True).strip()
            return "dhcp" if m == "auto" else "manual" if m == "manual" else ""
        if tem("connmanctl"):
            svc = servico_connman(dev)
            if svc:
                t = executar(["connmanctl", "services", svc], True)
                m = (re.search(r"IPv4\.Configuration = \[ Method=(\w+)", t)
                     or re.search(r"IPv4 = \[ Method=(\w+)", t))
                if m:
                    return "dhcp" if m.group(1) == "dhcp" else "manual"
        linha = executar(["ip", "-4", "-o", "addr", "show", "dev", dev], True)
        if linha.strip():
            return "dhcp" if "dynamic" in linha else "manual"
    except Exception:
        pass
    return ""


def config_atual(dev, ident=""):
    """Lê IP, prefixo, gateway e DNS atuais (Linux)."""
    r = {"ip": "", "mascara": "", "gateway": "", "dns1": "", "dns2": "",
         "modo": modo_atual(dev, ident or dev), "metric": metric_atual(dev)}
    if SISTEMA == "Windows":
        return r
    try:
        m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)/(\d+)",
                      executar(["ip", "-4", "-o", "addr", "show", "dev", dev], True))
        if m:
            r["ip"], r["mascara"] = m.group(1), m.group(2)
        m = re.search(r"default via (\d+\.\d+\.\d+\.\d+)",
                      executar(["ip", "-4", "route", "show", "default", "dev", dev], True))
        if m:
            r["gateway"] = m.group(1)
        with open("/etc/resolv.conf") as f:
            dns = re.findall(r"^nameserver\s+(\d+\.\d+\.\d+\.\d+)", f.read(), re.M)
        if dns:
            r["dns1"] = dns[0]
        if len(dns) > 1:
            r["dns2"] = dns[1]
    except Exception:
        pass
    return r


def mascara_para_prefixo(txt):
    txt = txt.strip()
    if txt.isdigit():
        p = int(txt)
        if not 0 <= p <= 32:
            raise ValueError
        return p
    return ipaddress.IPv4Network(f"0.0.0.0/{txt}").prefixlen


def metric_padrao(dev):
    """wlan1 -> 101, wlan2 -> 102... (números diferentes para cada placa)."""
    m = re.search(r"(\d+)$", dev)
    return str(100 + int(m.group(1))) if m else "100"


def metric_atual(dev):
    if SISTEMA == "Windows":
        return ""
    try:
        t = executar(["ip", "-4", "route", "show", "default", "dev", dev], True)
    except Exception:
        return ""
    m = re.search(r"metric (\d+)", t)
    if m:
        return m.group(1)
    return "0" if t.strip() else ""


def ajustar_metric(dev, metric):
    """Linux sem nmcli: recria a rota padrão SÓ desta placa com a prioridade pedida,
    sem apagar a rota padrão das outras placas."""
    if not metric or SISTEMA == "Windows" or tem_nmcli():
        return
    for _ in range(10):
        t = executar(["ip", "-4", "route", "show", "default", "dev", dev], True)
        m = re.search(r"default via (\d+\.\d+\.\d+\.\d+)", t)
        if m:
            if metric_atual(dev) != str(metric):
                executar(["ip", "route", "del", "default", "dev", dev], True)
                executar(["ip", "route", "add", "default", "via", m.group(1),
                          "dev", dev, "metric", str(metric)])
            return
        time.sleep(1)


def metric_windows(ident, metric):
    if SISTEMA == "Windows" and metric:
        executar(["netsh", "interface", "ipv4", "set", "interface",
                  f"name={ident}", f"metric={metric}"])


def mac_de(dev):
    try:
        with open(f"/sys/class/net/{dev}/address") as f:
            return f.read().strip().replace(":", "").lower()
    except Exception:
        return ""


def ssid_atual(dev):
    """Nome da rede wifi em que a placa já está conectada ('' se não souber)."""
    if SISTEMA == "Windows" or not dev:
        return ""
    tentativas = []
    if tem_nmcli():
        tentativas.append(lambda: next((re.split(r"(?<!\\):", l, 1)[1].replace("\\:", ":")
            for l in executar(["nmcli", "-t", "-f", "ACTIVE,SSID", "dev", "wifi", "list",
                               "ifname", dev, "--rescan", "no"], True).splitlines()
            if l.startswith("yes:")), ""))
    if tem("iw"):
        tentativas.append(lambda: (re.search(r"SSID: (.*)", executar(["iw", "dev", dev, "link"], True)) or [None, ""])[1].strip())
    if tem("iwgetid"):
        tentativas.append(lambda: executar(["iwgetid", "-r", dev], True).strip())
    if tem("wpa_cli"):
        tentativas.append(lambda: (re.search(r"^ssid=(.*)$", executar(["wpa_cli", "-i", dev, "status"], True), re.M) or [None, ""])[1].strip())
    if tem("connmanctl"):
        def cm():
            mac = mac_de(dev)
            for l in executar(["connmanctl", "services"], True).splitlines():
                p = l.split()
                if l.startswith("*A") and p and p[-1].startswith("wifi_") and (not mac or mac in p[-1].lower()):
                    return l[4:].rsplit(None, 1)[0].strip()
            return ""
        tentativas.append(cm)
    for t in tentativas:
        try:
            r = t()
            if r:
                return r
        except Exception:
            pass
    return ""


def wpa_ok(dev):
    if not tem("wpa_cli"):
        return False
    try:
        r = subprocess.run(["wpa_cli", "-i", dev, "status"], capture_output=True, text=True, timeout=5)
    except Exception:
        return False
    return r.returncode == 0 and "wpa_state" in r.stdout


def _add(redes, ssid, sinal, seguro, sid=""):
    if not ssid:
        return
    ant = redes.get(ssid)
    if ant is None or (isinstance(sinal, int) and isinstance(ant["sinal"], int) and ant["sinal"] < sinal):
        redes[ssid] = {"ssid": ssid, "sinal": sinal, "seguro": seguro, "id": sid}


def _scan_nmcli(dev):
    redes = {}
    saida = executar(["nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY", "dev", "wifi",
                      "list", "ifname", dev, "--rescan", "yes"])
    for linha in saida.splitlines():
        p = re.split(r"(?<!\\):", linha)
        if len(p) >= 3:
            _add(redes, p[0].replace("\\:", ":"), int(p[1]) if p[1].isdigit() else 0,
                 p[2].strip() not in ("", "--"))
    return redes


def _scan_wpa(dev):
    redes = {}
    executar(["wpa_cli", "-i", dev, "scan"], True)
    time.sleep(5)
    for linha in executar(["wpa_cli", "-i", dev, "scan_results"]).splitlines():
        p = linha.split("\t")
        if len(p) >= 5:
            try:
                dbm = int(p[2])
            except ValueError:
                continue
            _add(redes, p[4].strip(), max(0, min(100, 2 * (dbm + 100))),
                 "WPA" in p[3] or "WEP" in p[3])
    return redes


def _scan_connman(dev):
    redes = {}
    executar(["connmanctl", "scan", "wifi"], True)
    mac = mac_de(dev)
    antes = -1
    for _ in range(8):
        time.sleep(1)
        redes = {}
        for linha in executar(["connmanctl", "services"], True).splitlines():
            partes = linha.split()
            if not partes or not partes[-1].startswith("wifi_"):
                continue
            sid = partes[-1]
            if mac and mac not in sid.lower():
                continue
            nome = linha[4:].rsplit(None, 1)[0].strip()
            _add(redes, nome, "", not sid.endswith("_none"), sid)
        if redes and len(redes) == antes:
            break
        antes = len(redes)
    return redes


def _scan_iw(dev):
    redes = {}
    t = executar(["iw", "dev", dev, "scan"])
    for bloco in re.split(r"(?m)^BSS ", t)[1:]:
        ms = re.search(r"^\s*SSID: (.*)$", bloco, re.M)
        sg = re.search(r"signal: (-?[\d.]+) dBm", bloco)
        if ms and sg:
            _add(redes, ms.group(1).strip(), max(0, min(100, int(2 * (float(sg.group(1)) + 100)))),
                 "RSN:" in bloco or "WPA:" in bloco)
    return redes


def redes_wifi(dev):
    if SISTEMA == "Windows":
        raise RuntimeError("Escolher a rede wifi por aqui só funciona no Linux.")
    if not dev:
        raise RuntimeError("Escolha uma interface.")
    metodos = []
    if tem_nmcli():
        metodos.append(("nmcli", _scan_nmcli))
    if wpa_ok(dev):
        metodos.append(("wpa_cli", _scan_wpa))
    if tem("connmanctl"):
        metodos.append(("connmanctl", _scan_connman))
    if tem("iw"):
        metodos.append(("iw", _scan_iw))
    if not metodos:
        raise RuntimeError("Não achei nmcli, wpa_cli, connmanctl nem iw para procurar redes wifi.")
    erros = []
    for nome, f in metodos:
        try:
            redes = f(dev)
        except Exception as e:
            erros.append(f"{nome}: {e}")
            continue
        if redes:
            return sorted(redes.values(), key=lambda r: -(r["sinal"] if isinstance(r["sinal"], int) else 0))
        erros.append(f"{nome}: nenhuma rede encontrada")
    raise RuntimeError(" | ".join(erros) + f"\n(a placa {dev} existe e está ligada?)")


def conectar_wifi(dev, ssid, senha, sid=""):
    """Conecta a placa 'dev' na rede 'ssid' sem derrubar outras interfaces."""
    if SISTEMA == "Windows":
        raise RuntimeError("Escolher a rede wifi por aqui só funciona no Linux.")
    if not dev or not ssid:
        raise RuntimeError("Escolha a interface e a rede.")
    if tem_nmcli():
        cmd = ["nmcli", "dev", "wifi", "connect", ssid, "ifname", dev]
        if senha:
            cmd += ["password", senha]
        executar(cmd)
        return f"{dev} conectada em {ssid}."
    if wpa_ok(dev):
        def wpa(*a):
            t = executar(["wpa_cli", "-i", dev] + list(a)).strip()
            if t.splitlines()[-1:] == ["FAIL"]:
                raise RuntimeError(f"O wpa_cli recusou o comando '{a[0]}' (senha com 8 a 63 caracteres?).")
            return t
        n = wpa("add_network").splitlines()[-1].strip()
        wpa("set_network", n, "ssid", f'"{ssid}"')
        if senha:
            wpa("set_network", n, "psk", f'"{senha}"')
        else:
            wpa("set_network", n, "key_mgmt", "NONE")
        wpa("select_network", n)
        executar(["wpa_cli", "-i", dev, "save_config"], True)
        return f"{dev} conectando em {ssid}. Agora clique em Aplicar para pegar o IP."
    if tem("connmanctl"):
        if not sid:
            raise RuntimeError("Clique em Buscar e escolha uma rede da lista.")
        if senha:
            pasta = "/var/lib/connman"
            if not os.path.isdir(pasta):
                raise RuntimeError(f"Pasta {pasta} não existe; não consegui gravar a senha.")
            nome = re.sub(r"[^A-Za-z0-9_]", "_", f"{dev}_{ssid}")
            caminho = f"{pasta}/mudarip_{nome}.config"
            with open(caminho, "w") as f:
                f.write(f"[service_mudarip_{nome}]\nType = wifi\nName = {ssid}\nPassphrase = {senha}\n")
            os.chmod(caminho, 0o600)
            time.sleep(3)
        executar(["connmanctl", "connect", sid])
        return f"{dev} conectada em {ssid}."
    raise RuntimeError("Não achei nmcli, wpa_cli nem connmanctl para conectar no wifi.")


def reconectar(ident, dev, modo):
    if SISTEMA == "Windows":
        executar(["netsh", "interface", "set", "interface", f"name={ident}", "admin=disabled"], True)
        time.sleep(2)
        executar(["netsh", "interface", "set", "interface", f"name={ident}", "admin=enabled"], True)
    elif tem_nmcli():
        executar(["nmcli", "con", "down", ident], True)
        time.sleep(1)
        executar(["nmcli", "con", "up", ident])
    elif tem("connmanctl") and modo == "dhcp":
        svc = servico_connman(dev)
        if svc:
            executar(["connmanctl", "disconnect", svc], True)
            time.sleep(2)
            executar(["connmanctl", "connect", svc], True)


def esperar_conexao(dev, gw=""):
    flag = ["-n", "1", "-w", "2000"] if SISTEMA == "Windows" else ["-c", "1", "-W", "2"]
    try:
        for _ in range(6):
            alvo = gw or config_atual(dev).get("gateway") or "8.8.8.8"
            if subprocess.run(["ping"] + flag + [alvo], capture_output=True).returncode == 0:
                return True
            time.sleep(2)
    except FileNotFoundError:
        return None
    return False


def mensagem_final(dev, gw, reconectou):
    if not reconectou:
        return "Configuração aplicada com sucesso."
    ok = esperar_conexao(dev, gw)
    if ok is True:
        return "Reconectado: conexão funcionando."
    if ok is None:
        return "Reconectado."
    return ("Aplicado e reconectado, mas a rede não respondeu. "
            "Confira IP, máscara e gateway, ou volte para o automático.")


def aplicar(d):
    ident = d["interface"]
    dev = d.get("dev", ident)
    if not dev:
        raise RuntimeError("Escolha uma interface válida.")
    rec = bool(d.get("reconectar"))
    metric = str(d.get("metric", "")).strip()
    if metric and not (metric.isdigit() and 0 < int(metric) <= 9999):
        raise RuntimeError("A prioridade (metric) deve ser um número de 1 a 9999.")
    if not metric and SISTEMA != "Windows" and not tem_nmcli():
        metric = metric_padrao(dev)
    if d["modo"] == "dhcp":
        aplicar_dhcp(ident, dev, metric)
        MODOS[dev] = "dhcp"
        if rec:
            reconectar(ident, dev, "dhcp")
        ajustar_metric(dev, metric)
        return mensagem_final(dev, "", rec)
    ip = d["ip"].strip()
    gw = d.get("gateway", "").strip()
    dns = [x.strip() for x in (d.get("dns1", ""), d.get("dns2", "")) if x.strip()]
    ipaddress.IPv4Address(ip)
    if gw:
        ipaddress.IPv4Address(gw)
    for x in dns:
        ipaddress.IPv4Address(x)
    prefixo = mascara_para_prefixo(d["mascara"])
    if gw and ipaddress.IPv4Address(gw) not in ipaddress.IPv4Network(f"{ip}/{prefixo}", strict=False):
        raise RuntimeError("O gateway não está na mesma rede do IP. "
                           "Confira o IP, a máscara e o gateway.")
    aplicar_estatico(ident, dev, ip, prefixo, gw, dns, rec, metric)
    MODOS[dev] = "manual"
    if rec and tem_nmcli():
        reconectar(ident, dev, "manual")
    ajustar_metric(dev, metric)
    return mensagem_final(dev, gw, rec)


def servico_connman(dev):
    prefixo = "wifi_" if dev.startswith("wl") else "ethernet_"
    try:
        with open(f"/sys/class/net/{dev}/address") as f:
            mac = f.read().strip().replace(":", "").lower()
    except Exception:
        mac = ""
    achados = []
    for linha in executar(["connmanctl", "services"], True).splitlines():
        partes = linha.split()
        if partes and partes[-1].startswith(prefixo) and (not mac or mac in partes[-1].lower()):
            achados.append((linha.lstrip().startswith("*"), partes[-1]))
    achados.sort(reverse=True)
    return achados[0][1] if achados else None


def aplicar_dhcp(ident, dev, metric=""):
    if SISTEMA == "Windows":
        executar(["netsh", "interface", "ip", "set", "address", f"name={ident}", "source=dhcp"])
        executar(["netsh", "interface", "ip", "set", "dns", f"name={ident}", "source=dhcp"])
        metric_windows(ident, metric)
        return
    if tem_nmcli() and ident:
        executar(["nmcli", "con", "mod", ident, "ipv4.method", "auto",
                  "ipv4.addresses", "", "ipv4.gateway", "", "ipv4.dns", "",
                  "ipv4.route-metric", metric or "-1"])
        executar(["nmcli", "con", "up", ident])
        return
    if tem("connmanctl"):
        svc = servico_connman(dev)
        if svc:
            executar(["connmanctl", "config", svc, "--ipv4", "dhcp"])
            return
    executar(["ip", "addr", "flush", "dev", dev])
    executar(["ip", "link", "set", dev, "up"])
    if tem("dhcpcd"):
        executar(["dhcpcd", "-n", dev], True)
        executar(["dhcpcd"] + (["-m", metric] if metric else []) + [dev])
    elif tem("dhclient"):
        executar(["dhclient", "-r", dev], True)
        executar(["dhclient", dev])
    elif tem("udhcpc"):
        executar(["udhcpc", "-i", dev, "-n", "-q"])
    else:
        raise RuntimeError("Este sistema não tem nenhum programa de DHCP "
                           "(nmcli, connmanctl, dhcpcd, dhclient ou udhcpc).")


def aplicar_estatico(ident, dev, ip, prefixo, gw, dns, reconectar=False, metric=""):
    if SISTEMA == "Windows":
        mascara = str(ipaddress.IPv4Network(f"0.0.0.0/{prefixo}").netmask)
        cmd = ["netsh", "interface", "ip", "set", "address", f"name={ident}", "static", ip, mascara]
        if gw:
            cmd.append(gw)
        executar(cmd)
        if dns:
            executar(["netsh", "interface", "ip", "set", "dns", f"name={ident}", "static", dns[0]])
            for i, x in enumerate(dns[1:], start=2):
                executar(["netsh", "interface", "ip", "add", "dns", f"name={ident}", x, f"index={i}"])
        metric_windows(ident, metric)
    elif tem_nmcli() and ident:
        executar(["nmcli", "con", "mod", ident, "ipv4.method", "manual",
                  "ipv4.addresses", f"{ip}/{prefixo}", "ipv4.gateway", gw,
                  "ipv4.dns", " ".join(dns), "ipv4.route-metric", metric or "-1"])
        executar(["nmcli", "con", "up", ident])
    else:
        executar(["ip", "link", "set", dev, "up"])
        executar(["ip", "addr", "replace", f"{ip}/{prefixo}", "dev", dev])
        if gw:
            executar(["ip", "route", "del", "default", "dev", dev], True)
            cmd = ["ip", "route", "add", "default", "via", gw, "dev", dev]
            if metric:
                cmd += ["metric", metric]
            executar(cmd)
        if dns:
            antigos = []
            try:
                with open("/etc/resolv.conf") as f:
                    antigos = re.findall(r"^nameserver\s+(\S+)", f.read(), re.M)
            except OSError:
                pass
            todos = []
            for x in dns + antigos:
                if x not in todos:
                    todos.append(x)
            with open("/etc/resolv.conf", "w") as f:
                f.write("".join(f"nameserver {x}\n" for x in todos[:4]))


PAGINA = """<!doctype html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mudar IP</title>
<style>
 body{font-family:system-ui,sans-serif;background:#f2f4f7;margin:0;display:flex;justify-content:center;padding:30px}
 .card{background:#fff;border-radius:12px;padding:24px;width:380px;box-shadow:0 2px 12px #0002}
 h1{font-size:20px;margin:0 0 16px}
 label{display:block;font-size:13px;margin:10px 0 3px;color:#444}
 input,select{width:100%;padding:8px;border:1px solid #bbb;border-radius:6px;font-size:14px;box-sizing:border-box}
 input:disabled{background:#eee}
 .modo{display:flex;gap:16px;margin:12px 0}
 .modo label{margin:0;display:flex;align-items:center;gap:5px;font-size:14px}
 .modo input{width:auto}
 button{width:100%;margin-top:18px;padding:10px;border:0;border-radius:6px;background:#2563eb;color:#fff;font-size:15px;cursor:pointer}
 button:disabled{opacity:.6}
 #msg{margin-top:12px;font-size:14px;white-space:pre-wrap}
 .ok{color:#15803d}.erro{color:#b91c1c}
 .dica{font-size:12px;color:#666;margin-top:10px}
 .sec{background:#475569}
 summary{cursor:pointer;font-size:13px;color:#2563eb;margin:12px 0 4px}
 .linha{display:flex;gap:6px}
 .linha select{flex:1}
 .linha button{width:auto;margin:0;padding:8px 12px;font-size:13px}
</style></head><body><div class="card">
<h1>Mudar IP</h1>
<label>Interface</label><select id="interface"></select>
<div id="atual" class="dica"></div>
<details id="trocar"><summary>Trocar de rede wifi (só se precisar)</summary>
<div class="linha"><select id="ssid"></select><button id="bscan" class="sec">Buscar</button></div>
<input id="senha" type="password" placeholder="Senha (vazia se a rede já foi salva antes)" style="margin-top:6px">
<button id="bwifi" class="sec" style="margin-top:8px">Conectar nesta rede</button>
</details>
<div class="modo">
 <label><input type="radio" name="modo" value="manual" checked> IP manual</label>
 <label><input type="radio" name="modo" value="dhcp"> Automático (DHCP)</label>
</div>
<div id="campos">
 <label>IP</label><input id="ip">
 <label>Máscara ou prefixo</label><input id="mascara">
 <label>Gateway (IP do roteador)</label><input id="gateway">
 <label>DNS 1</label><input id="dns1">
 <label>DNS 2</label><input id="dns2">
</div>
<label>Prioridade da internet (metric)</label><input id="metric" placeholder="ex.: 100 (número menor = preferida)">
<div class="dica">Com duas placas, use números diferentes (ex.: wlan1 = 100, wlan2 = 200). A de menor número é a principal; a outra assume se ela cair.</div>
<label style="display:flex;align-items:center;gap:6px;margin-top:14px"><input id="rec" type="checkbox" style="width:auto"> Reconectar a rede depois de aplicar</label>
<button id="btn">Aplicar</button>
<div id="msg"></div>
</div>
<script>
const TOKEN="__TOKEN__";
const H={"X-Token":TOKEN};
const $=id=>document.getElementById(id);
const msg=(t,c)=>{$("msg").textContent=t;$("msg").className=c||""};
let lista=[];let redes=[];
function modo(){return document.querySelector('input[name=modo]:checked').value}
function atualizar(){document.querySelectorAll('#campos input').forEach(i=>i.disabled=modo()==="dhcp")}
document.querySelectorAll('input[name=modo]').forEach(r=>r.onchange=atualizar);
function dev(){const i=lista[$("interface").selectedIndex];return i?i.dev:""}
async function preencher(){
  try{
    const d=await (await fetch("/atual?dev="+encodeURIComponent(dev())+"&id="+encodeURIComponent($("interface").value),{headers:H})).json();
    for(const k of ["ip","mascara","gateway","dns1","dns2","metric"]) $(k).value=d[k]||"";
    const nomes={dhcp:"Automático (DHCP)",manual:"Manual (IP fixo)"};
    const esc=t=>t.replace(/[&<>]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;"}[c]));
    $("atual").innerHTML=(d.ssid?"Rede wifi: <b>"+esc(d.ssid)+"</b><br>":"")+(d.modo?"Modo atual: <b>"+nomes[d.modo]+"</b>":"Modo atual: não foi possível detectar");
    $("trocar").open=(!d.ip&&!d.ssid);
    if(d.modo){document.querySelector('input[name=modo][value='+d.modo+']').checked=true;atualizar()}
  }catch(e){}
}
function limparRedes(){redes=[];$("ssid").innerHTML="";$("senha").value="";
  const o=document.createElement("option");o.textContent="(clique em Buscar)";$("ssid").appendChild(o)}
$("interface").onchange=()=>{limparRedes();msg("");preencher()};
async function carregar(manter){
  const d=await (await fetch("/interfaces",{headers:H})).json();
  if(d.erro){msg(d.erro,"erro");return}
  lista=d.interfaces;$("interface").innerHTML="";limparRedes();
  lista.forEach(i=>{const o=document.createElement("option");o.value=i.id;o.textContent=i.label;$("interface").appendChild(o)});
  const k=lista.findIndex(i=>i.dev===manter);
  if(k>=0)$("interface").selectedIndex=k;
  preencher();
}
carregar("").catch(e=>msg("Falha ao listar interfaces: "+e,"erro"));
$("bscan").onclick=async()=>{
  $("bscan").disabled=true;msg("Procurando redes em "+dev()+"...");
  try{
    const d=await (await fetch("/redes?dev="+encodeURIComponent(dev()),{headers:H})).json();
    if(d.erro){msg(d.erro,"erro")}else{
      redes=d.redes;$("ssid").innerHTML="";
      redes.forEach(r=>{const o=document.createElement("option");
        o.textContent=r.ssid+(r.sinal!==""?"  ("+r.sinal+"%)":"")+(r.seguro?"  [senha]":"");$("ssid").appendChild(o)});
      msg(redes.length+" rede(s) encontrada(s).","ok");
    }
  }catch(e){msg("Erro: "+e,"erro")}
  $("bscan").disabled=false;
};
$("bwifi").onclick=async()=>{
  const r=redes[$("ssid").selectedIndex];
  if(!r){msg("Clique em Buscar e escolha uma rede.","erro");return}
  const d0=dev();
  $("bwifi").disabled=true;msg("Conectando em "+r.ssid+"...");
  try{
    const x=await fetch("/wifi",{method:"POST",headers:{...H,"Content-Type":"application/json"},
      body:JSON.stringify({dev:d0,ssid:r.ssid,id:r.id||"",senha:$("senha").value})});
    const d=await x.json();
    if(d.ok){msg(d.info,"ok");$("senha").value="";setTimeout(()=>carregar(d0),3000)}else msg(d.erro,"erro");
  }catch(e){msg("Erro: "+e,"erro")}
  $("bwifi").disabled=false;
};
$("btn").onclick=async()=>{
  $("btn").disabled=true;msg("Aplicando...");
  const corpo={interface:$("interface").value,dev:dev(),modo:modo(),ip:$("ip").value,mascara:$("mascara").value,
    reconectar:$("rec").checked,gateway:$("gateway").value,dns1:$("dns1").value,dns2:$("dns2").value,metric:$("metric").value};
  try{
    const r=await fetch("/aplicar",{method:"POST",headers:{...H,"Content-Type":"application/json"},body:JSON.stringify(corpo)});
    const d=await r.json();
    if(d.ok){msg(d.info||"Configuração aplicada com sucesso.","ok");setTimeout(preencher,1500)}else msg(d.erro,"erro");
  }catch(e){msg("Erro: "+e,"erro")}
  $("btn").disabled=false;
};
</script></body></html>"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def responder(self, codigo, corpo, tipo="application/json"):
        dados = corpo.encode("utf-8")
        self.send_response(codigo)
        self.send_header("Content-Type", f"{tipo}; charset=utf-8")
        self.send_header("Content-Length", str(len(dados)))
        self.end_headers()
        self.wfile.write(dados)

    def host_ok(self):
        return self.headers.get("Host", "") in (f"{HOST}:{PORT}", f"localhost:{PORT}")

    def do_GET(self):
        if not self.host_ok():
            return self.responder(403, "{}")
        url = urlparse(self.path)
        if url.path == "/":
            return self.responder(200, PAGINA.replace("__TOKEN__", TOKEN), "text/html")
        if self.headers.get("X-Token") != TOKEN:
            return self.responder(403, "{}")
        if url.path == "/interfaces":
            try:
                return self.responder(200, json.dumps({"interfaces": listar_interfaces()}))
            except Exception as e:
                return self.responder(200, json.dumps({"erro": f"Não foi possível listar as interfaces: {e}"}))
        if url.path == "/atual":
            q = parse_qs(url.query)
            dev = q.get("dev", [""])[0]
            ident = q.get("id", [""])[0]
            cfg = config_atual(dev, ident)
            cfg["ssid"] = ssid_atual(dev)
            return self.responder(200, json.dumps(cfg))
        if url.path == "/redes":
            q = parse_qs(url.query)
            try:
                return self.responder(200, json.dumps({"redes": redes_wifi(q.get("dev", [""])[0])}))
            except Exception as e:
                return self.responder(200, json.dumps({"erro": f"Não foi possível procurar redes: {e}"}))
        self.responder(404, "{}")

    def do_POST(self):
        if not self.host_ok() or self.headers.get("X-Token") != TOKEN or self.path not in ("/aplicar", "/wifi"):
            return self.responder(403, "{}")
        try:
            tam = int(self.headers.get("Content-Length", 0))
            dados = json.loads(self.rfile.read(tam))
            if self.path == "/wifi":
                info = conectar_wifi(dados.get("dev", ""), dados.get("ssid", ""),
                                     dados.get("senha", ""), dados.get("id", ""))
            else:
                info = aplicar(dados)
            self.responder(200, json.dumps({"ok": True, "info": info}))
        except ValueError:
            self.responder(200, json.dumps({"erro": "IP, máscara, gateway ou DNS inválido."}))
        except Exception as e:
            dica = "\n\nExecute o programa como Administrador." if SISTEMA == "Windows" else \
                   "\n\nTente executar com sudo/root."
            self.responder(200, json.dumps({"erro": f"{e}{dica}"}))


if __name__ == "__main__":
    servidor = HTTPServer((HOST, PORT), Handler)
    url = f"http://{HOST}:{PORT}/"
    print(f"Mudar IP rodando em {url}  (Ctrl+C para sair)")
    threading.Timer(0.8, lambda: webbrowser.open(url)).start()
    try:
        servidor.serve_forever()
    except KeyboardInterrupt:
        pass