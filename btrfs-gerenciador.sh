#!/bin/bash
# Gerenciador btrfs. Janelas yad; sem yad usa zenity; depois xmessage; depois um painel HTML.
# Coloque em /userdata/roms/aplicativos/ (ou onde ficam seus .sh) e execute.

export DISPLAY="${DISPLAY:-:0.0}"
# Mantém o cursor do mouse sempre visível enquanto este script estiver rodando.
# O laço termina sozinho quando o script (pid $$) termina.
mostrar_cursor_sempre() {
    command -v unclutter-remote >/dev/null 2>&1 || return 0
    local pai=$$
    (
        while kill -0 "$pai" 2>/dev/null; do
            unclutter-remote -s >/dev/null 2>&1
            sleep 2
        done
    ) >/dev/null 2>&1 &
}

# O yad precisa de locale UTF-8; sem isso ele recusa os textos com acento
# e a janela nem abre (acontece quando o sistema inicia o script com locale "C").
if ! locale charmap 2>/dev/null | grep -qi 'utf-*8'; then
    for l in C.UTF-8 en_US.UTF-8 pt_BR.UTF-8; do
        if LC_ALL=$l locale charmap 2>/dev/null | grep -qi 'utf-*8'; then
            export LC_ALL=$l LANG=$l
            break
        fi
    done
    case "${LC_ALL:-}" in
        *[Uu][Tt][Ff]*) ;;
        *) export LC_ALL=C.UTF-8 LANG=C.UTF-8 ;;
    esac
fi
TITULO="Gerenciador btrfs"
W=780
H=520

# =====================================================================
# INTERFACE EM TRÊS NÍVEIS (escolhida sozinha, na ordem):
#   1) yad       janelas completas (o que você já usava)
#   2) zenity    janelas GTK simples; formulários e andamento viram janelas em sequência (sem yad)
#   3) xmessage  janelas simples com botões numerados (sem yad e sem zenity)
#   4) HTML      painel no navegador, servido por python3 (sem nenhum dos anteriores)
# Para forçar um nível:  BTRFS_UI=yad|zenity|xmessage|html  bash este-script.sh
#   BTRFS_UI_LAN=1          (HTML) deixa abrir de outro aparelho da rede, pelo endereço mostrado
#   BTRFS_UI_NAVEGADOR=cmd  (HTML) navegador a usar (por padrão procura sozinho)
#   BTRFS_UI_ASCII=1        (xmessage) tira os acentos, se a fonte do xmessage não mostrar
# =====================================================================
SELF=$(readlink -f "$0")
: "${W:=780}" "${H:=520}"
UI=""; UI_DIR=""; UI_DONO=""

ui_detectar() {
    UI="${BTRFS_UI_MODO:-}"
    if [ -z "$UI" ]; then
        case "${BTRFS_UI:-auto}" in
            yad)      command -v yad >/dev/null 2>&1 && UI=yad ;;
            zenity)   command -v zenity >/dev/null 2>&1 && UI=zenity ;;
            xmessage) command -v xmessage >/dev/null 2>&1 && UI=xmessage ;;
            html)     command -v python3 >/dev/null 2>&1 && UI=html ;;
        esac
        if [ -z "$UI" ]; then
            if command -v yad >/dev/null 2>&1; then UI=yad
            elif command -v zenity >/dev/null 2>&1; then UI=zenity
            elif command -v xmessage >/dev/null 2>&1; then UI=xmessage
            elif command -v python3 >/dev/null 2>&1; then UI=html
            fi
        fi
        [ -n "$UI" ] || { echo "Nenhuma interface disponível: instale yad, zenity, xmessage ou python3." >&2; exit 1; }
        export BTRFS_UI_MODO="$UI"
    fi
    # Quem recebeu BTRFS_UI_DIR é um processo filho (iniciado pela página): não é dono da pasta.
    if [ -n "${BTRFS_UI_DIR:-}" ]; then UI_DIR="$BTRFS_UI_DIR"; UI_DONO=""
    else UI_DIR="/tmp/btrfs_ui.$$"; UI_DONO=1; fi
    trap ui_limpar EXIT
}

ui_limpar() {
    [ -n "$UI_DONO" ] && [ -n "$UI_DIR" ] || return 0
    if [ -s "$UI_DIR/servidor.pid" ]; then
        : > "$UI_DIR/fim"; sleep 1.2
        kill "$(cat "$UI_DIR/servidor.pid")" 2>/dev/null
    fi
    rm -rf "$UI_DIR"
}

# ---------------------------------------------------------------- textos
ui_plano() {    # marcação do yad -> texto simples
    printf '%s' "$1" | sed -e 's/\\n/\n/g' -e 's/<[^>]*>//g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g'
}

# ================================================================= zenity
ui_zt() { printf '%s' "$1" | sed 's/\\n/\n/g'; }   # \n literal -> quebra de linha (a marcação <b> o zenity entende)

# Formulário em sequência: lista os campos; "Editar" muda o campo escolhido; o botão extra confirma.
ui_zen_form() {   # ui_zen_form <titulo> <texto> campos...   (campo = TIPO|rótulo|valor)
    local titulo="$1" texto="$2"; shift 2
    local n=$# c t r v i rc out disp novo
    local tipos=() rots=() vals=() opcs=() rows=() opc=()
    for c in "$@"; do
        IFS='|' read -r t r v <<< "$c"
        tipos+=("$t"); rots+=("$r"); opcs+=("$v")
        if [ "$t" = CB ]; then vals+=("${v%%!*}"); else vals+=("$v"); fi
    done
    while true; do
        rows=()
        for (( i = 0; i < n; i++ )); do
            if [ "${tipos[i]}" = CHK ]; then disp="[ ]"; [ "${vals[i]}" = TRUE ] && disp="[x]"
            else disp="${vals[i]:-(vazio)}"; fi
            rows+=("$(( i + 1 ))" "${rots[i]}" "$disp")
        done
        out=$(zenity --list --title="$titulo" --text="$(ui_zt "$texto")"$'\n\n'"Escolha um campo e clique em Editar (caixas: clique para ligar/desligar)." \
            --column=n --column=Campo --column=Valor "${rows[@]}" --hide-column=1 --print-column=1 --separator="" \
            --width="${UI_W:-760}" --height="${UI_H:-420}" --ok-label=Editar --cancel-label="${UI_NAO:-Voltar}" \
            --extra-button="${UI_SIM:-Continuar}" 2>/dev/null)
        rc=$?
        if [ "$out" = "${UI_SIM:-Continuar}" ]; then printf '%s|' "${vals[@]}"; echo; return 0; fi
        [ "$rc" -eq 0 ] && [ -n "$out" ] || return 1
        i=$(( out - 1 ))
        case "${tipos[i]}" in
            CHK) if [ "${vals[i]}" = TRUE ]; then vals[i]=FALSE; else vals[i]=TRUE; fi ;;
            CB)  IFS='!' read -ra opc <<< "${opcs[i]}"
                 novo=$(zenity --list --title="$TITULO" --text="${rots[i]}" --column="Opção" "${opc[@]}" \
                     --width=760 --height=360 --ok-label=OK --cancel-label=Voltar 2>/dev/null) && vals[i]="$novo" ;;
            DIR|ENTD)
                 novo=$(zenity --file-selection --directory --title="${rots[i]}" --filename="${vals[i]%/}/" 2>/dev/null) && vals[i]="$novo" ;;
            *)   novo=$(zenity --entry --title="$titulo" --text="${rots[i]}" --entry-text="${vals[i]}" --width=620 2>/dev/null) && vals[i]="$novo" ;;
        esac
    done
}

# Andamento de uma tarefa: 11 atualizar, 12 finalizar/fechar, 13 menu, 99 tempo esgotado (atualizar sozinho)
ui_zen_ver() {   # ui_zen_ver <arquivo> <rodando:1|0>
    local lab out rc to=()
    if [ "$2" = 1 ]; then lab="Finalizar"; to=(--timeout=5); else lab="Fechar aba"; fi
    out=$(zenity --text-info --title="$TITULO" --filename="$1" --width="$W" --height="$H" \
        --ok-label="Menu" --extra-button="Atualizar" --extra-button="$lab" "${to[@]}" 2>/dev/null)
    rc=$?
    case "$out" in
        Atualizar) return 11 ;;
        "$lab")    return 12 ;;
    esac
    [ "$rc" -eq 5 ] && return 99
    return 13
}

# ================================================================ xmessage
# ui_xm <texto> <"Rótulo:código,..."> [timeout]  -> código do botão (98 = janela fechada, 99 = tempo esgotado)
ui_xm() {
    local f="$UI_DIR/xm.txt" rc t0=$SECONDS
    mkdir -p "$UI_DIR" 2>/dev/null
    if [ -n "${BTRFS_UI_ASCII:-}" ]; then
        printf '%s\n' "$1" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null | fold -s -w 110 > "$f"
    else
        printf '%s\n' "$1" | fold -s -w 110 > "$f"
    fi
    xmessage -center -title "$TITULO" ${3:+-timeout "$3"} -buttons "$2" -file "$f" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -lt 10 ]; then
        if [ -n "$3" ] && [ $(( SECONDS - t0 )) -ge $(( $3 - 1 )) ]; then rc=99; else rc=98; fi
    fi
    return "$rc"
}

# Mostra um texto longo em páginas de 30 linhas. Botões extras entram depois de Anterior/Próxima.
ui_xm_ver() {   # ui_xm_ver <texto> <"Rótulo:código,..."> [timeout]
    local linhas=() total npag pag=0 por=30 ini bt rc corpo
    mapfile -t linhas <<< "$1"
    total=${#linhas[@]}; npag=$(( (total + por - 1) / por )); [ "$npag" -ge 1 ] || npag=1
    while true; do
        ini=$(( pag * por )); bt=""
        [ "$pag" -gt 0 ] && bt+="< Anterior:91,"
        [ "$pag" -lt $(( npag - 1 )) ] && bt+="Proxima >:92,"
        bt+="$2"
        corpo=$(printf '%s\n' "${linhas[@]:ini:por}")
        [ "$npag" -gt 1 ] && corpo+=$'\n'"--- página $(( pag + 1 )) de $npag ---"
        ui_xm "$corpo" "$bt" "$3"; rc=$?
        case "$rc" in
            91) pag=$(( pag - 1 )) ;;
            92) pag=$(( pag + 1 )) ;;
            *)  return "$rc" ;;
        esac
    done
}

# Lista numerada, 6 por página. Imprime a 1ª coluna da linha escolhida.
ui_xm_lista() {  # ui_xm_lista <titulo> <texto> <"Col1|Col2"> dados...
    local texto="$2" cab="$3"; shift 3
    local cols=() dados=("$@") n total pag=0 por=6 ini fim i j v linha txt bt rc idx
    IFS='|' read -ra cols <<< "$cab"; n=${#cols[@]}; total=$(( ${#dados[@]} / n ))
    if [ "$total" -eq 0 ]; then ui_xm "$(ui_plano "$texto")"$'\n\n(nada para escolher)' "Voltar:13"; return 1; fi
    while true; do
        ini=$(( pag * por )); fim=$(( ini + por )); [ "$fim" -gt "$total" ] && fim=$total
        txt="$(ui_plano "$texto")"$'\n\n'; bt=""
        for (( i = ini; i < fim; i++ )); do
            linha=""
            for (( j = 0; j < n; j++ )); do
                [ "$j" -eq 0 ] && [ -n "${UI_HIDE1:-}" ] && continue
                v="${dados[i*n+j]}"; [ -z "${v// /}" ] && continue
                linha+="${linha:+  |  }$v"
            done
            txt+="$(( i - ini + 1 ))) $linha"$'\n'
            bt+="$(( i - ini + 1 )):$(( 20 + i - ini )),"
        done
        [ "$total" -gt "$por" ] && txt+=$'\n'"--- página $(( pag + 1 )) de $(( (total + por - 1) / por )) ---"
        [ "$pag" -gt 0 ] && bt+="< Anterior:11,"
        [ "$fim" -lt "$total" ] && bt+="Proxima >:12,"
        bt+="${UI_NAO:-Voltar}:13"
        ui_xm "$txt" "$bt"; rc=$?
        case "$rc" in
            11) pag=$(( pag - 1 )) ;;
            12) pag=$(( pag + 1 )) ;;
            2[0-9])
                idx=$(( ini + rc - 20 ))
                if [ "${UI_SIM:-}" = "Executar" ]; then
                    ui_xm "Executar esta opção?"$'\n\n'"$(( rc - 19 ))) ${dados[idx*n]}" "Executar:10,Escolher outra:11"
                    [ $? -eq 10 ] || continue
                fi
                printf '%s\n' "${dados[idx*n]}"; return 0 ;;
            *) return 1 ;;
        esac
    done
}

# Escolhe pasta (dir) ou arquivo (arq) navegando por botões.
ui_xm_navegar() {  # ui_xm_navegar <dir|arq> <início> <titulo> <texto>
    local modo="$1" cur="$2" texto="$4" f base pag=0 por=5 nomes=() eh=() total ini fim i rc txt bt sel
    [ -d "$cur" ] || cur=$(dirname "$cur")
    [ -d "$cur" ] || cur=/
    cur=$(readlink -f "$cur")
    while true; do
        base="${cur%/}"; nomes=(); eh=()
        for f in "$base"/* "$base"/.[!.]*; do
            [ -d "$f" ] && { nomes+=("${f##*/}"); eh+=(d); }
        done
        if [ "$modo" = arq ]; then
            for f in "$base"/* "$base"/.[!.]*; do
                if [ -e "$f" ] && [ ! -d "$f" ]; then nomes+=("${f##*/}"); eh+=(f); fi
            done
        fi
        total=${#nomes[@]}
        ini=$(( pag * por )); fim=$(( ini + por )); [ "$fim" -gt "$total" ] && fim=$total
        txt="$(ui_plano "$texto")"$'\n\n'"Pasta atual: $cur"$'\n\n'; bt=""
        [ "$total" -eq 0 ] && txt+="(vazia)"$'\n'
        for (( i = ini; i < fim; i++ )); do
            if [ "${eh[i]}" = d ]; then txt+="$(( i - ini + 1 ))) [pasta] ${nomes[i]}/"$'\n'
            else txt+="$(( i - ini + 1 ))) ${nomes[i]}"$'\n'; fi
            bt+="$(( i - ini + 1 )):$(( 20 + i - ini )),"
        done
        [ "$total" -gt "$por" ] && txt+=$'\n'"--- página $(( pag + 1 )) de $(( (total + por - 1) / por )) ---"
        bt+="Subir:11,"
        [ "$modo" = dir ] && bt+="Usar esta pasta:10,"
        [ "$pag" -gt 0 ] && bt+="<:12,"
        [ "$fim" -lt "$total" ] && bt+=">:13,"
        bt+="Cancelar:14"
        ui_xm "$txt" "$bt"; rc=$?
        case "$rc" in
            10) printf '%s\n' "$cur"; return 0 ;;
            11) cur=$(dirname "$cur"); pag=0 ;;
            12) pag=$(( pag - 1 )) ;;
            13) pag=$(( pag + 1 )) ;;
            2[0-9])
                i=$(( ini + rc - 20 ))
                if [ "${eh[i]}" = d ]; then cur="$base/${nomes[i]}"; pag=0
                else printf '%s\n' "$base/${nomes[i]}"; return 0; fi ;;
            *) return 1 ;;
        esac
    done
}

