#!/bin/bash
# ====================================================================
#  CriarVHD-Batocera.sh - Instalador de Windows em VHDX para o Batocera
#  O Batocera nao tem qemu-img, wimlib, sgdisk etc. Entao o script baixa
#  um mini Linux (Alpine) em /userdata/system/vhdtools, instala as
#  ferramentas la dentro (so na 1a vez, precisa de internet) e roda tudo
#  em chroot. Nao mexe no sistema do Batocera.
#  A ISO e escolhida na hora (busca no HD ou janela yad).
# ====================================================================

# Aberto sem terminal: abre um xterm e so fecha depois do ENTER
if [ "${VHD_INNER:-}" != "1" ] && [ ! -t 0 ]; then
    export DISPLAY="${DISPLAY:-:0.0}"
    exec xterm -fa Monospace -fs 12 -e bash -c 'bash "$0" "$@"; echo; read -r -p "Pressione ENTER para fechar..."' "$(readlink -f "$0")" "$@"
fi

if [ "$EUID" -ne 0 ]; then
    exec sudo bash "$0" "$@"
fi

TOOLS=/userdata/system/vhdtools

# ====================================================================
#  PARTE EXTERNA (roda no Batocera): prepara e entra no chroot
# ====================================================================
if [ "${VHD_INNER:-}" != "1" ]; then
    SELF="$(readlink -f "$0")"

    # ---- Escolha da ISO (feita aqui fora porque o yad esta no Batocera) ----
    BASE="$(findmnt -n -o TARGET -T "$SELF")"
    [ -d /media/Ventoy-Boot ] && BASE=/media/Ventoy-Boot

    echo "  [1] Criar um VHDX novo"
    echo "  [2] Finalizar VHDX (depois que aparecer o erro no 1o boot)"
    read -r -p "Digite 1 ou 2: " ACAO
    if [ "$ACAO" = "2" ] || [ "$1" = "--corrigir" ]; then
        cat > /tmp/arrumar_vhd.sh <<'FIM_ARRUMAR'
#!/bin/bash
# ArrumarVHD.sh - versao Batocera do ArrumarVHD.bat
# Copie para a mesma pasta do VHDX. Baixa o mini Linux se precisar.
[ "$EUID" -ne 0 ] && exec sudo "$0" "$@"
CH=/userdata/system/vhdtools/alpine

