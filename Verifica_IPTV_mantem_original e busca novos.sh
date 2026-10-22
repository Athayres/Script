#!/bin/bash

# --- Named pipes (FIFOs) para o YAD ---
export PROG_FIFO=$(mktemp -u)
export LOG_FIFO=$(mktemp -u)
mkfifo "$PROG_FIFO" "$LOG_FIFO"

cleanup() {
    rm -f "$PROG_FIFO" "$LOG_FIFO"
    [ -n "$TEMP_DIR" ] && rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

# --- 1. Tela de Configuração ---
CONFIGURACAO=$(yad --form \
    --title="Configuração do Validador M3U8" \
    --window-icon="video-display" \
    --width=560 --height=280 \
    --field="Arquivos M3U8 (Selecione 1 ou mais):MFL" "lista_final_completa.m3u8" \
    --field="Arquivo Fonte dos LOGOS (Opcional):FL" "" \
    --field="Timeout por canal (segundos):NUM" "15!1..60!1" \
    --field="Verificações Paralelas (Threads):NUM" "30!1..100!1" \
    --field="Tentativas em caso de falha:NUM" "1!1..5!1" \
    --field="Tentar substituto para canais offline (opcional):CHK" "FALSE" \
    --field="Fontes IPTV-org (substituição e canais novos, M3U/URL):" "https://iptv-org.github.io/iptv/languages/por.m3u https://iptv-org.github.io/iptv/countries/br.m3u" \
    --button="Cancelar:1" \
    --button="Iniciar Verificação:0")

[ $? -ne 0 ] && exit 0

ARQUIVOS_BRUTOS=$(echo "$CONFIGURACAO" | cut -d'|' -f1)
LOGO_FILE_BRUTO=$(echo "$CONFIGURACAO" | cut -d'|' -f2)
export TIMEOUT_CURL=$(echo "$CONFIGURACAO" | cut -d'|' -f3 | cut -d',' -f1)
export PARALELISMO=$(echo "$CONFIGURACAO" | cut -d'|' -f4 | cut -d',' -f1)
export TENTATIVAS=$(echo "$CONFIGURACAO" | cut -d'|' -f5 | cut -d',' -f1)
export USAR_SUBST=$(echo "$CONFIGURACAO" | cut -d'|' -f6 | tr -d '[:space:]')
SUBST_URL_BRUTA=$(echo "$CONFIGURACAO" | cut -d'|' -f7 | sed 's/^[ \t]*//;s/[ \t]*$//')
export SUBST_URL="${SUBST_URL_BRUTA:-https://iptv-org.github.io/iptv/languages/por.m3u https://iptv-org.github.io/iptv/countries/br.m3u}"

export LOGO_SOURCE=""
LOGO_FILE_LIMPO=$(echo "$LOGO_FILE_BRUTO" | sed 's/^[ \t]*//;s/[ \t]*$//')
if [ -n "$LOGO_FILE_LIMPO" ] && [ -f "$LOGO_FILE_LIMPO" ]; then
    export LOGO_SOURCE="$LOGO_FILE_LIMPO"
fi

export TEMP_DIR=$(mktemp -d)

# --- Processamento e Mesclagem dos Arquivos Selecionados ---
ARQUIVOS_VALIDOS=()
IFS='!' read -r -a ARQS <<< "$ARQUIVOS_BRUTOS"
for a in "${ARQS[@]}"; do
    a_limpo=$(echo "$a" | sed 's/^[ \t]*//;s/[ \t]*$//')
    if [ -n "$a_limpo" ] && [ -f "$a_limpo" ]; then
        ARQUIVOS_VALIDOS+=("$a_limpo")
    fi
done

if [ ${#ARQUIVOS_VALIDOS[@]} -eq 0 ]; then
    yad --error --title="Erro" --text="Nenhum arquivo M3U8 válido foi encontrado!" --width=300
    exit 1
fi

# Concatena o conteúdo na ordem de seleção (1º, 2º, 3º...)
export ARQUIVO_ENTRADA="$TEMP_DIR/entrada_mesclada.m3u8"
> "$ARQUIVO_ENTRADA"

for arq in "${ARQUIVOS_VALIDOS[@]}"; do
    cat "$arq" >> "$ARQUIVO_ENTRADA"
    echo "" >> "$ARQUIVO_ENTRADA"
done

# Define o arquivo de saída final
if [ ${#ARQUIVOS_VALIDOS[@]} -eq 1 ]; then
    export ARQUIVO_DESTINO="${ARQUIVOS_VALIDOS[0]}"
else
    export ARQUIVO_DESTINO="$(dirname "${ARQUIVOS_VALIDOS[0]}")/lista_mesclada_validada.m3u8"
fi

export ARQUIVO_SAIDA="$TEMP_DIR/NOVO.m3u8"

# --- 2. Funções de teste / propriedades / substituição ---

# Testa uma URL: curl (HTTP 200) + ffprobe. Uso:
#   testar_url URL TIMEOUT TENTATIVAS [REFERRER] [USER_AGENT]
# Deixa o último código HTTP em $TESTE_STATUS. Retorna 0 se o stream funciona.
testar_url() {
    local url="$1" timeout_curl="$2" tentativas="$3" referrer="$4" ua="$5"
    local curl_ua="${ua:-Kodi/21.2}"
    local -a curl_extra=() ff_extra=()
    if [ -n "$referrer" ]; then
        curl_extra+=(-e "$referrer")
        ff_extra+=(-referer "$referrer")
    fi
    [ -n "$ua" ] && ff_extra+=(-user_agent "$ua")

    TESTE_STATUS=""
    local t=1
    while [ $t -le "$tentativas" ]; do
        TESTE_STATUS=$(timeout "$((timeout_curl + 5))" curl -A "$curl_ua" "${curl_extra[@]}" -so /dev/null -w "%{http_code}" -L --connect-timeout 5 --max-time "$timeout_curl" "$url" 2>/dev/null)

        if [ "$TESTE_STATUS" -eq 200 ] 2>/dev/null; then
            if timeout "$((timeout_curl + 3))" ffprobe -v error "${ff_extra[@]}" -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 -- "$url" >/dev/null 2>&1; then
                return 0
            fi
        fi

        ((t++))
        [ $t -le "$tentativas" ] && sleep 1
    done
    return 1
}

# Bloco de propriedades Kodi/VLC. Sem argumentos gera o bloco padrão de sempre;
# com referrer/user-agent (streams do iptv-org que exigem isso) inclui os dois.
#   gerar_kodi_props [USER_AGENT] [REFERRER]
gerar_kodi_props() {
    local ua="${1:-Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Gecko/20100101 Firefox/115.0}"
    local ref="$2"
    local vlc_ref="" hdr="User-Agent=$ua"
    if [ -n "$ref" ]; then
        vlc_ref="#EXTVLCOPT:http-referrer=$ref"$'\n'
        hdr="$hdr&Referer=$ref"
    fi
    cat << EOF
#EXTVLCOPT:http-reconnect=true
#EXTVLCOPT:http-continuous=1
#EXTVLCOPT:http-continuous-seek=true
#EXTVLCOPT:http-user-agent=$ua
${vlc_ref}#KODIPROP:http-reconnect=true
#KODIPROP:inputstream=inputstream.ffmpegdirect
#KODIPROP:mimetype=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.manifest_type=hls
#KODIPROP:inputstream.ffmpegdirect.open_mode=ffmpeg
#KODIPROP:inputstream.ffmpegdirect.mime_type=application/vnd.apple.mpegurl
#KODIPROP:inputstream.ffmpegdirect.is_realtime_stream=true
#KODIPROP:inputstream.ffmpegdirect.default_buffer_size=8388608
#KODIPROP:inputstream.ffmpegdirect.playback_buffer_size=16777216
#KODIPROP:inputstream.ffmpegdirect.network_timeout=20000000
#KODIPROP:inputstream.ffmpegdirect.stream_headers=$hdr
EOF
}

# --- Worker de Validação ---
testar_canal() {
    local index="$1"
    local temp_dir="$2"
    local timeout_curl="$3"
    local tentativas="$4"
    local cabecalho="$5"
    local url="$6"

    local nome_canal
    nome_canal=$(echo "$cabecalho" | grep '^#EXTINF' | head -n1 | cut -d ',' -f2-)
    [ -z "$nome_canal" ] && nome_canal="Canal Sem Nome"

    local sucesso=0
    local status=""
    local status_code=""

    if [[ "$url" =~ ^https?:// ]]; then
        if testar_url "$url" "$timeout_curl" "$tentativas"; then
            sucesso=1
        fi
        status_code="$TESTE_STATUS"
    else
        if [ -n "$url" ]; then
            status="URL ignorada (não é stream HTTP/HTTPS)"
        else
            status="URL ausente"
        fi
    fi

    local kodi_props
    kodi_props=$(gerar_kodi_props)

    if [ $sucesso -eq 1 ]; then
        # ONLINE: Grava cabeçalho + propriedades + URL + quebra de linha
        printf "%s\n%s\n%s\n\n" "$cabecalho" "$kodi_props" "$url" > "$temp_dir/item_$index.tmp"
        echo "[OK] - $nome_canal" >&4
        echo "VALIDO" > "$temp_dir/res_$index.status"
    else
        if [ -z "$status" ]; then
            case "$status_code" in
                301) status="301 Redirecionamento permanente" ;;
                302) status="302 Redirecionamento temporário" ;;
                400) status="400 Bad Request" ;;
                403) status="403 Forbidden" ;;
                404) status="404 Not Found" ;;
                500) status="500 Erro Interno do Servidor" ;;
                502) status="502 Bad Gateway" ;;
                503) status="503 Serviço Indisponível" ;;
                504) status="504 Timeout no Servidor" ;;
                *)   status="Sem resposta ($status_code)" ;;
            esac
        fi

        # OFFLINE: Mantém apenas o cabeçalho original com quebra de linha.
        # (Se a busca de substituto estiver ligada, a fase 2 tenta trocar a URL
        #  por uma que funcione antes de o canal ficar assim de vez.)
        printf "%s\n\n" "$cabecalho" > "$temp_dir/item_$index.tmp"
        echo "[OFFLINE] - $nome_canal -- $status (entrada mantida sem URL)" >&4
        echo "INVALIDO" > "$temp_dir/res_$index.status"
    fi
}