# Formulário por botões: cada campo vira um número (liga/desliga, escolhe, navega).
ui_xm_form() {   # ui_xm_form <texto> campos...   (campo = TIPO|rótulo|valor)
    local texto="$1"; shift
    local n=$# c t r v i rc txt bt mark sel opc=()
    local tipos=() rots=() vals=() opcs=()
    for c in "$@"; do
        IFS='|' read -r t r v <<< "$c"
        tipos+=("$t"); rots+=("$r"); opcs+=("$v")
        if [ "$t" = CB ]; then vals+=("${v%%!*}"); else vals+=("$v"); fi
    done
    while true; do
        txt="$(ui_plano "$texto")"$'\n\n'; bt=""
        for (( i = 0; i < n; i++ )); do
            case "${tipos[i]}" in
                CHK) mark="[ ]"; [ "${vals[i]}" = TRUE ] && mark="[x]"; txt+="$(( i + 1 ))) $mark ${rots[i]}"$'\n' ;;
                *)   txt+="$(( i + 1 ))) ${rots[i]}: ${vals[i]:-(vazio)}"$'\n' ;;
            esac
            bt+="$(( i + 1 )):$(( 20 + i )),"
        done
        bt+="${UI_NAO:-Voltar}:11,${UI_SIM:-Continuar}:10"
        ui_xm "$txt" "$bt"; rc=$?
        case "$rc" in
            10) printf '%s|' "${vals[@]}"; echo; return 0 ;;
            2[0-9])
                i=$(( rc - 20 ))
                case "${tipos[i]}" in
                    CHK) if [ "${vals[i]}" = TRUE ]; then vals[i]=FALSE; else vals[i]=TRUE; fi ;;
                    CB)  IFS='!' read -ra opc <<< "${opcs[i]}"
                         sel=$(UI_SIM="" UI_NAO="Voltar" ui_xm_lista "$TITULO" "${rots[i]}" "Opção" "${opc[@]}") && vals[i]="$sel" ;;
                    DIR|ENTD) sel=$(ui_xm_navegar dir "${vals[i]:-/}" "$TITULO" "${rots[i]}") && vals[i]="$sel" ;;
                    ARQ) sel=$(ui_xm_navegar arq "${vals[i]:-/}" "$TITULO" "${rots[i]}") && vals[i]="$sel" ;;
                    *)   ui_xm "Este campo pede texto digitado, e o xmessage não permite digitar."$'\n\n'"Campo: ${rots[i]}"$'\n'"Valor atual: ${vals[i]:-(vazio)}"$'\n\n'"Para digitar, use o modo yad ou o modo HTML (BTRFS_UI=html)." "OK:10" ;;
                esac ;;
            *) return 1 ;;
        esac
    done
}

