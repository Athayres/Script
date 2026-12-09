#!/bin/bash

#################################################################
# Script:       convert-SQUASHFS-PS3.sh
# Descrição:    Converte .squashfs de PS3 de volta para pasta .ps3
#               (inverso do convert-PS3.sh). Extrai com unsquashfs,
#               confere se não deu erro e se quantidade/tamanho dos
#               arquivos batem, e só então apaga o .squashfs.
# Uso:          ./convert-SQUASHFS-PS3.sh [-r] [diretório]
#               Sem argumentos (clique duplo): usa a pasta do script,
#               com subpastas.
#               -r = inclui as subpastas
# Requer:       unsquashfs (squashfs-tools)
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
LOG="$SCRIPT_DIR/ERRO_SQUASHFS_PS3.log"

if ! command -v unsquashfs >/dev/null 2>&1; then
    echo "ERRO: 'unsquashfs' não encontrado (pacote squashfs-tools)."
    [ -t 0 ] && read -r -p "Pressione ENTER para fechar..." _
    exit 1
fi

# Confere se a pasta extraída bate com o squashfs (quantidade e tamanho)
verifica() {
    local sqfs="$1" pasta="$2"
    local listagem sq_qtd sq_bytes pasta_qtd pasta_bytes

    listagem=$(unsquashfs -ll "$sqfs" 2>/dev/null) || { echo "  Falha: não consegui listar o squashfs."; return 1; }
    # linhas que começam com '-' são arquivos; o campo 3 é o tamanho
    sq_qtd=$(printf '%s\n' "$listagem" | awk '/^-/ {c++} END {print c+0}')
    sq_bytes=$(printf '%s\n' "$listagem" | awk '/^-/ {s+=$3} END {printf "%d", s}')

    pasta_qtd=$(find "$pasta" -type f | wc -l)
    pasta_bytes=$(find "$pasta" -type f -printf '%s\n' | awk '{s+=$1} END {printf "%d", s}')

    echo "  Squashfs: $sq_qtd arquivos, $sq_bytes bytes"
    echo "  Pasta:    $pasta_qtd arquivos, $pasta_bytes bytes"

    [ "$sq_qtd" -gt 0 ] && [ "$sq_qtd" -eq "$pasta_qtd" ] && [ "$sq_bytes" -eq "$pasta_bytes" ]
}

if [ "$RECURSIVO" -eq 1 ]; then
    BUSCA=(-type f -iname "*.squashfs" -print0)
else
    BUSCA=(-maxdepth 1 -type f -iname "*.squashfs" -print0)
fi

echo "Procurando .squashfs em: $TARGET_DIR"

find "$TARGET_DIR" "${BUSCA[@]}" | while IFS= read -r -d '' sqfs; do

    echo "--------------------------------------------------------------"
    nome=$(basename "$sqfs")
    echo "Processando: $nome"

    pasta="${sqfs%.*}.ps3"

    # Já existe a pasta? pula (não mexe em nada que já existe)
    if [ -e "$pasta" ]; then
        echo "Pasta já existe, pulando: $(basename "$pasta")"
        continue
    fi

    # Confere se é um jogo de PS3 (evita mexer em squashfs de outros sistemas)
    if ! unsquashfs -l "$sqfs" 2>/dev/null | grep -q "squashfs-root/PS3_GAME"; then
        echo "Aviso: não achei PS3_GAME dentro do squashfs, pulando."
        echo "Sem PS3_GAME: $sqfs" >> "$LOG"
        continue
    fi

    # Extrai direto para a pasta .ps3
    echo "Extraindo para $(basename "$pasta")..."
    if unsquashfs -d "$pasta" "$sqfs"; then
        echo "Verificando..."
        if verifica "$sqfs" "$pasta"; then
            echo "Sucesso: $(basename "$pasta") criada e conferida."
            echo "Removendo squashfs original..."
            rm -f -- "$sqfs"
        else
            echo "ERRO na verificação: $nome (squashfs mantido)"
            { echo "Verificação falhou: $sqfs"; echo "========================"; } >> "$LOG"
            # a pasta foi criada por este script agora, então pode remover
            [ -n "$pasta" ] && rm -rf -- "$pasta"
        fi
    else
        echo "ERRO ao extrair: $nome (squashfs mantido)"
        { echo "Erro no unsquashfs: $sqfs"; echo "========================"; } >> "$LOG"
        [ -n "$pasta" ] && rm -rf -- "$pasta"
    fi
done

echo "--------------------------------------------------------------"
echo "Processo finalizado."

# Mantém a janela aberta quando rodado por clique
if [ -t 0 ]; then
    read -r -p "Pressione ENTER para fechar..." _
fi