# --- Worker de substituição (fase 2) ---
# Lê $temp_dir/cand_<index>.tsv (candidatos do iptv-org já ordenados, campos
# separados por \x1f: url, referrer, user-agent, nome) e testa um por um.
# O primeiro que funcionar vira a URL do canal (o cabeçalho original é mantido).
testar_substituto() {
    local index="$1" temp_dir="$2" timeout_curl="$3" tentativas="$4" cabecalho="$5"
    local cand_file="$temp_dir/cand_$index.tsv"
    [ -f "$cand_file" ] || return 0

    local nome_canal
    nome_canal=$(echo "$cabecalho" | grep -m1 '^#EXTINF' | cut -d ',' -f2-)

    local url ref ua cname chave
    while IFS=$'\x1f' read -r url ref ua cname; do
        [ -z "$url" ] && continue

        # Reserva a URL (mkdir é atômico): dois canais nunca pegam o mesmo substituto.
        chave=$(printf '%s' "$url" | md5sum | cut -d' ' -f1)
        mkdir "$temp_dir/claim_$chave" 2>/dev/null || continue

        if testar_url "$url" "$timeout_curl" "$tentativas" "$ref" "$ua"; then
            printf "%s\n%s\n%s\n\n" "$cabecalho" "$(gerar_kodi_props "$ua" "$ref")" "$url" > "$temp_dir/item_$index.tmp"
            echo "SUBSTITUIDO" > "$temp_dir/res_$index.status"
            echo "[SUBSTITUÍDO] - $nome_canal -- novo stream: $cname" >&4
            return 0
        fi
    done < "$cand_file"

    echo "[SEM SUBSTITUTO] - $nome_canal -- nenhum candidato funcionou (ou já foi usado por outro canal)" >&4
}