# ==================================================================== HTML
ui_servidor_py() {
cat <<'PYEOF'
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# Servidor local do painel HTML (usado só quando não há yad nem xmessage).
# Uso: servidor.py <pasta-de-troca> <script> <lan:0|1>
# O programa em bash e esta página conversam por arquivos na pasta de troca:
#   req.<id>/   pedido de diálogo (o bash cria, a página responde)
#   resp.<id>   resposta (este servidor grava)
#   cab, titulo, menu.tsv, abas.tsv, live.<aba>, ativa   estado que o bash atualiza
import json
import os
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse
import secrets
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

D, SELF, LAN = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
TOK = secrets.token_hex(16)
ULTIMO = [0.0]
TEVE = [False]


def rd(nome, padrao=""):
    try:
        with open(os.path.join(D, nome), encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return padrao


def linhas(s):
    return [l for l in s.split("\n") if l != ""]


def pedidos():
    saida = []
    try:
        nomes = sorted(n for n in os.listdir(D) if n.startswith("req.") and os.path.isdir(os.path.join(D, n)))
    except OSError:
        return saida
    for n in nomes:
        d = os.path.join(D, n)

        def r(x, d=d):
            try:
                with open(os.path.join(d, x), encoding="utf-8", errors="replace") as f:
                    return f.read()
            except OSError:
                return ""

        p = {"id": n[4:], "tipo": r("tipo").strip(), "titulo": r("titulo"), "texto": r("texto").rstrip("\n"),
             "sim": r("sim").strip(), "nao": r("nao").strip()}
        t = p["tipo"]
        if t == "lista":
            p["cols"] = r("cols").rstrip("\n").split("\t")
            p["rows"] = [l.split("\t") for l in linhas(r("rows"))]
            p["hide1"] = r("hide1").strip() == "1"
        elif t == "form":
            campos = []
            for l in linhas(r("campos")):
                tp, rot, val = (l.split("\t") + ["", "", ""])[:3]
                campos.append({"t": tp, "r": rot, "v": val})
            p["campos"] = campos
        elif t == "texto":
            p["conteudo"] = r("conteudo")
            p["refresh"] = os.path.exists(os.path.join(d, "refresh"))
        elif t == "digitar":
            p["palavra"] = r("palavra").strip()
        saida.append(p)
    return saida


def estado():
    abas = []
    for l in linhas(rd("abas.tsv")):
        k, nome, rod, botao = (l.split("\t") + ["", "", "", ""])[:4]
        abas.append({"k": k, "nome": nome, "rodando": rod == "1", "botao": botao, "texto": rd("live." + k).rstrip("\n")})
    menu = [l.split("\t") for l in linhas(rd("menu.tsv"))]
    ativa = rd("ativa").strip().split(" ")
    return {
        "titulo": rd("titulo").strip(),
        "cab": rd("cab").strip(),
        "menu": menu,
        "abas": abas,
        "ativa": {"k": ativa[0], "stamp": ativa[1] if len(ativa) > 1 else ""} if ativa and ativa[0] else None,
        "pend": pedidos(),
        "fim": os.path.exists(os.path.join(D, "fim")),
    }


def responder(i, st, val):
    i = "".join(c for c in i if c.isalnum() or c in "-_")
    req = os.path.join(D, "req." + i)
    if not os.path.isdir(req) or st not in ("ok", "cancel", "refresh"):
        return False
    tmp = os.path.join(D, ".resp." + i)
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(st + "\n" + str(val).replace("\r", " ").replace("\n", " ") + "\n")
    os.replace(tmp, os.path.join(D, "resp." + i))
    shutil.rmtree(req, ignore_errors=True)
    return True


def listar(p, modo):
    p = os.path.abspath(p or "/")
    if not os.path.isdir(p):
        p = os.path.dirname(p) or "/"
    itens, err = [], ""
    try:
        with os.scandir(p) as it:
            for e in it:
                try:
                    d = e.is_dir()
                except OSError:
                    d = False
                if modo == "dir" and not d:
                    continue
                itens.append({"n": e.name, "d": d})
    except OSError as ex:
        err = str(ex)
    itens.sort(key=lambda x: (not x["d"], x["n"].lower()))
    return {"path": p, "parent": None if p == "/" else os.path.dirname(p), "itens": itens[:3000], "err": err}


def disparar(*args):
    subprocess.Popen(["bash", SELF] + list(args), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


class H(BaseHTTPRequestHandler):
    server_version = "btrfs-ui"

    def log_message(self, *a):
        pass

    def _enviar(self, codigo, tipo, dados, extra=None):
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(dados)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(dados)

    def _json(self, obj, codigo=200):
        self._enviar(codigo, "application/json; charset=utf-8", json.dumps(obj, ensure_ascii=False).encode("utf-8"))

    def _resto(self):
        u = urllib.parse.urlsplit(self.path)
        pref = "/" + TOK
        if u.path == pref:
            self._enviar(301, "text/plain", b"", {"Location": pref + "/"})
            return None, None
        if u.path.startswith(pref + "/"):
            return u.path[len(pref):], urllib.parse.parse_qs(u.query)
        self._enviar(404, "text/plain; charset=utf-8", b"nao encontrado")
        return None, None

    def do_GET(self):
        resto, q = self._resto()
        if resto is None:
            return
        if resto == "/":
            self._enviar(200, "text/html; charset=utf-8", PAGINA.encode("utf-8"))
        elif resto == "/api/estado":
            TEVE[0] = True
            ULTIMO[0] = time.time()
            self._json(estado())
        elif resto == "/api/ls":
            self._json(listar(q.get("p", ["/"])[0], q.get("modo", ["dir"])[0]))
        else:
            self._enviar(404, "text/plain; charset=utf-8", b"nao encontrado")

    def do_POST(self):
        resto, _ = self._resto()
        if resto is None:
            return
        try:
            n = int(self.headers.get("Content-Length") or 0)
            corpo = json.loads(self.rfile.read(min(n, 1 << 20)) or b"{}")
        except (ValueError, OSError):
            self._json({"ok": False}, 400)
            return
        ok = True
        if resto == "/api/resp":
            ok = responder(str(corpo.get("id", "")), str(corpo.get("st", "")), corpo.get("val", ""))
        elif resto == "/api/acao":
            t = str(corpo.get("texto", ""))
            if t and "\x00" not in t:
                disparar("--acao", t)
        elif resto == "/api/finalizar":
            k = str(corpo.get("k", ""))
            if k.isalnum():
                disparar("--finalizar", k)
        elif resto == "/api/sair":
            open(os.path.join(D, "sair"), "w").close()
        else:
            ok = False
        self._json({"ok": ok})


def vigia():
    while True:
        time.sleep(2)
        if not os.path.isdir(D):
            os._exit(0)
        if os.path.exists(os.path.join(D, "fim")):
            time.sleep(4)
            os._exit(0)
        if TEVE[0] and time.time() - ULTIMO[0] > 150 and not os.path.exists(os.path.join(D, "sair")):
            open(os.path.join(D, "fechou"), "w").close()


PAGINA = r"""<!doctype html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Painel</title>
<style>
:root{color-scheme:light dark;--bg:#f4f6fb;--fg:#1b2130;--mut:#5d6980;--card:#fff;--bd:#d3d9e6;--ac:#2f6feb;--acfg:#fff;--bad:#c62828;--sel:#e3ecff}
@media (prefers-color-scheme:dark){:root{--bg:#0e1117;--fg:#e6e9f1;--mut:#96a1b7;--card:#171c27;--bd:#2a3244;--ac:#6ea0ff;--acfg:#0a0f1c;--bad:#ff7b7b;--sel:#1f2d4d}}
*{box-sizing:border-box}
html,body{height:100%}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;display:flex;flex-direction:column}
header{display:flex;gap:12px;align-items:center;flex-wrap:wrap;padding:10px 16px;background:var(--card);border-bottom:1px solid var(--bd)}
header h1{font-size:16px;margin:0}
#cab{flex:1;min-width:160px;color:var(--mut)}
nav{display:flex;gap:4px;padding:8px 16px 0;background:var(--card);border-bottom:1px solid var(--bd);overflow-x:auto}
.tab{border:1px solid var(--bd);border-bottom:none;border-radius:8px 8px 0 0;background:transparent;color:var(--fg);padding:8px 14px;cursor:pointer;white-space:nowrap}
.tab.on{background:var(--bg);font-weight:600}
main{flex:1;overflow:auto;padding:16px}
button{font:inherit;border-radius:8px;border:1px solid var(--bd);padding:7px 14px;cursor:pointer;background:var(--card);color:var(--fg)}
button.pri{background:var(--ac);color:var(--acfg);border-color:var(--ac)}
button.bad{background:var(--bad);border-color:var(--bad);color:#fff}
button:disabled{opacity:.45;cursor:default}
.dica{color:var(--mut);margin:0 0 12px}
.tw{overflow-x:auto}
table{border-collapse:collapse;width:100%}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--bd);vertical-align:top}
th{color:var(--mut);font-weight:600;font-size:13px}
tr.lin{cursor:pointer}
tr.lin:hover{background:var(--sel)}
tr.sel{background:var(--sel)}
td.a{font-weight:600;white-space:nowrap}
td.mut{color:var(--mut)}
pre{margin:0;padding:12px;background:var(--card);border:1px solid var(--bd);border-radius:10px;overflow:auto;font:13px/1.4 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;white-space:pre-wrap;word-break:break-word;min-height:200px;max-height:calc(100vh - 230px)}
.barra{margin-top:12px;display:flex;gap:8px}
#erro{position:fixed;left:0;right:0;bottom:0;padding:10px 16px;background:var(--bad);color:#fff;text-align:center}
#fimmsg,#ov,#ov2{position:fixed;inset:0;background:rgba(0,0,0,.5);display:flex;align-items:center;justify-content:center;padding:12px;z-index:5}
#ov2{z-index:6}
#fimmsg[hidden],#ov[hidden],#ov2[hidden],#erro[hidden]{display:none}
#fimmsg>div,#dlg,#dlg2{background:var(--card);border:1px solid var(--bd);border-radius:14px;padding:18px;width:min(760px,100%);max-height:92vh;overflow:auto;box-shadow:0 12px 40px rgba(0,0,0,.35)}
.dt{font-weight:700;font-size:16px;margin-bottom:8px}
.dx{white-space:pre-wrap;margin-bottom:12px}
.db{display:flex;gap:8px;justify-content:flex-end;margin-top:14px;flex-wrap:wrap}
.lst{max-height:46vh;overflow:auto;border:1px solid var(--bd);border-radius:10px}
.conteudo{max-height:56vh}
.caminho{font:13px ui-monospace,Menlo,Consolas,monospace;color:var(--mut);margin-bottom:8px;word-break:break-all}
.form{display:flex;flex-direction:column;gap:10px}
.fl{display:flex;flex-direction:column;gap:4px}
.fl:has(input[type=checkbox]){flex-direction:row;align-items:center;gap:8px}
.campo{display:flex;gap:6px}
.campo input{flex:1}
input[type=text],select{font:inherit;padding:7px 10px;border:1px solid var(--bd);border-radius:8px;background:var(--bg);color:var(--fg);width:100%}
</style>
</head>
<body>
<header><h1 id="tit">Painel</h1><div id="cab"></div><button id="sair">Sair</button></header>
<nav id="abas"></nav>
<main>
  <section id="v-menu"><p class="dica">Clique em <b>Abrir</b> (ou dê dois cliques numa linha).</p><div class="tw"><table id="tmenu"></table></div></section>
  <section id="v-aba" hidden><pre id="live"></pre><div class="barra"><button id="bt-aba" class="pri"></button></div></section>
</main>
<div id="erro" hidden>Sem conexão com o programa. Se ele já terminou, pode fechar esta aba.</div>
<div id="fimmsg" hidden><div><div class="dt">Encerrado</div><div class="dx">O programa terminou. Pode fechar esta aba.</div></div></div>
<div id="ov" hidden><div id="dlg" role="dialog" aria-modal="true"></div></div>
<div id="ov2" hidden><div id="dlg2" role="dialog" aria-modal="true"></div></div>
<script>
'use strict';
const $ = s => document.querySelector(s);
const mk = (tag, cls, txt) => { const e = document.createElement(tag); if (cls) e.className = cls; if (txt !== undefined) e.textContent = txt; return e; };
function marc(s) {
  const P = [];
  s = String(s).replace(/<(\/?)(b|i|u|tt|big|small)>/g, (m, a, t) => { P.push('<' + a + t + '>'); return '\u0001' + (P.length - 1) + '\u0002'; });
  s = s.replace(/&(?!(amp|lt|gt|quot);)/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  return s.replace(/\u0001(\d+)\u0002/g, (m, i) => P[+i]);
}
async function api(path, body) {
  const r = await fetch(path, body === undefined ? { cache: 'no-store' } : { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  return r.json();
}
let est = null, aba = 'menu', stampVisto = null, modalId = null, falhas = 0, acabou = false, chaveAbas = '', chaveMenu = '';
let _env = null, _can = null;
const respondidos = new Set();

function construirMenu() {
  const t = $('#tmenu'); t.innerHTML = '';
  const th = mk('tr'); ['Ação', 'O que faz', 'O que acontece', ''].forEach(x => th.appendChild(mk('th', '', x))); t.appendChild(th);
  est.menu.forEach(r => {
    const tr = mk('tr', 'lin');
    tr.appendChild(mk('td', 'a', r[0])); tr.appendChild(mk('td', '', r[1] || '')); tr.appendChild(mk('td', 'mut', r[2] || ''));
    const td = mk('td'); const b = mk('button', 'pri', 'Abrir');
    b.onclick = e => { e.stopPropagation(); api('api/acao', { texto: r[0] }); };
    td.appendChild(b); tr.appendChild(td);
    tr.ondblclick = () => api('api/acao', { texto: r[0] });
    t.appendChild(tr);
  });
}
function barraAbas() {
  const k = JSON.stringify([aba, est.abas.map(a => [a.k, a.nome, a.rodando])]);
  if (k === chaveAbas) return;
  chaveAbas = k;
  const nav = $('#abas'); nav.innerHTML = '';
  const add = (id, nome) => { const b = mk('button', id === aba ? 'tab on' : 'tab', nome); b.onclick = () => { aba = id; chaveAbas = ''; desenhar(); }; nav.appendChild(b); };
  add('menu', 'Menu');
  est.abas.forEach(a => add(a.k, a.nome + (a.rodando ? ' ●' : '')));
}
function vista() {
  const m = aba === 'menu';
  $('#v-menu').hidden = !m; $('#v-aba').hidden = m;
  if (m) return;
  const a = est.abas.find(x => x.k === aba); if (!a) return;
  const pre = $('#live');
  if (pre.dataset.k !== a.k) { pre.dataset.k = a.k; pre.textContent = ''; }
  if (pre.textContent !== a.texto) { const st = pre.scrollTop; pre.textContent = a.texto; pre.scrollTop = st; }
  const b = $('#bt-aba');
  if (b.textContent !== a.botao) b.textContent = a.botao;
  b.className = a.rodando ? 'bad' : 'pri';
  b.onclick = () => api('api/finalizar', { k: a.k });
}
function desenhar() {
  $('#tit').textContent = est.titulo || 'Painel';
  document.title = est.titulo || 'Painel';
  $('#cab').textContent = est.cab || '';
  const ck = JSON.stringify(est.menu);
  if (ck !== chaveMenu) { chaveMenu = ck; construirMenu(); }
  if (est.ativa && est.ativa.stamp !== stampVisto) {
    stampVisto = est.ativa.stamp;
    if (est.ativa.k === 'menu' || est.abas.some(a => a.k === est.ativa.k)) aba = est.ativa.k;
  }
  if (aba !== 'menu' && !est.abas.some(a => a.k === aba)) aba = 'menu';
  barraAbas(); vista();
  const p = est.pend.find(x => !respondidos.has(x.id));
  if (p && modalId !== p.id) abrirModal(p);
  else if (!p && modalId !== null) fecharModal();
  if (est.fim && !acabou) { acabou = true; $('#fimmsg').hidden = false; }
}
function fecharModal() { $('#ov').hidden = true; $('#dlg').innerHTML = ''; modalId = null; _env = null; _can = null; }
function fechar2() { $('#ov2').hidden = true; $('#dlg2').innerHTML = ''; }
function abrirModal(p) {
  modalId = p.id;
  const d = $('#dlg'); d.innerHTML = '';
  d.appendChild(mk('div', 'dt', p.titulo));
  if (p.texto) { const tx = mk('div', 'dx'); tx.innerHTML = marc(p.texto); d.appendChild(tx); }
  const bar = mk('div', 'db');
  let enviar = null, cancelar = null;
  const resp = (st, val) => { respondidos.add(p.id); fecharModal(); api('api/resp', { id: p.id, st: st, val: val || '' }); };
  const btn = (rot, cls, fn) => { const b = mk('button', cls || '', rot); b.onclick = fn; bar.appendChild(b); return b; };
  switch (p.tipo) {
    case 'msg':
      enviar = cancelar = () => resp('ok');
      btn('OK', 'pri', enviar);
      break;
    case 'sim':
      cancelar = () => resp('cancel'); enviar = () => resp('ok');
      btn(p.nao || 'Não', '', cancelar); btn(p.sim || 'Sim', 'pri', enviar);
      break;
    case 'texto':
      d.appendChild(mk('pre', 'conteudo', p.conteudo));
      enviar = cancelar = () => resp('ok');
      if (p.refresh) btn('Atualizar', '', () => resp('refresh'));
      btn(p.sim || 'Voltar', 'pri', enviar);
      break;
    case 'lista': {
      const tw = mk('div', 'tw lst'); const t = mk('table'); tw.appendChild(t);
      const ini = p.hide1 ? 1 : 0;
      const th = mk('tr'); p.cols.slice(ini).forEach(c => th.appendChild(mk('th', '', c))); t.appendChild(th);
      let sel = -1; const trs = [];
      cancelar = () => resp('cancel');
      btn(p.nao || 'Voltar', '', cancelar);
      const ok = btn(p.sim || 'OK', 'pri', () => enviar()); ok.disabled = true;
      enviar = () => { if (sel >= 0) resp('ok', p.rows[sel][0]); };
      p.rows.forEach((r, i) => {
        const tr = mk('tr', 'lin'); r.slice(ini).forEach(c => tr.appendChild(mk('td', '', c)));
        tr.onclick = () => { sel = i; trs.forEach((x, j) => x.classList.toggle('sel', j === i)); ok.disabled = false; };
        tr.ondblclick = () => resp('ok', r[0]);
        t.appendChild(tr); trs.push(tr);
      });
      d.appendChild(tw);
      break;
    }
    case 'form': {
      const grade = mk('div', 'form'); const get = [];
      p.campos.forEach(c => {
        const row = mk('label', 'fl');
        if (c.t === 'CHK') {
          const i1 = mk('input'); i1.type = 'checkbox'; i1.checked = c.v === 'TRUE';
          row.appendChild(i1); row.appendChild(mk('span', '', c.r)); get.push(() => i1.checked ? 'TRUE' : 'FALSE');
        } else if (c.t === 'CB') {
          row.appendChild(mk('span', '', c.r)); const s = mk('select');
          c.v.split('!').forEach(o => { const op = mk('option', '', o); op.value = o; s.appendChild(op); });
          row.appendChild(s); get.push(() => s.value);
        } else {
          row.appendChild(mk('span', '', c.r));
          const wrap = mk('div', 'campo'); const i1 = mk('input'); i1.type = 'text'; i1.value = c.v; wrap.appendChild(i1);
          if (c.t === 'DIR' || c.t === 'ENTD' || c.t === 'ARQ') {
            const b = mk('button', '', 'Procurar…'); b.type = 'button';
            b.onclick = () => procurar(i1.value, c.t === 'ARQ' ? 'arq' : 'dir', v => { i1.value = v; });
            wrap.appendChild(b);
          }
          row.appendChild(wrap); get.push(() => i1.value);
        }
        grade.appendChild(row);
      });
      d.appendChild(grade);
      cancelar = () => resp('cancel'); enviar = () => resp('ok', get.map(f => f()).join('|') + '|');
      btn(p.nao || 'Voltar', '', cancelar); btn(p.sim || 'Continuar', 'pri', enviar);
      break;
    }
    case 'digitar': {
      const i1 = mk('input'); i1.type = 'text'; i1.placeholder = p.palavra; i1.autocomplete = 'off'; d.appendChild(i1);
      cancelar = () => resp('cancel'); btn(p.nao || 'Cancelar', '', cancelar);
      enviar = () => { if (i1.value === p.palavra) resp('ok', i1.value); };
      const ok = btn(p.sim || 'Confirmar', 'pri', () => enviar()); ok.disabled = true;
      i1.oninput = () => { ok.disabled = i1.value !== p.palavra; };
      break;
    }
    default:
      enviar = cancelar = () => resp('cancel');
      btn('OK', 'pri', enviar);
  }
  d.appendChild(bar);
  _env = enviar; _can = cancelar;
  $('#ov').hidden = false;
  const f = d.querySelector('input[type=text],select') || d.querySelector('button.pri'); if (f) f.focus();
}
async function procurar(ini, modo, cb) {
  const ov = $('#ov2'), d = $('#dlg2'); ov.hidden = false;
  async function ir(p) {
    const r = await api('api/ls?modo=' + modo + '&p=' + encodeURIComponent(p));
    d.innerHTML = '';
    d.appendChild(mk('div', 'dt', modo === 'dir' ? 'Escolher pasta' : 'Escolher arquivo'));
    d.appendChild(mk('div', 'caminho', r.path));
    if (r.err) d.appendChild(mk('div', 'dx', r.err));
    const tw = mk('div', 'tw lst'); const t = mk('table'); tw.appendChild(t);
    if (r.parent) { const tr = mk('tr', 'lin'); tr.appendChild(mk('td', '', '⬆ .. (pasta acima)')); tr.onclick = () => ir(r.parent); t.appendChild(tr); }
    r.itens.forEach(it => {
      const tr = mk('tr', 'lin'); tr.appendChild(mk('td', '', (it.d ? '📁 ' : '') + it.n));
      const full = (r.path === '/' ? '' : r.path) + '/' + it.n;
      tr.onclick = () => { if (it.d) ir(full); else { fechar2(); cb(full); } };
      t.appendChild(tr);
    });
    d.appendChild(tw);
    const bar = mk('div', 'db');
    const c = mk('button', '', 'Cancelar'); c.onclick = fechar2; bar.appendChild(c);
    if (modo === 'dir') { const u = mk('button', 'pri', 'Usar esta pasta'); u.onclick = () => { fechar2(); cb(r.path); }; bar.appendChild(u); }
    d.appendChild(bar);
  }
  ir(ini || '/');
}
document.addEventListener('keydown', e => {
  if (!$('#ov2').hidden) { if (e.key === 'Escape') fechar2(); return; }
  if ($('#ov').hidden) return;
  if (e.key === 'Escape' && _can) _can();
  else if (e.key === 'Enter' && _env && e.target.tagName !== 'BUTTON') { e.preventDefault(); _env(); }
});
$('#sair').onclick = () => { $('#sair').disabled = true; $('#sair').textContent = 'Saindo…'; api('api/sair', {}); };
async function ciclo() {
  try {
    est = await api('api/estado'); falhas = 0; $('#erro').hidden = true; desenhar();
  } catch (e) {
    if (++falhas >= 4) $('#erro').hidden = false;
  }
  if (!acabou) setTimeout(ciclo, document.hidden ? 2000 : 900);
}
ciclo();
</script>
</body>
</html>
"""


def main():
    srv = ThreadingHTTPServer(("0.0.0.0" if LAN else "127.0.0.1", 0), H)
    srv.daemon_threads = True
    with open(os.path.join(D, "servidor.pid"), "w") as f:
        f.write(str(os.getpid()))
    tmp = os.path.join(D, ".porta.tmp")
    with open(tmp, "w") as f:
        f.write("%d %s\n" % (srv.server_address[1], TOK))
    os.replace(tmp, os.path.join(D, "porta"))
    threading.Thread(target=vigia, daemon=True).start()
    srv.serve_forever()


if __name__ == "__main__":
    main()
PYEOF
}

ui_h_navegador() {   # abre o endereço num navegador; 1 se não achou nenhum
    local url="$1" b sb=""
    [ "$(id -u)" = 0 ] && sb="--no-sandbox"
    if [ -n "${BTRFS_UI_NAVEGADOR:-}" ]; then
        nohup ${BTRFS_UI_NAVEGADOR} "$url" >/dev/null 2>&1 &
        return 0
    fi
    for b in chromium chromium-browser google-chrome google-chrome-stable brave-browser microsoft-edge; do
        command -v "$b" >/dev/null 2>&1 || continue
        nohup "$b" --app="$url" --user-data-dir="$UI_DIR/perfil" $sb --no-first-run >/dev/null 2>&1 &
        return 0
    done
    for b in firefox firefox-esr; do
        command -v "$b" >/dev/null 2>&1 || continue
        nohup "$b" --new-window "$url" >/dev/null 2>&1 &
        return 0
    done
    for b in epiphany falkon qutebrowser midori surf xdg-open; do
        command -v "$b" >/dev/null 2>&1 || continue
        nohup "$b" "$url" >/dev/null 2>&1 &
        return 0
    done
    return 1
}

ui_h_abrir() {       # ui_h_abrir <porta> <token>
    local url="http://127.0.0.1:$1/$2/" aviso ip lan=""
    echo "$url" > "$UI_DIR/url"
    if [ "${BTRFS_UI_LAN:-0}" = 1 ]; then
        for ip in $(hostname -I 2>/dev/null); do lan="$lan"$'\n'"http://$ip:$1/$2/"; done
    fi
    ui_h_navegador "$url" && return 0
    aviso="Não encontrei um navegador neste sistema."$'\n\n'"Abra este endereço num navegador:"$'\n'"$url"
    if [ -n "$lan" ]; then aviso+=$'\n\n'"Ou, de outro aparelho da rede:$lan"
    else aviso+=$'\n\n'"Para abrir de outro aparelho da rede (celular, PC), rode com BTRFS_UI_LAN=1."; fi
    printf '%s\n' "$aviso" >&2
    if command -v xmessage >/dev/null 2>&1; then
        printf '%s\n' "$aviso" > "$UI_DIR/aviso.txt"
        nohup xmessage -center -buttons OK:0 -file "$UI_DIR/aviso.txt" >/dev/null 2>&1 &
    fi
}

ui_h_iniciar() {     # garante o servidor (idempotente; funciona também dentro de $( ))
    local pidf="$UI_DIR/servidor.pid" i=0 porta tok
    if [ -s "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then
        export BTRFS_UI_DIR="$UI_DIR"; return 0
    fi
    [ -z "$UI_DONO" ] && return 1        # processo filho sem servidor: não há como mostrar
    mkdir -p "$UI_DIR"; chmod 700 "$UI_DIR"
    export BTRFS_UI_DIR="$UI_DIR"
    ui_servidor_py > "$UI_DIR/servidor.py"
    printf '%s' "$TITULO" > "$UI_DIR/titulo"
    nohup python3 "$UI_DIR/servidor.py" "$UI_DIR" "$SELF" "${BTRFS_UI_LAN:-0}" > "$UI_DIR/servidor.log" 2>&1 &
    while [ ! -s "$UI_DIR/porta" ] && [ "$i" -lt 60 ]; do sleep 0.1; i=$(( i + 1 )); done
    if [ ! -s "$UI_DIR/porta" ]; then
        echo "O servidor da interface HTML não iniciou:" >&2; cat "$UI_DIR/servidor.log" >&2; return 1
    fi
    read -r porta tok < "$UI_DIR/porta"
    ui_h_abrir "$porta" "$tok"
    return 0
}

ui_h_novo() {        # ui_h_novo <tipo> <titulo> <texto>  (cria o pedido em UI_H_REQ)
    ui_h_iniciar || return 1
    UI_H_ID="$(date +%s%N)-$$-$RANDOM"
    UI_H_REQ="$UI_DIR/tmp.$UI_H_ID"
    mkdir -p "$UI_H_REQ"
    printf '%s' "$1" > "$UI_H_REQ/tipo"
    printf '%s' "$2" > "$UI_H_REQ/titulo"
    printf '%s' "$3" | sed 's/\\n/\n/g' > "$UI_H_REQ/texto"
    [ -n "${UI_SIM:-}" ] && printf '%s' "$UI_SIM" > "$UI_H_REQ/sim"
    [ -n "${UI_NAO:-}" ] && printf '%s' "$UI_NAO" > "$UI_H_REQ/nao"
    return 0
}
ui_h_enviar() {      # publica o pedido e espera a resposta -> UI_ST / UI_VAL (1 se a página sumiu)
    local r="$UI_DIR/resp.$UI_H_ID" i=0 pidf="$UI_DIR/servidor.pid"
    mv "$UI_H_REQ" "$UI_DIR/req.$UI_H_ID"
    UI_ST=cancel; UI_VAL=""
    while [ ! -e "$r" ]; do
        if [ -e "$UI_DIR/fechou" ] || [ -e "$UI_DIR/fim" ]; then rm -rf "$UI_DIR/req.$UI_H_ID"; return 1; fi
        if [ $(( i % 10 )) -eq 9 ] && ! kill -0 "$(cat "$pidf" 2>/dev/null)" 2>/dev/null; then return 1; fi
        sleep 0.2; i=$(( i + 1 ))
    done
    { IFS= read -r UI_ST; IFS= read -r UI_VAL; } < "$r"
    rm -f "$r"
    return 0
}

# --- painel HTML: o que o bash mantém atualizado para a página ---
ui_h_feeder() {      # ui_h_feeder <aba>: processo que grava o texto ao vivo da aba
    local k="$1" pidf; pidf=$(arq "$k" feeder)
    if [ -s "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then return 0; fi
    ( export EMIT_ARQ="$UI_DIR/live.$k"; loop_conteudo html "$k" ) >/dev/null 2>&1 &
    echo $! > "$pidf"
}
ui_h_parar_feeder() {
    local k="$1" pidf; pidf=$(arq "$k" feeder)
    [ -s "$pidf" ] || return 0
    kill "$(cat "$pidf")" 2>/dev/null
    rm -f "$pidf" "$UI_DIR/live.$k"
}
ui_h_estado() {
    local k rod botao tmp="$UI_DIR/.abas.tmp"
    : > "$tmp"
    for k in $ABAS; do
        if [ -e "$(arq "$k" aba)" ]; then
            ui_h_feeder "$k"
            if tarefa_rodando "$k"; then rod=1; botao="■ Finalizar $(nome_aba "$k")"
            else rod=0; botao="✕ Fechar $(nome_aba "$k")"; fi
            printf '%s\t%s\t%s\t%s\n' "$k" "$(nome_aba "$k")" "$rod" "$botao" >> "$tmp"
        else
            ui_h_parar_feeder "$k"
        fi
    done
    mv -f "$tmp" "$UI_DIR/abas.tsv"
    texto_cabecalho > "$UI_DIR/.cab"; mv -f "$UI_DIR/.cab" "$UI_DIR/cab"
}
ui_h_menu_tsv() {
    local i v
    : > "$UI_DIR/.menu"
    for (( i = 0; i < ${#MENU_LINHAS[@]}; i += 3 )); do
        printf '%s\t%s\t%s\n' "${MENU_LINHAS[i]}" "${MENU_LINHAS[i+1]}" "${MENU_LINHAS[i+2]}" >> "$UI_DIR/.menu"
    done
    mv -f "$UI_DIR/.menu" "$UI_DIR/menu.tsv"
}

# Texto ao vivo das abas: no yad vai para o canal "--listen" (com \f); nos outros modos, para um arquivo.
emitir() {
    if [ -n "${EMIT_ARQ:-}" ]; then
        printf '%s\n' "$1" > "$EMIT_ARQ.tmp" && mv -f "$EMIT_ARQ.tmp" "$EMIT_ARQ"
    else
        printf '\f\n%s\n' "$1"
    fi
}

# ========================================================= interface comum
ui_msg() {
    case "$UI" in
        yad) yad --center --title="$TITULO" --text="$1" --button="OK:0" --width="${UI_W:-480}" ;;
        zenity) zenity --info --title="$TITULO" --text="$(ui_zt "$1")" --width="${UI_W:-480}" --ok-label=OK 2>/dev/null; return 0 ;;
        xmessage) ui_xm "$(ui_plano "$1")" "OK:10"; return 0 ;;
        html) ui_h_novo msg "$TITULO" "$1" && ui_h_enviar; return 0 ;;
    esac
}

ui_sim() {
    case "$UI" in
        yad) yad --center --title="$TITULO" --text="$1" --button="${UI_NAO:-Não}:1" --button="${UI_SIM:-Sim}:0" --width="${UI_W:-520}" ;;
        zenity) zenity --question --title="$TITULO" --text="$(ui_zt "$1")" --width="${UI_W:-520}" \
                    --ok-label="${UI_SIM:-Sim}" --cancel-label="${UI_NAO:-Não}" 2>/dev/null ;;
        xmessage) ui_xm "$(ui_plano "$1")" "${UI_NAO:-Não}:11,${UI_SIM:-Sim}:10"; [ $? -eq 10 ] ;;
        html) ui_h_novo sim "$TITULO" "$1" && ui_h_enviar && [ "$UI_ST" = ok ] ;;
    esac
}

