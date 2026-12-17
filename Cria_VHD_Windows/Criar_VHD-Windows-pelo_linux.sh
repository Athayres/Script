#!/bin/bash
# ====================================================================
#  INSTALADOR UNIVERSAL DE WINDOWS EM VHDX (Linux)
#  Equivalente ao CriarVHD.bat. Precisa de: qemu-utils (qemu-img, qemu-nbd),
#  wimlib (wimlib-imagex), gdisk (sgdisk), dosfstools, ntfs-3g (mkfs.ntfs)
# ====================================================================

SELF="$(readlink -f "$0")"

pausa() {
    echo
    read -r -p "Pressione ENTER para fechar..." _
}

# Aberto com clique (sem terminal): reabre dentro de um terminal
if [ ! -t 0 ]; then
    command -v gnome-terminal >/dev/null && exec gnome-terminal -- bash "$SELF" "$@"
    command -v mate-terminal  >/dev/null && exec mate-terminal -x bash "$SELF" "$@"
    command -v xfce4-terminal >/dev/null && exec xfce4-terminal -x bash "$SELF" "$@"
    command -v xterm          >/dev/null && exec xterm -e bash "$SELF" "$@"
    command -v notify-send    >/dev/null && notify-send "CriarVHD" "Nenhum terminal encontrado."
    exit 1
fi

# Precisa ser root (nbd, mount, mkfs)
if [ "$EUID" -ne 0 ]; then
    echo "Digite sua senha para continuar."
    sudo -v || { echo "[ERRO] Sem permissao de administrador."; pausa; exit 1; }
    exec sudo bash "$SELF" "$@"
fi

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
WORK=""
ISO_MNT=""
ESP_MNT=""
NBD=""
VHD_PATH=""
ISO_EXTRACT=""