# --- Worker para canais novos do catálogo ---
# Só acrescenta canais novos cujo stream passe na validação; canais sem stream
# funcional são ignorados (não entram no M3U final) e ficam registrados no log.
testar_novo_canal() {
    local index="$1" temp_dir="$2" timeout_curl="$3" tentativas="$4"
    local cabecalho="$5" url="$6" ref="$7" ua="$8" nome_canal="$9"

    if [[ "$url" =~ ^https?:// ]] && testar_url "$url" "$timeout_curl" "$tentativas" "$ref" "$ua"; then
        printf "%s\n%s\n%s\n\n" "$cabecalho" "$(gerar_kodi_props "$ua" "$ref")" "$url" > "$temp_dir/novo_item_$index.tmp"
        echo "NOVO_VALIDO" > "$temp_dir/novo_res_$index.status"
        echo "[NOVO/OK] - $nome_canal -- canal adicionado com stream funcional" >&4
    else
        local status_code="${TESTE_STATUS:-sem resposta}"
        # Não cria novo_item para impedir que canais quebrados sejam adicionados.
        echo "NOVO_IGNORADO" > "$temp_dir/novo_res_$index.status"
        echo "[NOVO/IGNORADO] - $nome_canal -- stream indisponível ($status_code); canal novo não adicionado" >&4
    fi
}

export -f testar_url gerar_kodi_props testar_canal testar_substituto testar_novo_canal

# --- 3. Processamento Principal ---
executar_teste() {
    exec 3>"$PROG_FIFO"
    exec 4>"$LOG_FIFO"

    echo "0" >&3
    echo "# Carregando lista M3U8..." >&3
    echo "--- INICIANDO PROCESSAMENTO DE ${#ARQUIVOS_VALIDOS[@]} ARQUIVO(S) ---" >&4
    echo " Configuração: $PARALELISMO Threads | $TENTATIVAS Tentativa(s) | Timeout ${TIMEOUT_CURL}s" >&4
    echo " Arquivo final: $ARQUIVO_DESTINO" >&4
    [ "$USAR_SUBST" = "TRUE" ] && echo " Substituto p/ offline: $SUBST_URL" >&4

    grep "^#EXTM3U" "$ARQUIVO_ENTRADA" > "$ARQUIVO_SAIDA" || echo "#EXTM3U" > "$ARQUIVO_SAIDA"
    # (a linha em branco depois do cabeçalho é gravada após o parse, junto com as
    #  tags #EXT-X-SESSION-DATA, que ficam logo abaixo do #EXTM3U)

    local idx=0
    declare -a CABECALHOS
    declare -a URLS
    declare -a TIPOS   # CANAL ou COMENTARIO (comentário solto, ex: "#-------#")

    local arq_urls_vistas="$TEMP_DIR/urls_vistas.txt"
    touch "$arq_urls_vistas"

    local ult_cabecalho=""
    local duplicados_ignorados=0

    # Tags globais #EXT-X-SESSION-DATA: pertencem à lista, não a um canal.
    local arq_session="$TEMP_DIR/session_data.txt"
    : > "$arq_session"

    # Lê o arquivo inteiro já limpo (sem \r, sem espaços nas pontas, sem linhas
    # vazias) para poder olhar a linha seguinte quando aparecer um comentário.
    local -a LINHAS
    mapfile -t LINHAS < <(tr -d '\r' < "$ARQUIVO_ENTRADA" | sed 's/^[ \t]*//;s/[ \t]*$//' | grep -v '^$')
    local n_linhas=${#LINHAS[@]}
    local li j nxt eh_url linha_limpa

    # >>> PARSE_INICIO
    for (( li=0; li<n_linhas; li++ )); do
        linha_limpa="${LINHAS[$li]}"

        [[ "$linha_limpa" == \#EXTM3U* ]] && continue

        if [[ "$linha_limpa" == \#* ]]; then
            # EXTVLCOPT/KODIPROP que já vieram do arquivo de origem são ignorados —
            # o script sempre gera seu próprio bloco; manter o antigo só duplicaria.
            if [[ "$linha_limpa" == \#EXTVLCOPT* ]] || [[ "$linha_limpa" == \#KODIPROP* ]]; then
                continue
            fi

            if [[ "$linha_limpa" == \#EXTINF* ]]; then
                # Nova #EXTINF com outra ainda sem URL pendente: fecha a anterior (sem URL).
                if [[ "$ult_cabecalho" == *"#EXTINF"* ]]; then
                    ((idx++))
                    CABECALHOS[$idx]="$ult_cabecalho"
                    URLS[$idx]=""
                    TIPOS[$idx]="CANAL"
                    ult_cabecalho=""
                fi
                if [ -n "$ult_cabecalho" ]; then
                    ult_cabecalho="${ult_cabecalho}"$'\n'"${linha_limpa}"
                else
                    ult_cabecalho="$linha_limpa"
                fi

            elif [[ "$linha_limpa" != \#EXT* ]]; then
                # COMENTÁRIO SOLTO (ex: "#-------#", separadores de grupo).
                # Vira um item próprio, gravado EXATAMENTE onde apareceu no arquivo —
                # em vez de ficar colado no canal seguinte/anterior.
                if [[ "$ult_cabecalho" == *"#EXTINF"* ]]; then
                    # Tem #EXTINF pendente: o comentário é dele (fica entre a #EXTINF e a
                    # URL) ou o canal está sem URL (offline de uma execução anterior)?
                    # Olha pra frente: se vier uma URL antes da próxima #EXTINF, é dele.
                    eh_url=0
                    j=$((li+1))
                    while (( j < n_linhas )); do
                        nxt="${LINHAS[$j]}"
                        if [[ "$nxt" == \#EXTINF* ]]; then break; fi
                        if [[ "$nxt" != \#* ]]; then eh_url=1; break; fi
                        ((j++))
                    done

                    if [ $eh_url -eq 1 ]; then
                        ult_cabecalho="${ult_cabecalho}"$'\n'"${linha_limpa}"
                        continue
                    fi

                    # Canal sem URL: grava ele primeiro, o comentário vem depois dele.
                    ((idx++))
                    CABECALHOS[$idx]="$ult_cabecalho"
                    URLS[$idx]=""
                    TIPOS[$idx]="CANAL"
                    ult_cabecalho=""
                fi

                if [ -n "$ult_cabecalho" ]; then
                    # Tags soltas pendentes (ex: #EXTGRP antes da #EXTINF): mantém a ordem.
                    ult_cabecalho="${ult_cabecalho}"$'\n'"${linha_limpa}"
                else
                    # Mesmo comentário repetido em seguida (ex: dois "#-------#" seguidos)
                    # vira um só.
                    if [ "${TIPOS[$idx]}" = "COMENTARIO" ] && [ "${CABECALHOS[$idx]}" = "$linha_limpa" ]; then
                        continue
                    fi
                    ((idx++))
                    CABECALHOS[$idx]="$linha_limpa"
                    URLS[$idx]=""
                    TIPOS[$idx]="COMENTARIO"
                fi

            else
                # #EXT-X-SESSION-DATA é da lista inteira: guarda (sem repetir) pra gravar
                # logo abaixo do #EXTM3U, em vez de colar no primeiro canal.
                if [[ "$linha_limpa" == \#EXT-X-SESSION-DATA* ]]; then
                    grep -qxF -- "$linha_limpa" "$arq_session" 2>/dev/null || echo "$linha_limpa" >> "$arq_session"
                    continue
                fi
                # Outras tags #EXT... (#EXTGRP, #EXT-X-..., etc.): ficam com o canal.
                if [ -n "$ult_cabecalho" ]; then
                    ult_cabecalho="${ult_cabecalho}"$'\n'"${linha_limpa}"
                else
                    ult_cabecalho="$linha_limpa"
                fi
            fi
        else
            # Confere se a URL exata já foi cadastrada anteriormente
            if grep -qxF -- "$linha_limpa" "$arq_urls_vistas" 2>/dev/null; then
                # URL DUPLICADA: Descarta esta ocorrência
                ((duplicados_ignorados++))
                ult_cabecalho=""
            else
                # URL INÉDITA: Guarda a URL e mantém o cabeçalho correto
                echo "$linha_limpa" >> "$arq_urls_vistas"
                ((idx++))
                CABECALHOS[$idx]="$ult_cabecalho"
                URLS[$idx]="$linha_limpa"
                TIPOS[$idx]="CANAL"
                ult_cabecalho=""
            fi
        fi
    done

    if [[ "$ult_cabecalho" == *"#EXTINF"* ]]; then
        ((idx++))
        CABECALHOS[$idx]="$ult_cabecalho"
        URLS[$idx]=""
        TIPOS[$idx]="CANAL"
    fi
    # <<< PARSE_FIM

    # Cabeçalho final: #EXTM3U... / #EXT-X-SESSION-DATA... / (linha em branco) / itens
    [ -s "$arq_session" ] && cat "$arq_session" >> "$ARQUIVO_SAIDA"
    printf "\n" >> "$ARQUIVO_SAIDA"

    TOTAL=$idx
    CANAIS_TOTAL=0
    for (( i=1; i<=TOTAL; i++ )); do
        [ "${TIPOS[$i]}" = "CANAL" ] && ((CANAIS_TOTAL++))
    done

    if [ $duplicados_ignorados -gt 0 ]; then
        echo "[INFO] $duplicados_ignorados URLs duplicadas foram ignoradas (1ª cópia mantida)." >&4
    fi

    if [ $CANAIS_TOTAL -eq 0 ]; then
        echo "# Nenhum canal encontrado." >&3
        echo "[ERRO] Não foi possível ler os canais do arquivo." >&4
        exec 3>&-
        exec 4>&-
        return
    fi

    echo "# Validando $CANAIS_TOTAL canais em paralelo ($PARALELISMO threads)..." >&3

    # A fase 1 ocupa 0-80% da barra quando a busca de substitutos está ligada
    local FASE1_MAX=100
    [ "$USAR_SUBST" = "TRUE" ] && FASE1_MAX=80

    # Disparo Paralelo (comentários soltos não gastam thread: só são gravados)
    local ativos=0 canal_n=0
    for (( i=1; i<=TOTAL; i++ )); do
        if [ "${TIPOS[$i]}" = "COMENTARIO" ]; then
            printf "%s\n\n" "${CABECALHOS[$i]}" > "$TEMP_DIR/item_$i.tmp"
        else
            ((canal_n++))
            testar_canal "$i" "$TEMP_DIR" "$TIMEOUT_CURL" "$TENTATIVAS" "${CABECALHOS[$i]}" "${URLS[$i]}" &
            ((ativos++))
            if [ $((ativos % PARALELISMO)) -eq 0 ]; then
                wait
            fi
            echo "# Verificando canal $canal_n de $CANAIS_TOTAL..." >&3
        fi

        PERCENT=$(( i * FASE1_MAX / TOTAL ))
        echo "$PERCENT" >&3
    done

    wait

    # --- Fase 2: em vez de apagar a URL de quem ficou offline, procura um
    #     substituto que funcione na lista do iptv-org ---
    if [ "$USAR_SUBST" = "TRUE" ]; then
        local OFFLINE_FILE="$TEMP_DIR/offline.tsv"
        : > "$OFFLINE_FILE"
        local n_off=0 ext
        for (( i=1; i<=TOTAL; i++ )); do
            [ "${TIPOS[$i]}" = "COMENTARIO" ] && continue
            if [ -f "$TEMP_DIR/res_$i.status" ] && [ "$(cat "$TEMP_DIR/res_$i.status")" == "INVALIDO" ]; then
                ext=$(grep -m1 '^#EXTINF' <<< "${CABECALHOS[$i]}" | tr '\t' ' ')
                [ -z "$ext" ] && continue
                printf '%s\x1f%s\x1f%s\n' "$i" "${URLS[$i]}" "$ext" >> "$OFFLINE_FILE"
                ((n_off++))
            fi
        done

        if [ $n_off -gt 0 ]; then
            echo "# Procurando substitutos para $n_off canais offline..." >&3
            echo "--------------------------------------------------" >&4
            echo "[SUBST] Buscando substitutos para $n_off canal(is) offline em: ${SUBST_URL// / + }" >&4

            cat > "$TEMP_DIR/buscar_substitutos.py" << 'PYEOF'
import sys, re, os, unicodedata, urllib.request
from difflib import SequenceMatcher

offline_file, vistas_file, list_url, threshold, max_cand, out_dir = sys.argv[1:7]
threshold = float(threshold)
max_cand = int(max_cand)
SEP = "\x1f"

def normalize(name: str) -> str:
    if not name: return ""
    s = name.upper()
    s = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    s = re.sub(r"[\(\[][^\)\]]*[\)\]]", " ", s)
    NOISE_PATTERNS = [
        r"\bFULL\s*HD\d*\b", r"\bFHD\d*\b", r"\bUHD\d*\b", r"\b4K\d*\b", r"\bHD\d*\b", r"\bSD\d*\b",
        r"\bH265\b", r"\bH264\b", r"\bHEVC\b", r"\bLATIN AMERICA\b", r"\bBRAZIL\b",
        r"\bBRASIL\b", r"\bBR\b", r"\bUS\b", r"\bUSA\b"
    ]
    for pat in NOISE_PATTERNS:
        s = re.sub(pat, " ", s)
    s = re.sub(r"[^A-Z0-9 ]", " ", s)
    return re.sub(r"\s+", " ", s).strip()

def trailing_number(s: str):
    # HBO 2 / HBO2 != HBO (mesma regra do logo e do EPG)
    m = re.search(r"(\d+)$", s.replace(" ", ""))
    return m.group(1) if m else None

def extinf_name(l: str) -> str:
    # nome = texto depois da primeira vírgula que vem após o último atributo "..."
    q = l.rfind('"')
    c = l.find(",", q + 1 if q != -1 else 0)
    return l[c + 1:].strip() if c != -1 else ""

def ler_lista(src: str) -> str:
    if os.path.isfile(src):
        with open(src, "r", encoding="utf-8", errors="ignore") as f:
            return f.read()
    req = urllib.request.Request(src, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=40) as resp:
        return resp.read().decode("utf-8", errors="ignore")

def parse_lista(texto):
    out, cur = [], None
    for raw in texto.splitlines():
        l = raw.strip()
        if not l:
            continue
        if l.startswith("#EXTINF"):
            cur = {"name": extinf_name(l), "ref": "", "ua": "", "url": ""}
        elif l.startswith("#EXTVLCOPT:") and cur is not None:
            k, _, v = l[len("#EXTVLCOPT:"):].partition("=")
            if k in ("http-referrer", "http-referer"):
                cur["ref"] = v.strip()
            elif k == "http-user-agent":
                cur["ua"] = v.strip()
        elif l.startswith("#"):
            continue
        else:
            if cur is not None and re.match(r"https?://", l, re.I):
                cur["url"] = l
                out.append(cur)
            cur = None
    return out

# --- candidatos: várias fontes (separadas por espaço), na ordem informada.
# Em empate de qualidade, a fonte que vem primeiro tem preferência.
fontes = [f for f in re.split(r"\s+", list_url.strip()) if f]
cands, urls_cand = [], set()
for fonte in fontes:
    try:
        texto = ler_lista(fonte)
    except Exception as e:
        print(f"[SUBST] Falha ao baixar {fonte}: {e}", file=sys.stderr)
        continue
    novos = 0
    for c in parse_lista(texto):
        if c["url"] in urls_cand:
            continue  # mesma URL já veio de outra fonte
        urls_cand.add(c["url"])
        cands.append(c)
        novos += 1
    print(f"[SUBST] {fonte}: {novos} streams novos", file=sys.stderr)

if not cands:
    print("[SUBST] Nenhuma lista de substitutos pôde ser carregada", file=sys.stderr)
    print(0)
    sys.exit(0)

print(f"[SUBST] Total de candidatos: {len(cands)} streams", file=sys.stderr)

with open(vistas_file, "r", encoding="utf-8", errors="ignore") as f:
    vistas = set(x.strip() for x in f if x.strip())

by_key = {}
for c in cands:
    k = normalize(c["name"])
    if len(k) >= 3:
        by_key.setdefault(k, []).append(c)
keys = list(by_key)

def resolucao(c):
    m = re.search(r"\((\d{3,4})p\)", c["name"])
    return int(m.group(1)) if m else 0

def ordenar(lista):
    # sem [Geo-blocked] primeiro, sem [Not 24/7] depois, maior resolução por último critério
    return sorted(lista, key=lambda c: ("[Geo-blocked]" in c["name"], "[Not 24/7]" in c["name"], -resolucao(c)))

def achar(display):
    k = normalize(display)
    if len(k) < 3:
        return []
    if k in by_key:
        return ordenar(by_key[k])
    # aproximação por similaridade — só com o número final igual (HBO2 nunca vira HBO)
    num = trailing_number(k)
    sm = SequenceMatcher(None)
    sm.set_seq2(k)
    achados = []
    for key in keys:
        if trailing_number(key) != num:
            continue
        sm.set_seq1(key)
        if sm.real_quick_ratio() < threshold or sm.quick_ratio() < threshold:
            continue
        r = sm.ratio()
        if r >= threshold:
            achados.append((r, key))
    achados.sort(reverse=True)
    out = []
    for _, key in achados:
        out.extend(ordenar(by_key[key]))
    return out

com_cand = 0
with open(offline_file, "r", encoding="utf-8", errors="ignore") as f:
    for linha in f:
        partes = linha.rstrip("\n").split(SEP, 2)
        if len(partes) < 3:
            continue
        idx, orig_url, extinf = partes

        nomes = [extinf_name(extinf)]
        m = re.search(r'tvg-name="([^"]+)"', extinf, re.IGNORECASE)
        if m:
            nomes.append(m.group(1))

        achados = []
        for n in nomes:
            achados = achar(n)
            if achados:
                break

        usados, saida = set(), []
        for c in achados:
            u = c["url"]
            # não repete URL que já existe na lista (evita duplicar canal)
            if u in vistas or u in usados or u == orig_url:
                continue
            usados.add(u)
            saida.append(c)
            if len(saida) >= max_cand:
                break

        if saida:
            with open(os.path.join(out_dir, f"cand_{idx}.tsv"), "w", encoding="utf-8") as o:
                for c in saida:
                    o.write(SEP.join([c["url"], c["ref"], c["ua"], c["name"]]) + "\n")
            com_cand += 1

print(com_cand)
PYEOF

            local COM_CAND
            COM_CAND=$(python3 "$TEMP_DIR/buscar_substitutos.py" "$OFFLINE_FILE" "$arq_urls_vistas" "$SUBST_URL" "${SUBST_FUZZY_THRESHOLD:-0.85}" "${SUBST_MAX_CAND:-3}" "$TEMP_DIR" 2>&4)
            [[ "$COM_CAND" =~ ^[0-9]+$ ]] || COM_CAND=0
            echo "[SUBST] $COM_CAND de $n_off canais offline têm candidato com nome compatível" >&4

            if [ "$COM_CAND" -gt 0 ]; then
                local ativos_s=0 feitos_s=0 cf idx_c
                for cf in "$TEMP_DIR"/cand_*.tsv; do
                    [ -f "$cf" ] || continue
                    idx_c="${cf##*/cand_}"
                    idx_c="${idx_c%.tsv}"

                    testar_substituto "$idx_c" "$TEMP_DIR" "$TIMEOUT_CURL" "$TENTATIVAS" "${CABECALHOS[$idx_c]}" &
                    ((ativos_s++))
                    ((feitos_s++))
                    if [ $((ativos_s % PARALELISMO)) -eq 0 ]; then
                        wait
                    fi
                    echo "# Testando substitutos: $feitos_s de $COM_CAND..." >&3
                    echo "$(( 80 + feitos_s * 18 / COM_CAND ))" >&3
                done
                wait
            fi
            echo "--------------------------------------------------" >&4
        fi
    fi

    echo "# Salvando estrutura no arquivo M3U8..." >&3

    VALIDOS=0
    SUBSTITUIDOS=0
    for (( i=1; i<=TOTAL; i++ )); do
        if [ -f "$TEMP_DIR/item_$i.tmp" ]; then
            cat "$TEMP_DIR/item_$i.tmp" >> "$ARQUIVO_SAIDA"
        fi
        if [ -f "$TEMP_DIR/res_$i.status" ]; then
            case "$(cat "$TEMP_DIR/res_$i.status")" in
                VALIDO)       ((VALIDOS++)) ;;
                SUBSTITUIDO)  ((SUBSTITUIDOS++)) ;;
            esac
        fi
    done

    # --- Fase 3: acrescenta canais novos das fontes IPTV-org configuradas ---
    # As fontes padrão continuam sendo Brasil + português. Só inclui canais de TV,
    # ignora rádios e evita repetir canais/URLs já presentes (inclusive offline).
    local ARQ_NOVOS="$TEMP_DIR/novos_canais.tsv"
    local NOVOS_ENCONTRADOS=0 NOVOS_VALIDOS=0 NOVOS_OFFLINE=0
    : > "$ARQ_NOVOS"
    echo "# Procurando canais de televisão novos no catálogo IPTV-org..." >&3
    echo "[NOVOS] Consultando fontes: $SUBST_URL" >&4

    python3 - "$ARQUIVO_ENTRADA" "$SUBST_URL" "$ARQ_NOVOS" << 'PYNEW' 2>&4
import os, re, sys, unicodedata, urllib.request

entrada, list_urls, output_path = sys.argv[1:4]
SEP = "\x1f"

def normalize(value):
    if not value:
        return ""
    value = "".join(c for c in unicodedata.normalize("NFKD", value.upper()) if not unicodedata.combining(c))
    value = re.sub(r"[\(\[][^\)\]]*[\)\]]", " ", value)
    for pattern in (
        r"\bFULL\s*HD\d*\b", r"\bFHD\d*\b", r"\bUHD\d*\b", r"\b4K\d*\b",
        r"\bHD\d*\b", r"\bSD\d*\b", r"\bH265\b", r"\bH264\b", r"\bHEVC\b",
        r"\bLATIN AMERICA\b", r"\bBRAZIL\b", r"\bBRASIL\b", r"\bBR\b", r"\bUS\b", r"\bUSA\b",
    ):
        value = re.sub(pattern, " ", value)
    return re.sub(r"\s+", " ", re.sub(r"[^A-Z0-9 ]", " ", value)).strip()

def display_name(header):
    q = header.rfind('"')
    comma = header.find(',', q + 1 if q != -1 else 0)
    return header[comma + 1:].strip() if comma != -1 else ""

def attr(header, key):
    match = re.search(r'\b' + re.escape(key) + r'="([^"]*)"', header, re.I)
    return match.group(1).strip() if match else ""

def radio_channel(header):
    name = " ".join((display_name(header), attr(header, "tvg-name")))
    group = attr(header, "group-title")

    # Normaliza acentos antes do filtro: "Rádio" e "Radio" precisam ter
    # o mesmo tratamento. O catálogo nem sempre identifica o tipo do stream
    # num campo próprio, então usamos grupo e indicações explícitas no nome.
    def plain(value):
        value = "".join(c for c in unicodedata.normalize("NFKD", value.upper())
                       if not unicodedata.combining(c))
        return re.sub(r"\s+", " ", value).strip()

    name = plain(name)
    group = plain(group)
    radio_group = re.search(
        r"\b(RADIO|RADIO STATION|AUDIO|PODCAST|WEB ?RADIO)\b", group
    )
    radio_name = re.search(
        r"\b(WEB ?RADIO|RADIO|PODCAST)\b"
        r"|\bFM\s*\d{2,3}(?:[.,]\d)?\b"
        r"|\b\d{2,3}(?:[.,]\d)?\s*FM\b",
        name,
    )
    return bool(radio_group or radio_name)

def read_source(source):
    if os.path.isfile(source):
        with open(source, encoding="utf-8", errors="ignore") as f:
            return f.read()
    req = urllib.request.Request(source, headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=40) as response:
        return response.read().decode("utf-8", errors="ignore")

def parse_playlist(text):
    result, current = [], None
    for raw in text.splitlines():
        line = raw.strip().lstrip("\ufeff")
        if not line:
            continue
        if line.startswith("#EXTINF"):
            current = {"header": line, "ref": "", "ua": "", "url": ""}
        elif line.startswith("#EXTVLCOPT:") and current is not None:
            key, _, value = line[len("#EXTVLCOPT:"):].partition("=")
            if key in ("http-referrer", "http-referer"):
                current["ref"] = value.strip()
            elif key == "http-user-agent":
                current["ua"] = value.strip()
        elif line.startswith("#"):
            continue
        elif current is not None:
            if re.match(r"https?://", line, re.I):
                current["url"] = line
                result.append(current)
            current = None
    return result

existing_names, existing_ids, existing_urls = set(), set(), set()
with open(entrada, encoding="utf-8", errors="ignore") as f:
    for raw in f:
        line = raw.strip()
        if line.startswith("#EXTINF"):
            for value in (display_name(line), attr(line, "tvg-name")):
                key = normalize(value)
                if key:
                    existing_names.add(key)
            channel_id = attr(line, "tvg-id")
            if channel_id:
                existing_ids.add(channel_id.casefold())
        elif re.match(r"https?://", line, re.I):
            existing_urls.add(line)

sources = [x for x in re.split(r"\s+", list_urls.strip()) if x]
seen_urls, seen_names, seen_ids = set(), set(), set()
new_count = 0
with open(output_path, "w", encoding="utf-8") as output:
    for source in sources:
        try:
            items = parse_playlist(read_source(source))
        except Exception as error:
            print(f"[NOVOS] Falha ao ler {source}: {error}", file=sys.stderr)
            continue
        source_count = 0
        for item in items:
            header, url = item["header"], item["url"]
            name = display_name(header)
            tvg_name = attr(header, "tvg-name")
            channel_id = attr(header, "tvg-id")
            names = {normalize(name), normalize(tvg_name)} - {""}
            cid = channel_id.casefold()
            if radio_channel(header):
                continue
            if not names or url in existing_urls or url in seen_urls:
                continue
            if names.intersection(existing_names) or names.intersection(seen_names):
                continue
            if cid and (cid in existing_ids or cid in seen_ids):
                continue
            # Não escreve campos com quebras de linha nem o separador TSV.
            fields = [header, url, item["ref"], item["ua"], name or tvg_name or "Canal sem nome"]
            if any(SEP in field or "\n" in field or "\r" in field for field in fields):
                continue
            output.write(SEP.join(fields) + "\n")
            new_count += 1
            source_count += 1
            seen_urls.add(url)
            seen_names.update(names)
            if cid:
                seen_ids.add(cid)
        print(f"[NOVOS] {source}: {source_count} canais de TV novos candidatos", file=sys.stderr)
print(new_count)
PYNEW

    local cabecalho_novo url_nova ref_nova ua_novo nome_novo
    local indice_novo=0 ativos_novos=0
    while IFS=$'\x1f' read -r cabecalho_novo url_nova ref_nova ua_novo nome_novo; do
        [ -n "$cabecalho_novo" ] || continue
        ((indice_novo++))
        ((ativos_novos++))
        testar_novo_canal "$indice_novo" "$TEMP_DIR" "$TIMEOUT_CURL" "$TENTATIVAS" \
            "$cabecalho_novo" "$url_nova" "$ref_nova" "$ua_novo" "$nome_novo" &
        if [ $((ativos_novos % PARALELISMO)) -eq 0 ]; then
            wait
        fi
        echo "# Validando novo canal $indice_novo..." >&3
    done < "$ARQ_NOVOS"
    wait

    NOVOS_TESTADOS=$indice_novo
    for (( i_novo=1; i_novo<=NOVOS_TESTADOS; i_novo++ )); do
        # Um novo canal só tem arquivo temporário se a URL foi validada; assim,
        # nenhum canal novo offline é acrescentado à lista final.
        [ -f "$TEMP_DIR/novo_item_$i_novo.tmp" ] && cat "$TEMP_DIR/novo_item_$i_novo.tmp" >> "$ARQUIVO_SAIDA"
        if [ -f "$TEMP_DIR/novo_res_$i_novo.status" ]; then
            case "$(cat "$TEMP_DIR/novo_res_$i_novo.status")" in
                NOVO_VALIDO) ((NOVOS_VALIDOS++)) ;;
                NOVO_IGNORADO) ((NOVOS_OFFLINE++)) ;;
            esac
        fi
    done
    NOVOS_ENCONTRADOS=$NOVOS_VALIDOS
    echo "[NOVOS] Candidatos testados: $NOVOS_TESTADOS; adicionados com stream funcional: $NOVOS_VALIDOS; ignorados por stream indisponível: $NOVOS_OFFLINE" >&4

    LOGOS_APLICADOS=0
    if [ -n "$LOGO_SOURCE" ]; then
        echo "# Associando logos aos canais sem tvg-logo..." >&3
        LOGOS_APLICADOS=$(python3 - "$ARQUIVO_SAIDA" "$LOGO_SOURCE" "${LOGO_FUZZY_THRESHOLD:-0.85}" << 'EOF'
import sys, re, unicodedata
from difflib import SequenceMatcher

output_file = sys.argv[1]
logo_file = sys.argv[2]
logo_threshold = float(sys.argv[3]) if len(sys.argv) > 3 else 0.85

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
try:
    with open(logo_file, 'r', encoding='utf-8', errors='ignore') as f:
        for line in f:
            line = line.strip()
            if not line.startswith("#EXTINF"):
                continue
            m = re.search(r'tvg-logo="([^"]+)"', line, re.IGNORECASE)
            if not m or not m.group(1):
                continue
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
except Exception:
    pass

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

aplicados = 0
if logo_map:
    with open(output_file, 'r', encoding='utf-8', errors='ignore') as f:
        linhas = f.read().split("\n")

    for i, linha in enumerate(linhas):
        if not linha.startswith("#EXTINF"):
            continue
        if 'tvg-logo="' in linha and re.search(r'tvg-logo="[^"]+"', linha):
            continue  # já tem logo preenchido, não mexe (não sobrescreve o que já existia)

        display_name = linha.split(",")[-1].strip() if "," in linha else ""
        norm = normalize(display_name)
        logo_url = find_logo(norm)
        if not logo_url:
            continue

        if 'tvg-logo=""' in linha:
            linhas[i] = linha.replace('tvg-logo=""', f'tvg-logo="{logo_url}"')
        elif 'tvg-logo=' not in linha:
            linhas[i] = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-logo="' + logo_url + '"', linha, count=1)
        else:
            continue
        aplicados += 1

    with open(output_file, 'w', encoding='utf-8') as f:
        f.write("\n".join(linhas))

print(aplicados)
EOF
)
        [[ "$LOGOS_APLICADOS" =~ ^[0-9]+$ ]] || LOGOS_APLICADOS=0
    fi

    echo "# Baixando guia(s) EPG e conferindo tvg-id..." >&3
    EPG_CORRIGIDOS=$(python3 - "$ARQUIVO_SAIDA" << 'EOF' 2>&4
import sys, re, unicodedata, gzip, urllib.request
import xml.etree.ElementTree as ET
from difflib import SequenceMatcher

output_file = sys.argv[1]
logo_threshold = 0.85  # mesmo limiar usado na aproximação de logo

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

def trailing_number(s: str):
    """Extrai o número final do nome (ex: 'HBO 2'/'HBO2' -> '2'; 'HBO' -> None).
    Números finais são canal diferente (HBO2/HBO² != HBO); já 'HBO HD²'/'HBO SD³'
    viram 'HBO' puro lá em cima no normalize(), então nem chegam a ter número aqui."""
    m = re.search(r"(\d+)$", s.replace(" ", ""))
    return m.group(1) if m else None

# ----------------------------------------------------------------------
# EPG: lê os guias XMLTV padrão e confere se o tvg-id de cada canal
# existe de verdade lá. Se não existir, tenta achar o id certo pelo nome
# (mesma lógica de normalização/aproximação do logo) e substitui. Falha
# de rede/parse em uma fonte não trava o script — só pula pra próxima;
# se todas falharem, os tvg-id ficam como estavam.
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

for url in EPG_URLS:
    try:
        raw = fetch_epg_bytes(url)
        root = ET.fromstring(raw)
    except Exception as e:
        print(f"[EPG] Falhou ({url}): {e}", file=sys.stderr)
        continue
    for ch in root.findall("channel"):
        cid = (ch.get("id") or "").strip()
        if not cid:
            continue
        epg_ids.add(cid)
        norm_id = normalize(cid)
        if norm_id and norm_id not in epg_name_to_id:
            epg_name_to_id[norm_id] = cid
        for dn in ch.findall("display-name"):
            name = (dn.text or "").strip()
            norm_name = normalize(name)
            if norm_name and norm_name not in epg_name_to_id:
                epg_name_to_id[norm_name] = cid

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

corrigidos = 0
if epg_ids or epg_name_to_id:
    with open(output_file, 'r', encoding='utf-8', errors='ignore') as f:
        linhas = f.read().split("\n")

    for i, linha in enumerate(linhas):
        if not linha.startswith("#EXTINF"):
            continue
        m_id = re.search(r'tvg-id="([^"]*)"', linha, re.IGNORECASE)
        current_id = m_id.group(1).strip() if m_id else ""
        if current_id and current_id in epg_ids:
            continue

        display_name = linha.split(",")[-1].strip() if "," in linha else ""
        norm = normalize(display_name)
        epg_id = find_epg_id(norm)
        if not epg_id or epg_id == current_id:
            continue

        if m_id:
            linhas[i] = re.sub(r'tvg-id="[^"]*"', f'tvg-id="{epg_id}"', linha, count=1)
        else:
            linhas[i] = re.sub(r'(#EXTINF:[^\s,]+)', r'\1 tvg-id="' + epg_id + '"', linha, count=1)
        corrigidos += 1

    with open(output_file, 'w', encoding='utf-8') as f:
        f.write("\n".join(linhas))

print(corrigidos)
EOF
)
    [[ "$EPG_CORRIGIDOS" =~ ^[0-9]+$ ]] || EPG_CORRIGIDOS=0

    mv "$ARQUIVO_SAIDA" "$ARQUIVO_DESTINO"

    echo "100" >&3
    echo "# Concluído!" >&3
    echo "==================================================" >&4
    echo " PROCESSO FINALIZADO COM SUCESSO!" >&4
    echo " Canais válidos: $VALIDOS / $CANAIS_TOTAL" >&4
    [ "$USAR_SUBST" = "TRUE" ] && echo " Substituídos por stream funcionando: $SUBSTITUIDOS" >&4
    echo " Canais originais sem URL (sem substituto): $(( CANAIS_TOTAL - VALIDOS - SUBSTITUIDOS ))" >&4
    echo " Canais novos de TV adicionados com stream funcional: $NOVOS_ENCONTRADOS" >&4
    echo " Candidatos novos ignorados por stream indisponível: $NOVOS_OFFLINE" >&4
    [ $duplicados_ignorados -gt 0 ] && echo " Copias duplicadas removidas: $duplicados_ignorados" >&4
    [ -n "$LOGO_SOURCE" ] && echo " Logos aplicados: $LOGOS_APLICADOS" >&4
    echo " tvg-id corrigidos via EPG: $EPG_CORRIGIDOS" >&4
    echo " Salvo em: $ARQUIVO_DESTINO" >&4
    echo "==================================================" >&4

    exec 3>&-
    exec 4>&-
}

export -f executar_teste

# --- 4. Interface YAD ---
KEY=$RANDOM

yad --plug=$KEY --tabnum=1 --progress \
    --percentage=0 --progress-text="Aguardando..." \
    --listen < "$PROG_FIFO" &

yad --plug=$KEY --tabnum=2 --text-info \
    --fontname="Monospace 10" \
    --tail \
    --listen < "$LOG_FIFO" &

executar_teste &

yad --paned --key=$KEY --orient=vertical \
    --title="Terminal de Validação IPTV" \
    --width=850 --height=600 \
    --button="Fechar:0"