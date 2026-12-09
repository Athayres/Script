#!/bin/bash
# Recuperar btrfs: restore, find-root, rescue, check, montar somente leitura e imagem, com janelas yad.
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
            sleep 0.5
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
TITULO="Recuperar btrfs"
INFO="/tmp/btrfs_recuperar_info.txt"
W=780
H=520

command -v yad >/dev/null 2>&1 || { echo "yad não encontrado"; exit 1; }
command -v btrfs >/dev/null 2>&1 || { yad --center --title="$TITULO" --text="Comando btrfs não encontrado (pacote btrfs-progs)." --button="OK:0"; exit 1; }

msg()  { yad --center --title="$TITULO" --text="$1" --button="OK:0" --width=480; }
sim()  { yad --center --title="$TITULO" --text="$1" --button="Não:1" --button="Sim:0" --width=520; }



# ------------------------------------------------- arquivos de estado (/tmp)
SELF=$(readlink -f "$0")
DEVFILE="/tmp/btrfs_recuperar.dev"          # dispositivo (ou arquivo de imagem) a recuperar
DESTFILE="/tmp/btrfs_recuperar.dest"        # pasta onde salvar o que for recuperado
TABFILE="/tmp/btrfs_recuperar.aba"          # aba que a janela deve mostrar ao (re)abrir
NBFILE="/tmp/btrfs_recuperar.nb"            # pid da janela principal
RELOAD="/tmp/btrfs_recuperar.reload"        # marca: reabrir a janela (abas mudaram)
GENFILE="/tmp/btrfs_recuperar.gen"          # identifica a janela atual (os loops saem se mudar)
MNT="/mnt/btrfs_recuperar"                  # onde montar em somente leitura

# A árvore: Menu (raiz) -> abas. Cada aba tem arquivos de estado próprios.
KINDS="diag restore versoes reparo imagem"
ABAS="$KINDS"
nome_aba() {
    case "$1" in
        diag)    echo "Diagnóstico" ;;
        restore) echo "Restore" ;;
        versoes) echo "Versões antigas" ;;
        reparo)  echo "Reparo" ;;
        imagem)  echo "Imagem" ;;
    esac
}
arq() { echo "/tmp/btrfs_recuperar.$1.$2"; }       # arq <aba> <pid|log|stop|tit|aba|...>
filhos() {               # pids dos filhos diretos de um processo
    pgrep -P "$1" 2>/dev/null || ps -eo pid=,ppid= 2>/dev/null | awk -v p="$1" '$2==p {print $1}'
}
matar_arvore() {         # encerra um processo e todos os descendentes
    local c
    for c in $(filhos "$1"); do matar_arvore "$c"; done
    kill -TERM "$1" 2>/dev/null
}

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

# ------------------------------------------------------------ barra de progresso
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


# ----------------------------------------------------------------- utilidades
dev_atual()  { cat "$DEVFILE" 2>/dev/null; }
dest_atual() { cat "$DESTFILE" 2>/dev/null; }
humano() { awk -v b="${1:-0}" 'BEGIN { split("B KiB MiB GiB TiB", u, " "); i = 1; while (b >= 1024 && i < 5) { b /= 1024; i++ } printf "%.1f %s", b, u[i] }'; }

montado_em() {           # pontos de montagem do dispositivo (um por linha)
    local d; d=$(readlink -f "$1" 2>/dev/null)
    awk -v d="$d" '$1 == d { print $2 }' /proc/mounts | sed 's/\\040/ /g'
}
disco_de() {             # disco inteiro a que um dispositivo pertence (vazio se for arquivo)
    local d pk; d=$(readlink -f "$1" 2>/dev/null)
    [ -b "$d" ] || return 0
    pk=$(lsblk -no PKNAME "$d" 2>/dev/null | head -1)
    if [ -n "$pk" ]; then echo "/dev/$pk"; else echo "$d"; fi
}
disco_do_destino() {     # disco onde fica uma pasta
    local src; src=$(findmnt -no SOURCE -T "$1" 2>/dev/null | head -1)
    [ -n "$src" ] || src=$(df --output=source "$1" 2>/dev/null | tail -1)
    src=${src%%\[*}
    disco_de "$src"
}
mesmo_disco() {          # mesmo_disco <dispositivo> <pasta>: 0 se a pasta fica no mesmo disco
    local a b; a=$(disco_de "$1"); b=$(disco_do_destino "$2")
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" = "$b" ]
}
tam_dispositivo() {      # tamanho em bytes de um dispositivo ou arquivo
    local d="$1" t
    t=$(blockdev --getsize64 "$d" 2>/dev/null)
    [ -n "$t" ] || t=$(stat -c %s "$d" 2>/dev/null)
    echo "${t:-0}"
}
bytes_usados() {         # bytes usados segundo o superbloco
    btrfs inspect-internal dump-super "$1" 2>/dev/null | awk '/^bytes_used/ { print $2 }'
}
caminho_para_regex() {   # /docs/fotos  ->  ^/(|docs(|/fotos(|/.*)))$   (sintaxe do btrfs restore)
    local p="${1#/}" parte r="^/(" primeiro=1 n=0
    p="${p%/}"
    [ -n "$p" ] || return 1
    local IFS=/
    for parte in $p; do
        parte=$(printf '%s' "$parte" | sed 's/[][\.*^$+?(){}|]/\\&/g')
        if [ "$primeiro" = 1 ]; then r="$r|$parte("; primeiro=0; else r="$r|/$parte("; fi
        n=$(( n + 1 ))
    done
    r="$r|/.*"
    while [ "$n" -ge 0 ]; do r="$r)"; n=$(( n - 1 )); done
    printf '%s$' "$r"
}
confirmar_digitando() {  # confirmar_digitando <palavra> <texto>
    local r
    r=$(yad --entry --center --title="$TITULO" --width=560 \
        --text="$2\n\nPara confirmar, digite <b>$1</b> (em maiúsculas):" \
        --button="Cancelar:1" --button="Confirmar:0") || return 1
    [ "$r" = "$1" ]
}

# ------------------------------------------- dispositivo e pasta de destino
escolher_dispositivo() {
    local linhas=() l nome tam tipo fs lab mp sis out
    val() { printf '%s' "$1" | sed -n "s/.*\(^\| \)$2=\"\([^\"]*\)\".*/\2/p"; }
    if command -v lsblk >/dev/null 2>&1; then
        while IFS= read -r l; do
            nome=$(val "$l" NAME); tam=$(val "$l" SIZE); tipo=$(val "$l" TYPE)
            fs=$(val "$l" FSTYPE); lab=$(printf '%b' "$(val "$l" LABEL)"); mp=$(val "$l" MOUNTPOINT)
            case "$tipo" in disk|part|loop|lvm|md|crypt) ;; *) continue ;; esac
            sis="${fs:-(sem sistema reconhecido)}"
            [ "$fs" = btrfs ] && sis="btrfs ✔"
            linhas+=("$nome" "$(humano "$tam")" "$tipo" "$sis" "${lab:- }" "${mp:- }")
        done < <(lsblk -P -b -p -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINT 2>/dev/null)
    else
        while read -r _ _ blocos nome; do
            [[ "$blocos" =~ ^[0-9]+$ ]] || continue
            linhas+=("/dev/$nome" "$(humano $(( blocos * 1024 )))" "?" "?" " " " ")
        done < /proc/partitions
    fi
    linhas+=("OUTRO" "" "" "Digitar um caminho, por exemplo um arquivo de imagem" " " " ")
    out=$(yad --list --center --title="Dispositivo a recuperar" \
        --text="Escolha o disco ou partição (o que foi apagado, formatado ou está com defeito).\nPara trabalhar numa <b>cópia</b> (recomendado), escolha <b>OUTRO</b> e informe o arquivo de imagem." \
        --column="Dispositivo" --column="Tamanho" --column="Tipo" --column="Sistema" --column="Nome" --column="Montado em" \
        "${linhas[@]}" --print-column=1 --separator="" --width=900 --height=460 \
        --button="Voltar:1" --button="Escolher:0") || return 1
    out=$(echo "$out" | tr -d '|')
    if [ "$out" = OUTRO ]; then
        out=$(yad --entry --center --title="$TITULO" --width=620 \
            --text="Digite o caminho do dispositivo ou do arquivo de imagem:" --entry-text="/dev/" \
            --button="Voltar:1" --button="OK:0") || return 1
    fi
    [ -n "$out" ] || return 1
    if [ ! -b "$out" ] && [ ! -f "$out" ]; then msg "Não encontrei:\n$out"; return 1; fi
    echo "$out" > "$DEVFILE"
    return 0
}

