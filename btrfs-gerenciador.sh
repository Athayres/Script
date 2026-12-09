#!/bin/bash
# Gerenciador btrfs com janelas yad (sem navegador).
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

command -v yad >/dev/null 2>&1 || { echo "yad não encontrado"; exit 1; }
command -v btrfs >/dev/null 2>&1 || { yad --center --title="$TITULO" --text="Comando btrfs não encontrado." --button="OK:0"; exit 1; }

msg()  { yad --center --title="$TITULO" --text="$1" --button="OK:0" --width=480; }
sim()  { yad --center --title="$TITULO" --text="$1" --button="Não:1" --button="Sim:0" --width=520; }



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
        sel=$(yad --list --center --title="$TITULO" \
            --text="<b>Escolha em qual disco você quer trabalhar.</b>\n\nUm <i>volume</i> é um disco ou partição formatado em btrfs. Todas as ações deste programa vão valer só para o volume escolhido aqui.\n<b>Escolher não altera nada</b>; só define onde os comandos serão aplicados. Para ver outro volume ao mesmo tempo, abra o script de novo (ou use <b>Trocar de volume</b>)." \
            --column="Pasta" --column="O que é" --column="Livre" "${args[@]}" \
            --print-column=1 --width=700 --height=360 --separator="" \
            --button="Sair:1" --button="Escolher:0") || return 1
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
        if [ "$saida" != "$ant" ]; then printf '\f\n%s\n' "$saida"; ant="$saida"; fi
        i=$(( i + 1 ))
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
            if [ "$saida" != "$ant" ]; then printf '\f\n%s\n' "$saida"; ant="$saida"; fi
        fi
        i=$(( i + 1 ))
        sleep "$pausa"
    done
}

# --------------------------------------------------------- abas e tarefas
# Reabre a janela mostrando a aba pedida (menu, status, balance, ...).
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
    yad --text-info --center --title="Ajuda" --filename="$INFO" \
        --fontname="monospace 10" --width=$W --height=$H --button="Voltar:0"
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
        yad --text-info --center --title="Situação — $VOL" --filename="$INFO" \
            --fontname="monospace 10" --width=$W --height=$H \
            --button="Atualizar!gtk-refresh:2" --button="Voltar!gtk-go-back:0"
        rc=$?
        [ $rc -eq 2 ] || break
    done
}

# ------------------------------------------------------------- compressão
escolher_comp() {
    local c
    c=$(yad --list --center --title="$1" \
        --text="$2" --column="Compressão" --column="Descrição" \
        "zstd" "Recomendada: boa economia de espaço e rápida." \
        "lzo" "Mais leve para o processador, economiza menos." \
        "zlib" "Economiza mais, porém mais lenta." \
        "nenhuma" "Sem compressão." \
        --print-column=1 --width=640 --height=320 --separator="" \
        --button="Voltar:1" --button="OK:0") || return 1
    COMP=$(echo "$c" | tr -d '|')
    [ -n "$COMP" ]
}
# Escolhe a pasta onde a propriedade de compressão será lida/definida.
# Resultado em PASTA. Volta 1 se cancelar ou se a pasta não servir.
escolher_pasta_comp() {   # escolher_pasta_comp <título> <texto>
    local out tipo
    out=$(yad --form --center --title="$1" --width=700 \
        --text="$2" \
        --field="Pasta:DIR" "$VOL" \
        --button="Voltar:1" --button="Continuar:0") || return 1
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
    c=$(yad --list --center --title="$1" \
        --text="$2" --column="Compressão" --column="Descrição" \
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
        "nenhuma" "Sem compressão (bom para vídeo, ISO, CHD, zip, rar)." \
        --print-column=1 --width=700 --height=480 --separator="" \
        --button="Voltar:1" --button="OK:0") || return 1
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
    out=$(yad --form --center --title="Backup — $modo" --separator="|" \
        --text="<b>$modo</b>\n<b>Deixe \"só simular\" marcado na primeira vez:</b> mostra o que seria feito, sem copiar nem apagar nada." \
        --field="Origem (copiar DE)" "/userdata/" \
        --field="Destino (copiar PARA)" "/media/Backup/batocera/" \
        --field="Só simular (não altera nada):CHK" TRUE \
        --width=700 --button="Voltar:1" --button="Executar:0") || return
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
    o=$(yad --list --center --title="Balance — $VOL" \
        --text="<b>Para que serve:</b> reorganiza o espaço interno do disco e libera espaço preso.\n<b>Não apaga arquivos.</b> Comece pelo 0%; só suba para os valores maiores se precisar de mais espaço.\n<i>O número é o limite: pega os blocos de dados com até essa % de uso. Quanto maior, mais demora e mais desgasta o disco.</i>\n<i>As linhas <b>Uso N%</b> mexem só nos blocos de dados. Os blocos de metadados têm a linha própria <b>Metadados 5%</b>.</i>" \
        --column="Opção" --column="O que faz" \
        "Uso 0%"   "Só limpa blocos vazios. Rápido e o mais seguro." \
        "Uso 5%"   "Junta blocos quase vazios (até 5% de uso). Rápido." \
        "Metadados 5%" "Só os blocos de metadados com até 5% de uso (-musage=5). Rápido; não mexe nos dados." \
        "Uso 20%"  "Junta blocos com até 20% de uso. Mais demorado." \
        "Uso 50%"  "Junta blocos com até 50% de uso. Bem demorado." \
        "Uso 80%"  "Junta blocos com até 80% de uso. Muito demorado, reescreve quase o disco todo." \
        "Uso 99%"  "Junta blocos com até 99% de uso. Muito demorado, reescreve quase o disco todo." \
        "Uso 100%" "Balance completo: reescreve TODOS os blocos. Demora horas e desgasta o disco. Raramente vale a pena." \
        --print-column=1 --width=760 --height=420 --separator="" \
        --button="Voltar:1" --button="Executar:0") || return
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
    o=$(yad --list --center --title="Scrub — $VOL" \
        --text="<b>Para que serve:</b> lê o disco inteiro e confere se algum dado estragou.\n<b>Não altera arquivos</b>, mas demora." \
        --column="Opção" --column="O que faz" \
        "Iniciar scrub"   "Começa a revisão do disco." \
        "Continuar scrub" "Retoma uma revisão que foi cancelada." \
        --print-column=1 --width=640 --height=280 --separator="" \
        --button="Voltar:1" --button="Executar:0") || return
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
    if yad --center --title="$TITULO" --width=600 \
        --text="A pasta <b>$pasta</b> está no volume <b>$outro</b>, mas esta janela é do volume <b>$VOL</b>.\n\nPor segurança, aqui não desfragmento pastas de outro volume.\nQuer abrir o volume <b>$outro</b> em <b>outra janela</b>? Lá você escolhe Desfragmentar de novo (o Status e o progresso ficam no disco certo)." \
        --button="Voltar:1" --button="Abrir $outro em outra janela:0"; then
        nohup setsid bash "$SELF" --abrir "$outro" >/dev/null 2>&1 &
    fi
    return 1
}