# Sem ISO na pasta do script? Usa a raiz do HD (Ventoy)
if ! ls "$ROOT_DIR"/*.[iI][sS][oO] >/dev/null 2>&1; then
    RAIZ="$(findmnt -n -o TARGET -T "$ROOT_DIR")"
    [ -n "$RAIZ" ] && [ "$RAIZ" != "/" ] && ROOT_DIR="$RAIZ"
fi

echo "===================================================================="
echo "  INSTALADOR UNIVERSAL DE WINDOWS EM VHDX (LINUX)"
echo "  Pasta das ISOs / VHDX: $ROOT_DIR/"
echo "===================================================================="
echo

# ------------------------------------------------------------------
#  Limpeza (roda sempre ao sair)
# ------------------------------------------------------------------
cleanup() {
    sync
    [ -n "$ESP_MNT" ] && mountpoint -q "$ESP_MNT" && umount "$ESP_MNT"
    [ -n "$ISO_MNT" ] && mountpoint -q "$ISO_MNT" && umount "$ISO_MNT"
    if [ -n "$NBD" ]; then
        qemu-nbd --disconnect "$NBD" >/dev/null 2>&1
        NBD=""
    fi
    [ -n "$ISO_EXTRACT" ] && rm -rf "$ISO_EXTRACT"
    [ -n "$WORK" ] && rm -rf "$WORK"
}
trap 'cleanup; pausa' EXIT

erro() {
    echo "[ERRO] $*"
    if [ -n "$VHD_PATH" ] && [ -e "$VHD_PATH" ]; then
        echo "O VHDX pode ter ficado incompleto: $VHD_PATH"
        echo "Apague-o antes de tentar de novo."
    fi
    exit 1
}

# ------------------------------------------------------------------
#  Dependencias
# ------------------------------------------------------------------
verificar() {
    FALTA=""
    for cmd in qemu-img qemu-nbd wimlib-imagex sgdisk sfdisk mkfs.vfat mkfs.ntfs partprobe; do
        command -v "$cmd" >/dev/null 2>&1 || FALTA="$FALTA $cmd"
    done
    python3 -c 'import hivex' 2>/dev/null || FALTA="$FALTA python3-hivex"
}

PACOTES="qemu-utils wimtools gdisk dosfstools ntfs-3g parted util-linux fdisk python3-hivex"
verificar
if [ -n "$FALTA" ]; then
    echo "Faltando:$FALTA"
    command -v apt-get >/dev/null 2>&1 || erro "Instale manualmente: $PACOTES"
    echo "Instalando (precisa de internet)..."
    apt-get update
    if ! apt-get install -y $PACOTES; then
        # wimtools fica no repositorio universe
        command -v add-apt-repository >/dev/null 2>&1 && add-apt-repository -y universe && apt-get update
        apt-get install -y $PACOTES || erro "A instalacao falhou. Veja a mensagem acima."
    fi
    verificar
    [ -n "$FALTA" ] && erro "Ainda faltando:$FALTA"
    echo "Programas instalados."
    echo
fi

# ------------------------------------------------------------------
#  Finalizar um VHDX que deu erro no 1o boot
# ------------------------------------------------------------------
echo "  [1] Criar um VHDX novo"
echo "  [2] Finalizar VHDX (depois que aparecer o erro no 1o boot)"
read -r -p "Digite 1 ou 2: " ACAO
if [ "$ACAO" = "2" ] || [ "$1" = "--corrigir" ]; then
    python3 -c 'import hivex' 2>/dev/null || { echo "Instale: apt install python3-hivex"; exit 1; }
    shopt -s nullglob
    V=("$ROOT_DIR"/*.vhdx)
    for i in "${!V[@]}"; do echo "  [$((i+1))] $(basename "${V[$i]}")"; done
    read -r -p "Numero do VHDX: " N
    [[ "$N" =~ ^[0-9]+$ ]] && [ "$N" -ge 1 ] && [ "$N" -le ${#V[@]} ] || { echo "Opcao invalida."; exit 1; }
    cp --sparse=always "${V[$((N-1))]}" "${V[$((N-1))]}.bak" || { echo "[ERRO] Sem espaco para a copia de seguranca."; exit 1; }
    WORK="$(mktemp -d /tmp/criarvhd.XXXXXX)"; MNT="$WORK/win"; ESP_MNT="$MNT"; mkdir -p "$MNT"
    modprobe nbd max_part=16 2>/dev/null
    for n in /sys/block/nbd*; do
        [ ! -e "$n/pid" ] && [ -b "/dev/$(basename "$n")" ] && { NBD="/dev/$(basename "$n")"; break; }
    done
    [ -z "$NBD" ] && erro "Nenhum /dev/nbdX livre."
    qemu-nbd --connect="$NBD" -f vhdx "${V[$((N-1))]}" || { NBD=""; erro "qemu-nbd falhou."; }
    sleep 1; partprobe "$NBD"; udevadm settle 2>/dev/null
    ACHOU=""
    for p in "$NBD"p*; do
        mount -t ntfs-3g "$p" "$MNT" 2>/dev/null || continue
        [ -d "$MNT/Windows/System32/config" ] && { ACHOU=1; break; }
        umount "$MNT"
    done
    [ -n "$ACHOU" ] || erro "Nao achei o Windows dentro do VHDX."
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
    echo "Terminado. Abra o VHDX pelo Ventoy. Usuario: Administrador, sem senha."
    exit 0
fi

# ------------------------------------------------------------------
# 1. Lista as ISOs
# ------------------------------------------------------------------
shopt -s nullglob nocaseglob
ISOS=("$ROOT_DIR"/*.iso)
shopt -u nocaseglob
if [ ${#ISOS[@]} -eq 0 ]; then
    echo "[ERRO] Nenhuma imagem .ISO encontrada em $ROOT_DIR/"
    exit 1
fi
for i in "${!ISOS[@]}"; do
    echo "  [$((i+1))] $(basename "${ISOS[$i]}")"
done
echo
read -r -p "Digite o NUMERO da ISO que deseja instalar: " ISO_NUM
if ! [[ "$ISO_NUM" =~ ^[0-9]+$ ]] || [ "$ISO_NUM" -lt 1 ] || [ "$ISO_NUM" -gt ${#ISOS[@]} ]; then
    echo "[ERRO] Opcao invalida."
    exit 1
fi
ISO_PATH="${ISOS[$((ISO_NUM-1))]}"
ISO_NAME="$(basename "$ISO_PATH")"

# ------------------------------------------------------------------
# 2. Modo de boot
# ------------------------------------------------------------------
echo
echo "===================================================================="
echo "  ESCOLHA O TIPO DE PARTICAO / MODO DE BOOT:"
echo "  [1] UEFI / GPT   (Recomendado para PCs modernos)"
echo "  [2] Legacy / MBR (Para PCs antigos sem UEFI)"
echo "===================================================================="
read -r -p "Digite 1 para UEFI/GPT ou 2 para Legacy/MBR: " BOOT_MODE
if [ "$BOOT_MODE" != "1" ] && [ "$BOOT_MODE" != "2" ]; then
    echo "[ERRO] Escolha invalida. Digite apenas 1 ou 2."
    exit 1
fi

# ------------------------------------------------------------------
# 3. Nome e tamanho do VHDX
# ------------------------------------------------------------------
echo
read -r -p "Nome do arquivo VHDX (Enter para 'Windows.vhdx'): " VHD_NAME
[ -z "$VHD_NAME" ] && VHD_NAME="Windows.vhdx"
case "${VHD_NAME,,}" in
    *.vhdx) ;;
    *) VHD_NAME="$VHD_NAME.vhdx" ;;
esac
VHD_PATH="$ROOT_DIR/$VHD_NAME"
if [ -e "$VHD_PATH" ]; then
    VHD_PATH_TMP="$VHD_PATH"
    VHD_PATH=""   # nao apagar nada que ja existia
    echo "[ERRO] O arquivo \"$VHD_PATH_TMP\" ja existe."
    exit 1
fi

read -r -p "Tamanho em GB (Enter para 40 GB): " TAMANHO_GB
[ -z "$TAMANHO_GB" ] && TAMANHO_GB=40
if ! [[ "$TAMANHO_GB" =~ ^[0-9]+$ ]] || [ "$TAMANHO_GB" -lt 12 ]; then
    VHD_PATH=""
    echo "[ERRO] Tamanho invalido. Use um numero de GB igual ou maior que 12."
    exit 1
fi

echo
echo "  TIPO DO VHDX:"
echo "  [1] Fixo      (mais estavel, demora varios minutos para criar)"
echo "  [2] Dinamico  (cria na hora e ocupa pouco espaco, cresce com o uso)"
read -r -p "Digite 1 ou 2 (Enter para 1 - Fixo): " VHD_TIPO
SUBFORMAT="fixed"
VHD_TIPO_NOME="fixo"
if [ "$VHD_TIPO" = "2" ]; then
    SUBFORMAT="dynamic"
    VHD_TIPO_NOME="dinamico"
fi

WORK="$(mktemp -d /tmp/criarvhd.XXXXXX)"

# ------------------------------------------------------------------
# 4. Abre a ISO (mount loop; se falhar, extrai com 7z)
# ------------------------------------------------------------------
echo
echo "[1/5] Abrindo a ISO \"$ISO_NAME\"..."
WIM_FILE=""
ISO_MNT="$WORK/iso"
mkdir -p "$ISO_MNT"
if mount -o loop,ro "$ISO_PATH" "$ISO_MNT" 2>/dev/null; then
    echo "  [mount] ISO montada em $ISO_MNT"
    for f in install.wim install.esd; do
        # ignora maiusculas/minusculas
        found="$(find "$ISO_MNT/sources" -maxdepth 1 -iname "$f" 2>/dev/null | head -n1)"
        if [ -n "$found" ]; then WIM_FILE="$found"; break; fi
    done
else
    ISO_MNT=""
    echo "  [mount] falhou, tentando 7z..."
    SEVENZ="$(command -v 7z || command -v 7zz || command -v 7za)"
    [ -z "$SEVENZ" ] && erro "Nao consegui montar a ISO e o 7z nao foi encontrado."
    ISO_EXTRACT="$ROOT_DIR/_iso_tmp"
    mkdir -p "$ISO_EXTRACT"
    echo "  [7z] extraindo install.wim/esd para $ISO_EXTRACT (pode demorar)"
    "$SEVENZ" e "$ISO_PATH" sources/install.wim sources/install.esd -o"$ISO_EXTRACT" -y >/dev/null
    for f in install.wim install.esd; do
        [ -f "$ISO_EXTRACT/$f" ] && WIM_FILE="$ISO_EXTRACT/$f" && break
    done
fi
[ -z "$WIM_FILE" ] && erro "install.wim ou install.esd nao encontrado."
echo "Imagem: $WIM_FILE"

# ------------------------------------------------------------------
# 5. Edicoes
# ------------------------------------------------------------------
echo
echo "===================================================================="
echo "  EDICOES DISPONIVEIS NA ISO (anote o numero do Index):"
echo "===================================================================="
wimlib-imagex info "$WIM_FILE" | grep -E '^(Index|Name|Description|Edition ID)'
echo
read -r -p "Digite o numero do INDEX da edicao desejada (Enter para 1): " INDEX
[ -z "$INDEX" ] && INDEX=1
[[ "$INDEX" =~ ^[0-9]+$ ]] || erro "Index invalido."

# ------------------------------------------------------------------
# 6. Cria o VHDX e conecta via NBD (so esse disco sera mexido)
# ------------------------------------------------------------------
echo
echo "[2/5] Criando $VHD_NAME ($TAMANHO_GB GB $VHD_TIPO_NOME)"
[ "$SUBFORMAT" = "fixed" ] && echo "AVISO: disco FIXO demora varios minutos. Aguarde."

qemu-img create -f vhdx -o subformat=$SUBFORMAT "$VHD_PATH" "${TAMANHO_GB}G" || erro "qemu-img falhou."

modprobe nbd max_part=16 2>/dev/null
for n in /sys/block/nbd*; do
    dev="/dev/$(basename "$n")"
    # nbd livre = sem arquivo "pid"
    if [ ! -e "$n/pid" ] && [ -b "$dev" ]; then
        NBD="$dev"
        break
    fi
done
[ -z "$NBD" ] && erro "Nenhum /dev/nbdX livre (modulo nbd carregado?)."

qemu-nbd --connect="$NBD" -f vhdx "$VHD_PATH" || { NBD=""; erro "qemu-nbd falhou."; }
sleep 1
echo "O VHDX virou $NBD. So esse disco sera particionado."

# Seguranca: confere que o tamanho bate com o VHDX
TAM_DEV=$(blockdev --getsize64 "$NBD")
TAM_ESP=$(( TAMANHO_GB * 1024 * 1024 * 1024 ))
if [ "$TAM_DEV" -ne "$TAM_ESP" ]; then
    erro "O tamanho de $NBD ($TAM_DEV) nao bate com o VHDX criado. Por seguranca, nada foi formatado."
fi

# ------------------------------------------------------------------
# 7. Particiona e formata
# ------------------------------------------------------------------
if [ "$BOOT_MODE" = "1" ]; then
    sgdisk -Z "$NBD" >/dev/null 2>&1
    sgdisk -n1:0:+100M -t1:ef00 -c1:"System" \
           -n2:0:+16M  -t2:0c01 -c2:"Microsoft reserved" \
           -n3:0:0     -t3:0700 -c3:"Windows_VHD" "$NBD" || erro "sgdisk falhou."
    ESP_PART="${NBD}p1"
    WIN_PART="${NBD}p3"
else
    echo 'type=7, bootable' | sfdisk --label dos "$NBD" || erro "sfdisk falhou."
    WIN_PART="${NBD}p1"
fi

partprobe "$NBD" 2>/dev/null
udevadm settle 2>/dev/null
for i in 1 2 3 4 5 6 7 8 9 10; do
    [ -b "$WIN_PART" ] && break
    sleep 1
done
[ -b "$WIN_PART" ] || erro "A particao $WIN_PART nao apareceu."

if [ "$BOOT_MODE" = "1" ]; then
    mkfs.vfat -F32 -n System "$ESP_PART" >/dev/null || erro "Falha ao formatar a particao EFI."
fi
mkfs.ntfs -f -L Windows_VHD "$WIN_PART" >/dev/null || erro "Falha ao formatar a particao NTFS."

# ------------------------------------------------------------------
# 8. Aplica a imagem (wimlib grava direto no NTFS, preservando ACLs)
# ------------------------------------------------------------------
echo
echo "[3/5] Instalando o Windows (Index $INDEX) em $WIN_PART ..."
if ! wimlib-imagex apply "$WIM_FILE" "$INDEX" "$WIN_PART"; then
    echo "[AVISO] Aplicacao direta no NTFS falhou. Tentando via ntfs-3g montado..."
    WIN_MNT="$WORK/win"
    mkdir -p "$WIN_MNT"
    mount -t ntfs-3g -o windows_names "$WIN_PART" "$WIN_MNT" || erro "Nao consegui montar a particao NTFS."
    wimlib-imagex apply "$WIM_FILE" "$INDEX" "$WIN_MNT"
    RC=$?
    umount "$WIN_MNT"
    [ $RC -ne 0 ] && erro "O wimlib encontrou um erro ao aplicar a imagem."
fi


# 8b. Tira a etapa do BCD do Specialize (falha 0xC000000F no Ventoy)
mkdir -p "$WORK/fix"; ESP_MNT="$WORK/fix"
mount -t ntfs-3g "$WIN_PART" "$WORK/fix" || erro "Nao consegui montar o NTFS."
XML="$(find "$WORK/fix" -ipath '*/Windows/System32/Sysprep/ActionFiles/Specialize.xml' | head -n1)"
[ -n "$XML" ] || erro "Specialize.xml nao encontrado."
perl -0777 -pi -e 's{<([\w:]+)\b[^<>]*Sysprep_Online_Specialize_Bcd[^<>]*?(?:/>|>.*?</\1>)}{}gs' "$XML"
grep -q Sysprep_Online_Specialize_Bcd "$XML" && erro "Nao consegui tirar a etapa do BCD."
umount "$WORK/fix"