escolher_destino() {
    local d atual; atual=$(dest_atual)
    d=$(yad --file --directory --center --title="Pasta onde salvar o que for recuperado" \
        --filename="${atual:-/userdata/}/" --width=760 --height=520 \
        --button="Voltar:1" --button="Escolher:0") || return 1
    d=${d%%|*}
    [ -d "$d" ] || { msg "Essa pasta não existe:\n$d"; return 1; }
    [ -w "$d" ] || { msg "Não dá para gravar nessa pasta:\n$d"; return 1; }
    local dev; dev=$(dev_atual)
    if [ -n "$dev" ] && mesmo_disco "$dev" "$d"; then
        msg "Essa pasta fica no <b>mesmo disco</b> que você quer recuperar.\n\nGravar ali pode sobrescrever justamente os dados apagados. Escolha uma pasta em <b>outro disco</b>."
        return 1
    fi
    echo "$d" > "$DESTFILE"
    return 0
}

garantir_dispositivo() {   # deixa o dispositivo em $DEV (pergunta se ainda não escolheu)
    DEV=$(dev_atual)
    if [ -z "$DEV" ]; then
        msg "Escolha primeiro o <b>dispositivo</b> a recuperar."
        escolher_dispositivo || return 1
        DEV=$(dev_atual)
        abrir_aba menu
    fi
    [ -n "$DEV" ]
}
garantir_destino() {       # deixa a pasta de destino em $DEST
    DEST=$(dest_atual)
    if [ -z "$DEST" ] || [ ! -d "$DEST" ]; then
        msg "Escolha primeiro a <b>pasta de destino</b>, em outro disco."
        escolher_destino || return 1
        DEST=$(dest_atual)
        abrir_aba menu
    fi
    [ -n "$DEV" ] || DEV=$(dev_atual)
    if [ -n "$DEV" ] && mesmo_disco "$DEV" "$DEST"; then
        msg "A pasta de destino fica no mesmo disco do dispositivo a recuperar.\nEscolha outra pasta, em <b>outro disco</b>."
        return 1
    fi
    [ -n "$DEST" ]
}
garantir_desmontado() {    # garantir_desmontado <dispositivo>: oferece desmontar
    local pontos p
    pontos=$(montado_em "$1")
    [ -z "$pontos" ] && return 0
    sim "O dispositivo está <b>montado</b> em:\n$(echo "$pontos" | esc)\n\nPara esta operação ele precisa estar desmontado. Desmontar agora?" || return 1
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        umount "$p" 2>/tmp/btrfs_recuperar_erro.txt || { msg "Não consegui desmontar <b>$(echo "$p" | esc)</b>:\n$(esc < /tmp/btrfs_recuperar_erro.txt)"; return 1; }
    done <<< "$pontos"
    return 0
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


# Mostra o progresso de uma tarefa que está rodando (nada se não der para medir).
#   diag / versoes / reparo -> última etapa "[N/M]" que o btrfs ou este programa escreveu
#   restore                 -> bytes já copiados / bytes usados no volume (estimativa)
#   imagem                  -> "pct rescued" do ddrescue, ou bytes do dd / tamanho do dispositivo
progresso_tarefa() {
    local k="$1" log p txt dest total atual agora n modo t
    tarefa_rodando "$k" || return 0
    log=$(arq "$k" log)
    case "$k" in
        diag|versoes|reparo)
            txt=$(grep -oE '\[[0-9]+/[0-9]+\]' "$log" 2>/dev/null | tail -1 | tr -d '[]')
            [ -n "$txt" ] && barra_progresso "${txt%/*}" "${txt#*/}" "$(nome_aba "$k") (etapa)      :" ;;
        restore)
            n=$(grep -c '^Restoring' "$log" 2>/dev/null)
            modo=$(cat "$(arq restore modo)" 2>/dev/null)
            dest=$(cat "$(arq restore dest)" 2>/dev/null); total=$(cat "$(arq restore total)" 2>/dev/null)
            if [ "$modo" = real ] && [[ "$total" =~ ^[0-9]+$ ]] && [ "$total" -gt 0 ] && [ -d "$dest" ]; then
                agora=$(date +%s); t=$(cat "$(arq restore du)" 2>/dev/null)
                if [ -z "$t" ] || [ $(( agora - ${t%% *} )) -ge 5 ]; then      # du é pesado: no máximo a cada 5 s
                    atual=$(du -sb "$dest" 2>/dev/null | cut -f1); echo "$agora ${atual:-0}" > "$(arq restore du)"
                else
                    atual=${t#* }
                fi
                barra_progresso "${atual:-0}" "$total" "Restore (bytes, estim.):"
                echo "                         $(humano "${atual:-0}") de ~$(humano "$total") | $n itens"
            else
                echo "Restore: $n itens listados até agora"
            fi ;;
        imagem)
            p=$(tail -c 6000 "$log" 2>/dev/null | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -oE 'pct rescued: +[0-9.]+%' | tail -1 | grep -oE '[0-9.]+')
            if [ -n "$p" ]; then
                barra_progresso "$(awk -v p="$p" 'BEGIN { printf "%d", p * 100 }')" 10000 "Imagem (ddrescue)       :"
            else
                atual=$(tail -c 600 "$log" 2>/dev/null | tr '\r' '\n' | grep -oE '^[0-9]+ bytes' | tail -1 | cut -d' ' -f1)
                total=$(cat "$(arq imagem total)" 2>/dev/null)
                [ -n "$atual" ] && [ -n "$total" ] && barra_progresso "$atual" "$total" "Imagem (dd)             :"
            fi ;;
    esac
}

