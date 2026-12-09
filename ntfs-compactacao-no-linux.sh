#!/bin/bash
# Compressão NTFS com janelas yad (sem navegador).
# Coloque em /userdata/roms/aplicativos/ (ou onde ficam seus .sh) e execute.
# Funciona com ntfs-3g (atributo via getfattr/setfattr) e com ntfs3 (chattr).

export DISPLAY="${DISPLAY:-:0.0}"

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

TITULO="Compactação NTFS"
W=780
H=520
INFO="/tmp/ntfs_compactacao.info"
ERRO="/tmp/ntfs_compactacao.erro"
RESUMO="/tmp/ntfs_compactacao.resumo"
ERRMSG="/tmp/ntfs_compactacao.errmsg"
FALHAS="/tmp/ntfs_compactacao.falhas"
LOGDIR="/userdata/system/logs"
[ -d "$LOGDIR" ] && [ -w "$LOGDIR" ] || LOGDIR="/tmp"
LOG="$LOGDIR/ntfs-compactacao.log"

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$$" "$*" >> "$LOG" 2>/dev/null; }
SUFIXO=".__tmp_comp"      # cópia temporária (o original só é trocado depois de conferir)
ULTIMA=""
MODO="nenhum"

shopt -s nullglob dotglob

command -v yad >/dev/null 2>&1 || { echo "yad não encontrado"; exit 1; }

msg() { yad --center --title="$TITULO" --text="$1" --button="OK:0" --width=520; }
sim() { yad --center --title="$TITULO" --text="$1" --button="Não:1" --button="Sim:0" --width=560; }
esc() { sed 's/&/\&amp;/g; s/</\&lt;/g'; }
e()   { printf '%s' "$1" | esc; }

# ------------------------------------------------------------ sistema de arquivos
fs_de() {
    local t
    t=$(findmnt -no FSTYPE -T "$1" 2>/dev/null | head -n1)
    [ -n "$t" ] || t=$(stat -f -c %T "$1" 2>/dev/null)
    printf '%s' "$t"
}

montagens_ntfs() {
    awk '$3=="fuseblk"||$3=="ntfs3"||$3=="ntfs"||$3=="ntfs-3g"{gsub(/\\040/," ",$2); print $2}' /proc/mounts | sort -u
}

ler_attrib() {
    getfattr -h -e hex -n system.ntfs_attrib_be "$1" 2>/dev/null \
        | sed -n 's/^system.ntfs_attrib_be=0x//p'
}

# 0 = está marcada como compactada
compactada() {
    local h
    case "$MODO" in
        xattr)
            h=$(ler_attrib "$1")
            [ -n "$h" ] && (( 0x$h & 0x800 ))
            ;;
        chattr)
            lsattr -d -- "$1" 2>/dev/null | awk '{print $1}' | grep -q c
            ;;
        *) return 1 ;;
    esac
}

definir() {   # definir <caminho> <on|off>   (só liga/desliga a marca; não mexe nos dados)
    local h n r
    : > "$ERRMSG"
    case "$MODO" in
        xattr)
            h=$(ler_attrib "$1"); [ -n "$h" ] || { echo "não consegui ler o atributo NTFS" > "$ERRMSG"; log "FALHA ($2) $1 -> não consegui ler o atributo NTFS"; return 1; }
            if [ "$2" = on ]; then n=$(( 0x$h | 0x800 )); else n=$(( 0x$h & ~0x800 )); fi
            setfattr -h -n system.ntfs_attrib_be -v "$(printf '0x%08x' "$n")" "$1" 2>"$ERRMSG"
            r=$?
            if [ "$r" -eq 0 ]; then   # o driver pode aceitar e ignorar: confere
                local novo; novo=$(ler_attrib "$1")
                if [ "$2" = on ]; then (( 0x${novo:-0} & 0x800 )) || r=1; else (( 0x${novo:-0} & 0x800 )) && r=1; fi
                [ "$r" -ne 0 ] && echo "o driver aceitou mas não aplicou a mudança" > "$ERRMSG"
            fi
            ;;
        chattr)
            if [ "$2" = on ]; then chattr +c -- "$1" 2>"$ERRMSG"; else chattr -c -- "$1" 2>"$ERRMSG"; fi
            r=$?
            ;;
        *) return 1 ;;
    esac
    [ "$r" -ne 0 ] && log "FALHA ($2) $1 -> $(tr '\n' ' ' < "$ERRMSG")"
    return $r
}

