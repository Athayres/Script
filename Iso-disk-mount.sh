#!/bin/sh
# Monta/desmonta uma ISO em /mnt/iso (alterna a cada execução)

MNT="/mnt/iso"

if grep -qs " $MNT " /proc/mounts; then
    echo "$MNT está montado. Desmontando..."
    if umount "$MNT"; then
        rmdir "$MNT" 2>/dev/null
        echo "Desmontado."
    else
        echo "Erro: não consegui desmontar (feche o gerenciador de arquivos ou outros programas usando $MNT)."
        exit 1
    fi
else
    if [ -z "$1" ] || [ ! -f "$1" ]; then
        echo "Uso: $0 /caminho/para/arquivo.iso"
        exit 1
    fi

    echo "$MNT não está montado. Montando '$1'..."
    mkdir -p "$MNT"
    if mount -o loop,ro "$1" "$MNT"; then
        pcmanfm "$MNT" &
    else
        echo "Erro ao montar a ISO."
        rmdir "$MNT" 2>/dev/null
        exit 1
    fi
fi