# ------------------------------------------------------------------
# 9. Bootloader
# ------------------------------------------------------------------
echo
echo "[4/5] Bootloader..."
echo "  No Linux nao existe o bcdboot, entao o BCD NAO foi criado aqui."
echo "  Com o Ventoy (modo VHD) ele monta o proprio BCD, entao pode funcionar assim."
echo "  Para boot independente: anexe o VHDX no Windows/WinPE e rode:"
if [ "$BOOT_MODE" = "1" ]; then
    echo "    bcdboot X:\\Windows /s Y: /f UEFI    (X: = Windows_VHD, Y: = System)"
else
    echo "    bcdboot X:\\Windows /s X: /f BIOS    (X: = Windows_VHD)"
fi

# ------------------------------------------------------------------
# 10. Finaliza
# ------------------------------------------------------------------
echo
echo "[5/5] Finalizando e desconectando o disco virtual..."
cleanup
trap pausa EXIT

echo
echo "===================================================================="
echo "  INSTALACAO DO WINDOWS NO VHDX CONCLUIDA."
echo "  Reinicie o PC, abra o Ventoy e selecione: $VHD_NAME"
echo "  1) Ligue pelo VHDX e espere aparecer o erro."
echo "  2) Depois abra este script de novo e escolha a opcao 2."
echo "  Usuario: Administrador, sem senha."
echo "===================================================================="