janela_atual() { [ "$(cat "$GENFILE" 2>/dev/null)" = "$1" ]; }

loop_aba() {             # abas das tarefas: cabeçalho + barra + últimas linhas do log
    # O log é relido ~5 vezes por segundo; o andamento e a barra, 1 vez por segundo.
    local gen="$1" k="$2" est topo="" saida ant="" log prog i=0 tam tam_ant="" n=22 pausa=0.2 dev
    log=$(arq "$k" log)
    sleep 0.2 2>/dev/null || pausa=1
    while janela_atual "$gen"; do
        if [ $(( i % 5 )) -eq 0 ]; then
            dev=$(dev_atual)
            if tarefa_rodando "$k"; then est="RODANDO — $(cat "$(arq "$k" tit)" 2>/dev/null)"
            elif [ -s "$(arq "$k" tit)" ]; then est="parada ou terminada — $(cat "$(arq "$k" tit)")"
            else est="nenhuma tarefa iniciada ainda (use o Menu para iniciar)"; fi
            topo="Dispositivo: ${dev:-(nenhum)}   |   $est"$'\n\n'
            prog=$(progresso_tarefa "$k")
            [ -n "$prog" ] && topo="$topo$prog"$'\n\n'
            tam_ant=""                                  # força redesenhar com o topo novo
        fi
        tam=$(stat -c %s "$log" 2>/dev/null)
        if [ "$tam" != "$tam_ant" ]; then               # só relê o log se ele cresceu
            tam_ant="$tam"
            if [ "$k" = imagem ]; then   # o ddrescue redesenha a tela com códigos de cursor
                saida="$topo$(tail -c 4000 "$log" 2>/dev/null | tr '\r' '\n' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -v '^\s*$' | tail -n 12)"
            else
                saida="$topo$(ultimas_linhas "$log" "$k" "$n")"
            fi
            if [ "$saida" != "$ant" ]; then printf '\f\n%s\n' "$saida"; ant="$saida"; fi
        fi
        i=$(( i + 1 ))
        sleep "$pausa"
    done
}

parar_tarefa() {         # parar_tarefa <tarefa>: encerra a tarefa e tudo o que ela iniciou
    local k="$1" pid parar
    tarefa_rodando "$k" || return 0
    pid=$(cat "$(arq "$k" pid)"); parar=$(cat "$(arq "$k" stop)" 2>/dev/null)
    matar_arvore "$pid"
    [ -n "$parar" ] && sh -c "$parar" >/dev/null 2>&1
    { echo ""; echo "== interrompida pelo usuário =="; } >> "$(arq "$k" log)"
}

# --------------------------------------------------------- abas e tarefas
abrir_aba() {
    echo "$1" > "$TABFILE"
    touch "$RELOAD"
    kill "$(cat "$NBFILE" 2>/dev/null)" 2>/dev/null
}
abrir_tab() {            # abre (cria) a aba de um item do Menu e vai até ela
    touch "$(arq "$1" aba)"
    abrir_aba "$1"
}
fechar_aba() {
    rm -f "$(arq "$1" aba)"
    abrir_aba menu
}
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
rodar() {
    local k="$1" titulo="$2" parar="$3" log
    shift 3
    ja_rodando "$k" && return 1
    if [ "$k" != reparo ] && tarefa_rodando reparo; then
        msg "Há um <b>Reparo</b> em andamento.\n\nEspere terminar (ou finalize) antes de iniciar outra tarefa: o disco está sendo alterado."
        return 1
    fi
    log=$(arq "$k" log)
    : > "$log"
    [ -n "$RODAR_SEM_ECO" ] || echo "\$ $*" >> "$log"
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


# ------------------------------------------------ o que cada aba executa
# (rodam em segundo plano: bash "$SELF" --exec-<tarefa> ...; a saída vai para o log da aba)

exec_diag() {            # exec_diag <dispositivo> <modo>
    local dev="$1" modo="$2"
    export TERM="${TERM:-xterm}"
    case "$modo" in
        resumo)
            echo "\$ btrfs filesystem show $dev";                   btrfs filesystem show "$dev" 2>&1; echo
            echo "\$ btrfs inspect-internal dump-super $dev";       btrfs inspect-internal dump-super "$dev" 2>&1 | head -70 ;;
        check)        echo "\$ btrfs check --readonly $dev";                    btrfs check --readonly "$dev" 2>&1 ;;
        check_backup) echo "\$ btrfs check --readonly --backup $dev";           btrfs check --readonly --backup "$dev" 2>&1 ;;
        check_dados)  echo "\$ btrfs check --readonly --check-data-csum $dev";  btrfs check --readonly --check-data-csum "$dev" 2>&1 ;;
        check_lowmem) echo "\$ btrfs check --readonly --mode lowmem $dev";      btrfs check --readonly --mode lowmem "$dev" 2>&1 ;;
        raizes)       echo "\$ btrfs restore --list-roots $dev";                btrfs restore --list-roots "$dev" 2>&1 ;;
    esac
    echo; echo "== fim do diagnóstico =="
}

