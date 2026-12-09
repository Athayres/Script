#!/bin/bash

#################################################################
# Script:       convert-PS3.sh
# Descrição:    Converte pastas .ps3 (RPCS3) para .squashfs (Batocera)
#               e só apaga a pasta original depois de conferir o MD5
#               de TODOS os arquivos (pasta original x dentro do squashfs)
# Uso:          ./convert-PS3.sh [-r] [diretório]
#               Sem argumentos (clique duplo): usa a pasta do script, com subpastas
#               -r = inclui as subpastas
# Requer:       mksquashfs (squashfs-tools), md5sum e permissão de root
#               para montar o squashfs (no Batocera já é root)
#################################################################

# Pasta onde o script está (usada quando você clica e roda no terminal)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Opção -r: procura também nas subpastas
RECURSIVO=0
if [ "$1" = "-r" ]; then
    RECURSIVO=1
    shift
fi

if [ -z "$1" ]; then
    # Sem argumentos (clique duplo): usa a pasta do script, com subpastas
    TARGET_DIR="$SCRIPT_DIR"
    RECURSIVO=1
else
    TARGET_DIR="$1"
fi
LOG="$SCRIPT_DIR/ERRO_PS3.log"
COMP="zstd"

if ! command -v mksquashfs >/dev/null 2>&1; then
    echo "ERRO: 'mksquashfs' não encontrado (pacote squashfs-tools)."
    exit 1
fi

# Desmonta com segurança (tenta normal, depois de novo, fusermount e lazy)
desmonta() {
    local p="$1"
    grep -qs " $p " /proc/mounts || return 0
    umount "$p" 2>/dev/null && return 0
    sleep 1
    umount "$p" 2>/dev/null && return 0
    fusermount -u "$p" 2>/dev/null && return 0
    umount -l "$p" 2>/dev/null
}

# Confere o MD5 de todos os arquivos: pasta original x squashfs montado
verifica_md5() {
    local pasta="$1" sqfs="$2"
    local tmp mnt montou=0 ok=1

    tmp=$(mktemp -d /tmp/ps3md5.XXXXXX) || return 1
    mnt="$tmp/mnt"
    mkdir -p "$mnt"

    # Monta o squashfs somente leitura
    if mount -t squashfs -o loop,ro "$sqfs" "$mnt" 2>/dev/null; then
        montou=1
    elif command -v squashfuse >/dev/null 2>&1 && squashfuse "$sqfs" "$mnt" 2>/dev/null; then
        montou=2
    else
        echo "  Falha: não consegui montar o squashfs para conferir."
        rmdir "$mnt" "$tmp" 2>/dev/null
        return 1
    fi

    echo "  Calculando MD5 da pasta original..."
    (cd "$pasta" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r md5sum) > "$tmp/orig.md5" 2>/dev/null

    echo "  Calculando MD5 dentro do squashfs..."
    (cd "$mnt" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r md5sum) > "$tmp/sqfs.md5" 2>/dev/null

    local qtd_orig qtd_sq
    qtd_orig=$(wc -l < "$tmp/orig.md5")
    qtd_sq=$(wc -l < "$tmp/sqfs.md5")
    echo "  Arquivos: original=$qtd_orig, squashfs=$qtd_sq"

    if [ "$qtd_orig" -eq 0 ] || ! cmp -s "$tmp/orig.md5" "$tmp/sqfs.md5"; then
        echo "  Falha: MD5 diferente ou arquivos faltando."
        ok=0
    fi

    # Desmonta e limpa (sem rm -rf: só remove o que o script criou)
    desmonta "$mnt"
    rm -f "$tmp/orig.md5" "$tmp/sqfs.md5"
    rmdir "$mnt" 2>/dev/null
    rmdir "$tmp" 2>/dev/null

    [ "$ok" -eq 1 ]
}

echo "Procurando pastas .ps3 em: $TARGET_DIR"

# Com -r usa -prune para não entrar dentro de uma pasta .ps3 já encontrada
if [ "$RECURSIVO" -eq 1 ]; then
    BUSCA=(-type d -iname "*.ps3" -prune -print0)
else
    BUSCA=(-maxdepth 1 -type d -iname "*.ps3" -print0)
fi

find "$TARGET_DIR" "${BUSCA[@]}" | while IFS= read -r -d '' pasta; do

    echo "--------------------------------------------------------------"
    nome=$(basename "$pasta")
    echo "Processando: $nome"

    sqfs="${pasta%.*}.squashfs"

    if [ -f "$sqfs" ]; then
        echo "Squashfs já existe, pulando: $(basename "$sqfs")"
        continue
    fi

    if [ ! -d "$pasta/PS3_GAME" ]; then
        echo "Aviso: não achei PS3_GAME dentro de '$nome', pulando."
        echo "Sem PS3_GAME: $pasta" >> "$LOG"
        continue
    fi

    if mksquashfs "$pasta" "$sqfs" -noappend -comp "$COMP"; then
        echo "Verificando MD5 de $(basename "$sqfs")..."
        if verifica_md5 "$pasta" "$sqfs"; then
            echo "Sucesso: $(basename "$sqfs") criado e MD5 conferido."
            if [ -n "$pasta" ] && [ "$pasta" != "/" ] && [ "$pasta" != "." ]; then
                echo "Removendo pasta original..."
                rm -rf -- "$pasta"
            fi
        else
            echo "ERRO na verificação: $nome (pasta mantida)"
            { echo "Verificação MD5 falhou: $pasta"; echo "========================"; } >> "$LOG"
            rm -f -- "$sqfs"
        fi
    else
        echo "ERRO ao criar squashfs: $nome (pasta mantida)"
        { echo "Erro no mksquashfs: $pasta"; echo "========================"; } >> "$LOG"
        rm -f -- "$sqfs"
    fi
done

echo "--------------------------------------------------------------"
echo "Processo finalizado."

# Mantém a janela aberta quando rodado por clique
if [ -t 0 ]; then
    read -r -p "Pressione ENTER para fechar..." _
fi