# Confere se a pasta (PASTA) está em NTFS e se as ferramentas existem. Define MODO.
preparar() {
    local t
    t=$(fs_de "$PASTA"); MODO="nenhum"
    case "$t" in
        fuseblk|ntfs-3g|ntfs) MODO="xattr" ;;
        ntfs3)                MODO="chattr" ;;
    esac
    # ntfs3: nem todo kernel aceita chattr (ioctl). Testa o que funciona de verdade.
    if [ "$MODO" = chattr ]; then
        if command -v lsattr >/dev/null 2>&1 && lsattr -d -- "$PASTA" >/dev/null 2>&1; then
            :   # chattr funciona
        elif command -v getfattr >/dev/null 2>&1 && [ -n "$(ler_attrib "$PASTA")" ]; then
            MODO="xattr"
            log "ntfs3: chattr/lsattr não suportado neste kernel; usando atributo NTFS via getfattr/setfattr"
        else
            log "ntfs3: nem chattr (ioctl) nem xattr system.ntfs_attrib_be funcionam em $PASTA -> nada a fazer"
            msg "Este kernel <b>não permite</b> mudar a compactação nessa partição com o driver <b>ntfs3</b>.\n\nO <b>chattr</b> responde <i>Operation not supported</i> e o atributo NTFS também não está disponível.\n\nNada foi alterado.\n\nPara usar este programa, a partição precisa estar montada com o <b>ntfs-3g</b> (tipo <i>fuseblk</i>).\n\nLog: $(e "$LOG")"
            return 1
        fi
    fi
    log "Pasta escolhida: $PASTA | sistema de arquivos: $t | modo: $MODO | usuário: $(id -un) | montagem: $(findmnt -no OPTIONS -T "$PASTA" 2>/dev/null | head -n1)"
    if [ "$MODO" = nenhum ]; then
        msg "Essa pasta não está em uma partição NTFS (é <b>$(e "$t")</b>).\n\nEscolha uma pasta dentro de uma partição NTFS."
        return 1
    fi
    if [ "$MODO" = xattr ]; then
        if ! command -v getfattr >/dev/null 2>&1 || ! command -v setfattr >/dev/null 2>&1; then
            msg "Faltam os comandos <b>getfattr</b> e <b>setfattr</b> (pacote <i>attr</i>)."
            return 1
        fi
        if [ -z "$(ler_attrib "$PASTA")" ]; then
            msg "Não consegui ler os atributos NTFS dessa pasta.\n\nA partição está montada com ntfs-3g?"
            return 1
        fi
    else
        if ! command -v lsattr >/dev/null 2>&1 || ! command -v chattr >/dev/null 2>&1; then
            msg "Faltam os comandos <b>lsattr</b> e <b>chattr</b>."
            return 1
        fi
    fi
    return 0
}