exec_reparo() {          # exec_reparo <dispositivo> <operação>
    local dev="$1" op="$2"
    export TERM="${TERM:-xterm}"
    case "$op" in
        super-recover)  echo "\$ btrfs rescue super-recover -y -v $dev";    btrfs rescue super-recover -y -v "$dev" 2>&1 ;;
        zero-log)       echo "\$ btrfs rescue zero-log $dev";               btrfs rescue zero-log "$dev" 2>&1 ;;
        chunk-recover)  echo "\$ btrfs rescue chunk-recover -y -v $dev";    btrfs rescue chunk-recover -y -v "$dev" 2>&1 ;;
        fix-size)       echo "\$ btrfs rescue fix-device-size $dev";        btrfs rescue fix-device-size "$dev" 2>&1 ;;
        cache-v1)       echo "\$ btrfs rescue clear-space-cache v1 $dev";   btrfs rescue clear-space-cache v1 "$dev" 2>&1 ;;
        cache-v2)       echo "\$ btrfs rescue clear-space-cache v2 $dev";   btrfs rescue clear-space-cache v2 "$dev" 2>&1 ;;
        uuid-tree)      echo "\$ btrfs rescue clear-uuid-tree $dev";        btrfs rescue clear-uuid-tree "$dev" 2>&1 ;;
        check-repair)   echo "\$ btrfs check --repair $dev";                btrfs check --repair "$dev" 2>&1 ;;
        init-csum)      echo "\$ btrfs check --init-csum-tree $dev";        btrfs check --init-csum-tree "$dev" 2>&1 ;;
        init-extent)    echo "\$ btrfs check --init-extent-tree $dev";      btrfs check --init-extent-tree "$dev" 2>&1 ;;
    esac
    echo; echo "== fim do reparo (rode o Diagnóstico para conferir o resultado) =="
}

exec_versoes() {         # exec_versoes <dispositivo>: acha as versões antigas e conta os arquivos de cada uma
    local dev="$1" saida lista total i b g n tag tab dummy
    tab=$(arq versoes tab); dummy="/tmp/btrfs_recuperar_simulacao"; mkdir -p "$dummy"
    export TERM="${TERM:-xterm}"
    : > "$tab"
    echo "\$ btrfs-find-root $dev"
    echo "(lê o disco inteiro procurando versões antigas da árvore; pode demorar bastante)"
    saida=$(btrfs-find-root "$dev" 2>&1)
    lista=$( {
        echo "$saida" | sed -n 's/^Found tree root at \([0-9]*\) gen \([0-9]*\) level.*/\1 \2 atual/p'
        echo "$saida" | sed -n 's/^Well block \([0-9]*\)(gen: \([0-9]*\) level.*/\1 \2 antiga/p'
    } | sort -k2,2nr -u | head -12 )
    if [ -z "$lista" ]; then
        echo; echo "Não achei nenhuma versão. Saída do btrfs-find-root:"; echo "$saida" | tail -15
        echo; echo "== fim =="; return 0
    fi
    total=$(echo "$lista" | wc -l); i=0
    echo; echo "Contando os arquivos de cada versão (simulação do btrfs restore, nada é copiado):"
    while read -r b g tag; do
        i=$(( i + 1 ))
        n=$(btrfs -vv restore -D -t "$b" "$dev" "$dummy" 2>&1 | awk -v pre="$dummy" '/^Restoring /{ r[substr($0, 11 + length(pre))] = 1 } /^Done searching /{ d[substr($0, 16)] = 1 } END{ n = 0; for (p in r) if (!(p in d)) n++; print n }')
        [ "$tag" = atual ] && tag=" (atual)" || tag=""
        echo "[$i/$total] geração $g$tag — endereço $b: $n arquivos"
        echo "$g|$b|$n|$tag" >> "$tab"
    done <<< "$lista"
    echo
    echo "Pronto. Em 'Copiar arquivos (restore)' escolha a versão com mais arquivos (ou a mais recente"
    echo "que ainda tenha o que você perdeu). Versões mais antigas tendem a ter arquivos apagados há mais tempo."
    echo; echo "== fim =="
}

exec_imagem() {          # exec_imagem <dispositivo> <arquivo de imagem>
    local dev="$1" img="$2"
    export TERM="${TERM:-xterm}"
    tam_dispositivo "$dev" > "$(arq imagem total)"; echo "$img" > "$(arq imagem img)"
    if command -v ddrescue >/dev/null 2>&1; then
        echo "\$ ddrescue -f -r1 $dev $img $img.map"
        ddrescue -f -r1 "$dev" "$img" "$img.map" 2>&1
    else
        echo "ddrescue não encontrado: usando dd (setores ilegíveis viram zeros)."
        echo "\$ dd if=$dev of=$img bs=1M conv=noerror,sync status=progress"
        dd if="$dev" of="$img" bs=1M conv=noerror,sync status=progress 2>&1
    fi
    echo; echo "== fim da imagem: $img =="
}