# Imprime a 1ª coluna da linha escolhida. Vars: UI_W UI_H UI_SIM(ok) UI_NAO(voltar) UI_HIDE1(esconde a coluna 1)
ui_lista() {     # ui_lista <titulo> <texto> <"Col1|Col2|..."> dados...
    local titulo="$1" texto="$2" cab="$3"; shift 3
    local c=() x cols=() ocultar=() n j v
    case "$UI" in
        yad)
            IFS='|' read -ra c <<< "$cab"
            for x in "${c[@]}"; do cols+=(--column="$x"); done
            [ -n "${UI_HIDE1:-}" ] && ocultar=(--hide-column=1)
            yad --list --center --title="$titulo" --text="$texto" "${cols[@]}" "$@" \
                --print-column=1 "${ocultar[@]}" --separator="" --width="${UI_W:-700}" --height="${UI_H:-360}" \
                --button="${UI_NAO:-Voltar}:1" --button="${UI_SIM:-OK}:0" ;;
        zenity)
            IFS='|' read -ra c <<< "$cab"
            for x in "${c[@]}"; do cols+=(--column="$x"); done
            [ -n "${UI_HIDE1:-}" ] && ocultar=(--hide-column=1)
            zenity --list --title="$titulo" --text="$(ui_zt "$texto")" "${cols[@]}" "$@" \
                --print-column=1 "${ocultar[@]}" --separator="" --width="${UI_W:-700}" --height="${UI_H:-360}" \
                --ok-label="${UI_SIM:-OK}" --cancel-label="${UI_NAO:-Voltar}" 2>/dev/null ;;
        xmessage) ui_xm_lista "$titulo" "$texto" "$cab" "$@" ;;
        html)
            IFS='|' read -ra c <<< "$cab"; n=${#c[@]}
            ui_h_novo lista "$titulo" "$texto" || return 1
            ( IFS=$'\t'; printf '%s\n' "${c[*]}" ) > "$UI_H_REQ/cols"
            while [ $# -ge "$n" ]; do
                for (( j = 0; j < n; j++ )); do
                    v="$1"; v=${v//$'\t'/ }; v=${v//$'\n'/ }
                    printf '%s' "$v"; [ "$j" -lt $(( n - 1 )) ] && printf '\t'
                    shift
                done
                printf '\n'
            done > "$UI_H_REQ/rows"
            [ -n "${UI_HIDE1:-}" ] && echo 1 > "$UI_H_REQ/hide1"
            ui_h_enviar || return 1
            [ "$UI_ST" = ok ] || return 1
            printf '%s\n' "$UI_VAL" ;;
    esac
}

# Mostra o conteúdo de um arquivo. Com "refresh" aparece o botão Atualizar (retorna 2).
ui_texto() {     # ui_texto <titulo> <arquivo> [refresh]     vars: UI_W UI_H UI_FECHAR
    local bt rc
    case "$UI" in
        yad)
            bt=(--button="${UI_FECHAR:-Voltar}:0")
            [ "$3" = refresh ] && bt=(--button="Atualizar!gtk-refresh:2" --button="Voltar!gtk-go-back:0")
            yad --text-info --center --title="$1" --filename="$2" --fontname="monospace 10" \
                --width="${UI_W:-$W}" --height="${UI_H:-$H}" "${bt[@]}" ;;
        zenity)
            bt=(--ok-label="${UI_FECHAR:-Voltar}")
            [ "$3" = refresh ] && bt=(--ok-label="Voltar" --extra-button="Atualizar")
            rc=$(zenity --text-info --title="$1" --filename="$2" --width="${UI_W:-$W}" --height="${UI_H:-$H}" "${bt[@]}" 2>/dev/null)
            [ "$rc" = Atualizar ] && return 2
            return 0 ;;
        xmessage)
            bt="${UI_FECHAR:-Voltar}:10"
            [ "$3" = refresh ] && bt="Atualizar:11,$bt"
            ui_xm_ver "$(cat "$2")" "$bt"; rc=$?
            [ "$rc" -eq 11 ] && return 2
            return 0 ;;
        html)
            ui_h_novo texto "$1" "" || return 1
            cp "$2" "$UI_H_REQ/conteudo"
            [ "$3" = refresh ] && : > "$UI_H_REQ/refresh"
            [ -n "${UI_FECHAR:-}" ] && printf '%s' "$UI_FECHAR" > "$UI_H_REQ/sim"
            ui_h_enviar || return 1
            [ "$UI_ST" = refresh ] && return 2
            return 0 ;;
    esac
}