# Escolhe a pasta. Resultado em PASTA (e SUB, se $3 foi dado: caixinha extra).
escolher_pasta() {   # escolher_pasta <título> <texto> [texto da caixinha]
    local out ini resto
    ini=${ULTIMA:-$(montagens_ntfs | head -n1)}
    [ -d "$ini" ] || ini="/"
    if [ -n "$3" ]; then
        out=$(yad --form --center --title="$1" --width=700 --text="$2" \
            --field="Pasta:DIR" "$ini" --field="$3:CHK" TRUE \
            --button="Voltar:1" --button="Continuar:0") || return 1
    else
        out=$(yad --form --center --title="$1" --width=700 --text="$2" \
            --field="Pasta:DIR" "$ini" \
            --button="Voltar:1" --button="Continuar:0") || return 1
    fi
    PASTA=${out%%|*}
    resto=${out#*|}; SUB=${resto%%|*}
    [ "$PASTA" != "/" ] && PASTA=${PASTA%/}
    [ -n "$PASTA" ] || return 1
    [ -d "$PASTA" ] || { msg "Essa pasta não existe:\n$(e "$PASTA")"; return 1; }
    ULTIMA="$PASTA"
    preparar
}

# ------------------------------------------------------------------ só mostrar
ver_compressao() {
    escolher_pasta "Ver compressão" \
        "<b>Ver a compressão de qual pasta?</b>\n\nSó mostra. Não altera nada." || return
    local args=() d estado
    if compactada "$PASTA"; then estado="COMPACTADA"; args+=("package-x-generic" "[esta pasta] $PASTA" "$estado")
    else estado="normal"; args+=("folder" "[esta pasta] $PASTA" "$estado"); fi
    for d in "$PASTA"/*/; do
        d=${d%/}
        if compactada "$d"; then args+=("package-x-generic" "${d##*/}" "COMPACTADA")
        else args+=("folder" "${d##*/}" "normal"); fi
    done
    yad --list --center --title="Compressão — $PASTA" \
        --text="<b>Estado da pasta e das subpastas.</b>\n<i>COMPACTADA = arquivos novos gravados ali são compactados. Não diz nada sobre os arquivos que já existiam.</i>" \
        --column=":IMG" --column="Pasta" --column="Estado" "${args[@]}" \
        --width=760 --height=460 --button="Voltar:0"
}

# ------------------------------------------------------------ só a propriedade
marcar_pasta() {   # marcar_pasta <on|off>
    local acao="$1" titulo texto d sub
    if [ "$acao" = on ]; then
        titulo="Marcar pasta como compactada"
        texto="<b>Qual pasta marcar como compactada?</b>\n\nA marca vale para os arquivos <b>NOVOS</b> gravados nela. <b>Não mexe nos arquivos que já existem</b> e não grava nada neles."
    else
        titulo="Desmarcar pasta"
        texto="<b>Qual pasta desmarcar?</b>\n\nOs arquivos novos voltam a ser gravados normais. <b>Não mexe nos arquivos que já existem.</b>"
    fi
    escolher_pasta "$titulo" "$texto" "Marcar também as subpastas que já existem (só a marca)" || return
    sub="$SUB"

    rm -f "$ERRO" "$FALHAS"
    log "INÍCIO marcar ($acao) em $PASTA | subpastas: $sub"
    {
        if ! definir "$PASTA" "$acao"; then
            { tr '\n' ' ' < "$ERRMSG"; echo; } > "$ERRO"
            [ -s "$ERRO" ] || echo "erro sem mensagem" > "$ERRO"
        fi
        if [ "$sub" = "TRUE" ] && [ ! -s "$ERRO" ]; then
            while IFS= read -r -d '' d; do
                definir "$d" "$acao" || printf '%s\n' "$d" >> "$FALHAS"
            done < <(find "$PASTA" -xdev -mindepth 1 -type d -print0 2>/dev/null)
        fi
    } 2>/dev/null | yad --progress --pulsate --auto-close --center --title="$TITULO" \
        --text="Aplicando a marca..." --width=420 --no-buttons 2>/dev/null

    local nfalhas=0 lista="" detalhe
    [ -s "$FALHAS" ] && nfalhas=$(wc -l < "$FALHAS")

    if [ -s "$ERRO" ]; then
        detalhe=$(head -c 300 "$ERRO" | esc)
        log "FIM marcar ($acao) $PASTA -> FALHOU na pasta principal: $(cat "$ERRO")"
        msg "Não consegui mudar a marca dessa pasta.\n\n<b>Erro:</b> ${detalhe:-(sem mensagem)}\n<b>Rodando como:</b> $(id -un) (uid $(id -u))\n\nSe aparecer <i>Permission denied</i> e o usuário não for root, abra o script como root. Se aparecer <i>Read-only</i>, a partição está só para leitura. Se aparecer <i>Input/output error</i>, o NTFS pode estar com erro.\n\nLog: $(e "$LOG")"
        return
    fi

    if compactada "$PASTA"; then d="COMPACTADA"; else d="normal"; fi
    if [ "$nfalhas" -gt 0 ]; then
        lista=$(head -n 8 "$FALHAS" | esc | sed 's/$/\\n/' | tr -d '\n')
        log "FIM marcar ($acao) $PASTA -> pasta principal ok ($d), $nfalhas subpasta(s) com falha"
        msg "Pasta: <b>$(e "$PASTA")</b>\n\nAgora: <b>$d</b>\n\n<b>ATENÇÃO:</b> $nfalhas subpasta(s) <b>não</b> foram alteradas:\n$lista\n(o motivo de cada uma está no log)\n\nLog: $(e "$LOG")"
    else
        log "FIM marcar ($acao) $PASTA -> ok ($d), nenhuma falha"
        msg "Pasta: <b>$(e "$PASTA")</b>\n\nAgora: <b>$d</b>\n\n(arquivos existentes não foram alterados)\n\nLog: $(e "$LOG")"
    fi
}