# ------------------------------------------------------------ janelas do Menu
informacoes() {
    garantir_dispositivo || return
    local t
    t=$(
        echo "\$ lsblk $DEV";               lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINT "$DEV" 2>&1; echo
        echo "\$ blkid $DEV";               blkid "$DEV" 2>&1; echo
        echo "\$ btrfs filesystem show $DEV"; btrfs filesystem show "$DEV" 2>&1; echo
        echo "\$ btrfs inspect-internal dump-super $DEV   (resumo)"
        btrfs inspect-internal dump-super "$DEV" 2>&1 | grep -E '^(ERROR|superblock|csum_type|label|generation|root|bytes_used|total_bytes|num_devices|sectorsize|nodesize|fsid|magic|incompat_flags|compat_ro_flags|log_root)|^[a-z_]*: ' | head -24
        echo
        if command -v smartctl >/dev/null 2>&1 && [ -b "$DEV" ]; then echo "\$ smartctl -H $DEV"; smartctl -H "$DEV" 2>&1 | tail -4; fi
    )
    echo "$t" | yad --text-info --center --title="Informações — $DEV" --width=880 --height=580 \
        --fontname="monospace 10" --button="Fechar:0" >/dev/null 2>&1
}

menu_diag() {
    tarefa_rodando diag && { abrir_tab diag; return; }
    garantir_dispositivo || return
    local o m
    o=$(yad --list --center --title="Diagnóstico — $DEV" \
        --text="<b>Só lê o disco. Não altera nada.</b>\nO <i>btrfs check</i> precisa que o dispositivo esteja desmontado." \
        --column="Opção" --column="O que faz" \
        "Resumo rápido" "Dispositivos do volume e superbloco. Se o superbloco estiver ruim, o erro aparece aqui." \
        "Verificar (btrfs check, só leitura)" "Confere as estruturas do sistema de arquivos e lista os problemas." \
        "Verificar com a raiz de backup (-b)" "Igual, mas usando a cópia de backup da raiz (útil se a raiz atual estiver ruim)." \
        "Verificar conferindo os dados (checksums)" "Lê todos os dados e confere os checksums. Bem mais lento." \
        "Verificar com pouca memória (lowmem)" "Para máquinas com pouca RAM. Mais lento." \
        "Listar raízes das árvores" "btrfs restore -l: mostra as árvores que o btrfs consegue achar." \
        --print-column=1 --width=820 --height=380 --separator="" \
        --button="Voltar:1" --button="Executar:0") || return
    o=$(echo "$o" | tr -d '|')
    case "$o" in
        "Resumo rápido") m=resumo ;;
        "Verificar (btrfs check, só leitura)") m=check ;;
        "Verificar com a raiz de backup (-b)") m=check_backup ;;
        "Verificar conferindo os dados (checksums)") m=check_dados ;;
        "Verificar com pouca memória (lowmem)") m=check_lowmem ;;
        "Listar raízes das árvores") m=raizes ;;
        *) return ;;
    esac
    case "$m" in resumo|raizes) ;; *) garantir_desmontado "$DEV" || return ;; esac
    RODAR_SEM_ECO=1 rodar diag "Diagnóstico — $o" "" bash "$SELF" --exec-diag "$DEV" "$m" && abrir_tab diag
}

menu_restore() {
    tarefa_rodando restore && { abrir_tab restore; return; }
    garantir_dispositivo || return
    local cb="Atual (padrão)" g b n tag out vers dry ign meta sym snap xat ovw pasta raiz="" rx used avail destino modo titulo
    local opts=()
    if [ "$(cat "$(arq versoes dev)" 2>/dev/null)" = "$DEV" ] && [ -s "$(arq versoes tab)" ]; then
        while IFS='|' read -r g b n tag; do
            [ "$tag" = " (atual)" ] && continue
            cb="$cb!geração $g — $n arquivos (endereço $b)"
        done < "$(arq versoes tab)"
    fi
    out=$(yad --form --center --title="Copiar arquivos (btrfs restore)" --width=780 \
        --text="<b>btrfs restore</b> copia os arquivos para outra pasta, sem alterar o disco de origem.\n<b>Comece com \"Só simular\"</b> para ver o que seria recuperado. Para arquivos apagados, rode antes <i>Versões antigas</i> e escolha uma versão." \
        --field="Versão (raiz) do sistema de arquivos:CB" "$cb" \
        --field="Só simular (lista os arquivos, não copia nada):CHK" TRUE \
        --field="Ignorar erros e continuar (-i):CHK" TRUE \
        --field="Restaurar dono, permissões e datas (-m):CHK" TRUE \
        --field="Restaurar links simbólicos (-S):CHK" TRUE \
        --field="Incluir snapshots (-s):CHK" FALSE \
        --field="Restaurar atributos estendidos (-x):CHK" FALSE \
        --field="Sobrescrever arquivos que já existem (-o):CHK" FALSE \
        --field="Só esta pasta (ex.: /docs/fotos; vazio = tudo):ENT" "" \
        --button="Voltar:1" --button="Executar:0") || return
    IFS='|' read -r vers dry ign meta sym snap xat ovw pasta _ <<< "$out"
    [[ "$vers" =~ endereço\ ([0-9]+) ]] && raiz=${BASH_REMATCH[1]}
    [ "$dry" = TRUE ] && opts+=(-D)
    [ "$ign" = TRUE ] && opts+=(-i)
    [ "$meta" = TRUE ] && opts+=(-m)
    [ "$sym" = TRUE ] && opts+=(-S)
    [ "$snap" = TRUE ] && opts+=(-s)
    [ "$xat" = TRUE ] && opts+=(-x)
    [ "$ovw" = TRUE ] && opts+=(-o)
    [ -n "$raiz" ] && opts+=(-t "$raiz")
    if [ -n "$pasta" ]; then
        rx=$(caminho_para_regex "$pasta") || { msg "Caminho inválido: $pasta"; return; }
        opts+=(--path-regex "$rx")
    fi
    garantir_desmontado "$DEV" || return
    rm -f "$(arq restore du)"
    if [ "$dry" = TRUE ]; then
        destino="/tmp/btrfs_recuperar_simulacao"; mkdir -p "$destino"; modo=simulacao; titulo="Restore (simulação)${raiz:+, versão $raiz}"
    else
        garantir_destino || return
        destino="$DEST"; modo=real
        used=$(bytes_usados "$DEV"); avail=$(df -B1 --output=avail "$DEST" 2>/dev/null | tail -1 | tr -d ' ')
        if [[ "$used" =~ ^[0-9]+$ ]] && [[ "$avail" =~ ^[0-9]+$ ]] && [ "$avail" -lt "$used" ]; then
            sim "O volume usa cerca de <b>$(humano "$used")</b> e o destino só tem <b>$(humano "$avail")</b> livres.\n\nContinuar mesmo assim?" || return
        fi
        echo "${used:-0}" > "$(arq restore total)"
        titulo="Restore → $DEST${raiz:+ (versão $raiz)}"
    fi
    echo "$destino" > "$(arq restore dest)"; echo "$modo" > "$(arq restore modo)"
    rodar restore "$titulo" "" btrfs -vv restore "${opts[@]}" "$DEV" "$destino" && abrir_tab restore
}