# Formulário. Imprime os valores como o yad:  v1|v2|...|
# campo = TIPO|rótulo|valor   TIPO: ENT (texto)  ENTD (pasta digitável)  ARQ (caminho)  DIR (pasta)  CHK (TRUE/FALSE)  CB (a!b!c)
ui_form() {      # ui_form <titulo> <texto> campos...      vars: UI_W UI_SIM UI_NAO
    local titulo="$1" texto="$2"; shift 2
    local c t r v args=()
    case "$UI" in
        yad)
            for c in "$@"; do
                IFS='|' read -r t r v <<< "$c"
                case "$t" in
                    CB|CHK|ENT|DIR) args+=(--field="$r:$t" "$v") ;;
                    *) args+=(--field="$r" "$v") ;;
                esac
            done
            yad --form --center --title="$titulo" --width="${UI_W:-700}" --separator="|" --text="$texto" "${args[@]}" \
                --button="${UI_NAO:-Voltar}:1" --button="${UI_SIM:-Continuar}:0" ;;
        zenity) ui_zen_form "$titulo" "$texto" "$@" ;;
        xmessage) ui_xm_form "$texto" "$@" ;;
        html)
            ui_h_novo form "$titulo" "$texto" || return 1
            for c in "$@"; do
                IFS='|' read -r t r v <<< "$c"
                v=${v//$'\t'/ }; v=${v//$'\n'/ }
                printf '%s\t%s\t%s\n' "$t" "$r" "$v"
            done > "$UI_H_REQ/campos"
            ui_h_enviar || return 1
            [ "$UI_ST" = ok ] || return 1
            printf '%s\n' "$UI_VAL" ;;
    esac
}

# Escolhe uma pasta. Imprime o caminho. UI_CHOOSER=1 usa o seletor de arquivos do yad.
ui_pasta() {     # ui_pasta <titulo> <texto> <início>
    local out
    case "$UI" in
        yad)
            if [ -n "${UI_CHOOSER:-}" ]; then
                out=$(yad --file --directory --center --title="$1" --filename="$3" \
                    --width="${UI_W:-760}" --height="${UI_H:-520}" --button="Voltar:1" --button="Escolher:0") || return 1
            else
                out=$(ui_form "$1" "$2" "DIR|Pasta|$3") || return 1
            fi ;;
        zenity) out=$(ui_form "$1" "$2" "DIR|Pasta|$3") || return 1 ;;
        xmessage) out=$(ui_xm_navegar dir "$3" "$1" "$2") || return 1 ;;
        html) out=$(ui_form "$1" "$2" "DIR|Pasta|$3") || return 1 ;;
    esac
    printf '%s\n' "${out%%|*}"
}

# Pede um caminho (dispositivo ou arquivo).
ui_caminho() {   # ui_caminho <titulo> <texto> <padrão>
    local out
    case "$UI" in
        yad) yad --entry --center --title="$1" --width="${UI_W:-620}" --text="$2" --entry-text="$3" \
                 --button="Voltar:1" --button="OK:0" ;;
        zenity) zenity --entry --title="$1" --text="$(ui_zt "$2")" --entry-text="$3" --width="${UI_W:-620}" \
                    --ok-label=OK --cancel-label=Voltar 2>/dev/null ;;
        xmessage) ui_xm_navegar arq "${3:-/}" "$1" "$2" ;;
        html) out=$(ui_form "$1" "$2" "ARQ|Caminho|$3") || return 1; printf '%s\n' "${out%%|*}" ;;
    esac
}

# Confirmação forte: no yad/HTML digita-se a palavra; no xmessage clica-se no botão com a palavra.
ui_digitar_confirmar() {   # ui_digitar_confirmar <palavra> <texto>
    local r
    case "$UI" in
        yad)
            r=$(yad --entry --center --title="$TITULO" --width=560 \
                --text="$2\n\nPara confirmar, digite <b>$1</b> (em maiúsculas):" \
                --button="Cancelar:1" --button="Confirmar:0") || return 1
            [ "$r" = "$1" ] ;;
        zenity)
            r=$(zenity --entry --title="$TITULO" --width=560 \
                --text="$(ui_zt "$2\n\nPara confirmar, digite <b>$1</b> (em maiúsculas):")" \
                --ok-label=Confirmar --cancel-label=Cancelar 2>/dev/null) || return 1
            [ "$r" = "$1" ] ;;
        xmessage)
            ui_xm "$(ui_plano "$2\n\nPara confirmar, clique no botão CONFIRMAR $1.")" "Cancelar:11,CONFIRMAR $1:10"
            [ $? -eq 10 ] ;;
        html)
            ui_h_novo digitar "$TITULO" "$2\n\nPara confirmar, digite <b>$1</b> (em maiúsculas):" || return 1
            printf '%s' "$1" > "$UI_H_REQ/palavra"
            ui_h_enviar || return 1
            [ "$UI_ST" = ok ] && [ "$UI_VAL" = "$1" ] ;;
    esac
}

# ================================================ painéis (zenity e xmessage / HTML)
# Cada script define: MENU_LINHAS, ABAS, nome_aba, arq, tarefa_rodando, tarefas_ativas,
# executar_acao, finalizar_pedido, texto_cabecalho, loop_conteudo <gen> <aba>.
ver_aba_xm() {   # mostra uma aba (andamento) em janelas que se atualizam sozinhas
    local k="$1" snap txt rc bt to
    snap="$UI_DIR/snap.$k"
    mkdir -p "$UI_DIR"
    while [ -e "$(arq "$k" aba)" ]; do
        : > "$snap"
        EMIT_ARQ="$snap" UI_UMA_VEZ=1 loop_conteudo xm "$k"
        txt=$(cat "$snap" 2>/dev/null); [ -n "$txt" ] || txt="(sem saída ainda)"
        if tarefa_rodando "$k"; then bt="Atualizar:11,Finalizar:12,Menu:13"; to=5
        else bt="Atualizar:11,Fechar aba:12,Menu:13"; to=""; fi
        if [ "$UI" = zenity ]; then
            printf '%s\n' "$txt" > "$snap.txt"
            if tarefa_rodando "$k"; then ui_zen_ver "$snap.txt" 1; else ui_zen_ver "$snap.txt" 0; fi; rc=$?
        else
            ui_xm_ver "$txt" "$bt" "$to"; rc=$?
        fi
        case "$rc" in
            12) finalizar_pedido "$k"; echo menu > "$TABFILE" ;;
            13|98) break ;;
        esac
    done
    echo menu > "$TABFILE"
}

painel_xmessage() {
    local rows k sel alvo ativas cab achou est
    echo xm > "$GENFILE"
    while true; do
        rows=("${MENU_LINHAS[@]}")
        for k in $ABAS; do
            [ -e "$(arq "$k" aba)" ] || continue
            if tarefa_rodando "$k"; then est="rodando"; else est="parada ou terminada"; fi
            rows+=("Andamento: $(nome_aba "$k")" "Mostra a tela ao vivo desta tarefa ($est)." "Abre o andamento")
        done
        alvo=$(cat "$TABFILE" 2>/dev/null)
        if [ -n "$alvo" ] && [ "$alvo" != menu ]; then echo menu > "$TABFILE"; ver_aba_xm "$alvo"; continue; fi
        ativas=$(tarefas_ativas | tr '\n' ';')
        cab="$(texto_cabecalho)"; [ -n "$ativas" ] && cab="$cab\nRodando: ${ativas%;}"
        sel=$(UI_NAO="Sair" ui_lista "$TITULO" "$cab\n\nEscolha uma opção:" "Ação|O que faz|O que acontece" "${rows[@]}") || break
        achou=""
        for k in $ABAS; do [ "$sel" = "Andamento: $(nome_aba "$k")" ] && { achou="$k"; break; }; done
        if [ -n "$achou" ]; then ver_aba_xm "$achou"; else executar_acao "$sel"; fi
    done
}

painel_html() {
    local k
    ui_h_iniciar || { echo "Não consegui iniciar a interface HTML." >&2; return 1; }
    echo html > "$GENFILE"
    ui_h_menu_tsv
    while [ ! -e "$UI_DIR/sair" ] && [ ! -e "$UI_DIR/fechou" ]; do
        ui_h_estado
        sleep 1
    done
    for k in $ABAS; do ui_h_parar_feeder "$k"; done
}

ui_detectar

msg()  { ui_msg "$1"; }
sim()  { ui_sim "$1"; }
command -v btrfs >/dev/null 2>&1 || { msg "Comando btrfs não encontrado."; exit 1; }



# ------------------------------------------------- arquivos de estado (/tmp)
# Tudo que as abas e as ações precisam compartilhar fica em /tmp.
# Cada VOLUME tem a sua própria janela e os seus próprios arquivos de estado,
# então dá para abrir o script de novo, escolher outro volume e ter os dois
# volumes ao vivo (Status, Balance, Scrub...) ao mesmo tempo, sem um atrapalhar o outro.
SELF=$(readlink -f "$0")
definir_estado() {       # definir_estado <volume>
    INST=$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')
    P="/tmp/btrfs_gerenciador.$INST"
    export BTRFS_INST="$INST"                # as ações dos cliques herdam o volume da janela
    VOLFILE="$P.vol"        # volume desta janela (as abas leem daqui)
    TABFILE="$P.aba"        # aba que a janela deve mostrar ao (re)abrir
    NBFILE="$P.nb"          # pid da janela principal
    MAINFILE="$P.main"      # pid deste script (para saber se já há janela aberta)
    RELOAD="$P.reload"      # marca: reabrir a janela (abas mudaram)
    GENFILE="$P.gen"        # identifica a janela atual (os loops saem se mudar)
    INFO="$P.info"
}
janela_aberta() {        # já existe uma janela viva para o volume $1?
    local f pid; f="/tmp/btrfs_gerenciador.$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_').main"
    [ -s "$f" ] || return 1
    pid=$(cat "$f"); kill -0 "$pid" 2>/dev/null
}
if [ -n "${BTRFS_INST:-}" ]; then            # ações chamadas pelos cliques: mesma janela
    INST="$BTRFS_INST"; P="/tmp/btrfs_gerenciador.$INST"
    VOLFILE="$P.vol"; TABFILE="$P.aba"; NBFILE="$P.nb"; MAINFILE="$P.main"
    RELOAD="$P.reload"; GENFILE="$P.gen"; INFO="$P.info"
fi

# A árvore: Menu (raiz) -> abas. Cada aba tem arquivos de estado próprios.
KINDS="balance scrub defrag backup"         # tarefas que rodam em segundo plano
ABAS="status $KINDS"                        # ordem das abas ao lado do Menu
nome_aba() {
    case "$1" in
        status)  echo "Status ao vivo" ;;
        balance) echo "Balance" ;;
        scrub)   echo "Scrub" ;;
        defrag)  echo "Desfragmentar" ;;
        backup)  echo "Backup" ;;
    esac
}
arq() { echo "/tmp/btrfs_gerenciador.$INST.$1.$2"; }     # arq <aba> <pid|log|stop|tit|aba>
tarefa_rodando() {       # vivo e não "zumbi" (já terminou mas ainda não foi recolhido)
    local p pid; p=$(arq "$1" pid)
    [ -s "$p" ] || return 1
    pid=$(cat "$p")
    kill -0 "$pid" 2>/dev/null || return 1
    ! grep -q ') Z' "/proc/$pid/stat" 2>/dev/null
}
tarefas_ativas() {       # uma linha por tarefa rodando
    local k
    for k in $KINDS; do
        tarefa_rodando "$k" && cat "$(arq "$k" tit)" 2>/dev/null
    done
}
esc() { sed 's/&/\&amp;/g; s/</\&lt;/g'; }

# ---------------------------------------------------------------- volumes
montagens() { awk '$3=="btrfs"{gsub(/\\040/," ",$2); print $2}' /proc/mounts | sort -u; }

descricao_volume() {
    case "$1" in
        /userdata) echo "Disco principal do Batocera (jogos, configurações, seus scripts)" ;;
        /media/Backup*) echo "Disco de backup" ;;
        *) echo "Outro volume btrfs" ;;
    esac
}

escolher_volume() {
    # A lista SEMPRE mostra /userdata e /media/Backup (mesmo desmontado), mais
    # qualquer outro btrfs que esteja montado.
    local lista sel m livre desc args montados
    while true; do
        montados=$(montagens)
        lista=$( { echo /userdata; echo /media/Backup; echo "$montados"; } | awk 'NF && !visto[$0]++' )
        args=()
        while IFS= read -r m; do
            [ -z "$m" ] && continue
            if echo "$montados" | grep -qxF "$m"; then
                desc=$(descricao_volume "$m")
                livre=$(df -h "$m" 2>/dev/null | awk 'NR==2{print $4}')
            else
                desc="$(descricao_volume "$m") — NÃO montado agora"
                livre="—"
            fi
            args+=("$m" "$desc" "$livre")
        done <<< "$lista"
        sel=$(UI_W=700 UI_H=360 UI_NAO="Sair" UI_SIM="Escolher" ui_lista "$TITULO" \
        "<b>Escolha em qual disco você quer trabalhar.</b>\n\nUm <i>volume</i> é um disco ou partição formatado em btrfs. Todas as ações deste programa vão valer só para o volume escolhido aqui.\n<b>Escolher não altera nada</b>; só define onde os comandos serão aplicados. Para ver outro volume ao mesmo tempo, abra o script de novo (ou use <b>Trocar de volume</b>)." \
        "Pasta|O que é|Livre" "${args[@]}") || return 1
        VOL=$(echo "$sel" | tr -d '|')
        [ -n "$VOL" ] || return 1
        if echo "$montados" | grep -qxF "$VOL"; then
            return 0
        fi
        msg "O volume <b>$VOL</b> não está montado agora.\n\nMonte o disco e escolha de novo."
    done
}


# ------------------------------------------------------ conteúdo ao vivo das abas
# Cada aba mostra um texto que se atualiza sozinho (cabeçalho, barra e as últimas linhas do log) (só reescreve
# quando algo mudou, para não pular a rolagem). Os loops saem sozinhos quando a
# janela é recriada ($GENFILE muda).
# ------------------------------------------------------------ barra de progresso
# barra_progresso <atual> <máximo> [texto]  ->  Texto [#####-----] 50%
barra_progresso() {
    local atual=$1 max=$2 texto=${3:-Progresso Total:} tam=25 pct cheias vazias
    [[ "$atual" =~ ^[0-9]+$ ]] || atual=0
    [[ "$max" =~ ^[0-9]+$ ]] || max=1
    [ "$max" -eq 0 ] && max=1
    [ "$atual" -gt "$max" ] && atual=$max
    pct=$(( atual * 100 / max ))
    cheias=$(( atual * tam / max ))
    vazias=$(( tam - cheias ))
    printf '%s [%s%s] %d%%\n' "$texto" "$(printf '%*s' "$cheias" '' | tr ' ' '#')" "$(printf '%*s' "$vazias" '' | tr ' ' '-')" "$pct"
}