# ----------------------------------------------- avançado: reescrever arquivos
gravar_resumo() {   # gravar_resumo <status>
    printf 'STATUS=%s\nOK=%d\nPULADOS=%d\nERROS=%d\nTOTAL=%d\n' "$1" "$ok" "$pulados" "$erros" "$total" > "$RESUMO"
    log "FIM reescrever -> status=$1 ok=$ok pulados=$pulados erros=$erros total=$total"
}

# Roda com a saída ligada ao yad --progress. Se o yad fechar (botão Parar), o
# próximo "echo" recebe SIGPIPE e o laço termina entre dois arquivos.
reescrever_arquivos() {   # reescrever_arquivos <pasta> <on|off>
    local alvo="$1" acao="$2" f d tam livre tmp="" i=0 ok=0 pulados=0 erros=0 total=0 verif="" estado
    local -a arqs
    trap 'rm -f -- "$tmp"; gravar_resumo interrompido; exit 0' PIPE TERM HUP INT

    log "INÍCIO reescrever ($acao) em $alvo"
    echo "# Marcando as pastas..."
    definir "$alvo" "$acao"
    while IFS= read -r -d '' d; do
        definir "$d" "$acao"
    done < <(find "$alvo" -xdev -mindepth 1 -type d -print0 2>/dev/null)

    echo "# Procurando arquivos..."
    mapfile -d '' arqs < <(find "$alvo" -xdev -type f -size +0 -links 1 ! -name "*$SUFIXO" -print0 2>/dev/null)
    total=${#arqs[@]}

    for f in "${arqs[@]}"; do
        i=$(( i + 1 ))
        echo $(( i * 100 / total ))
        echo "# $i de $total — ${f##*/}"

        # já está no estado pedido? então não precisa mexer
        if [ "$acao" = on ]; then compactada "$f" && continue; else compactada "$f" || continue; fi

        tam=$(stat -c %s -- "$f" 2>/dev/null)
        livre=$(df -B1 --output=avail -- "$alvo" 2>/dev/null | tail -n1 | tr -d ' ')
        # só reescreve se sobrar espaço: tamanho do arquivo + 1 GiB de folga
        if ! [[ "$tam" =~ ^[0-9]+$ && "$livre" =~ ^[0-9]+$ ]] || [ "$livre" -lt $(( tam + 1073741824 )) ]; then
            pulados=$(( pulados + 1 )); log "PULADO (pouco espaço livre: $livre; arquivo: $tam) $f"; continue
        fi

        tmp="$f$SUFIXO"
        if cp -p -- "$f" "$tmp" 2>/dev/null && [ "$(stat -c %s -- "$tmp" 2>/dev/null)" = "$tam" ]; then
            # o original só é trocado agora, depois da cópia conferida
            if mv -f -- "$tmp" "$f" 2>/dev/null; then ok=$(( ok + 1 )); else rm -f -- "$tmp"; erros=$(( erros + 1 )); log "ERRO (mv falhou, original intacto) $f"; fi
        else
            rm -f -- "$tmp"; erros=$(( erros + 1 )); log "ERRO (cópia falhou ou tamanho diferente, original intacto) $f"
        fi
        tmp=""

        # no primeiro arquivo, confere se o sistema realmente aplicou o estado pedido
        if [ -z "$verif" ] && [ "$ok" -ge 1 ]; then
            verif=1
            if compactada "$f"; then estado=on; else estado=off; fi
            if [ "$estado" != "$acao" ]; then
                gravar_resumo nao_funcionou
                trap - PIPE TERM HUP INT
                return 0
            fi
        fi
    done

    echo 100
    gravar_resumo ok
    trap - PIPE TERM HUP INT
}

reescrever_existentes() {   # reescrever_existentes <on|off>
    local acao="$1" titulo texto aviso="" livre sobras
    if [ "$acao" = on ]; then
        titulo="Compactar o que já existe (avançado)"
        texto="<b>Em qual pasta compactar os arquivos que já existem?</b>\n\nCada arquivo é copiado de novo, já compactado, e só então troca o original."
    else
        titulo="Descompactar o que já existe (avançado)"
        texto="<b>Em qual pasta descompactar os arquivos que já existem?</b>\n\nCada arquivo é copiado de novo, sem compressão, e só então troca o original."
    fi
    escolher_pasta "$titulo" "$texto" || return

    sobras=$(find "$PASTA" -xdev -type f -name "*$SUFIXO" 2>/dev/null | wc -l)
    if [ "$sobras" -gt 0 ]; then
        if sim "Achei <b>$sobras</b> arquivo(s) <b>*$SUFIXO</b> de uma operação interrompida antes.\n\nSão só cópias temporárias; os originais continuam intactos.\n\nApagar essas cópias agora?"; then
            find "$PASTA" -xdev -type f -name "*$SUFIXO" -delete 2>/dev/null
        fi
    fi

    livre=$(df -B1 --output=avail -- "$PASTA" 2>/dev/null | tail -n1 | tr -d ' ')
    if [[ "$livre" =~ ^[0-9]+$ ]] && [ "$livre" -lt 5368709120 ]; then
        aviso="<b>ATENÇÃO:</b> só restam $(( livre / 1048576 )) MiB livres. Arquivos que não couberem com folga serão <b>pulados</b>.\n\n"
    fi
    sim "${aviso}Fazer isso em <b>$(e "$PASTA")</b> e em todas as subpastas?\n\n• Demora (pode ser horas) e escreve bastante no disco.\n• Arquivos com mais de um link e arquivos vazios são ignorados.\n• Só reescreve se sobrar o tamanho do arquivo + 1 GiB livres.\n• <b>Se você parar ou o programa for interrompido, nada fica pela metade:</b> o arquivo original só é trocado depois da cópia conferida. O máximo que sobra é uma cópia temporária *$SUFIXO.\n\nFaça backup dos arquivos importantes antes. Continuar?" || return

    rm -f "$RESUMO"
    reescrever_arquivos "$PASTA" "$acao" | yad --progress --center --title="$titulo" \
        --text="Começando..." --width=600 --auto-close \
        --button="Parar:1"

    local STATUS="interrompido" OK=0 PULADOS=0 ERROS=0 TOTAL=0
    [ -s "$RESUMO" ] && . "$RESUMO"
    case "$STATUS" in
        ok)             msg "<b>Terminou.</b>\n\nReescritos: <b>$OK</b>\nPulados (sem espaço): <b>$PULADOS</b>\nCom erro (originais intactos): <b>$ERROS</b>" ;;
        nao_funcionou)  msg "<b>Parei depois do primeiro arquivo.</b>\n\nO sistema não aplicou o estado pedido ao arquivo reescrito (o driver pode não compactar ao gravar).\n\nNada foi estragado: o arquivo tem o mesmo conteúdo de antes." ;;
        *)              msg "<b>Interrompido.</b>\n\nReescritos até agora: <b>$OK</b>\n\nOs outros arquivos continuam como estavam." ;;
    esac
}

