#!/usr/bin/env bash
# ==============================================================================
# IPTV Tools Suite - Leitura Sequencial com Ordenação por Arquivo
# ==============================================================================

# Verificação de Dependências
for cmd in yad ffprobe timeout python3 curl; do
    if ! command -v "$cmd" &>/dev/null; then
        yad --error --title="Erro de Dependência" \
            --text="O comando <b>$cmd</b> não está instalado.\nInstale ffmpeg, yad e python3 para continuar." \
            --width=350
        exit 1
    fi
done

gui_main() {
    # --- ETAPA 0: SELEÇÃO INDIVIDUAL E SEQUENCIAL DE ARQUIVOS ---
    local ARQUIVOS_VALIDOS=()

    while true; do
        local TEXTO_LISTA=""
        if [ ${#ARQUIVOS_VALIDOS[@]} -gt 0 ]; then
            TEXTO_LISTA="Ordem atual de processamento:\n"
            for i in "${!ARQUIVOS_VALIDOS[@]}"; do
                TEXTO_LISTA+="  $((i+1)). ${ARQUIVOS_VALIDOS[$i]}\n"
            done
        else
            TEXTO_LISTA="Nenhum arquivo adicionado ainda."
        fi

        local NOVO_ARQ
        NOVO_ARQ=$(yad --file \
            --title="Seleção de Arquivo (Posição #$(( ${#ARQUIVOS_VALIDOS[@]} + 1 )))" \
            --text="$TEXTO_LISTA" \
            --width=600 --height=400 \
            --file-filter="Todos os Arquivos (*)|*" \
            --file-filter="Arquivos M3U8 (*.m3u8)|*.m3u8" \
            --file-filter="Arquivos M3U (*.m3u)|*.m3u" \
            --button="Fechar:3" \
            --button="Limpar Lista:2" \
            --button="Adicionar Mais Um:0" \
            --button="Concluir Seleção:1")

        local RES=$?

        if [ $RES -eq 2 ]; then
            ARQUIVOS_VALIDOS=()
            continue
        elif [ $RES -eq 0 ] && [ -n "$NOVO_ARQ" ]; then
            ARQUIVOS_VALIDOS+=("$NOVO_ARQ")
        elif [ $RES -eq 1 ]; then
            [ -n "$NOVO_ARQ" ] && ARQUIVOS_VALIDOS+=("$NOVO_ARQ")
            break
        elif [ $RES -eq 3 ]; then
            exit 0
        else
            exit 0
        fi
    done

    if [ ${#ARQUIVOS_VALIDOS[@]} -eq 0 ]; then
        yad --error --title="Erro" --text="Nenhum arquivo válido foi selecionado!" --width=300
        return 1
    fi

    # --- ETAPA DE CONFIGURAÇÃO ---
    local FORM
    FORM=$(yad --form --title="⚙️ Processador IPTV (Ordena por Arquivo — Híbrido)" \
        --width=680 --align=left \
        --field="Arquivo Local de LOGOS (Opcional):FL" "" \
        --field="URL de LOGOS da Internet (Padrão Automático):TEXT" "https://raw.githubusercontent.com/iptv-org/logos/master/build/logos.m3u" \
        --field="Arquivo de Saída (deixe em branco p/ sobrescrever a entrada):SFL" "" \
        --field="Timeout por canal (s):NUM" "10!3..60!1" \
        --field="Testes Simultâneos (Threads):NUM" "15!1..50!1" \
        --field="Tentativas em caso de falha:NUM" "1!1..5!1" \
        --field="Ignorar teste de links (Salvar TODOS os canais lidos):CHK" "FALSE" \
        --button="Cancelar:1" --button="▶ Executar Fluxo Completo:0")

    [ $? -ne 0 ] && exit 0

    IFS='|' read -r LOGO_FILE_LOCAL LOGO_URL_ONLINE OUTP_BRUTO TIMEOUT MAX_JOBS TENTATIVAS SKIP_TEST _ <<< "$FORM"
    TIMEOUT=${TIMEOUT%.*}
    MAX_JOBS=${MAX_JOBS%.*}
    TENTATIVAS=${TENTATIVAS%.*}

    local FILES_INPUT
    FILES_INPUT=$(IFS='!'; echo "${ARQUIVOS_VALIDOS[*]}")

    # Saída: se o campo ficou em branco, sobrescreve a própria entrada (se só 1
    # arquivo) ou gera "lista_ordem_arquivo.m3u8" ao lado do primeiro arquivo
    # (se vários). Se o usuário informou um nome, usa esse nome.
    local OUTP
    OUTP_BRUTO=$(echo "$OUTP_BRUTO" | sed 's/^[ \t]*//;s/[ \t]*$//')
    if [ -n "$OUTP_BRUTO" ]; then
        OUTP="$OUTP_BRUTO"
    elif [ ${#ARQUIVOS_VALIDOS[@]} -eq 1 ]; then
        OUTP="${ARQUIVOS_VALIDOS[0]}"
    else
        OUTP="$(dirname "${ARQUIVOS_VALIDOS[0]}")/lista_ordem_arquivo.m3u8"
    fi

    (
        set -m

        local TMP_MERGED TMP_DEDUP TMP_VERIFIED TMP_RESULTS_DIR
        TMP_MERGED=$(mktemp)
        TMP_DEDUP=$(mktemp)
        TMP_VERIFIED=$(mktemp)
        TMP_RESULTS_DIR=$(mktemp -d)

        # Fonte de logos local + online (baixa uma vez, usada na ETAPA 3)
        local LOGO_SOURCE_LOCAL="" LOGO_SOURCE_ONLINE=""
        LOGO_FILE_LOCAL=$(echo "$LOGO_FILE_LOCAL" | sed 's/^[ \t]*//;s/[ \t]*$//')
        if [ -n "$LOGO_FILE_LOCAL" ] && [ -f "$LOGO_FILE_LOCAL" ]; then
            LOGO_SOURCE_LOCAL="$LOGO_FILE_LOCAL"
        fi
        if [ -n "$LOGO_URL_ONLINE" ]; then
            echo "# LOG: Baixando repositório de logos online..."
            curl -s -L -A "Mozilla/5.0" --connect-timeout 10 "$LOGO_URL_ONLINE" -o "$TMP_RESULTS_DIR/logos_online.m3u"
            if [ -s "$TMP_RESULTS_DIR/logos_online.m3u" ]; then
                LOGO_SOURCE_ONLINE="$TMP_RESULTS_DIR/logos_online.m3u"
            else
                echo "# LOG: ⚠️ Não foi possível baixar a fonte de logos online."
            fi
        fi

        # ----------------------------------------------------------------------
        # ETAPA 1: LER E ORDENAR ALFABETICAMENTE CADA ARQUIVO INDIVIDUALMENTE
        # ----------------------------------------------------------------------
        echo "5"
        echo "# LOG: [ETAPA 1/3] Lendo arquivos e ordenando canais individualmente..."

        local count_files=0
        IFS='!' read -ra FILE_LIST <<< "$FILES_INPUT"

        for f in "${FILE_LIST[@]}"; do
            [ -f "$f" ] || continue
            ((count_files++))
            local base_f
            base_f=$(basename "$f")

            echo "# LOG: Lendo e ordenando arquivo $count_files: $base_f..."

            # Processamento em Python: extrai os canais do arquivo atual e os ordena A-Z pelo nome
            python3 - "$f" "$TMP_MERGED" << 'EOF'
import sys
import re

input_f = sys.argv[1]
merged_f = sys.argv[2]

comments = []
current_extinf = ""
entries = []

def extract_channel_name(extinf: str) -> str:
    m_name = re.search(r'tvg-name="([^"]+)"', extinf, re.IGNORECASE)
    if m_name and m_name.group(1).strip():
        return m_name.group(1).strip().lower()
    if "," in extinf:
        return extinf.split(",")[-1].strip().lower()
    return extinf.strip().lower()

with open(input_f, 'r', encoding='utf-8', errors='ignore') as infile:
    for line in infile:
        line = line.strip()
        if not line or line.startswith("#EXTM3U"):
            continue
        
        if line.startswith("#EXTINF"):
            current_extinf = line
        elif line.startswith("#"):
            comments.append(line)
        elif len(line) > 3:
            c_str = "@@COM@@".join(comments) if comments else "NO_COMMENT"
            if not current_extinf:
                current_extinf = "#EXTINF:-1,Canal Sem Nome"
            
            entries.append((c_str, current_extinf, line))
            
            comments = []
            current_extinf = ""

# Ordena os canais DESTE ARQUIVO especificamente em ordem alfabética (case-insensitive)
entries.sort(key=lambda x: extract_channel_name(x[1]))

# Grava os canais já ordenados deste arquivo no arquivo consolidado
with open(merged_f, 'a', encoding='utf-8') as outfile:
    for c_str, extinf, url in entries:
        outfile.write(f"{c_str}\t{extinf}\t{url}\n")
EOF
        done

        if [ "$count_files" -eq 0 ]; then
            echo "# LOG: ❌ [ERRO] Nenhum arquivo válido foi processado!"
            rm -rf "$TMP_MERGED" "$TMP_DEDUP" "$TMP_VERIFIED" "$TMP_RESULTS_DIR"
            exit 1
        fi

        echo "# LOG: Removendo URLs duplicadas (mantendo ordem e prioridade)..."
        awk -F'\t' '!seen[$3]++' "$TMP_MERGED" > "$TMP_DEDUP"

        local TOTAL_MERGED
        TOTAL_MERGED=$(wc -l < "$TMP_DEDUP" | tr -d ' ')

        if [[ -z "$TOTAL_MERGED" || "$TOTAL_MERGED" -eq 0 ]]; then
            echo "# LOG: ❌ [ERRO] Nenhum canal válido encontrado."
            rm -rf "$TMP_MERGED" "$TMP_DEDUP" "$TMP_VERIFIED" "$TMP_RESULTS_DIR"
            exit 1
        fi

        echo "# LOG: ✅ [SUCESSO] Etapa 1 concluída: $TOTAL_MERGED canais lidos e ordenados."
        echo "20"

        # ----------------------------------------------------------------------
        # ETAPA 2: VERIFICAÇÃO DE LINKS (FFPROBE)
        # ----------------------------------------------------------------------
        if [ "$SKIP_TEST" = "TRUE" ]; then
            echo "# LOG: ⚠️ Teste ffprobe IGNORADO pelo usuário. Mantendo todos os $TOTAL_MERGED canais."
            cp "$TMP_DEDUP" "$TMP_VERIFIED"
            echo "70"
        else
            echo "# LOG: =========================================="
            echo "# LOG: [ETAPA 2/3] Testando $TOTAL_MERGED streams ($MAX_JOBS threads paralelas)..."

            local count=0
            local timeout_us=$(( TIMEOUT * 1000000 ))

            while IFS=$'\t' read -r comments inf url || [[ -n "$url" ]]; do
                url=$(echo "$url" | tr -d '\r\n\t ')
                [[ -z "$url" ]] && continue
                ((count++))

                local job_id="$count"

                (
                    local ch_name
                    ch_name=$(echo "$inf" | awk -F',' '{print $NF}')
                    [ -z "$ch_name" ] && ch_name="Canal $job_id"

                    local sucesso=0
                    local t=1
                    while [ $t -le "$TENTATIVAS" ]; do
                        local status_code
                        status_code=$(timeout -k 2s "$((TIMEOUT + 5))" curl -A "Kodi/21.2" -so /dev/null -w "%{http_code}" -L --connect-timeout 5 --max-time "$TIMEOUT" "$url" 2>/dev/null)

                        if [ "$status_code" -eq 200 ] 2>/dev/null; then
                            local PROBE
                            PROBE=$(timeout --kill-after=3 "${TIMEOUT}s" ffprobe -v error \
                                -show_entries stream=codec_type \
                                -of default=noprint_wrappers=1:nokey=1 \
                                -rw_timeout "$timeout_us" \
                                -timeout "$timeout_us" \
                                "$url" 2>/dev/null)

                            local HAS_VIDEO HAS_AUDIO
                            HAS_VIDEO=$(echo "$PROBE" | grep -c "video")
                            HAS_AUDIO=$(echo "$PROBE" | grep -c "audio")

                            if [ "$HAS_VIDEO" -gt 0 ] && [ "$HAS_AUDIO" -gt 0 ]; then
                                sucesso=1
                                break
                            fi
                        fi

                        ((t++))
                        [ $t -le "$TENTATIVAS" ] && sleep 1
                    done

                    if [ $sucesso -eq 1 ]; then
                        printf "%s\t%s\t%s\n" "$comments" "$inf" "$url" > "$TMP_RESULTS_DIR/$job_id.ok"
                        echo "# LOG: [$job_id/$TOTAL_MERGED] ✅ [OK] $ch_name"
                    else
                        echo "# LOG: [$job_id/$TOTAL_MERGED] ❌ [OFFLINE/HTTP $status_code] $ch_name"
                    fi
                ) &

                local pct=$(( 20 + (count * 50 / TOTAL_MERGED) ))
                echo "$pct"

                while [ "$(jobs -r -p | wc -l)" -ge "$MAX_JOBS" ]; do
                    sleep 0.05
                done

            done < "$TMP_DEDUP"

            wait

            for ((i=1; i<=TOTAL_MERGED; i++)); do
                if [ -f "$TMP_RESULTS_DIR/$i.ok" ]; then
                    cat "$TMP_RESULTS_DIR/$i.ok" >> "$TMP_VERIFIED"
                fi
            done
        fi

        local valid
        valid=$(wc -l < "$TMP_VERIFIED" 2>/dev/null || echo 0)
        valid=$(echo "$valid" | tr -d ' ')

        echo "# LOG: ✅ [SUCESSO] Etapa 2 concluída: $valid canais salvos."
        echo "70"

        if [ "$valid" -eq 0 ]; then
            echo "# LOG: ⚠️ [AVISO] Nenhum canal respondeu ao teste. Mantendo lista completa..."
            cp "$TMP_DEDUP" "$TMP_VERIFIED"
        fi

        # ----------------------------------------------------------------------
        # ETAPA 3: GERAR M3U COM OS COMENTÁRIOS MANTIDOS
        # ----------------------------------------------------------------------
        echo "# LOG: =========================================="
        echo "# LOG: [ETAPA 3/3] Gravando arquivo final..."

        python3 - "$TMP_VERIFIED" "$OUTP" "$LOGO_SOURCE_LOCAL" "$LOGO_SOURCE_ONLINE" 0.72 0.85 << 'EOF'
import sys
import re
import unicodedata
import gzip
import urllib.request
import xml.etree.ElementTree as ET
from difflib import SequenceMatcher

input_file = sys.argv[1]
output_file = sys.argv[2]
logo_file_local = sys.argv[3] if len(sys.argv) > 3 else ""
logo_file_online = sys.argv[4] if len(sys.argv) > 4 else ""
threshold = float(sys.argv[5]) if len(sys.argv) > 5 else 0.72
logo_threshold = float(sys.argv[6]) if len(sys.argv) > 6 else 0.85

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
        # "4K"), pois isso é variante de stream, não identidade do canal. Um número
        # colado direto no nome ("HBO2", "HBO²"->"HBO2") NÃO é tocado aqui: é canal
        # diferente (ex: HBO2 != HBO).
        s = re.sub(r"(?<![A-Z0-9])" + re.escape(token) + r"\d*(?![A-Z0-9])", " ", s)
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    return s

def similar(a: str, b: str) -> float:
    if not a or not b:
        return 0.0
    return SequenceMatcher(None, a, b).ratio()

logo_map = {}
for logo_file in (logo_file_local, logo_file_online):
    if not logo_file:
        continue
    try:
        with open(logo_file, 'r', encoding='utf-8', errors='ignore') as f:
            for line in f:
                line = line.strip()
                if line.startswith("#EXTINF"):
                    m_logo = re.search(r'tvg-logo="([^"]+)"', line, re.IGNORECASE)
                    if m_logo:
                        display_name = line.split(",")[-1].strip() if "," in line else ""
                        norm = normalize(display_name)
                        if norm and norm not in logo_map:
                            logo_map[norm] = m_logo.group(1)
    except Exception:
        pass

def trailing_number(s: str):
    """Extrai o número final do nome (ex: 'HBO 2' e 'HBO2' -> '2'; 'HBO' -> None).
    Usado pra impedir que 'HBO 2' (canal HBO2, diferente) pegue o logo de 'HBO'
    só porque o texto é parecido — canal numerado é canal diferente."""
    m = re.search(r"(\d+)$", s.replace(" ", ""))
    return m.group(1) if m else None

def find_logo(norm_name: str):
    """Match exato primeiro; se não achar, pega a chave mais parecida do logo_map
    (via similar()) desde que passe do logo_threshold E o número final do nome
    bata (pra nunca confundir 'HBO 2'/HBO2 com 'HBO')."""
    if not norm_name:
        return None
    if norm_name in logo_map:
        return logo_map[norm_name]
    num = trailing_number(norm_name)
    best_key, best_score = None, 0.0
    for key in logo_map:
        if trailing_number(key) != num:
            continue
        score = similar(norm_name, key)
        if score > best_score:
            best_score, best_key = score, key
    if best_key is not None and best_score >= logo_threshold:
        return logo_map[best_key]
    return None


# ----------------------------------------------------------------------
# EPG: lê os guias XMLTV listados no x-tvg-url (abaixo) e confere se o
# tvg-id de cada canal existe de verdade lá. Se não existir, tenta achar
# o id certo pelo nome (mesma lógica de normalização/aproximação do logo)
# e substitui. Falha de rede/parse em uma fonte não trava o script —
# só pula pra próxima; se todas falharem, os tvg-id ficam como estavam.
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

for _epg_url in EPG_URLS:
    try:
        print(f"# LOG: [EPG] Baixando guia: {_epg_url}")
        _raw = fetch_epg_bytes(_epg_url)
        _root = ET.fromstring(_raw)
    except Exception as _e:
        print(f"# LOG: [EPG] ⚠️ Falhou ({_epg_url}): {_e}")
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

    print(f"# LOG: [EPG] OK: {_epg_url} ({_n_canais} canais, {sum(_prog_count.values())} programas no guia)")

print(f"# LOG: [EPG] {epg_fontes_ok}/{len(EPG_URLS)} fonte(s) carregada(s), {len(epg_ids)} ids de canal conhecidos.")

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
        score = similar(norm_name, key)
        if score > best_score:
            best_score, best_key = score, key
    if best_key is not None and best_score >= logo_threshold:
        return epg_name_to_id[best_key]
    return None

epg_stats = {"corrigidos": 0, "ja_validos": 0}


def extract_channel_name(extinf: str) -> str:
    m_name = re.search(r'tvg-name="([^"]+)"', extinf, re.IGNORECASE)
    if m_name and m_name.group(1).strip():
        return m_name.group(1).strip()
    if "," in extinf:
        return extinf.split(",")[-1].strip()
    return extinf.strip()

def process_extinf_tags(extinf: str, display_name: str) -> str:
    safe_display_name = display_name.replace('"', '')
    norm = normalize(display_name)
    logo_url = find_logo(norm)

    if logo_url:
        if 'tvg-logo=' not in extinf:
            extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-logo="' + logo_url + '"', extinf, count=1)
        elif 'tvg-logo=""' in extinf:
            extinf = extinf.replace('tvg-logo=""', f'tvg-logo="{logo_url}"')

    m_name = re.search(r'tvg-name="([^"]*)"', extinf, re.IGNORECASE)
    if not m_name:
        if safe_display_name:
            extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-name="' + safe_display_name + '"', extinf, count=1)
    elif not m_name.group(1).strip() and safe_display_name:
        extinf = extinf.replace('tvg-name=""', f'tvg-name="{safe_display_name}"')

    m_id = re.search(r'tvg-id="([^"]*)"', extinf, re.IGNORECASE)
    if not m_id:
        if safe_display_name:
            extinf = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-id="' + safe_display_name + '"', extinf, count=1)
    elif not m_id.group(1).strip() and safe_display_name:
        extinf = extinf.replace('tvg-id=""', f'tvg-id="{safe_display_name}"')

    # Confere o tvg-id contra os ids reais do(s) guia(s) EPG (x-tvg-url).
    # Se o valor atual já existe no EPG, não mexe. Se não existir (ou não
    # tiver sido possível achar nenhuma fonte), tenta casar pelo nome
    # normalizado e substitui só quando encontra correspondência.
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

entries = []
with open(input_file, 'r', encoding='utf-8', errors='ignore') as f:
    for line in f:
        line = line.rstrip("\r\n")
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) != 3:
            continue
        comments, extinf, link = parts
        ch_name = extract_channel_name(extinf)
        entries.append((comments, ch_name, normalize(ch_name), extinf, link))

out = [
    '#EXTM3U8 x-tvg-url="https://iptv-epg.org/files/epg-br.xml,https://i.mjh.nz/PlutoTV/br.xml.gz,https://raw.githubusercontent.com/rootcoder/epgtv/main/guide.xml.gz,https://awtv.nuvemplay.live/epg/guia.xml,https://epgshare01.online/epgshare01/epg_ripper_BR2.xml.gz,http://up.kiwi/epg/351921603109/34939156"',
    '#EXT-X-SESSION-DATA:DATA-ID="com.xc_vm.2_3_9"',
    ""
]

group_anchor = None

for comments, name, norm, extinf, link in entries:
    if group_anchor is not None and similar(group_anchor, norm) < threshold:
        out.append("#-------#")
        out.append("")
        group_anchor = norm
    elif group_anchor is None:
        group_anchor = norm

    if comments != "NO_COMMENT":
        for c in comments.split("@@COM@@"):
            if c.strip():
                out.append(c.strip())

    display_name = extinf.split(",")[-1].strip() if "," in extinf else name
    extinf_updated = process_extinf_tags(extinf, display_name)

    out.append(extinf_updated)
   
 out.append("#EXTVLCOPT:http-reconnect=true
#EXTVLCOPT:http-continuous=1
#EXTVLCOPT:http-continuous-seek=true
#KODIPROP:http-reconnect=true
#KODIPROP:inputstream=inputstream.ffmpegdirect
#KODIPROP:mimetype=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.manifest_type=hls
#KODIPROP:inputstream.ffmpegdirect.open_mode=ffmpeg
#KODIPROP:inputstream.ffmpegdirect.mime_type=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.default_buffer_size=2097152
#KODIPROP:inputstream.ffmpegdirect.network_timeout=15000000
#KODIPROP:inputstream.ffmpegdirect.playback_buffer_size=5242880
#KODIPROP:inputstream.ffmpegdirect.is_realtime_stream=true")
    
    out.append(link)
    out.append("")

with open(output_file, 'w', encoding='utf-8') as f:
    f.write("\n".join(out) + ("\n" if out else ""))

if epg_ids or epg_name_to_id:
    print(f"# LOG: [EPG] tvg-id corrigido/preenchido em {epg_stats['corrigidos']} canal(is); "
          f"{epg_stats['ja_validos']} já batiam com o guia.")
else:
    print("# LOG: [EPG] Nenhuma fonte EPG pôde ser lida — tvg-id mantido como estava.")
EOF

        rm -rf "$TMP_MERGED" "$TMP_DEDUP" "$TMP_VERIFIED" "$TMP_RESULTS_DIR"

        echo "100"
        echo "# LOG: =========================================="
        echo "# LOG: RESUMO FINAL:"
        echo "# LOG: - Arquivos lidos na ordem:       $count_files"
        echo "# LOG: - Canais salvos no arquivo:      $valid"
        echo "# LOG: - Arquivo final gerado:          $OUTP"
        echo "# LOG: 🎉 PROCESSO CONCLUÍDO COM SUCESSO!"

    ) | yad --progress --title="Processamento Unificado IPTV" \
            --text="Iniciando tarefas..." \
            --percentage=0 \
            --width=650 --height=450 \
            --enable-log --log-height=300 \
            --button="Fechar:0"
}

gui_main "$@"