# Mostra o progresso de uma tarefa que está rodando (nada se não der para medir).
#   balance -> "X out of about Y chunks" do btrfs balance status
#   scrub   -> porcentagem de "Bytes scrubbed" do btrfs scrub status
#   defrag  -> arquivos já processados / total de arquivos (estimativa)
#   backup  -> porcentagem do rsync --info=progress2
progresso_tarefa() {
    local k="$1" v log b sc p n tot max nota
    tarefa_rodando "$k" || return 0
    v=$(cat "$VOLFILE" 2>/dev/null); log=$(arq "$k" log)
    case "$k" in
        balance)
            b=$(btrfs balance status "$v" 2>&1)
            if [[ "$b" =~ ([0-9]+)\ out\ of\ about\ ([0-9]+)\ chunks ]]; then
                barra_progresso "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "Balance (blocos)      :"
            fi ;;
        scrub)
            sc=$(btrfs scrub status "$v" 2>&1)
            p=$(printf '%s' "$sc" | grep -oE '\([0-9.]+%\)' | head -1 | tr -d '()%')
            [ -n "$p" ] && barra_progresso "$(awk -v p="$p" 'BEGIN{printf "%d", p*100}')" 10000 "Scrub                 :" ;;
        defrag)
            # processados / total. Enquanto a contagem de arquivos não termina, o total
            # é o "encontrado até agora" e vai crescendo (a barra pode oscilar, mas
            # sempre marca quanto já foi feito em relação ao que se sabe).
            n=$(grep -c '^/' "$log" 2>/dev/null); tot=$(cat "$(arq defrag total)" 2>/dev/null)
            p=$(cat "$(arq defrag total).parcial" 2>/dev/null)
            nota=""
            if [[ "$tot" =~ ^[0-9]+$ ]] && [ "$tot" -gt 0 ]; then
                max=$tot
            elif [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 0 ]; then
                nota="  (contando: $p encontrados até agora)"
                max=$p
                [ "$n" -ge "$max" ] && max=$(( n + 1 ))      # contando: nunca marca 100%
            else                                              # a contagem ainda não achou nada
                barra_progresso 0 1 "Desfragmentar (estim.):"
                echo "                         $n arquivos desfragmentados (contando o total...)"
                return 0
            fi
            [ "$n" -gt "$max" ] && max=$n
            barra_progresso "$n" "$max" "Desfragmentar (estim.):"
            echo "                         $n de ~$max arquivos$nota" ;;
        backup)
            p=$(tail -c 4000 "$log" 2>/dev/null | tr '\r' '\n' | grep -oE '[0-9]+%' | tail -1 | tr -d '%')
            [ -n "$p" ] && barra_progresso "$p" 100 "Backup                :" ;;
    esac
}

# Desfragmentar não informa o total: conta os arquivos em segundo plano (com
# prioridade baixa, mas não "ociosa", senão a desfragmentação nunca deixaria a
# contagem terminar) para a barra ser uma estimativa. Enquanto conta, grava o
# parcial em <total>.parcial. Termina sozinho ou ao finalizar a tarefa.
contar_arquivos() {      # contar_arquivos <volume> <arquivo-do-total>
    local vol="$1" out="$2" pre=""
    command -v nice >/dev/null 2>&1 && pre="nice -n 19"
    command -v ionice >/dev/null 2>&1 && pre="$pre ionice -c2 -n7"
    $pre find "$vol" -xdev -type f 2>/dev/null | awk -v f="$out" 'NR % 200 == 0 { print NR > (f ".parcial"); close(f ".parcial") } END { print NR > f }'
}
contar_arquivos_defrag() {   # contar_arquivos_defrag [pasta]
    local t d="${1:-$VOL}"; t=$(arq defrag total)
    rm -f "$t" "$t.parcial"
    nohup bash "$SELF" --contar "$d" "$t" >/dev/null 2>&1 &
    echo $! > "$(arq defrag count.pid)"
}

janela_atual() { [ "$(cat "$GENFILE" 2>/dev/null)" = "$1" ]; }

loop_status() {          # aba Status: os 3 comandos "watch" + tarefas rodando
    # watch -n 5 -d btrfs filesystem usage ./   (detalhado)
    # watch -n 1 df -h ./                       (sem detalhes)
    # watch -n 2 btrfs balance status ./        (só aparece se houver balance rodando)
    local gen="$1" v tarefa bal uso="" df saida ant="" i=0
    while janela_atual "$gen"; do
        v=$(cat "$VOLFILE" 2>/dev/null)
        [ $(( i % 5 )) -eq 0 ] && uso=$(btrfs filesystem usage "$v" 2>&1)
        df=$(df -h "$v" 2>&1)
        if [ $(( i % 2 )) -eq 0 ]; then
            bal=$(btrfs balance status "$v" 2>&1)
            case "$bal" in *"No balance found"*) bal="" ;; esac
        fi
        tarefa=$(tarefas_ativas | tr '\n' ';'); tarefa=${tarefa%;}; tarefa=${tarefa//;/  |  }
        [ -n "$tarefa" ] && tarefa="RODANDO — $tarefa" || tarefa="nenhuma tarefa rodando"
        saida="Volume: $v   |   Tarefa: $tarefa"$'\n\n'
        saida="$saida\$ watch -n 5 -d btrfs filesystem usage $v   (detalhado)"$'\n'"$uso"$'\n\n'
        saida="$saida\$ watch -n 1 df -h $v   (sem detalhes)"$'\n'"$df"
        # o bloco do balance só aparece enquanto existe um balance rodando
        [ -n "$bal" ] && saida="$saida"$'\n\n'"\$ watch -n 2 btrfs balance status $v"$'\n'"$bal"
        if [ "$saida" != "$ant" ]; then emitir "$saida"; ant="$saida"; fi
        i=$(( i + 1 ))
        [ -n "$UI_UMA_VEZ" ] && break
        sleep 1
    done
}

# Últimas N linhas do log. Enquanto a tarefa roda, uma última linha INCOMPLETA
# (cortada no meio de um caminho, porque o programa grava em blocos) é escondida.
ultimas_linhas() {       # ultimas_linhas <log> <tarefa> [N]
    local log="$1" k="$2" n="${3:-14}" txt
    txt=$(tail -n $(( n + 1 )) "$log" 2>/dev/null)
    if tarefa_rodando "$k" && [ -n "$(tail -c 1 "$log" 2>/dev/null)" ]; then
        txt=$(printf '%s\n' "$txt" | sed '$d')
    else
        txt=$(printf '%s\n' "$txt" | tail -n "$n")
    fi
    printf '%s' "$txt"
}

loop_aba() {             # abas das tarefas: andamento (balance/scrub) + barra + log
    # O log é relido ~5 vezes por segundo (as linhas do desfragmentar passam quase
    # na hora, como num terminal); o andamento e a barra, 1 vez por segundo.
    local gen="$1" k="$2" v est bloco topo="" saida ant="" log prog i=0 tam tam_ant="" n=14 pausa=0.2
    log=$(arq "$k" log)
    case "$k" in defrag|backup) n=22 ;; esac       # sem bloco de status: cabem mais linhas
    sleep 0.2 2>/dev/null || pausa=1
    while janela_atual "$gen"; do
        if [ $(( i % 5 )) -eq 0 ]; then
            v=$(cat "$VOLFILE" 2>/dev/null)
            bloco=""
            case "$k" in
                balance)
                    bloco=$(btrfs balance status "$v" 2>&1)
                    case "$bloco" in *"No balance found"*) bloco="" ;; esac
                    [ -n "$bloco" ] && bloco=$(printf '$ btrfs balance status %s\n%s\n\n' "$v" "$bloco") ;;
                scrub)
                    tarefa_rodando scrub && bloco=$(printf '$ btrfs scrub status %s\n%s\n\n' "$v" "$(btrfs scrub status "$v" 2>&1)") ;;
            esac
            if tarefa_rodando "$k"; then est="RODANDO — $(cat "$(arq "$k" tit)" 2>/dev/null)"
            elif [ -s "$(arq "$k" tit)" ]; then est="parada ou terminada — $(cat "$(arq "$k" tit)")"
            else est="nenhuma tarefa iniciada ainda (use o Menu para iniciar)"; fi
            topo="Volume: $v   |   $est"$'\n\n'
            [ -n "$bloco" ] && topo="$topo$bloco"$'\n\n'
            prog=$(progresso_tarefa "$k")
            [ -n "$prog" ] && topo="$topo$prog"$'\n\n'
            tam_ant=""                                  # força redesenhar com o topo novo
        fi
        tam=$(stat -c %s "$log" 2>/dev/null)
        if [ "$tam" != "$tam_ant" ]; then               # só relê o log se ele cresceu
            tam_ant="$tam"
            if [ "$k" = backup ]; then   # o rsync atualiza a linha de progresso com \r: não despeja no log
                saida="$topo$(tail -c 60000 "$log" 2>/dev/null | tr '\r' '\n' | grep -v 'to-chk\|to-check' | tail -n "$n")"
            else
                saida="$topo$(ultimas_linhas "$log" "$k" "$n")"
            fi
            if [ "$saida" != "$ant" ]; then emitir "$saida"; ant="$saida"; fi
        fi
        i=$(( i + 1 ))
        [ -n "$UI_UMA_VEZ" ] && break
        sleep "$pausa"
    done
}

# --------------------------------------------------------- abas e tarefas
# Reabre a janela mostrando a aba pedida (menu, status, balance, ...).
abrir_aba() {
    echo "$1" > "$TABFILE"
    case "$UI" in
        yad)  touch "$RELOAD"; kill "$(cat "$NBFILE" 2>/dev/null)" 2>/dev/null ;;
        html) printf '%s %s\n' "$1" "$(date +%s%N)" > "$UI_DIR/ativa" ;;
    esac
}
abrir_tab() {            # abre (cria) a aba de um item do Menu e vai até ela
    touch "$(arq "$1" aba)"
    abrir_aba "$1"
}
fechar_aba() {
    rm -f "$(arq "$1" aba)"
    abrir_aba menu
}
# Botão único da aba: "■ Finalizar <tarefa>" enquanto a tarefa roda; depois de
# finalizada (ou terminada) o botão vira "✕ Fechar <tarefa>" e fecha a aba.
# A aba NUNCA fecha com a tarefa rodando.
finalizar_pedido() {
    local k="$1" i
    if tarefa_rodando "$k"; then
        parar_tarefa "$k"
        for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
            tarefa_rodando "$k" || break
            sleep 0.2
        done
        abrir_aba "$k"          # reabre na mesma aba: o botão agora é "Fechar"
    else
        fechar_aba "$k"
    fi
}

ja_rodando() {           # avisa e retorna 0 se a tarefa já está rodando
    tarefa_rodando "$1" || return 1
    msg "Já existe um <b>$(nome_aba "$1")</b> rodando.\n\nPara iniciar outro, finalize este antes (botão <b>■ Finalizar</b>)."
    return 0
}

# uso: rodar <tarefa> "Título" "comando para parar (ou vazio)" comando args...
# Inicia em segundo plano (continua mesmo se a janela fechar). Retorna 0 se
# iniciou. Quem chama abre a aba com abrir_tab.
rodar() {
    local k="$1" titulo="$2" parar="$3" log
    shift 3
    ja_rodando "$k" && return 1
    log=$(arq "$k" log)
    : > "$log"
    echo "\$ $*" >> "$log"
    echo "$titulo" > "$(arq "$k" tit)"
    echo "$parar" > "$(arq "$k" stop)"
    # Programas em C só gravam em arquivo em blocos grandes, então o log "travava"
    # (os caminhos ficavam parados). stdbuf -oL faz cada linha aparecer na hora.
    local cmd=("$@")
    command -v stdbuf >/dev/null 2>&1 && cmd=(stdbuf -oL -eL "$@")
    nohup bash -c '"$@" >> "$0" 2>&1; r=$?; echo "" >> "$0"; echo "== terminou (código $r) ==" >> "$0"' "$log" "${cmd[@]}" >/dev/null 2>&1 &
    echo $! > "$(arq "$k" pid)"
    return 0
}

parar_tarefa() {         # parar_tarefa <tarefa>
    local k="$1" pid parar
    tarefa_rodando "$k" || return 0
    pid=$(cat "$(arq "$k" pid)"); parar=$(cat "$(arq "$k" stop)" 2>/dev/null)
    pkill -TERM -P "$pid" 2>/dev/null
    kill "$pid" 2>/dev/null
    if [ "$k" = defrag ] && [ -s "$(arq defrag count.pid)" ]; then
        pkill -TERM -P "$(cat "$(arq defrag count.pid)")" 2>/dev/null; kill "$(cat "$(arq defrag count.pid)")" 2>/dev/null
    fi
    [ -n "$parar" ] && sh -c "$parar" >/dev/null 2>&1
    { echo ""; echo "== interrompida pelo usuário =="; } >> "$(arq "$k" log)"
}