menu_versoes() {
    tarefa_rodando versoes && { abrir_tab versoes; return; }
    garantir_dispositivo || return
    command -v btrfs-find-root >/dev/null 2>&1 || { msg "O <b>btrfs-find-root</b> não foi encontrado neste sistema."; return; }
    garantir_desmontado "$DEV" || return
    sim "<b>Procurar versões antigas</b> do sistema de arquivos em <b>$DEV</b>.\n\nÉ o jeito de achar <b>arquivos apagados</b> no btrfs: cada versão antiga ainda pode ter os arquivos que existiam na época.\n\nNão altera nada, mas lê o disco inteiro e pode demorar. Continuar?" || return
    echo "$DEV" > "$(arq versoes dev)"
    RODAR_SEM_ECO=1 rodar versoes "Procurar versões antigas" "" bash "$SELF" --exec-versoes "$DEV" && abrir_tab versoes
}

# id | nome | o que faz | risco
REP_OPS=(
    "super-recover|Recuperar superbloco ruim|Troca o superbloco ruim por uma cópia boa (o btrfs guarda cópias). Use quando o disco não é reconhecido como btrfs ou o superbloco dá erro.|MÉDIO"
    "zero-log|Limpar o log da árvore|Descarta o log de gravações pendentes. Use quando o mount falha por causa do log. As últimas gravações (alguns segundos) podem ser perdidas.|MÉDIO"
    "fix-size|Corrigir o tamanho do dispositivo|Realinha o tamanho do dispositivo com o do superbloco (kernel novo recusa montar se diferirem).|BAIXO"
    "cache-v1|Limpar o cache de espaço v1|Remove o cache de espaço livre v1. É só cache: o kernel recria.|BAIXO"
    "cache-v2|Limpar o cache de espaço v2|Remove o cache de espaço livre v2 (free-space-tree). É só cache: o kernel recria.|BAIXO"
    "uuid-tree|Limpar a árvore de UUID|Apaga a árvore de UUID; o kernel a recria ao montar.|BAIXO"
    "chunk-recover|Recriar a árvore de chunks|Varre o disco inteiro para reconstruir a árvore de chunks. MUITO lento. Último recurso quando a árvore de chunks foi perdida.|ALTO"
    "check-repair|Reparar (btrfs check --repair)|Tenta consertar o sistema de arquivos. Pode piorar. Só depois de copiar o que for possível com Restore e de fazer uma imagem.|ALTO"
    "init-csum|Recriar a árvore de checksums|btrfs check --init-csum-tree. Os dados deixam de ter checksum confiável até o próximo scrub.|ALTO"
    "init-extent|Recriar a árvore de extents|btrfs check --init-extent-tree. Muito invasivo; só se o check apontar a árvore de extents como o problema.|ALTO"
)
menu_reparo() {
    tarefa_rodando reparo && { abrir_tab reparo; return; }
    garantir_dispositivo || return
    local rows=() linha id nome desc risco escolha sel aviso
    for linha in "${REP_OPS[@]}"; do
        IFS='|' read -r id nome desc risco <<< "$linha"
        rows+=("$id" "$nome" "$risco" "$desc")
    done
    escolha=$(yad --list --center --title="Reparar — $DEV" \
        --text="<b>ATENÇÃO:</b> estas operações <b>escrevem no disco</b>. Antes, copie o que der com <i>Copiar arquivos (restore)</i> e, se puder, faça uma <i>Imagem do disco</i>." \
        --column="id" --column="Operação" --column="Risco" --column="O que faz" "${rows[@]}" \
        --hide-column=1 --print-column=1 --separator="" --width=1000 --height=460 \
        --button="Voltar:1" --button="Executar:0") || return
    escolha=$(echo "$escolha" | tr -d '|')
    sel=""
    for linha in "${REP_OPS[@]}"; do [ "${linha%%|*}" = "$escolha" ] && sel="$linha"; done
    [ -n "$sel" ] || return
    IFS='|' read -r id nome desc risco <<< "$sel"
    if [ -n "$(tarefas_ativas)" ]; then
        msg "Há outra tarefa rodando.\nFinalize as outras abas antes de reparar, para ninguém ler o disco enquanto ele é alterado."
        return
    fi
    garantir_desmontado "$DEV" || return
    aviso="<b>$nome</b> em <b>$DEV</b>\n\n$desc\n\n<b>Risco: $risco.</b> Isto altera o disco e não dá para desfazer."
    if [ "$risco" = ALTO ]; then
        confirmar_digitando REPARAR "$aviso" || return
    else
        sim "$aviso\n\nContinuar?" || return
    fi
    RODAR_SEM_ECO=1 rodar reparo "Reparo — $nome" "" bash "$SELF" --exec-reparo "$DEV" "$id" && abrir_tab reparo
}