menu_defrag() {
    tarefa_rodando defrag && { abrir_tab defrag; return; }
    local out dir tipo mp
    escolher_comp "Desfragmentar — $VOL" "<b>Para que serve:</b> reescreve os arquivos existentes e aplica a compressão escolhida.\n<b>Não apaga arquivos</b>, mas demora bastante (pode ser horas) e escreve muito no disco.\nEscolha a compressão que será aplicada:" || return
    out=$(yad --form --center --title="Desfragmentar — pasta" --width=700 \
        --text="<b>Qual pasta desfragmentar?</b>\n\nO padrão é o <b>volume inteiro</b>. Para desfragmentar só uma parte (por exemplo <i>/userdata/roms</i>), clique no botão ao lado do caminho e escolha a pasta. Todas as subpastas dela também serão desfragmentadas." \
        --field="Pasta:DIR" "$VOL" \
        --button="Voltar:1" --button="Continuar:0") || return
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
    modo=$(yad --list --center --title="Backup com rsync" \
        --text="<b>Escolha o tipo de backup:</b>\n\n<b>Sem --delete:</b> copia arquivos novos e atualiza os que mudaram. <b>Nunca apaga nada</b> no destino (o mais seguro).\n<b>Com --delete:</b> deixa o destino <b>idêntico</b> à origem. Arquivos que só existem no destino são <b>APAGADOS</b>." \
        --column="Tipo" --column="Comando" \
        "Sem --delete" "rsync -avh --stats ORIGEM DESTINO" \
        "Com --delete" "rsync -avh --stats --delete ORIGEM DESTINO" \
        --print-column=1 --width=760 --height=340 --separator="" \
        --button="Voltar:1" --button="Continuar:0") || return
    modo=$(echo "$modo" | tr -d '|')
    [ -n "$modo" ] || return
    iniciar_backup "$modo"
}

# ------------------------------------------------------ compressão (popup)
menu_compressao() {
    local c
    c=$(yad --list --center --title="Compressão — $VOL" \
        --text="A compressão vale para arquivos <b>NOVOS</b>, na pasta que você escolher (com nível, como zstd:2). Os que já existem só mudam se você usar <b>Desfragmentar</b>." \
        --column="Ação" --column="O que faz" \
        "Ver compressão atual" "Mostra a compressão de uma pasta. Não altera nada." \
        "Definir compressão" "Escolhe pasta, algoritmo e nível para arquivos novos." \
        --print-column=1 --width=640 --height=280 --separator="" \
        --button="Voltar:1" --button="OK:0") || return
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
                nohup setsid bash "$SELF" --abrir "$VOL" >/dev/null 2>&1 &
                msg "Abri <b>outra janela</b> para <b>$VOL</b>.\n\nEsta janela continua no volume <b>$atual</b>."
            fi ;;
        "Ajuda"*)   ajuda ;;
    esac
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
trap 'rm -f "$MAINFILE"' EXIT
echo "$VOL" > "$VOLFILE"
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
echo fim > "$GENFILE"

ativas=$(tarefas_ativas)
if [ -n "$ativas" ]; then
    if sim "Ainda há tarefa(s) rodando:\n<b>$(echo "$ativas" | esc)</b>\n\nParar agora?\n(Se escolher Não, continuam rodando em segundo plano.)"; then
        for k in $KINDS; do parar_tarefa "$k"; done
        msg "Tarefas interrompidas."
    fi
fi
exit 0