ajuda() {
    cat > "$INFO" <<'TXT'
COMO USAR (é uma árvore)
  O Menu é a raiz e fica sempre aberto. Dois cliques em Balance, Scrub,
  Desfragmentar ou Backup abrem uma janelinha para escolher a opção; ao
  confirmar, a tarefa começa e abre a aba dela, ao lado do Menu, com o
  andamento ao vivo. "Espaço livre ao vivo" abre a aba Status.
  Se a aba nova não abrir sozinha, é só clicar nela.
  Cada aba de tarefa tem UM botão embaixo. Com a tarefa rodando ele é
  "■ Finalizar ...": interrompe a tarefa e a aba fica aberta mostrando o log.
  Depois ele vira "✕ Fechar ..." e fecha a aba. A aba NÃO fecha enquanto a
  tarefa estiver rodando.
  Dá para rodar balance, scrub, desfragmentação e backup ao mesmo tempo,
  cada um na sua aba. A tarefa continua mesmo se você fechar a janela.

O QUE É CADA COISA

Volume
  Disco ou partição formatado em btrfs. O /userdata é o disco do
  Batocera. O /media/Backup é o seu disco de backup.

Situação do volume
  Só mostra informações (espaço usado, livre, estado do balance e do
  scrub). Não altera nada. Pode abrir à vontade.

Balance
  Reorganiza o espaço interno do disco. Ajuda quando o disco diz que
  está cheio mas ainda tem espaço livre. Mexe só na organização
  interna; seus arquivos não são apagados. Pode demorar.

Scrub
  Faz uma "revisão" do disco: lê tudo e confere se algum dado estragou.
  Não apaga nem muda seus arquivos. Demora, e o disco fica mais lento
  enquanto roda.

Compressão
  Faz os arquivos NOVOS ocuparem menos espaço. Você escolhe a pasta
  e o nível (ex.: zstd:2). Níveis altos deixam a gravação mais lenta
  e usam mais processador. Não mexe nos arquivos que já existem.

Desfragmentar
  Reescreve os arquivos existentes juntos e já aplica a compressão
  escolhida. Demora muito. Se você usa snapshots ou cópias reflink,
  pode ocupar mais espaço.

Backup (rsync)
  Copia uma pasta para outra. Vem marcado "só simular", que mostra
  o que seria copiado sem copiar nada.

ROTINA SUGERIDA
  - De vez em quando: Scrub (a cada 1 ou 2 meses).
  - Disco enchendo: Balance 0%, depois 5%, 20%, só se precisar 50%.
    (80% e 100% só em último caso: são pesados e desgastam o disco.)
  - Compressão: defina uma vez e deixe.
  - Desfragmentar: raramente, só se quiser comprimir o que já existe.
  - Antes de mudanças grandes: faça o Backup.

NA DÚVIDA: "Situação do volume" e "Ver compressão" nunca alteram nada.
TXT
    ui_texto "Ajuda" "$INFO"
}

situacao() {
    local rc
    while true; do
        {
            echo "Esta tela SÓ MOSTRA informações. Nada é alterado."
            echo
            echo "=== USO DO DISCO ($VOL) ==="
            echo "(Device size = tamanho total | Used = usado | Free = livre)"
            btrfs filesystem usage -h "$VOL" 2>&1
            echo; echo "=== ESPAÇO (df -h) ==="
            df -h "$VOL" 2>&1
            echo; echo "=== COMPRESSÃO DA PASTA ==="
            echo "(vazio = sem compressão definida)"
            btrfs property get "$VOL" compression 2>&1
            echo; echo "=== BALANCE ==="
            echo "(\"No balance found\" = nenhum balance rodando)"
            btrfs balance status "$VOL" 2>&1
            echo; echo "=== SCRUB ==="
            echo "(mostra o último scrub e se achou erros)"
            btrfs scrub status "$VOL" 2>&1
        } > "$INFO"
        ui_texto "Situação — $VOL" "$INFO" refresh
        rc=$?
        [ $rc -eq 2 ] || break
    done
}

# ------------------------------------------------------------- compressão
escolher_comp() {
    local c
    c=$(UI_W=640 UI_H=320 UI_NAO="Voltar" UI_SIM="OK" ui_lista "$1" \
        "$2" \
        "Compressão|Descrição" \
        "zstd" "Recomendada: boa economia de espaço e rápida." \
        "lzo" "Mais leve para o processador, economiza menos." \
        "zlib" "Economiza mais, porém mais lenta." \
        "nenhuma" "Sem compressão.") || return 1
    COMP=$(echo "$c" | tr -d '|')
    [ -n "$COMP" ]
}
# Escolhe a pasta onde a propriedade de compressão será lida/definida.
# Resultado em PASTA. Volta 1 se cancelar ou se a pasta não servir.
escolher_pasta_comp() {   # escolher_pasta_comp <título> <texto>
    local out tipo
    out=$(ui_pasta "$1" "$2" "$VOL") || return 1
    PASTA=${out%%|*}
    [ -n "$PASTA" ] || PASTA="$VOL"
    [ -d "$PASTA" ] || { msg "Essa pasta não existe:\n$PASTA"; return 1; }
    tipo=$(stat -f -c %T "$PASTA" 2>/dev/null)
    if [ -n "$tipo" ] && [ "$tipo" != "btrfs" ]; then
        msg "Essa pasta não está em um volume btrfs (é <b>$tipo</b>).\n\nEscolha uma pasta dentro do volume btrfs."
        return 1
    fi
    return 0
}

# Algoritmo + nível para a PROPRIEDADE da pasta. (A desfragmentação usa só o
# algoritmo, sem nível, por isso ela continua usando escolher_comp.)
escolher_comp_nivel() {
    local c
    c=$(UI_W=700 UI_H=480 UI_NAO="Voltar" UI_SIM="OK" ui_lista "$1" \
        "$2" \
        "Compressão|Descrição" \
        "zstd:1" "Muito leve. Boa para processador fraco." \
        "zstd:2" "Leve, um pouco mais de economia que o zstd:1." \
        "zstd" "Padrão do zstd (nível 3). Um pouco mais de economia, mais CPU." \
        "zstd:4" "Intermediário: um pouco mais de economia que o zstd padrão." \
        "zstd:5" "Intermediário: gravação já mais pesada que o zstd:4." \
        "zstd:6" "Pesada ao gravar. Só para pasta que quase não muda." \
        "zstd:9" "Muito pesada. Pode travar máquina fraca ao gravar." \
        "zstd:15" "Máximo. Gravação lentíssima; só para arquivo morto." \
        "lzo" "A mais leve de todas, economiza menos." \
        "zlib" "Antiga e mais lenta que o zstd, sem vantagem em espaço." \
        "nenhuma" "Sem compressão (bom para vídeo, ISO, CHD, zip, rar).") || return 1
    COMP=$(echo "$c" | tr -d '|')
    [ -n "$COMP" ]
}

ver_compressao() {
    escolher_pasta_comp "Ver compressão" "<b>Ver a compressão de qual pasta?</b>\n\nSó mostra. Não altera nada." || return
    msg "Pasta: <b>$PASTA</b>\n\n$(btrfs property get "$PASTA" compression 2>&1 | esc)\n\n(vazio = sem propriedade definida; vale a compressão do volume)"
}

definir_compressao() {
    local nota="" base res
    escolher_pasta_comp "Definir compressão — pasta" "<b>Em qual pasta definir a compressão?</b>\n\nO padrão é o <b>volume inteiro</b>. Para definir só em uma pasta, clique no botão ao lado do caminho e escolha. A propriedade vale para os arquivos <b>NOVOS</b> gravados nessa pasta (e nas subpastas novas)." || return
    escolher_comp_nivel "Definir compressão — $PASTA" "Compressão para os arquivos novos em <b>$PASTA</b>:" || return
    if [ "$COMP" = "nenhuma" ]; then
        # "none" desliga de verdade nesta pasta; "" só remove a propriedade (e vale o mount).
        btrfs property set "$PASTA" compression none > "$INFO" 2>&1 \
            || btrfs property set "$PASTA" compression "" > "$INFO" 2>&1
    else
        if ! btrfs property set "$PASTA" compression "$COMP" > "$INFO" 2>&1; then
            if [[ "$COMP" == *:* ]]; then
                base=${COMP%%:*}
                btrfs property set "$PASTA" compression "$base" > "$INFO" 2>&1
                nota="\n\n<b>Aviso:</b> este kernel não aceitou o nível ($COMP). Foi usado só <b>$base</b> (nível padrão)."
            fi
        fi
    fi
    res=$(btrfs property get "$PASTA" compression 2>&1 | esc)
    msg "Pasta: <b>$PASTA</b>\nPedido: <b>$COMP</b>\n\nAgora: $res\n$(esc < "$INFO")$nota"
}

# ----------------------------------------------------------- desfragmentar
iniciar_defrag() {       # iniciar_defrag <zstd|lzo|zlib|nenhuma>
    local COMP="$1" dir="${2:-$VOL}" livre aviso=""
    ja_rodando defrag && return
    livre=$(df -B1 --output=avail "$dir" 2>/dev/null | tail -n 1 | tr -d ' ')
    if [[ "$livre" =~ ^[0-9]+$ ]] && [ "$livre" -lt 5368709120 ]; then
        aviso="<b>ATENÇÃO:</b> só restam $(( livre / 1048576 )) MiB livres. Desfragmentar com o disco quase cheio pode falhar ou travar. Libere espaço antes.\n\n"
    fi
    sim "${aviso}Desfragmentar <b>$dir</b> (e todas as subpastas) usando <b>$COMP</b>?\n\n<b>Não apaga arquivos</b>, mas demora bastante (pode ser horas) e escreve muito no disco. Se você usa snapshots ou cópias reflink, o espaço usado pode aumentar.\nVocê pode finalizar a qualquer momento pelo botão <b>■ Finalizar Desfragmentar</b> (os dados ficam seguros; o que já foi desfragmentado continua assim)." || return
    if [ "$COMP" = "nenhuma" ]; then
        rodar defrag "Desfragmentar — $dir" "" btrfs filesystem defragment -r -v "$dir" && { contar_arquivos_defrag "$dir"; abrir_tab defrag; }
    else
        rodar defrag "Desfragmentar ($COMP) — $dir" "" btrfs filesystem defragment -r -v -c"$COMP" "$dir" && { contar_arquivos_defrag "$dir"; abrir_tab defrag; }
    fi
}

# ------------------------------------------------------------------ backup
iniciar_backup() {       # iniciar_backup <"Sem --delete"|"Com --delete">
    local modo="$1" out src dst dry cmdtxt
    local args=(-avh --stats)
    ja_rodando backup && return
    rsync --help 2>&1 | grep -q -- '--info' && args+=(--info=progress2)   # barra de progresso (rsync >= 3.1)
    out=$(UI_SIM="Executar" ui_form "Backup — $modo" \
        "<b>$modo</b>\n<b>Deixe \"só simular\" marcado na primeira vez:</b> mostra o que seria feito, sem copiar nem apagar nada." \
        "ENTD|Origem (copiar DE)|/userdata/" \
        "ENTD|Destino (copiar PARA)|/media/Backup/batocera/" \
        "CHK|Só simular (não altera nada)|TRUE") || return
    IFS='|' read -r src dst dry _ <<< "$out"
    [ -d "$src" ] || { msg "Origem não existe:\n$src"; return; }
    [ -n "$dst" ] || { msg "Informe o destino."; return; }

    [ "$dry" = "TRUE" ] && args+=(-n)
    [ "$modo" = "Com --delete" ] && args+=(--delete)
    case "$src" in */) ;; *) src="$src/" ;; esac
    cmdtxt="rsync ${args[*]} $src $dst"

    if [ "$modo" = "Com --delete" ] && [ "$dry" != "TRUE" ]; then
        sim "Este backup <b>APAGA</b> do destino tudo o que não existe na origem.\n\nComando:\n$cmdtxt\n\nContinuar?" || return
    else
        sim "Executar este comando?\n\n$cmdtxt" || return
    fi
    mkdir -p "$dst"
    rodar backup "Backup (rsync) — $modo" "" rsync "${args[@]}" "$src" "$dst" && abrir_tab backup
}

# ------------------------------------------- janelinhas de escolha (Menu)
menu_balance() {
    tarefa_rodando balance && { abrir_tab balance; return; }
    local o u
    o=$(UI_W=760 UI_H=420 UI_NAO="Voltar" UI_SIM="Executar" ui_lista "Balance — $VOL" \
        "<b>Para que serve:</b> reorganiza o espaço interno do disco e libera espaço preso.\n<b>Não apaga arquivos.</b> Comece pelo 0%; só suba para os valores maiores se precisar de mais espaço.\n<i>O número é o limite: pega os blocos de dados com até essa % de uso. Quanto maior, mais demora e mais desgasta o disco.</i>\n<i>As linhas <b>Uso N%</b> mexem só nos blocos de dados. Os blocos de metadados têm a linha própria <b>Metadados 5%</b>.</i>" \
        "Opção|O que faz" \
        "Uso 0%"   "Só limpa blocos vazios. Rápido e o mais seguro." \
        "Uso 5%"   "Junta blocos quase vazios (até 5% de uso). Rápido." \
        "Metadados 5%" "Só os blocos de metadados com até 5% de uso (-musage=5). Rápido; não mexe nos dados." \
        "Uso 20%"  "Junta blocos com até 20% de uso. Mais demorado." \
        "Uso 50%"  "Junta blocos com até 50% de uso. Bem demorado." \
        "Uso 80%"  "Junta blocos com até 80% de uso. Muito demorado, reescreve quase o disco todo." \
        "Uso 99%"  "Junta blocos com até 99% de uso. Muito demorado, reescreve quase o disco todo." \
        "Uso 100%" "Balance completo: reescreve TODOS os blocos. Demora horas e desgasta o disco. Raramente vale a pena.") || return
    o=$(echo "$o" | tr -d '|')
    case "$o" in
        "Metadados 5%")
            rodar balance "Balance -musage=5" "btrfs balance cancel $VOL" btrfs balance start -musage=5 "$VOL" && abrir_tab balance
            return ;;
        "Uso 0%")   u=0 ;;
        "Uso 5%")   u=5 ;;
        "Uso 20%")  u=20 ;;
        "Uso 50%")  u=50 ;;
        "Uso 80%")  u=80 ;;
        "Uso 99%")  u=99 ;;
        "Uso 100%") u=100 ;;
        *) return ;;
    esac
    # opções pesadas: pede confirmação antes de começar
    if [ "$u" -ge 80 ]; then
        sim "O balance com <b>${u}%</b> reescreve todos os blocos de dados que estejam com até ${u}% de uso.\n\nPode levar <b>horas</b>, deixa o disco lento e desgasta SSD/pendrive. Precisa de espaço livre não alocado (pelo menos 1 GiB).\n\nPrimeiro vale tentar 0%, 20% e 50%. Continuar mesmo assim?" || return
    fi
    rodar balance "Balance -dusage=$u" "btrfs balance cancel $VOL" btrfs balance start -dusage=$u "$VOL" && abrir_tab balance
}