menu_montar() {
    garantir_dispositivo || return
    local o modos m err ok="" pontos
    o=$(yad --list --center --title="Montar somente leitura — $DEV" \
        --text="Monta o volume <b>só para leitura</b>, em <i>$MNT</i>, para você copiar os arquivos. Tenta sozinho, do modo mais seguro ao mais agressivo." \
        --column="Opção" --column="O que faz" \
        "Montar somente leitura" "Tenta: ro,nologreplay; depois com raiz de backup; depois rescue=all." \
        "Desmontar" "Desmonta o que este programa montou." \
        --print-column=1 --separator="" --width=760 --height=280 \
        --button="Voltar:1" --button="OK:0") || return
    o=$(echo "$o" | tr -d '|')
    case "$o" in
        Desmontar)
            if mountpoint -q "$MNT" 2>/dev/null; then
                umount "$MNT" 2>/tmp/btrfs_recuperar_erro.txt && msg "Desmontado." || msg "Não consegui desmontar:\n$(esc < /tmp/btrfs_recuperar_erro.txt)"
            else msg "Nada montado em $MNT."; fi ;;
        "Montar somente leitura")
            pontos=$(montado_em "$DEV")
            [ -n "$pontos" ] && { msg "Este dispositivo já está montado em:\n$(echo "$pontos" | esc)"; return; }
            mkdir -p "$MNT"
            modos=("ro,nologreplay" "ro,nologreplay,usebackuproot" "ro,rescue=all" "ro,rescue=all,usebackuproot")
            for m in "${modos[@]}"; do
                [ -b "$DEV" ] || m="loop,$m"
                if err=$(mount -t btrfs -o "$m" "$DEV" "$MNT" 2>&1); then ok="$m"; break; fi
            done
            if [ -n "$ok" ]; then
                msg "Montado em <b>$MNT</b> (somente leitura).\nOpções usadas: <i>$ok</i>\n\nCopie o que precisar pelo gerenciador de arquivos e depois use <b>Desmontar</b>."
            else
                msg "Não consegui montar.\n\n$(echo "$err" | esc)\n\n$(dmesg 2>/dev/null | grep -i btrfs | tail -4 | esc)\n\nTente <b>Copiar arquivos (restore)</b>, que não precisa montar."
            fi ;;
    esac
}

menu_imagem() {
    tarefa_rodando imagem && { abrir_tab imagem; return; }
    garantir_dispositivo || return
    garantir_destino || return
    local tam livre img
    tam=$(tam_dispositivo "$DEV"); livre=$(df -B1 --output=avail "$DEST" 2>/dev/null | tail -1 | tr -d ' ')
    if [[ "$livre" =~ ^[0-9]+$ ]] && [ "$livre" -lt "$tam" ]; then
        msg "A imagem precisa de <b>$(humano "$tam")</b> e o destino só tem <b>$(humano "$livre")</b> livres."
        return
    fi
    img="$DEST/imagem-$(basename "$DEV")-$(date +%Y%m%d-%H%M).img"
    sim "Criar uma <b>imagem</b> (cópia setor a setor) de <b>$DEV</b> ($(humano "$tam")) em:\n$img\n\nÉ a cópia de segurança antes de qualquer reparo: depois você escolhe essa imagem em <i>Dispositivo → OUTRO</i> e trabalha nela, sem arriscar o disco original.\nSó lê o disco de origem. Continuar?" || return
    RODAR_SEM_ECO=1 rodar imagem "Imagem de $DEV" "" bash "$SELF" --exec-imagem "$DEV" "$img" && abrir_tab imagem
}

ajuda() {
    cat > "$INFO" <<'AJUDA'
RECUPERAR BTRFS — passo a passo

REGRA Nº 1: pare de usar o disco. Tudo o que for gravado nele pode sobrescrever
justamente o que você quer recuperar. Salve sempre em OUTRO disco.

1) Dispositivo: escolha o disco/partição (ou um arquivo de imagem).
2) Pasta de destino: uma pasta em outro disco, com espaço livre.
3) Informações: confira se o superbloco é lido e o que o disco diz.

O QUE FAZER EM CADA CASO

Apaguei arquivos sem querer (o disco ainda funciona):
  - Desmonte o volume. Versões antigas (acha versões antigas da árvore) e
    depois Copiar arquivos (restore), escolhendo a versão que ainda tem os arquivos.
  - Use "Só simular" primeiro: lista o que seria recuperado, sem copiar.

O disco não monta / dá erro:
  - Diagnóstico (btrfs check, só leitura) para ver o problema.
  - Montar somente leitura tenta modos seguros. Se não der, Copiar arquivos
    (restore) lê direto do disco, sem montar.
  - Só depois, se precisar, Reparar: super-recover (superbloco), zero-log (log
    corrompido), chunk-recover. btrfs check --repair é o ÚLTIMO recurso.

Formatei / apaguei a partição:
  - Se a partição sumiu, restaure a tabela de partições antes (TestDisk) e
    escolha a partição de volta. Com a partição certa, o btrfs-find-root e o
    restore podem achar o que sobrou. Uma formatação nova (mkfs) sobrescreve
    as estruturas; versões antigas podem não existir mais.

IMAGEM (cópia de segurança): faça antes de Reparar. Com ddrescue (ou dd) a
cópia lê o disco original uma vez; depois você trabalha na cópia.

ABAS: cada tarefa abre a sua aba. "■ Finalizar" interrompe; depois o botão vira
"✕ Fechar". A aba não fecha com a tarefa rodando.
AJUDA
    yad --text-info --center --title="Ajuda — Recuperar btrfs" --filename="$INFO" \
        --width=820 --height=600 --fontname="monospace 10" --button="Fechar:0" >/dev/null 2>&1
}

# ---------------------------------------------------- conteúdo fixo da árvore
MENU_LINHAS=(
    "Dispositivo" "Escolhe o disco, a partição ou o arquivo de imagem a recuperar." "Janela rápida"
    "Pasta de destino" "Onde salvar o que for recuperado (em OUTRO disco)." "Janela rápida"
    "Informações do dispositivo" "Mostra o que o disco e o superbloco dizem." "Janela rápida"
    "Diagnóstico" "btrfs check (só leitura) e outras verificações." "Abre a aba Diagnóstico"
    "Copiar arquivos (restore)" "btrfs restore: copia os arquivos de um btrfs com defeito." "Abre a aba Restore"
    "Versões antigas" "btrfs-find-root: acha versões antigas (para arquivos apagados)." "Abre a aba Versões antigas"
    "Reparar" "btrfs rescue e btrfs check --repair (perigoso, escreve no disco)." "Abre a aba Reparo"
    "Montar somente leitura" "Tenta montar sem alterar nada, para copiar os arquivos." "Janela rápida"
    "Imagem do disco" "Cópia de segurança (ddrescue) antes de mexer em qualquer coisa." "Abre a aba Imagem"
    "Ajuda" "Passo a passo e avisos." "Janela rápida"
)