ver_log() {
    [ -s "$LOG" ] || { msg "O log ainda está vazio.\n\n$(e "$LOG")"; return; }
    tail -n 300 "$LOG" > "$INFO"
    yad --text-info --center --title="Log — $LOG" --filename="$INFO" \
        --fontname="monospace 9" --width=$W --height=$H --wrap --tail \
        --button="Voltar:0"
}

ajuda() {
    cat > "$INFO" <<'TXT'
COMO USAR
  Escolha uma linha e clique OK. Sempre aparece uma janela para
  escolher a pasta antes de qualquer coisa ser feita.

O QUE É CADA COISA

Ver compressão
  Só mostra se a pasta e as subpastas estão marcadas como compactadas.
  Não altera nada. Pode usar à vontade.

Marcar pasta / Desmarcar pasta
  Liga ou desliga a marca "compactada" da pasta (o mesmo atributo do
  Windows). Com a marca ligada, os arquivos NOVOS gravados ali pelo
  Linux (ntfs-3g) são compactados. Os arquivos que já existem NÃO são
  tocados. É rápido e seguro: só muda um atributo da pasta.

Compactar / Descompactar o que já existe (avançado)
  Reescreve os arquivos atuais, um por um, para ficarem compactados
  (ou normais). Demora e escreve muito no disco.
  Proteções: copia para um arquivo temporário, confere o tamanho e só
  então troca o original; pula arquivo se não sobrar espaço (tamanho
  + 1 GiB); para sozinho se o primeiro arquivo não ficar como pedido.
  Se for interrompido, sobra no máximo uma cópia temporária
  (*.__tmp_comp), que o programa oferece apagar na próxima vez.

NA DÚVIDA: use "Ver compressão". Ela nunca altera nada.
TXT
    yad --text-info --center --title="Ajuda" --filename="$INFO" \
        --fontname="monospace 10" --width=$W --height=$H --button="Voltar:0"
}