if [ "${VHD_INNER:-}" != "1" ]; then
    SELF="$(readlink -f "$0")"; BASE="${VHD_BASE:-$(dirname "$SELF")}"
    if [ ! -e "$CH/bin/busybox" ]; then
        echo "Baixando o mini Linux (precisa de internet)..."
        mkdir -p "$CH"
        URL="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64"
        FILE="$(curl -fsSL "$URL/latest-releases.yaml" | grep -o 'alpine-minirootfs-[0-9.]*-x86_64\.tar\.gz' | head -n1)"
        [ -n "$FILE" ] || { echo "[ERRO] Sem internet ou nao achei o Alpine."; exit 1; }
        curl -fL "$URL/$FILE" | tar xz -C "$CH" || { echo "[ERRO] Download falhou."; exit 1; }
    fi
    shopt -s nullglob nocaseglob
    mapfile -t V < <(find "$BASE" -type f -iname '*.vhdx' 2>/dev/null | sort)
    [ ${#V[@]} -eq 0 ] && { echo "Nenhum VHDX em $BASE"; exit 1; }
    for i in "${!V[@]}"; do echo "  [$((i+1))] ${V[$i]#$BASE/}"; done
    read -r -p "Numero do VHDX: " N
    [[ "$N" =~ ^[0-9]+$ ]] && [ "$N" -ge 1 ] && [ "$N" -le ${#V[@]} ] || { echo "Opcao invalida."; exit 1; }
    NOME="${V[$((N-1))]#$BASE/}"

    mkdir -p "$CH/dev" "$CH/proc" "$CH/sys" "$CH/work"
    cp /etc/resolv.conf "$CH/etc/resolv.conf" 2>/dev/null
    desmontar() {
        sync
        for m in $(awk -v p="$CH" 'index($2,p)==1{print $2}' /proc/mounts | sort -r); do umount -l "$m"; done
    }
    trap desmontar EXIT
    trap 'exit 130' INT TERM HUP
    mount --bind /dev "$CH/dev"; mount --bind /proc "$CH/proc"; mount --bind /sys "$CH/sys"
    mount --bind "$BASE" "$CH/work" || exit 1
    cp "$SELF" "$CH/tmp/arrumar.sh"
    [ -e "$CH/bin/bash" ] || chroot "$CH" /sbin/apk add --no-cache bash || { echo "[ERRO] apk falhou."; exit 1; }
    chroot "$CH" env VHD_INNER=1 NOME="$NOME" /bin/bash /tmp/arrumar.sh
    exit $?
fi

export PATH=/usr/sbin:/usr/bin:/sbin:/bin
VHD="/work/$NOME"; NOVO="$VHD.novo"; RAW=/var/tmp/arrumar.raw; MNT=/tmp/arrumar_mnt
LOOP=""
limpar() {
    sync
    mountpoint -q "$MNT" && umount "$MNT"
    [ -n "$LOOP" ] && losetup -d "$LOOP"
    rm -f "$RAW" "$NOVO"
}
trap limpar EXIT
trap 'exit 130' INT TERM HUP
erro() { echo "[ERRO] $*"; echo "Confira o VHDX e a copia .bak antes de apagar algo."; exit 1; }

apk add --no-cache qemu-img ntfs-3g util-linux python3 hivex py3-hivex >/dev/null || erro "Nao consegui instalar as ferramentas (internet?)."

echo "Abrindo o VHDX (demora alguns minutos)..."
qemu-img convert -p -f vhdx -O raw "$VHD" "$RAW" || erro "Nao consegui ler o VHDX (falta de espaco?)."
LOOP="$(losetup -f)" || erro "Nenhum loop livre."
[ -b "$LOOP" ] || mknod "$LOOP" b 7 "${LOOP#/dev/loop}"
losetup -P "$LOOP" "$RAW" || { LOOP=""; erro "losetup falhou."; }
partx -u "$LOOP" 2>/dev/null; sleep 2

mkdir -p "$MNT"
ACHOU=""
for p in "$LOOP"p*; do
    mount -t ntfs-3g "$p" "$MNT" 2>/dev/null || mount -t ntfs3 "$p" "$MNT" 2>/dev/null || continue
    [ -d "$MNT/Windows/System32/config" ] && { ACHOU=1; break; }
    umount "$MNT"
done
[ -n "$ACHOU" ] || erro "Nao achei o Windows dentro do VHDX."

mkdir -p /work/logs_windows
cp "$MNT"/Windows/Panther/*.log /work/logs_windows/ 2>/dev/null
cp "$MNT/Windows/Panther/UnattendGC/setuperr.log" /work/logs_windows/setuperr_oobe.log 2>/dev/null
echo "Logs copiados para a pasta logs_windows."

python3 - "$MNT/Windows/System32/config" <<'PY'
import sys, struct, hivex
d = sys.argv[1]

def abrir(nome, caminho):
    h = hivex.Hivex(d + "/" + nome, write=True)
    n = h.root()
    for k in caminho.split("\\"):
        n = h.node_get_child(n, k)
        if not n:
            sys.exit("Chave nao encontrada: " + caminho)
    return h, n

def dword(h, n, k, v):
    h.node_set_value(n, {"key": k, "t": 4, "value": struct.pack("<I", v)})

# Administrador: tira a marca de conta desativada
h, n = abrir("SAM", r"SAM\Domains\Account\Users\000001F4")
t, f = h.value_value(h.node_get_value(n, "F"))
f = bytearray(f)
f[0x38] &= 0xFE
h.node_set_value(n, {"key": "F", "t": t, "value": bytes(f)})
h.commit(None)
print("Conta Administrador ativada.")

# Sai do modo de instalacao
h, n = abrir("SYSTEM", "Setup")
for k in ("SetupType", "SystemSetupInProgress", "OOBEInProgress", "SetupPhase"):
    dword(h, n, k, 0)
h.node_set_value(n, {"key": "CmdLine", "t": 1, "value": "\0".encode("utf-16-le")})
h.commit(None)
print("Modo de instalacao desligado.")
PY
[ $? -eq 0 ] || erro "Nao consegui editar o registro."

sync; umount "$MNT" || erro "Nao consegui desmontar."
losetup -d "$LOOP"; LOOP=""
FMT=dynamic
# fixo ocupa o tamanho inteiro em disco
[ "$(du -k "$VHD" | cut -f1)" -ge "$(( $(stat -c %s "$RAW") / 1024 ))" ] && FMT=fixed
echo "Gravando o VHDX ($FMT)..."
qemu-img convert -p -f raw -O vhdx -o subformat=$FMT "$RAW" "$NOVO" || erro "Falha ao gravar (falta de espaco?)."
mv -f "$VHD" "$VHD.bak" && mv "$NOVO" "$VHD" || erro "Nao consegui substituir o VHDX."
echo "Copia anterior guardada em $NOME.bak"
sync
echo "Terminado."
FIM_ARRUMAR
        VHD_BASE="$BASE" exec bash /tmp/arrumar_vhd.sh
    fi

    echo "===================================================================="
    echo "  COMO ESCOLHER A ISO?"
    echo "  [1] Procurar automaticamente em todo o HD ($BASE)"
    echo "  [2] Escolher manualmente (janela yad)"
    echo "===================================================================="
    read -r -p "Digite 1 ou 2: " MODO_ISO

    ISO_REAL=""
    if [ "$MODO_ISO" = "1" ]; then
        echo "Procurando .iso em $BASE ..."
        mapfile -t ISOS < <(find "$BASE" -type f -iname '*.iso' 2>/dev/null | sort)
        [ ${#ISOS[@]} -eq 0 ] && { echo "[ERRO] Nenhuma .ISO encontrada em $BASE"; exit 1; }
        for i in "${!ISOS[@]}"; do echo "  [$((i+1))] ${ISOS[$i]#$BASE/}"; done
        echo
        read -r -p "Digite o NUMERO da ISO que deseja instalar: " ISO_NUM
        if ! [[ "$ISO_NUM" =~ ^[0-9]+$ ]] || [ "$ISO_NUM" -lt 1 ] || [ "$ISO_NUM" -gt ${#ISOS[@]} ]; then
            echo "[ERRO] Opcao invalida."; exit 1
        fi
        ISO_REAL="${ISOS[$((ISO_NUM-1))]}"
    elif [ "$MODO_ISO" = "2" ]; then
        if command -v yad >/dev/null 2>&1; then
            export DISPLAY="${DISPLAY:-:0.0}"
            ISO_REAL="$(yad --file --title="Escolha a ISO do Windows" \
                --filename="$BASE/" --file-filter="ISO | *.iso *.ISO" 2>/dev/null)"
        else
            echo "[AVISO] yad nao encontrado."
            read -r -p "Digite o caminho completo da ISO: " ISO_REAL
        fi
        [ -z "$ISO_REAL" ] && { echo "Nenhuma ISO escolhida."; exit 1; }
    else
        echo "[ERRO] Digite apenas 1 ou 2."; exit 1
    fi

    ISO_REAL="$(readlink -f "$ISO_REAL")"
    [ -f "$ISO_REAL" ] || { echo "[ERRO] Arquivo nao encontrado: $ISO_REAL"; exit 1; }
    # Disco onde a ISO esta: ele inteiro entra no chroot e o VHDX sera criado ao lado da ISO
    ROOT_REAL="$(findmnt -n -o TARGET -T "$ISO_REAL")"
    if [ -z "$ROOT_REAL" ] || [ "$ROOT_REAL" = "/" ]; then
        echo "[ERRO] A ISO precisa estar em um disco montado (ex: /media/...)."; exit 1
    fi
    ISO_REL="${ISO_REAL#$ROOT_REAL}"
    echo
    echo "ISO: $ISO_REAL"
    echo

    CH="$TOOLS/alpine"
    mkdir -p "$CH"

    if [ ! -x "$CH/bin/sh" ]; then
        echo "[1/3] Baixando o mini Linux (Alpine)..."
        BASE="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64"
        FILE="$(curl -fsSL "$BASE/latest-releases.yaml" | grep -o 'alpine-minirootfs-[0-9.]*-x86_64\.tar\.gz' | head -n1)"
        [ -z "$FILE" ] && { echo "[ERRO] Sem internet ou nao achei o Alpine."; exit 1; }
        curl -fL -o "$TOOLS/$FILE" "$BASE/$FILE" || { echo "[ERRO] Download falhou."; exit 1; }
        tar xzf "$TOOLS/$FILE" -C "$CH" || { echo "[ERRO] tar falhou."; exit 1; }
        rm -f "$TOOLS/$FILE"
    fi

    mkdir -p "$CH/dev" "$CH/proc" "$CH/sys" "$CH/work"
    cp /etc/resolv.conf "$CH/etc/resolv.conf" 2>/dev/null

    montar() { mount --bind "$1" "$2"; }
    desmontar() {
        sync
        for m in $(awk -v p="$CH" 'index($2,p)==1{print $2}' /proc/mounts | sort -r); do
            umount -l "$m" 2>/dev/null
        done
    }
    trap desmontar EXIT
    trap 'exit 130' INT TERM HUP

    montar /dev  "$CH/dev"
    montar /proc "$CH/proc"
    montar /sys  "$CH/sys"
    montar "$ROOT_REAL" "$CH/work"

    if [ ! -x "$CH/usr/bin/wimlib-imagex" ] || [ ! -x "$CH/usr/bin/qemu-img" ]; then
        echo "[2/3] Instalando as ferramentas no mini Linux (so na 1a vez)..."
        chroot "$CH" /bin/sh -c "apk update && apk add --no-cache bash qemu-img wimlib sgdisk sfdisk util-linux parted dosfstools ntfs-3g ntfs-3g-progs 7zip" \
            || { echo "[ERRO] apk falhou. Veja a internet ou os nomes dos pacotes."; exit 1; }
    fi

    echo "[3/3] Iniciando..."
    echo
    cp "$SELF" "$CH/tmp/criarvhd.sh"
    chroot "$CH" env VHD_INNER=1 ISO_PATH="/work$ISO_REL" TMPRAW=/var/tmp/vhd.raw /bin/bash /tmp/criarvhd.sh
    exit $?
fi

# ====================================================================
#  PARTE INTERNA (roda dentro do chroot)
# ====================================================================
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
WORK=""
LOOP=""
ISO_MNT=""
ISO_EXTRACT=""
VHD_PATH=""
VHD_NOVO=""

cleanup() {
    sync
    [ -n "$ISO_MNT" ] && mountpoint -q "$ISO_MNT" && umount "$ISO_MNT"
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null
    LOOP=""
    [ -n "$ISO_EXTRACT" ] && rm -rf "$ISO_EXTRACT"
    [ -n "$WORK" ] && rm -rf "$WORK"
    rm -f "$TMPRAW"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

erro() {
    echo "[ERRO] $*"
    if [ -n "$VHD_NOVO" ] && [ -e "$VHD_PATH" ]; then
        rm -f "$VHD_PATH"
        echo "O VHDX incompleto foi apagado."
    fi
    exit 1
}

echo "===================================================================="
echo "  INSTALADOR UNIVERSAL DE WINDOWS EM VHDX (BATOCERA)"
echo "===================================================================="
echo

# 1. ISO (ja escolhida na parte externa; o VHDX sera criado na mesma pasta)
ISO_NAME="$(basename "$ISO_PATH")"
OUT_DIR="$(dirname "$ISO_PATH")"
echo "ISO escolhida: $ISO_NAME"

# 2. Modo de boot
echo
echo "===================================================================="
echo "  [1] UEFI / GPT   (Recomendado para PCs modernos)"
echo "  [2] Legacy / MBR (Para PCs antigos sem UEFI)"
echo "===================================================================="
read -r -p "Digite 1 para UEFI/GPT ou 2 para Legacy/MBR: " BOOT_MODE
[ "$BOOT_MODE" != "1" ] && [ "$BOOT_MODE" != "2" ] && { echo "[ERRO] Digite apenas 1 ou 2."; exit 1; }

# 3. Nome, tamanho e tipo
echo
read -r -p "Nome do arquivo VHDX (Enter para 'Windows.vhdx'): " VHD_NAME
[ -z "$VHD_NAME" ] && VHD_NAME="Windows.vhdx"
case "${VHD_NAME,,}" in *.vhdx) ;; *) VHD_NAME="$VHD_NAME.vhdx" ;; esac
VHD_PATH="$OUT_DIR/$VHD_NAME"
[ -e "$VHD_PATH" ] && { echo "[ERRO] \"$VHD_NAME\" ja existe."; exit 1; }

read -r -p "Tamanho em GB (Enter para 40 GB): " TAMANHO_GB
[ -z "$TAMANHO_GB" ] && TAMANHO_GB=40
if ! [[ "$TAMANHO_GB" =~ ^[0-9]+$ ]] || [ "$TAMANHO_GB" -lt 12 ]; then
    echo "[ERRO] Use um numero de GB igual ou maior que 12."; exit 1
fi

echo
echo "  [1] Fixo      (mais estavel, demora varios minutos)"
echo "  [2] Dinamico  (ocupa pouco espaco, cresce com o uso)"
read -r -p "Digite 1 ou 2 (Enter para 1 - Fixo): " VHD_TIPO
SUBFORMAT="fixed"; VHD_TIPO_NOME="fixo"
[ "$VHD_TIPO" = "2" ] && { SUBFORMAT="dynamic"; VHD_TIPO_NOME="dinamico"; }

livre_gb() { df -Pk "$OUT_DIR" | awk 'NR==2{print int($4/1048576)}'; }

FSTIPO="$(findmnt -n -o FSTYPE -T "$OUT_DIR" 2>/dev/null)"
LIVRE="$(livre_gb)"
echo
echo "Destino: ${FSTIPO:-desconhecido}, ${LIVRE:-?} GB livres."
case "$FSTIPO" in vfat|msdos) echo "[ERRO] FAT32 nao aceita arquivo maior que 4 GB."; exit 1 ;; esac
if [ "$SUBFORMAT" = "fixed" ] && [ -n "$LIVRE" ] && [ "$LIVRE" -le "$TAMANHO_GB" ]; then
    echo "[ERRO] VHDX fixo de $TAMANHO_GB GB precisa de mais de $TAMANHO_GB GB livres."
    echo "Libere espaco, diminua o tamanho ou use o dinamico."; exit 1
fi

WORK="$(mktemp -d /tmp/criarvhd.XXXXXX)"

# 4. Abre a ISO
echo
echo "[1/5] Abrindo a ISO \"$ISO_NAME\"..."
WIM_FILE=""
ISO_MNT="$WORK/iso"
mkdir -p "$ISO_MNT"
MONTOU=""
# ISO do Windows e UDF: tenta udf primeiro (no iso9660 puro o install.wim nao aparece)
for FS in udf iso9660; do
    if mount -t "$FS" -o loop,ro "$ISO_PATH" "$ISO_MNT"; then
        WIM_FILE="$(find "$ISO_MNT/sources" -maxdepth 1 \( -iname install.wim -o -iname install.esd \) 2>/dev/null | head -n1)"
        if [ -n "$WIM_FILE" ]; then
            MONTOU=1
            echo "  [mount] ISO montada como $FS."
            break
        fi
        echo "  [mount] montou como $FS, mas sem sources/install.wim."
        umount "$ISO_MNT"
    else
        echo "  [mount] falhou como $FS (veja a mensagem acima)."
    fi
done
if [ -z "$MONTOU" ]; then
    ISO_MNT=""
    echo "  [7z] extraindo install.wim/esd da ISO (pode demorar)..."
    ISO_EXTRACT="$WORK/extract"
    mkdir -p "$ISO_EXTRACT"
    7z e "$ISO_PATH" sources/install.wim sources/install.esd -o"$ISO_EXTRACT" -y | tail -n 5
    WIM_FILE="$(ls "$ISO_EXTRACT"/install.* 2>/dev/null | head -n1)"
fi
[ -z "$WIM_FILE" ] && erro "install.wim ou install.esd nao encontrado."
echo "Imagem: $WIM_FILE"

# 5. Edicoes
echo
echo "===================================================================="
echo "  EDICOES DISPONIVEIS NA ISO:"
echo "===================================================================="
wimlib-imagex info "$WIM_FILE" | grep -E '^(Index|Name|Description)'
echo
read -r -p "Digite o numero do INDEX da edicao desejada (Enter para 1): " INDEX
[ -z "$INDEX" ] && INDEX=1
[[ "$INDEX" =~ ^[0-9]+$ ]] || erro "Index invalido."

# 6. Imagem bruta temporaria (sparse, em /userdata) + loop
echo
echo "[2/5] Preparando disco virtual de $TAMANHO_GB GB..."
rm -f "$TMPRAW"
truncate -s "${TAMANHO_GB}G" "$TMPRAW" || erro "Nao consegui criar o arquivo temporario."
# losetup do busybox nao tem --show: pega o proximo loop livre e associa
LOOP="$(losetup -f)" || erro "Nenhum /dev/loopX livre."
if [ ! -b "$LOOP" ]; then
    mknod "$LOOP" b 7 "${LOOP#/dev/loop}" 2>/dev/null
fi
losetup -P "$LOOP" "$TMPRAW" || { LOOP=""; erro "losetup falhou."; }
echo "Disco virtual em $LOOP (so ele sera particionado)."

# 7. Particiona e formata
if [ "$BOOT_MODE" = "1" ]; then
    sgdisk -Z "$LOOP" >/dev/null 2>&1
    sgdisk -n1:0:+100M -t1:ef00 -c1:"System" \
           -n2:0:+16M  -t2:0c01 -c2:"Microsoft reserved" \
           -n3:0:0     -t3:0700 -c3:"Windows_VHD" "$LOOP" || erro "sgdisk falhou."
    ESP_PART="${LOOP}p1"; WIN_PART="${LOOP}p3"
else
    echo 'type=7, bootable' | sfdisk --label dos "$LOOP" || erro "sfdisk falhou."
    WIN_PART="${LOOP}p1"
fi
partx -u "$LOOP" 2>/dev/null; partprobe "$LOOP" 2>/dev/null
for i in 1 2 3 4 5 6 7 8 9 10; do [ -b "$WIN_PART" ] && break; sleep 1; done
[ -b "$WIN_PART" ] || erro "A particao $WIN_PART nao apareceu (kernel sem particoes em loop?)."

[ "$BOOT_MODE" = "1" ] && { mkfs.vfat -F32 -n System "$ESP_PART" >/dev/null || erro "Falha ao formatar a EFI."; }
mkfs.ntfs -f -L Windows_VHD "$WIN_PART" >/dev/null || erro "Falha ao formatar o NTFS."

# 8. Aplica a imagem
echo
echo "[3/5] Instalando o Windows (Index $INDEX)..."
if ! wimlib-imagex apply "$WIM_FILE" "$INDEX" "$WIN_PART"; then
    echo "[AVISO] Aplicacao direta falhou. Tentando via ntfs-3g montado..."
    mkdir -p "$WORK/win"
    mount -t ntfs-3g -o windows_names "$WIN_PART" "$WORK/win" || erro "Nao consegui montar o NTFS (fuse ativo?)."
    wimlib-imagex apply "$WIM_FILE" "$INDEX" "$WORK/win"; RC=$?
    umount "$WORK/win"
    [ $RC -ne 0 ] && erro "O wimlib falhou ao aplicar a imagem."
fi

# 8b. Drivers extras: pasta "Drivers" ao lado da ISO (instalados pelo proprio Windows)
DRV="$(find "$OUT_DIR" -maxdepth 1 -type d -iname drivers | head -n1)"
if [ -n "$DRV" ] && [ -n "$(find "$DRV" -type f -iname '*.inf' | head -n1)" ]; then
    echo
    echo "Copiando drivers de $DRV ..."
    mkdir -p "$WORK/drv"
    if mount -t ntfs-3g "$WIN_PART" "$WORK/drv" || mount -t ntfs3 "$WIN_PART" "$WORK/drv"; then
        WINDIR="$(find "$WORK/drv" -maxdepth 1 -type d -iname windows | head -n1)"
        SETUP="$(find "$WINDIR" -maxdepth 1 -type d -iname setup | head -n1)"
        [ -z "$SETUP" ] && SETUP="$WINDIR/Setup"
        SCR="$(find "$SETUP" -maxdepth 1 -type d -iname scripts 2>/dev/null | head -n1)"
        [ -z "$SCR" ] && SCR="$SETUP/Scripts"
        mkdir -p "$WORK/drv/Drivers" "$SCR"
        cp -r "$DRV/." "$WORK/drv/Drivers/" || echo "[AVISO] Falha ao copiar os drivers."
        printf '%s\r\n' '@echo off' 'pnputil /add-driver C:\Drivers\*.inf /subdirs /install > C:\Drivers\instalacao.log 2>&1' > "$SCR/SetupComplete.cmd"
        sync
        umount "$WORK/drv"
    else
        echo "[AVISO] Nao consegui montar o NTFS; drivers nao copiados."
    fi
else
    echo
    echo "Sem pasta Drivers com arquivos .inf ao lado da ISO; seguindo sem drivers extras."
fi


# 8c. EXPERIMENTAL: tira a etapa do BCD do Specialize (falha 0xC000000F no Ventoy)
echo
echo "Ajustando o Specialize.xml..."
command -v perl >/dev/null 2>&1 || apk add --no-cache perl || erro "Nao consegui instalar o perl."
mkdir -p "$WORK/fix"
mount -t ntfs-3g "$WIN_PART" "$WORK/fix" || mount -t ntfs3 "$WIN_PART" "$WORK/fix" || erro "Nao consegui montar o NTFS."
XML="$(find "$WORK/fix" -ipath '*/Windows/System32/Sysprep/ActionFiles/Specialize.xml' | head -n1)"
AJUSTOU=""
if [ -n "$XML" ]; then
    cp "$XML" "$OUT_DIR/Specialize-original.xml"
    perl -0777 -pi -e 's{<([\w:]+)\b[^<>]*Sysprep_Online_Specialize_Bcd[^<>]*?(?:/>|>.*?</\1>)}{}gs' "$XML"
    grep -q 'Sysprep_Online_Specialize_Bcd' "$XML" || { cmp -s "$XML" "$OUT_DIR/Specialize-original.xml" || AJUSTOU=1; }
fi
sync
umount "$WORK/fix"
[ -n "$AJUSTOU" ] || erro "Nao achei a etapa no Specialize.xml. Envie o Specialize-original.xml."
echo "Etapa do BCD removida."

# 9. Bootloader
echo
echo "[4/5] Bootloader: sem bcdboot no Linux, o BCD nao e criado aqui."
echo "  Com o Ventoy (modo VHD) ele monta o proprio BCD. Para boot independente,"
echo "  anexe o VHDX no WinPE e rode o bcdboot."

# 10. Converte para VHDX
echo
echo "[5/5] Convertendo para VHDX ($VHD_TIPO_NOME). Fixo demora varios minutos..."
sync
losetup -d "$LOOP"; LOOP=""
VHD_NOVO=1
LOG=/var/tmp/qemu-img.log
converter() {
    qemu-img convert -p -f raw -O vhdx -o subformat=$1 "$TMPRAW" "$VHD_PATH" 2> >(tee "$LOG" >&2)
}
converter "$SUBFORMAT"; RC=$?
if [ $RC -ne 0 ]; then
    sleep 1
    echo
    echo "================ DIAGNOSTICO ================"
    echo "Codigo de saida do qemu-img: $RC"
    cat "$LOG"
    df -h "$OUT_DIR" /var/tmp
    dmesg | tail -n 15
    echo "============================================="
    rm -f "$VHD_PATH"
    [ "$SUBFORMAT" = "fixed" ] || erro "Conversao para VHDX falhou."
    read -r -p "Tentar como DINAMICO, sem reinstalar? (s/N): " RESP
    [ "${RESP,,}" = "s" ] || erro "Conversao para VHDX falhou."
    converter dynamic || erro "Conversao dinamica tambem falhou."
fi
VHD_NOVO=""
sync

echo
echo "===================================================================="
echo "  PRONTO. Reinicie o PC, abra o Ventoy e selecione: $VHD_NAME"
echo "  1) Ligue pelo VHDX e espere aparecer o erro."
echo "  2) Depois abra este script de novo e escolha a opcao 2."
echo "  Usuario: Administrador, sem senha."
echo "===================================================================="
