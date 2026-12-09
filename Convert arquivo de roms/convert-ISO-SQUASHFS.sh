#!/bin/bash

#################################################################
# Script:       convert-ISO-PS3.sh
# Descrição:    Converte ISOs de PS3 (.iso) para .squashfs (Batocera)
#               sem extrair a ISO: monta a ISO, cria o squashfs e confere
#               o MD5 de todos os arquivos. Só apaga a ISO se tudo bater.
# Uso:          ./convert-ISO-PS3.sh [-r] [diretório]
#               Sem argumentos (clique duplo): usa a pasta do script, com subpastas
#               -r = inclui as subpastas
# Requer:       mksquashfs, md5sum e root (para montar com loop)
# Obs:          só serve para ISO DECRIPTADA. ISO criptografada (Redump
#               sem a chave .dkey) é detectada e pulada.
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
LOG="$SCRIPT_DIR/ERRO_ISO_PS3.log"
COMP="zstd"

if ! command -v mksquashfs >/dev/null 2>&1; then
    echo "ERRO: 'mksquashfs' não encontrado (pacote squashfs-tools)."
    exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
    echo "ERRO: rode como root (necessário para montar a ISO)."
    exit 1
fi

# Monta um arquivo (iso ou squashfs) em modo leitura. Uso: monta ARQUIVO PONTO
monta() {
    mount -o loop,ro "$1" "$2" 2>/dev/null
}

# Gera a lista de MD5 de uma pasta. Uso: lista_md5 PASTA SAIDA
lista_md5() {
    (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r md5sum) > "$2" 2>/dev/null
}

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

# Limpa os temporários SEM rm -rf: primeiro desmonta, depois remove só o
# que o script criou (listas .md5 e as pastas vazias).
limpa() {
    desmonta "$mnt_sq"
    desmonta "$mnt_iso"
    rm -f "$tmp/iso.md5" "$tmp/sq.md5"
    rmdir "$mnt_sq" "$mnt_iso" 2>/dev/null
    rmdir "$tmp" 2>/dev/null
}

echo "Procurando ISOs em: $TARGET_DIR"

if [ "$RECURSIVO" -eq 1 ]; then
    BUSCA=(-type f -iname "*.iso" -print0)
else
    BUSCA=(-maxdepth 1 -type f -iname "*.iso" -print0)
fi

find "$TARGET_DIR" "${BUSCA[@]}" | while IFS= read -r -d '' iso; do

    echo "--------------------------------------------------------------"
    nome=$(basename "$iso")
    echo "Processando: $nome"

    sqfs="${iso%.*}.squashfs"

    if [ -f "$sqfs" ]; then
        echo "Squashfs já existe, pulando: $(basename "$sqfs")"
        continue
    fi

    tmp=$(mktemp -d /tmp/isops3.XXXXXX) || continue
    mnt_iso="$tmp/iso"
    mnt_sq="$tmp/sq"
    mkdir -p "$mnt_iso" "$mnt_sq"

    # 1) Monta a ISO
    if ! monta "$iso" "$mnt_iso"; then
        echo "ERRO: não consegui montar a ISO (mantida): $nome"
        echo "Falha ao montar: $iso" >> "$LOG"
        limpa; continue
    fi

    # 2) Confere se é um jogo de PS3
    if [ ! -d "$mnt_iso/PS3_GAME" ]; then
        echo "Aviso: não achei PS3_GAME dentro da ISO, pulando."
        echo "Sem PS3_GAME: $iso" >> "$LOG"
        limpa; continue
    fi

    # 3) Detecta ISO criptografada (EBOOT.BIN decriptado começa com "SCE")
    eboot="$mnt_iso/PS3_GAME/USRDIR/EBOOT.BIN"
    if [ -f "$eboot" ] && [ "$(head -c 3 "$eboot")" != "SCE" ]; then
        echo "Aviso: ISO parece CRIPTOGRAFADA, pulando (precisa decriptar antes)."
        echo "ISO criptografada: $iso" >> "$LOG"
        limpa; continue
    fi

    # 4) Cria o squashfs direto da ISO montada
    if ! mksquashfs "$mnt_iso" "$sqfs" -noappend -comp "$COMP"; then
        echo "ERRO ao criar squashfs: $nome (ISO mantida)"
        { echo "Erro no mksquashfs: $iso"; echo "========================"; } >> "$LOG"
        rm -f -- "$sqfs"
        limpa; continue
    fi

    # 5) Confere MD5: ISO montada x squashfs montado
    echo "Verificando MD5..."
    if ! monta "$sqfs" "$mnt_sq"; then
        echo "ERRO: não consegui montar o squashfs para conferir (ISO mantida)."
        { echo "Falha ao montar squashfs: $sqfs"; echo "========================"; } >> "$LOG"
        rm -f -- "$sqfs"
        limpa; continue
    fi

    echo "  Calculando MD5 da ISO..."
    lista_md5 "$mnt_iso" "$tmp/iso.md5"
    echo "  Calculando MD5 do squashfs..."
    lista_md5 "$mnt_sq" "$tmp/sq.md5"

    qtd_iso=$(wc -l < "$tmp/iso.md5")
    qtd_sq=$(wc -l < "$tmp/sq.md5")
    echo "  Arquivos: iso=$qtd_iso, squashfs=$qtd_sq"

    if [ "$qtd_iso" -gt 0 ] && cmp -s "$tmp/iso.md5" "$tmp/sq.md5"; then
        limpa
        echo "Sucesso: $(basename "$sqfs") criado e MD5 conferido."
        echo "Removendo ISO original..."
        rm -f -- "$iso"
    else
        echo "ERRO na verificação MD5: $nome (ISO mantida)"
        { echo "Verificação MD5 falhou: $iso"; echo "========================"; } >> "$LOG"
        rm -f -- "$sqfs"
        limpa
    fi
done

echo "--------------------------------------------------------------"
echo "Processo finalizado."

# Mantém a janela aberta quando rodado por clique
if [ -t 0 ]; then
    read -r -p "Pressione ENTER para fechar..." _
fi