executar_acao() {
    case "$1" in
        "Dispositivo"*)       escolher_dispositivo && abrir_aba menu ;;
        "Pasta de destino"*)  escolher_destino && abrir_aba menu ;;
        "Informações"*)       informacoes ;;
        "Diagnóstico"*)       menu_diag ;;
        "Copiar arquivos"*)   menu_restore ;;
        "Versões antigas"*)   menu_versoes ;;
        "Reparar"*)           menu_reparo ;;
        "Montar"*)            menu_montar ;;
        "Imagem do disco"*)   menu_imagem ;;
        "Ajuda"*)             ajuda ;;
    esac
}

case "$1" in
    --acao)        shift; executar_acao "$*"; exit 0 ;;
    --finalizar)   finalizar_pedido "$2"; exit 0 ;;
    --exec-diag)   exec_diag "$2" "$3"; exit 0 ;;
    --exec-reparo) exec_reparo "$2" "$3"; exit 0 ;;
    --exec-versoes) exec_versoes "$2"; exit 0 ;;
    --exec-imagem) exec_imagem "$2" "$3"; exit 0 ;;
esac

mostrar_cursor_sempre        # cursor sempre visível enquanto a janela existir

# --------------------------------------------------------------- principal
# Árvore: Menu (raiz, sempre aberto) -> abas Diagnóstico, Restore, Versões antigas,
# Reparo e Imagem, que só existem depois que você abre.
# Cada aba mostra o andamento ao vivo; o botão "■ Finalizar" (depois "✕ Fechar") fica embaixo.

# Se o sistema tiver xdotool, leva a janela até a aba recém-aberta.
# (O yad ignora --active-tab quando as abas são "plugs", por isso este truque.)
ir_para_aba() {          # ir_para_aba <número da aba>
    command -v xdotool >/dev/null 2>&1 || return 0
    [ "$1" -gt 1 ] 2>/dev/null || return 0
    local wid="" t i
    for t in 1 2 3 4 5 6 7 8 9 10 11 12; do
        wid=$(xdotool search --name "^$TITULO — " 2>/dev/null | head -1)
        [ -n "$wid" ] && break
        sleep 0.25
    done
    [ -n "$wid" ] || return 0
    sleep 0.6
    xdotool windowfocus "$wid" 2>/dev/null
    xdotool mousemove --window "$wid" 45 25 click 1 2>/dev/null
    for (( i = 1; i < $1; i++ )); do xdotool key --clearmodifiers ctrl+Next; sleep 0.1; done
}

echo menu > "$TABFILE"
for k in $ABAS; do rm -f "$(arq "$k" aba)"; done
for k in $KINDS; do tarefa_rodando "$k" && touch "$(arq "$k" aba)"; done   # tarefas que ainda rodam voltam com a aba

while true; do
    rm -f "$RELOAD"
    key=$(( 20000 + RANDOM ))
    echo "$key" > "$GENFILE"
    plugs=""
    tabs=(--tab="Menu"); n=1; ativa=1
    alvo=$(cat "$TABFILE" 2>/dev/null)
    dev=$(dev_atual); dest=$(dest_atual)

    # aba 1: Menu (raiz)
    yad --plug=$key --tabnum=1 --list \
        --text="Dê <b>dois cliques</b> numa linha.\nDispositivo: <b>${dev:-(nenhum — escolha em \"Dispositivo\")}</b>     Destino: <b>${dest:-(nenhum)}</b>" \
        --column="Ação" --column="O que faz" --column="O que acontece" \
        "${MENU_LINHAS[@]}" \
        --dclick-action="bash $SELF --acao" >/dev/null 2>&1 &
    plugs="$!"

    # uma aba para cada item aberto (texto ao vivo) + o botão de finalizar/fechar dela
    botoes=()
    for k in $ABAS; do
        [ -e "$(arq "$k" aba)" ] || continue
        n=$(( n + 1 )); tabs+=(--tab="$(nome_aba "$k")")
        [ "$alvo" = "$k" ] && ativa=$n
        loop_aba "$key" "$k" | yad --plug=$key --tabnum=$n --text-info --listen \
            --fontname="monospace 10" >/dev/null 2>&1 &
        plugs="$plugs $!"
        if tarefa_rodando "$k"; then
            botoes+=(--button="■ Finalizar $(nome_aba "$k")!gtk-stop:bash $SELF --finalizar $k")
        else
            botoes+=(--button="✕ Fechar $(nome_aba "$k")!gtk-close:bash $SELF --finalizar $k")
        fi
    done

    yad --notebook --key=$key --center --title="$TITULO — ${dev:-sem dispositivo}" \
        --width=940 --height=640 "${tabs[@]}" "${botoes[@]}" \
        --button="Sair:0" >/dev/null 2>&1 &
    echo $! > "$NBFILE"
    ir_para_aba "$ativa" &
    wait "$(cat "$NBFILE")"

    kill $plugs 2>/dev/null
    [ -e "$RELOAD" ] && continue   # uma ação pediu para reabrir (abas mudaram)
    break
done
echo fim > "$GENFILE"

ativas=$(tarefas_ativas)
if [ -n "$ativas" ]; then
    if sim "Ainda há tarefa(s) rodando:\n<b>$(echo "$ativas" | esc)</b>\n\nParar agora?\n(Se escolher Não, continuam rodando em segundo plano.)"; then
        for k in $KINDS; do parar_tarefa "$k"; done
        msg "Tarefas interrompidas."
    fi
fi
exit 0
