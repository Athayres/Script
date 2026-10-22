#!/bin/bash

export PROG_FIFO=$(mktemp -u)
export LOG_FIFO=$(mktemp -u)
mkfifo "$PROG_FIFO" "$LOG_FIFO"

cleanup() {
    rm -f "$PROG_FIFO" "$LOG_FIFO"
    [ -n "$TEMP_DIR" ] && rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

# --- 1. Seleção Dinâmica de Arquivos ---
ARQUIVOS_VALIDOS=()

while true; do
    TEXTO_LISTA=""
    if [ ${#ARQUIVOS_VALIDOS[@]} -gt 0 ]; then
        TEXTO_LISTA="Ordem atual de processamento:\n"
        for i in "${!ARQUIVOS_VALIDOS[@]}"; do
            TEXTO_LISTA+="  $((i+1)). ${ARQUIVOS_VALIDOS[$i]}\n"
        done
    else
        TEXTO_LISTA="Nenhum arquivo adicionado ainda."
    fi

    NOVO_ARQ=$(yad --file \
        --title="Seleção de Arquivo" \
        --text="$TEXTO_LISTA" \
        --width=600 --height=400 \
        --file-filter="Todos os Arquivos (*)|*" \
        --file-filter="Arquivos M3U8 (*.m3u8)|*.m3u8" \
        --file-filter="Arquivos M3U (*.m3u)|*.m3u" \
        --button="Fechar:3" \
        --button="Limpar Lista:2" \
        --button="Adicionar Mais Um:0" \
        --button="Concluir Seleção:1")

    RES=$?
    if [ $RES -eq 2 ]; then
        ARQUIVOS_VALIDOS=()
        continue
    elif [ $RES -eq 0 ] && [ -n "$NOVO_ARQ" ]; then
        ARQUIVOS_VALIDOS+=("$NOVO_ARQ")
    elif [ $RES -eq 1 ]; then
        [ -n "$NOVO_ARQ" ] && ARQUIVOS_VALIDOS+=("$NOVO_ARQ")
        break
    else
        exit 0
    fi
done

[ ${#ARQUIVOS_VALIDOS[@]} -eq 0 ] && exit 1

# --- 2. Tela de Configuração ---
CONFIGURACAO=$(yad --form \
    --title="Configuração do Validador M3U8" \
    --window-icon="video-display" \
    --width=600 --height=280 \
    --field="Arquivo Local de LOGOS (Opcional):FL" "" \
    --field="URL de LOGOS da Internet (Padrão Automático):TEXT" "https://iptv-org.github.io/iptv/index.m3u" \
    --field="Arquivo de Saída (deixe em branco p/ sobrescrever a entrada):SFL" "" \
    --field="Timeout por canal (segundos):NUM" "15!1..60!1" \
    --field="Verificações Paralelas (Threads):NUM" "30!1..100!1" \
    --field="Tentativas em caso de falha:NUM" "1!1..5!1" \
    --button="Cancelar:1" \
    --button="Iniciar Verificação:0")

[ $? -ne 0 ] && exit 0

export LOGO_FILE_LOCAL=$(echo "$CONFIGURACAO" | cut -d'|' -f1)
export LOGO_URL_ONLINE=$(echo "$CONFIGURACAO" | cut -d'|' -f2 | sed 's/^[ \t]*//;s/[ \t]*$//')
OUTP_BRUTO=$(echo "$CONFIGURACAO" | cut -d'|' -f3 | sed 's/^[ \t]*//;s/[ \t]*$//')
export TIMEOUT_CURL=$(echo "$CONFIGURACAO" | cut -d'|' -f4 | cut -d',' -f1)
export PARALELISMO=$(echo "$CONFIGURACAO" | cut -d'|' -f5 | cut -d',' -f1)
export TENTATIVAS=$(echo "$CONFIGURACAO" | cut -d'|' -f6 | cut -d',' -f1)

export TEMP_DIR=$(mktemp -d)

# Limiar de similaridade usado para decidir quando inserir "#-------#"
# entre canais consecutivos (mesmo valor padrão do IPTV-Suit).
export LIMIAR_AGRUPAMENTO="0.72"

# Saída: em branco sobrescreve a entrada (1 arquivo) ou gera
# "lista_ordem_arquivo.m3u8" (vários); se você informar um nome, usa esse nome.
if [ -n "$OUTP_BRUTO" ]; then
    export ARQUIVO_DESTINO="$OUTP_BRUTO"
elif [ ${#ARQUIVOS_VALIDOS[@]} -eq 1 ]; then
    export ARQUIVO_DESTINO="${ARQUIVOS_VALIDOS[0]}"
else
    export ARQUIVO_DESTINO="$(dirname "${ARQUIVOS_VALIDOS[0]}")/lista_ordem_arquivo.m3u8"
fi

export ARQUIVO_SAIDA="$TEMP_DIR/NOVO.m3u8"

testar_canal() {
    local index="$1"
    local temp_dir="$2"
    local timeout_curl="$3"
    local tentativas="$4"
    local cabecalho_file="$temp_dir/cab_$index.txt"
    local url_file="$temp_dir/url_$index.txt"

    local cabecalho="" url=""
    [ -f "$cabecalho_file" ] && cabecalho=$(cat "$cabecalho_file")
    [ -f "$url_file" ] && url=$(cat "$url_file")

    local nome_canal
    nome_canal=$(echo "$cabecalho" | grep '^#EXTINF' | head -n1 | cut -d ',' -f2-)
    [ -z "$nome_canal" ] && nome_canal="Canal Sem Nome"

    if [ -z "$url" ]; then
        printf "%s\n\n" "$cabecalho" > "$temp_dir/item_$index.tmp"
        echo "[SEM URL] - $nome_canal" >&4
        echo "VALIDO" > "$temp_dir/res_$index.status"
        return 0
    fi

    local sucesso=0
    local status_code=""
    if [[ "$url" =~ ^https?:// ]]; then
        local t=1
        while [ $t -le "$tentativas" ]; do
            status_code=$(timeout -k 2s "$((timeout_curl + 3))" curl -A "Kodi/21.2" -so /dev/null -w "%{http_code}" -L --connect-timeout 5 --max-time "$timeout_curl" "$url" 2>/dev/null)
            if [ "$status_code" -eq 200 ] 2>/dev/null; then
                local timeout_us=$(( timeout_curl * 1000000 ))
                PROBE=$(timeout --kill-after=3 "${timeout_curl}s" ffprobe -v error \
                    -show_entries stream=codec_type \
                    -of default=noprint_wrappers=1:nokey=1 \
                    -rw_timeout "$timeout_us" \
                    -timeout "$timeout_us" \
                    "$url" 2>/dev/null)
                HAS_VIDEO=$(echo "$PROBE" | grep -c "video")
                HAS_AUDIO=$(echo "$PROBE" | grep -c "audio")
                if [ "$HAS_VIDEO" -gt 0 ] && [ "$HAS_AUDIO" -gt 0 ]; then
                    sucesso=1
                    break
                fi
            fi
            ((t++))
            [ $t -le "$tentativas" ] && sleep 1
        done
    fi

    local kodi_props="#EXTVLCOPT:http-reconnect=true
#EXTVLCOPT:http-continuous=1
#EXTVLCOPT:http-continuous-seek=true
#EXTVLCOPT:http-user-agent=Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Gecko/20100101 Firefox/115.0
#KODIPROP:http-reconnect=true
#KODIPROP:inputstream=inputstream.ffmpegdirect
#KODIPROP:mimetype=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.manifest_type=hls
#KODIPROP:inputstream.ffmpegdirect.open_mode=ffmpeg
#KODIPROP:inputstream.ffmpegdirect.mime_type=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.is_realtime_stream=true
#KODIPROP:inputstream.ffmpegdirect.default_buffer_size=8388608
#KODIPROP:inputstream.ffmpegdirect.playback_buffer_size=16777216
#KODIPROP:inputstream.ffmpegdirect.network_timeout=20000000
#KODIPROP:inputstream.ffmpegdirect.stream_headers=User-Agent=Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Gecko/20100101 Firefox/115.0"

    if [ $sucesso -eq 1 ]; then
        printf "%s\n%s\n%s\n\n" "$cabecalho" "$kodi_props" "$url" > "$temp_dir/item_$index.tmp"
        echo "[OK] - $nome_canal" >&4
        echo "VALIDO" > "$temp_dir/res_$index.status"
    else
        # Mesmo tratamento do caso "SEM URL": mantém o cabeçalho (já com
        # tvg-id/tvg-name/tvg-logo aplicados) no lugar dele na lista, só sem
        # kodi_props/URL — não descarta nem move o canal pra outro lugar.
        printf "%s\n\n" "$cabecalho" > "$temp_dir/item_$index.tmp"
        echo "[OFFLINE] - $nome_canal" >&4
        echo "INVALIDO" > "$temp_dir/res_$index.status"
    fi
}
export -f testar_canal

executar_teste() {
    exec 3>"$PROG_FIFO"
    exec 4>"$LOG_FIFO"

    echo "0" >&3
    echo "# Carregando base de logos..." >&3

    export LOGO_SOURCE_LOCAL=""
    export LOGO_SOURCE_ONLINE=""

    if [ -n "$LOGO_FILE_LOCAL" ] && [ -f "$LOGO_FILE_LOCAL" ]; then
        export LOGO_SOURCE_LOCAL="$LOGO_FILE_LOCAL"
    fi

    if [ -n "$LOGO_URL_ONLINE" ]; then
        echo "# Baixando repositório de logos online..." >&3
        curl -s -L -A "Mozilla/5.0" --connect-timeout 10 "$LOGO_URL_ONLINE" -o "$TEMP_DIR/logos_online.m3u"
        if [ -s "$TEMP_DIR/logos_online.m3u" ]; then
            export LOGO_SOURCE_ONLINE="$TEMP_DIR/logos_online.m3u"
        fi
    fi

    echo "# Associando logos ausentes nos canais..." >&3

    python3 - "${ARQUIVOS_VALIDOS[@]}" << 'EOF' >&4
import sys, os, re, unicodedata
import gzip
import urllib.request
import xml.etree.ElementTree as ET
from difflib import SequenceMatcher

args = sys.argv[1:]
logo_local = os.environ.get("LOGO_SOURCE_LOCAL", "")
logo_online = os.environ.get("LOGO_SOURCE_ONLINE", "")
temp_dir = os.environ.get("TEMP_DIR", "")
logo_threshold = float(os.environ.get("LOGO_FUZZY_THRESHOLD", "0.85"))

def normalize(name: str) -> str:
    if not name: return ""
    s = name.upper()
    # NFKD já converte superescritos (²/³) em dígitos normais (2/3) aqui.
    s = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    s = re.sub(r"[\(\[][^\)\]]*[\)\]]", " ", s)

    # \d* em cada padrão remove um número colado ao token de qualidade (ex: "HD2",
    # "SD3", "UHD2") — isso é variante de stream, não identidade do canal. Um número
    # colado direto no nome do canal ("HBO2", "HBO²"->"HBO2") NÃO cai em nenhum
    # desses padrões, então fica intacto: é canal diferente (ex: HBO2 != HBO).
    NOISE_PATTERNS = [
        r"\bFULL\s*HD\d*\b", r"\bFHD\d*\b", r"\bUHD\d*\b", r"\b4K\d*\b", r"\bHD\d*\b", r"\bSD\d*\b",
        r"\bH265\b", r"\bH264\b", r"\bHEVC\b", r"\bLATIN AMERICA\b", r"\bBRAZIL\b",
        r"\bBRASIL\b", r"\bBR\b", r"\bUS\b", r"\bUSA\b"
    ]
    for pat in NOISE_PATTERNS:
        s = re.sub(pat, " ", s)

    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    return re.sub(r"\s+", " ", s).strip()

logo_map = {}

def load_logos(filepath):
    if not filepath or not os.path.isfile(filepath):
        return
    with open(filepath, 'r', encoding='utf-8', errors='ignore') as f:
        for line in f:
            line = line.strip()
            if line.startswith("#EXTINF"):
                m = re.search(r'tvg-logo="([^"]+)"', line, re.IGNORECASE)
                if m and m.group(1):
                    logo_url = m.group(1)
                    disp_name = line.split(",")[-1].strip() if "," in line else ""
                    norm_disp = normalize(disp_name)
                    if norm_disp and norm_disp not in logo_map:
                        logo_map[norm_disp] = logo_url

                    m_tvg = re.search(r'tvg-name="([^"]+)"', line, re.IGNORECASE)
                    if m_tvg and m_tvg.group(1):
                        norm_tvg = normalize(m_tvg.group(1))
                        if norm_tvg and norm_tvg not in logo_map:
                            logo_map[norm_tvg] = logo_url

load_logos(logo_local)
load_logos(logo_online)

def trailing_number(s: str):
    """Extrai o número final do nome (ex: 'HBO 2'/'HBO2' -> '2'; 'HBO' -> None).
    Números finais são canal diferente (HBO2/HBO² != HBO); já 'HBO HD²'/'HBO SD³'
    viram 'HBO' puro lá em cima no normalize() (número colado no HD/SD é variante
    de stream, não canal), então nem chegam a ter número aqui."""
    m = re.search(r"(\d+)$", s.replace(" ", ""))
    return m.group(1) if m else None

def find_logo(norm_name: str) -> str:
    if not norm_name: return ""
    if norm_name in logo_map: return logo_map[norm_name]

    num = trailing_number(norm_name)

    for key in logo_map:
        if trailing_number(key) != num:
            continue
        if len(key) >= 3 and (norm_name == key or norm_name.startswith(key + " ")):
            return logo_map[key]

    # Último recurso: chave mais parecida por similaridade de texto
    # (ex: "HBO PLUS" vs "HBO"), só usa se passar do limiar E o número final bater
    # (nunca deixa "HBO 2"/HBO2 pegar o logo de "HBO").
    best_key, best_score = None, 0.0
    for key in logo_map:
        if trailing_number(key) != num:
            continue
        score = SequenceMatcher(None, norm_name, key).ratio()
        if score > best_score:
            best_score, best_key = score, key
    if best_key is not None and best_score >= logo_threshold:
        return logo_map[best_key]

    return ""

# ----------------------------------------------------------------------
# EPG: lê os guias XMLTV listados no x-tvg-url (mesmos usados no cabeçalho
# gerado mais abaixo) e confere se o tvg-id de cada canal existe de
# verdade lá. Se não existir, tenta achar o id certo pelo nome (mesma
# lógica de normalização/aproximação do logo) e substitui. Falha de
# rede/parse em uma fonte não trava o script — só pula pra próxima; se
# todas falharem, os tvg-id ficam como estavam.
# ----------------------------------------------------------------------
EPG_URLS = [
    "https://iptv-epg.org/files/epg-br.xml",
    "https://i.mjh.nz/PlutoTV/br.xml.gz",
    "https://raw.githubusercontent.com/rootcoder/epgtv/main/guide.xml.gz",
    "https://awtv.nuvemplay.live/epg/guia.xml",
    "https://epgshare01.online/epgshare01/epg_ripper_BR2.xml.gz",
    "http://up.kiwi/epg/351921603109/34939156",
]

def fetch_epg_bytes(url, timeout=25):
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        data = resp.read()
    if data[:2] == b"\x1f\x8b":  # magic number gzip, mesmo se a URL não terminar em .gz
        try:
            data = gzip.decompress(data)
        except Exception:
            pass
    return data

epg_ids = set()
epg_name_to_id = {}
epg_best_richness = {}  # chave normalizada -> nº de <programme> da fonte escolhida pra ela
epg_fontes_ok = 0

def _epg_consider(key, cid, richness):
    """Só troca o id escolhido pra essa chave se a nova fonte tiver MAIS
    informação de programação (mais <programme>) pra esse canal específico —
    não importa quantos canais a fonte tem no total."""
    if not key:
        return
    if key not in epg_best_richness or richness > epg_best_richness[key]:
        epg_best_richness[key] = richness
        epg_name_to_id[key] = cid

print("# Baixando guia(s) EPG para conferir tvg-id...")
for _epg_url in EPG_URLS:
    try:
        _raw = fetch_epg_bytes(_epg_url)
        _root = ET.fromstring(_raw)
    except Exception as _e:
        print(f"[EPG] Falhou ({_epg_url}): {_e}")
        continue
    epg_fontes_ok += 1

    # Conta quantos <programme channel="ID"> existem pra cada id nessa fonte —
    # isso é "quanta informação de guia de programação" a fonte traz pra cada canal.
    _prog_count = {}
    for _pr in _root.findall("programme"):
        _pcid = (_pr.get("channel") or "").strip()
        if _pcid:
            _prog_count[_pcid] = _prog_count.get(_pcid, 0) + 1

    _n_canais = 0
    for _ch in _root.findall("channel"):
        _cid = (_ch.get("id") or "").strip()
        if not _cid:
            continue
        _n_canais += 1
        epg_ids.add(_cid)
        _richness = _prog_count.get(_cid, 0)
        _epg_consider(normalize(_cid), _cid, _richness)
        for _dn in _ch.findall("display-name"):
            _name = (_dn.text or "").strip()
            _epg_consider(normalize(_name), _cid, _richness)

    print(f"[EPG] OK: {_epg_url} ({_n_canais} canais, {sum(_prog_count.values())} programas no guia)")

print(f"[EPG] {epg_fontes_ok}/{len(EPG_URLS)} fonte(s) carregada(s), {len(epg_ids)} ids de canal conhecidos.")

def find_epg_id(norm_name: str):
    """Mesma lógica do find_logo: match exato primeiro, senão aproximação
    por similaridade travada pelo número final (HBO2 nunca vira HBO)."""
    if not norm_name or not epg_name_to_id:
        return None
    if norm_name in epg_name_to_id:
        return epg_name_to_id[norm_name]
    num = trailing_number(norm_name)
    best_key, best_score = None, 0.0
    for key in epg_name_to_id:
        if trailing_number(key) != num:
            continue
        score = SequenceMatcher(None, norm_name, key).ratio()
        if score > best_score:
            best_score, best_key = score, key
    if best_key is not None and best_score >= logo_threshold:
        return epg_name_to_id[best_key]
    return None

epg_stats = {"corrigidos": 0, "ja_validos": 0}

def process_extinf(extinf: str) -> str:
    display_name = extinf.split(",")[-1].strip() if "," in extinf else ""
    safe_name = display_name.replace('"', '')
    norm = normalize(display_name)

    m_logo = re.search(r'tvg-logo="([^"]*)"', extinf, re.IGNORECASE)
    if m_logo:
        existing_url = m_logo.group(1).strip()
        if not existing_url:
            logo_url = find_logo(norm)
            if logo_url:
                extinf = re.sub(r'tvg-logo="[^"]*"', f'tvg-logo="{logo_url}"', extinf)
    else:
        logo_url = find_logo(norm)
        if logo_url:
            extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-logo="' + logo_url + '"', extinf, count=1)

    if 'tvg-name=' not in extinf and safe_name:
        extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-name="' + safe_name + '"', extinf, count=1)

    if 'tvg-id=' not in extinf and safe_name:
        extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-id="' + safe_name + '"', extinf, count=1)

    # Confere o tvg-id contra os ids reais do(s) guia(s) EPG. Se o valor
    # atual já existe no EPG, não mexe. Se não existir (ou nenhuma fonte
    # tiver sido lida), tenta casar pelo nome normalizado e substitui só
    # quando encontra correspondência.
    if epg_ids or epg_name_to_id:
        m_id2 = re.search(r'tvg-id="([^"]*)"', extinf, re.IGNORECASE)
        current_id = m_id2.group(1).strip() if m_id2 else ""
        if current_id and current_id in epg_ids:
            epg_stats["ja_validos"] += 1
        else:
            epg_id = find_epg_id(norm)
            if epg_id and epg_id != current_id:
                if m_id2:
                    extinf = re.sub(r'tvg-id="[^"]*"', f'tvg-id="{epg_id}"', extinf, count=1)
                else:
                    extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-id="' + epg_id + '"', extinf, count=1)
                epg_stats["corrigidos"] += 1

    return extinf

for i, filepath in enumerate(args, 1):
    out_lines = []
    with open(filepath, 'r', encoding='utf-8', errors='ignore') as f:
        for line in f:
            if line.startswith("#EXTINF"):
                out_lines.append(process_extinf(line.strip()))
            else:
                out_lines.append(line.rstrip())
    with open(f"{temp_dir}/prep_{i}.m3u", 'w', encoding='utf-8') as f:
        f.write("\n".join(out_lines) + "\n")

if epg_ids or epg_name_to_id:
    print(f"[EPG] tvg-id corrigido/preenchido em {epg_stats['corrigidos']} canal(is); "
          f"{epg_stats['ja_validos']} já batiam com o guia.")
else:
    print("[EPG] Nenhuma fonte EPG pôde ser lida — tvg-id mantido como estava.")
EOF

    # ------------------------------------------------------------------
    # Script auxiliar de AGRUPAMENTO (mesma lógica do IPTV-Suit):
    # normaliza o nome do canal, ordena e insere um marcador "1" (SEP)
    # sempre que a similaridade com o "âncora" do grupo anterior cai
    # abaixo do limiar -> vira um "#-------#" na montagem final.
    # ------------------------------------------------------------------
    cat > "$TEMP_DIR/agrupar.py" << 'PYEOF'
import sys
import re
import unicodedata
from difflib import SequenceMatcher

input_file = sys.argv[1]
output_file = sys.argv[2]
threshold = float(sys.argv[3]) if len(sys.argv) > 3 else 0.72

NOISE_TOKENS = [
    "FULL HD", "FHD", "UHD", "4K", "HD", "SD", "H265", "H264", "HEVC",
    "LATIN AMERICA", "BRAZIL", "BRASIL", "BR", "US", "USA",
]

def normalize(name: str) -> str:
    s = name.upper()
    # NFKD já converte superescritos (²/³) em dígitos normais (2/3) aqui.
    s = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    s = re.sub(r"[\(\[][^\)\]]*[\)\]]", " ", s)
    for token in NOISE_TOKENS:
        # \d* remove um número colado no token de qualidade (ex: "HD2", "SD³"->"SD3",
        # "4K"). Número colado direto no nome ("HBO2", "HBO²"->"HBO2") fica intacto:
        # é canal diferente (ex: HBO2 != HBO).
        s = re.sub(r"(?<![A-Z0-9])" + re.escape(token) + r"\d*(?![A-Z0-9])", " ", s)
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    return s

def similar(a: str, b: str) -> float:
    if not a or not b:
        return 0.0
    return SequenceMatcher(None, a, b).ratio()

entries = []
with open(input_file, 'r', encoding='utf-8', errors='ignore') as f:
    for line in f:
        line = line.rstrip("\n")
        if not line:
            continue
        parts = line.split("\t")
        nome_c = parts[0]
        resto = parts[1:]
        entries.append((nome_c, normalize(nome_c), resto))

entries.sort(key=lambda x: (x[1], x[0].upper()))

group_anchor = None
with open(output_file, 'w', encoding='utf-8') as out:
    for nome_c, norm, resto in entries:
        sep = "0"
        if group_anchor is not None and similar(group_anchor, norm) < threshold:
            sep = "1"
            group_anchor = norm
        elif group_anchor is None:
            group_anchor = norm
        out.write("\t".join([sep, nome_c] + resto) + "\n")
PYEOF

    echo "# Montando estrutura dos arquivos..." >&3
    echo -e "#EXTM3U8 x-tvg-url=\"https://iptv-epg.org/files/epg-br.xml,https://i.mjh.nz/PlutoTV/br.xml.gz,https://raw.githubusercontent.com/rootcoder/epgtv/main/guide.xml.gz,https://awtv.nuvemplay.live/epg/guia.xml,https://epgshare01.online/epgshare01/epg_ripper_BR2.xml.gz,http://up.kiwi/epg/351921603109/34939156\"" > "$ARQUIVO_SAIDA"
    echo -e "#EXT-X-SESSION-DATA:DATA-ID=\"com.xc_vm.2_3_9\"" >> "$ARQUIVO_SAIDA"
    printf "\n\n" >> "$ARQUIVO_SAIDA"

    local total_geral=0
    local arq_urls_vistas="$TEMP_DIR/urls_vistas.txt"
    touch "$arq_urls_vistas"
    local ordem_execucao="$TEMP_DIR/ordem_execucao.txt"
    > "$ordem_execucao"

    salvar_item() {
        local cab="$1" url="$2" n_arq="$3" arq_ordem="$4"
        [ -z "$cab" ] && return
        ((idx_local++))
        local nome_c=$(echo "$cab" | grep '^#EXTINF' | head -n1 | cut -d ',' -f2- | tr -d '\r\n')
        [ -z "$nome_c" ] && nome_c="Canal Sem Nome"
        printf "%s\t%d\n" "$nome_c" "$idx_local" >> "$arq_ordem"
        echo "$cab" > "$TEMP_DIR/cab_local_${n_arq}_${idx_local}.txt"
        echo "$url" > "$TEMP_DIR/url_local_${n_arq}_${idx_local}.txt"
        echo "$nome_c" > "$TEMP_DIR/nome_local_${n_arq}_${idx_local}.txt"
    }

    local num_arq=1
    for arq in "${ARQUIVOS_VALIDOS[@]}"; do
        local prep_file="$TEMP_DIR/prep_${num_arq}.m3u"
        local arq_ordem_local="$TEMP_DIR/ordem_arq_$num_arq.txt"
        > "$arq_ordem_local"
        local idx_local=0 ult_cabecalho=""

        while IFS= read -r linha || [ -n "$linha" ]; do
            linha_limpa=$(echo "$linha" | tr -d '\r' | sed 's/^[ \t]*//;s/[ \t]*$//')
            [ -z "$linha_limpa" ] && continue
            [[ "$linha_limpa" == \#EXTM3U* ]] && continue

            if [[ "$linha_limpa" == \#* ]]; then
                if [[ "$linha_limpa" == \#EXTINF* ]]; then
                    [ -n "$ult_cabecalho" ] && salvar_item "$ult_cabecalho" "" "$num_arq" "$arq_ordem_local"
                    ult_cabecalho="$linha_limpa"
                else
                    # Ignora EXTVLCOPT/KODIPROP que já vieram do arquivo de origem
                    # — o script sempre gera seu próprio bloco (kodi_props) em
                    # testar_canal; manter o antigo aqui só duplicaria na saída.
                    if [[ "$linha_limpa" == \#EXTVLCOPT* ]] || [[ "$linha_limpa" == \#KODIPROP* ]]; then
                        :
                    else
                        [ -n "$ult_cabecalho" ] && ult_cabecalho="$ult_cabecalho"$'\n'"$linha_limpa"
                    fi
                fi
                continue
            fi

            if [ -n "$ult_cabecalho" ]; then
                if ! grep -qxF -- "$linha_limpa" "$arq_urls_vistas" 2>/dev/null; then
                    echo "$linha_limpa" >> "$arq_urls_vistas"
                    salvar_item "$ult_cabecalho" "$linha_limpa" "$num_arq" "$arq_ordem_local"
                fi
                ult_cabecalho=""
            fi
        done < "$prep_file"

        [ -n "$ult_cabecalho" ] && salvar_item "$ult_cabecalho" "" "$num_arq" "$arq_ordem_local"

        # Agrupa por similaridade de nome DENTRO deste arquivo (mesmo método do IPTV-Suit)
        local arq_ordem_grupos="$TEMP_DIR/ordem_grupos_$num_arq.txt"
        python3 "$TEMP_DIR/agrupar.py" "$arq_ordem_local" "$arq_ordem_grupos" "$LIMIAR_AGRUPAMENTO"

        while IFS=$'\t' read -r sep_flag nome_c idx_loc; do
            [ -z "$idx_loc" ] && continue
            ((total_geral++))
            [ "$sep_flag" == "1" ] && echo "SEP" >> "$ordem_execucao"
            mv "$TEMP_DIR/cab_local_${num_arq}_${idx_loc}.txt" "$TEMP_DIR/cab_$total_geral.txt"
            mv "$TEMP_DIR/url_local_${num_arq}_${idx_loc}.txt" "$TEMP_DIR/url_$total_geral.txt"
            mv "$TEMP_DIR/nome_local_${num_arq}_${idx_loc}.txt" "$TEMP_DIR/nome_$total_geral.txt"
            echo "$total_geral" >> "$ordem_execucao"
        done < "$arq_ordem_grupos"

        ((num_arq++))
    done

    if [ $total_geral -eq 0 ]; then
        echo "# Nenhum canal encontrado." >&3
        echo "100" >&3
        exec 3>&-
        exec 4>&-
        return
    fi

    for (( i=1; i<=total_geral; i++ )); do
        testar_canal "$i" "$TEMP_DIR" "$TIMEOUT_CURL" "$TENTATIVAS" &
        [ $((i % PARALELISMO)) -eq 0 ] && wait

        pct=$(( i * 100 / total_geral ))
        nome_atual=$(cat "$TEMP_DIR/nome_$i.txt" 2>/dev/null)
        echo "# Checando $i de $total_geral ($pct%) - $nome_atual" >&3
        echo "$pct" >&3
    done
    wait

    echo "# Consolidando arquivo final..." >&3
    # Concatena respeitando a ordem/agrupamento, inserindo "#-------#" apenas
    # entre grupos que realmente têm canais válidos dos dois lados.
    local primeiro_escrito=0
    local sep_pendente=0
    while IFS= read -r linha; do
        if [ "$linha" == "SEP" ]; then
            sep_pendente=1
            continue
        fi
        if [ -f "$TEMP_DIR/item_${linha}.tmp" ]; then
            if [ "$sep_pendente" -eq 1 ] && [ "$primeiro_escrito" -eq 1 ]; then
                printf '#-------#\n\n' >> "$ARQUIVO_SAIDA"
            fi
            cat "$TEMP_DIR/item_${linha}.tmp" >> "$ARQUIVO_SAIDA"
            primeiro_escrito=1
            sep_pendente=0
        fi
    done < "$ordem_execucao"
    mv "$ARQUIVO_SAIDA" "$ARQUIVO_DESTINO"

    VALIDOS=0
    INVALIDOS=0
    for (( i=1; i<=total_geral; i++ )); do
        if [ -f "$TEMP_DIR/res_$i.status" ] && [ "$(cat "$TEMP_DIR/res_$i.status")" == "VALIDO" ]; then
            ((VALIDOS++))
        else
            ((INVALIDOS++))
        fi
    done

    echo "==================================================" >&4
    echo " PROCESSAMENTO CONCLUÍDO" >&4
    echo " Total de Canais: $total_geral | ON: $VALIDOS | OFF: $INVALIDOS" >&4
    echo " Arquivo final: $ARQUIVO_DESTINO" >&4
    echo "==================================================" >&4

    echo "# Finalizado! ON: $VALIDOS / OFF: $INVALIDOS" >&3
    echo "100" >&3

    exec 3>&-
    exec 4>&-
}
export -f executar_teste

KEY=$RANDOM
yad --plug=$KEY --tabnum=1 --progress --percentage=0 --listen < "$PROG_FIFO" &
yad --plug=$KEY --tabnum=2 --text-info --fontname="Monospace 10" --tail --listen < "$LOG_FIFO" &
executar_teste &
yad --paned --key=$KEY --orient=vertical --title="Validador M3U8 IPTV" --width=850 --height=600 --button="Fechar:0"