# ---------------------------------------------------------------------- menu
main() {
    local o
    : > "$LOG" 2>/dev/null   # o log recomeça do zero a cada vez que o programa abre
    log "=== Programa aberto (usuário $(id -un), uid $(id -u)) ==="
    while true; do
        o=$(yad --list --center --title="$TITULO" \
            --text="<b>O que você quer fazer?</b>\n\nEscolha uma linha e clique OK. <b>Ver compressão</b> só mostra; as duas primeiras ações de marcar só mudam a propriedade da pasta." \
            --column="Ação" --column="O que faz" \
            "Ver compressão" "Mostra se uma pasta e as subpastas estão compactadas. Não altera nada." \
            "Marcar pasta" "Arquivos NOVOS gravados na pasta passam a ser compactados. Não mexe nos que já existem." \
            "Desmarcar pasta" "Arquivos novos voltam a ser gravados normais. Não mexe nos que já existem." \
            "Compactar o que já existe (avançado)" "Reescreve os arquivos atuais compactados, um por um. Demora." \
            "Descompactar o que já existe (avançado)" "Reescreve os arquivos atuais sem compressão, um por um. Demora." \
            "Ver log" "Mostra o registro do que foi feito e dos erros (arquivo: $LOG)." \
            "Ajuda" "Explica cada item." \
            --print-column=1 --width=$W --height=420 --separator="" \
            --button="Sair:1" --button="OK:0") || break
        o=$(printf '%s' "$o" | tr -d '|')
        case "$o" in
            "Ver compressão"*)  ver_compressao ;;
            "Marcar pasta"*)    marcar_pasta on ;;
            "Desmarcar pasta"*) marcar_pasta off ;;
            "Compactar o que"*) reescrever_existentes on ;;
            "Descompactar o que"*) reescrever_existentes off ;;
            "Ver log"*)         ver_log ;;
            "Ajuda"*)           ajuda ;;
        esac
    done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main
    exit 0
fi