menu_scrub() {
    tarefa_rodando scrub && { abrir_tab scrub; return; }
    local o
    o=$(UI_W=640 UI_H=280 UI_NAO="Voltar" UI_SIM="Executar" ui_lista "Scrub — $VOL" \
        "<b>Para que serve:</b> lê o disco inteiro e confere se algum dado estragou.\n<b>Não altera arquivos</b>, mas demora." \
        "Opção|O que faz" \
        "Iniciar scrub"   "Começa a revisão do disco." \
        "Continuar scrub" "Retoma uma revisão que foi cancelada.") || return
    o=$(echo "$o" | tr -d '|')
    case "$o" in
        "Iniciar scrub")   rodar scrub "Scrub" "btrfs scrub cancel $VOL" btrfs scrub start -B "$VOL" ;;
        "Continuar scrub") rodar scrub "Scrub (continuar)" "btrfs scrub cancel $VOL" btrfs scrub resume -B "$VOL" ;;
        *) return ;;
    esac && abrir_tab scrub
}

# Ponto de montagem (o "volume") em que uma pasta está.
ponto_montagem() {
    local m; m=$(stat -c %m "$1" 2>/dev/null)
    [ -n "$m" ] || m=$(df -P "$1" 2>/dev/null | awk 'NR==2{print $NF}')
    printf '%s' "$m"
}
# A pasta escolhida é de OUTRO volume: não executa aqui; oferece abrir o outro
# volume numa janela própria (que tem o seu Status, abas e progresso).
pasta_de_outro_volume() {   # pasta_de_outro_volume <pasta> <volume-dela>
    local pasta="$1" outro="$2"
    if janela_aberta "$outro"; then
        msg "A pasta <b>$pasta</b> está no volume <b>$outro</b>, mas esta janela é do volume <b>$VOL</b>.\n\nPor segurança, aqui não desfragmento pastas de outro volume.\nO volume <b>$outro</b> <b>já está aberto em outra janela</b>: use o Desfragmentar dela."
        return 1
    fi
    if UI_W=600 UI_NAO="Voltar" UI_SIM="Abrir $outro em outra janela" ui_sim "A pasta <b>$pasta</b> está no volume <b>$outro</b>, mas esta janela é do volume <b>$VOL</b>.\n\nPor segurança, aqui não desfragmento pastas de outro volume.\nQuer abrir o volume <b>$outro</b> em <b>outra janela</b>? Lá você escolhe Desfragmentar de novo (o Status e o progresso ficam no disco certo)."; then
        BTRFS_UI_DIR= nohup setsid bash "$SELF" --abrir "$outro" >/dev/null 2>&1 &
    fi
    return 1
}

menu_defrag() {
    tarefa_rodando defrag && { abrir_tab defrag; return; }
    local out dir tipo mp
    escolher_comp "Desfragmentar — $VOL" "<b>Para que serve:</b> reescreve os arquivos existentes e aplica a compressão escolhida.\n<b>Não apaga arquivos</b>, mas demora bastante (pode ser horas) e escreve muito no disco.\nEscolha a compressão que será aplicada:" || return
    out=$(ui_pasta "Desfragmentar — pasta" "<b>Qual pasta desfragmentar?</b>\n\nO padrão é o <b>volume inteiro</b>. Para desfragmentar só uma parte (por exemplo <i>/userdata/roms</i>), clique no botão ao lado do caminho e escolha a pasta. Todas as subpastas dela também serão desfragmentadas." "$VOL") || return
    dir=${out%%|*}
    [ -n "$dir" ] || dir="$VOL"
    [ -d "$dir" ] || { msg "Essa pasta não existe:\n$dir"; return; }
    tipo=$(stat -f -c %T "$dir" 2>/dev/null)
    if [ -n "$tipo" ] && [ "$tipo" != "btrfs" ]; then
        msg "Essa pasta não está em um volume btrfs (é <b>$tipo</b>).\n\nEscolha uma pasta dentro do volume btrfs."
        return
    fi
    mp=$(ponto_montagem "$dir")
    if [ -n "$mp" ] && [ "$mp" != "$VOL" ]; then
        pasta_de_outro_volume "$dir" "$mp"
        return
    fi
    iniciar_defrag "$COMP" "$dir"
}

menu_backup() {
    tarefa_rodando backup && { abrir_tab backup; return; }
    local modo
    modo=$(UI_W=760 UI_H=340 UI_NAO="Voltar" UI_SIM="Continuar" ui_lista "Backup com rsync" \
        "<b>Escolha o tipo de backup:</b>\n\n<b>Sem --delete:</b> copia arquivos novos e atualiza os que mudaram. <b>Nunca apaga nada</b> no destino (o mais seguro).\n<b>Com --delete:</b> deixa o destino <b>idêntico</b> à origem. Arquivos que só existem no destino são <b>APAGADOS</b>." \
        "Tipo|Comando" \
        "Sem --delete" "rsync -avh --stats ORIGEM DESTINO" \
        "Com --delete" "rsync -avh --stats --delete ORIGEM DESTINO") || return
    modo=$(echo "$modo" | tr -d '|')
    [ -n "$modo" ] || return
    iniciar_backup "$modo"
}

# ------------------------------------------------------ compressão (popup)
menu_compressao() {
    local c
    c=$(UI_W=640 UI_H=280 UI_NAO="Voltar" UI_SIM="OK" ui_lista "Compressão — $VOL" \
        "A compressão vale para arquivos <b>NOVOS</b>, na pasta que você escolher (com nível, como zstd:2). Os que já existem só mudam se você usar <b>Desfragmentar</b>." \
        "Ação|O que faz" \
        "Ver compressão atual" "Mostra a compressão de uma pasta. Não altera nada." \
        "Definir compressão" "Escolhe pasta, algoritmo e nível para arquivos novos.") || return
    c=$(echo "$c" | tr -d '|')
    case "$c" in
        Ver*)     ver_compressao ;;
        Definir*) definir_compressao ;;
    esac
}

# ---------------------------------------------------- conteúdo fixo da árvore
# Linhas do Menu (raiz): ação | o que faz | o que abre
MENU_LINHAS=(
    "Espaço livre ao vivo" "usage, df e balance status se atualizando sozinhos." "Abre a aba Status"
    "Balance" "Reorganiza o espaço interno e libera espaço preso." "Escolhe e abre a aba Balance"
    "Scrub" "Confere se algum dado estragou." "Escolhe e abre a aba Scrub"
    "Desfragmentar" "Reescreve e comprime os arquivos (volume inteiro ou uma pasta)." "Escolhe e abre a aba Desfragmentar"
    "Backup (rsync)" "Copia uma pasta para outra, com ou sem --delete." "Escolhe e abre a aba Backup"
    "Compressão" "Arquivos novos passam a ocupar menos espaço (por pasta, com nível)." "Janela rápida"
    "Situação do volume" "Mostra espaço livre e o estado do disco." "Janela rápida"
    "Trocar de volume" "Escolhe outro disco para trabalhar." "Janela rápida"
    "Ajuda" "Explica cada item e uma rotina sugerida." "Janela rápida"
)

# ------------------------------------------------------------ ações dos cliques
executar_acao() {
    VOL=$(cat "$VOLFILE" 2>/dev/null)
    case "$1" in
        "Espaço livre ao vivo"*) abrir_tab status ;;
        "Balance"*)       menu_balance ;;
        "Scrub"*)         menu_scrub ;;
        "Desfragmentar"*) menu_defrag ;;
        "Backup"*)        menu_backup ;;
        "Compressão"*)         menu_compressao ;;
        "Situação do volume"*) situacao ;;
        "Trocar"*)
            local atual="$VOL"
            escolher_volume || return
            if [ "$VOL" = "$atual" ] || janela_aberta "$VOL"; then
                msg "O volume <b>$VOL</b> já está aberto numa janela.\n\nProcure essa janela (ou feche-a e abra de novo)."
            else
                BTRFS_UI_DIR= nohup setsid bash "$SELF" --abrir "$VOL" >/dev/null 2>&1 &
                msg "Abri <b>outra janela</b> para <b>$VOL</b>.\n\nEsta janela continua no volume <b>$atual</b>."
            fi ;;
        "Ajuda"*)   ajuda ;;
    esac
}

texto_cabecalho() { printf 'Volume: %s' "$(cat "$VOLFILE" 2>/dev/null)"; }
loop_conteudo() {        # loop_conteudo <gen> <aba>
    if [ "$2" = status ]; then loop_status "$1"; else loop_aba "$1" "$2"; fi
}

case "$1" in
    --acao)   shift; executar_acao "$*"; exit 0 ;;
    --contar) contar_arquivos "$2" "$3"; exit 0 ;;
    --finalizar) finalizar_pedido "$2"; exit 0 ;;
esac

mostrar_cursor_sempre        # cursor sempre visível enquanto a janela existir

# --------------------------------------------------------------- principal
# Árvore: Menu (raiz, sempre aberto) -> abas Status, Balance, Scrub,
# Desfragmentar e Backup, que só existem depois que você abre.
# Cada aba mostra o andamento ao vivo; o botão "■ Finalizar" (depois "✕ Fechar") fica embaixo.

# Se o sistema tiver xdotool, leva a janela até a aba recém-aberta.
# (O yad ignora --active-tab quando as abas são "plugs", por isso este truque.)
ir_para_aba() {          # ir_para_aba <número da aba>
    command -v xdotool >/dev/null 2>&1 || return 0
    [ "$1" -gt 1 ] 2>/dev/null || return 0
    local wid="" t i
    for t in 1 2 3 4 5 6 7 8 9 10 11 12; do
        wid=$(xdotool search --name "^$TITULO — $(cat "$VOLFILE")" 2>/dev/null | head -1)
        [ -n "$wid" ] && break
        sleep 0.25
    done
    [ -n "$wid" ] || return 0
    sleep 0.6
    xdotool windowfocus "$wid" 2>/dev/null
    # clica no rótulo da 1ª aba (canto superior esquerdo) para o foco ir para o
    # cabeçalho das abas; a lista do Menu engoliria o Ctrl+PageDown.
    xdotool mousemove --window "$wid" 45 25 click 1 2>/dev/null
    for (( i = 1; i < $1; i++ )); do xdotool key --clearmodifiers ctrl+Next; sleep 0.1; done
}

if [ "$1" = "--abrir" ]; then VOL="$2"; else escolher_volume || exit 0; fi
if janela_aberta "$VOL"; then
    msg "O volume <b>$VOL</b> já está aberto numa janela.\n\nEscolha outro volume, ou use a janela que já está aberta."
    exit 0
fi
definir_estado "$VOL"
echo $$ > "$MAINFILE"
trap 'rm -f "$MAINFILE"; ui_limpar' EXIT
echo "$VOL" > "$VOLFILE"
echo menu > "$TABFILE"
for k in $ABAS; do rm -f "$(arq "$k" aba)"; done
for k in $KINDS; do tarefa_rodando "$k" && touch "$(arq "$k" aba)"; done   # tarefas que ainda rodam voltam com a aba

painel_yad() {
while true; do
    rm -f "$RELOAD"
    key=$(( 20000 + RANDOM ))
    echo "$key" > "$GENFILE"
    plugs=""
    tabs=(--tab="Menu"); n=1; ativa=1
    alvo=$(cat "$TABFILE" 2>/dev/null)

    # aba 1: Menu (raiz)
    yad --plug=$key --tabnum=1 --list \
        --text="Dê <b>dois cliques</b> numa linha. Volume: <b>$(cat "$VOLFILE")</b>" \
        --column="Ação" --column="O que faz" --column="O que acontece" \
        "${MENU_LINHAS[@]}" \
        --dclick-action="bash $SELF --acao" >/dev/null 2>&1 &
    plugs="$!"

    # uma aba para cada item aberto (texto ao vivo) + o botão de fechar dela
    botoes=()
    for k in $ABAS; do
        [ -e "$(arq "$k" aba)" ] || continue
        n=$(( n + 1 )); tabs+=(--tab="$(nome_aba "$k")")
        [ "$alvo" = "$k" ] && ativa=$n
        if [ "$k" = status ]; then
            loop_status "$key" | yad --plug=$key --tabnum=$n --text-info --listen \
                --fontname="monospace 11" >/dev/null 2>&1 &
        else
            loop_aba "$key" "$k" | yad --plug=$key --tabnum=$n --text-info --listen \
                --fontname="monospace 10" >/dev/null 2>&1 &
        fi
        plugs="$plugs $!"
        if tarefa_rodando "$k"; then
            botoes+=(--button="■ Finalizar $(nome_aba "$k")!gtk-stop:bash $SELF --finalizar $k")
        else
            botoes+=(--button="✕ Fechar $(nome_aba "$k")!gtk-close:bash $SELF --finalizar $k")
        fi
    done

    yad --notebook --key=$key --center --title="$TITULO — $(cat "$VOLFILE")" \
        --width=920 --height=640 "${tabs[@]}" "${botoes[@]}" \
        --button="Sair:0" >/dev/null 2>&1 &
    echo $! > "$NBFILE"
    ir_para_aba "$ativa" &
    wait "$(cat "$NBFILE")"

    kill $plugs 2>/dev/null
    [ -e "$RELOAD" ] && continue   # uma ação pediu para reabrir (abas mudaram)
    break
done
}

case "$UI" in
    yad)      painel_yad ;;
    zenity|xmessage) painel_xmessage ;;
    html)     painel_html ;;
esac
echo fim > "$GENFILE"

ativas=$(tarefas_ativas)
if [ -n "$ativas" ]; then
    if sim "Ainda há tarefa(s) rodando:\n<b>$(echo "$ativas" | esc)</b>\n\nParar agora?\n(Se escolher Não, continuam rodando em segundo plano.)"; then
        for k in $KINDS; do parar_tarefa "$k"; done
        msg "Tarefas interrompidas."
    fi
fi
exit 0
