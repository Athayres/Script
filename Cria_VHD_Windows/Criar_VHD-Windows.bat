@echo off
setlocal DisableDelayedExpansion
title Instalador Universal Windows VHDX - WinPE / Ventoy
color 0B

set "ROOT_DIR=%~d0"
set "ISO_DRIVE="
set "ISO_MOUNTED="
set "ISO_PS="
set "ISO_EXTRACT="
set "VHD_ATTACHED="
set "IMDISK="

echo ====================================================================
echo   INSTALADOR UNIVERSAL DE WINDOWS EM VHDX (WINPE / VENTOY)
echo   Raiz do HD Externo: %ROOT_DIR%\
echo ====================================================================
echo.

:: 0. Menu
echo   [1] Criar um VHDX novo
echo   [2] Finalizar VHDX (depois que aparecer o erro no 1o boot)
set "ACAO="
set /p "ACAO=Digite 1 ou 2: "
if "%ACAO%"=="2" goto :FINALIZAR

:: 1. Lista as ISOs da raiz do HD
set "COUNT=0"
for %%F in ("%ROOT_DIR%\*.iso") do (
    set /a COUNT+=1
    setlocal EnableDelayedExpansion
    for %%C in (!COUNT!) do (
        endlocal
        set "ISO_%%C=%%~nxF"
        echo   [%%C] %%~nxF
    )
)

if %COUNT%==0 (
    echo [ERRO] Nenhuma imagem .ISO encontrada na raiz ^(%ROOT_DIR%\^)
    pause
    exit /b 1
)

echo.
set "ISO_NUM="
set /p "ISO_NUM=Digite o NUMERO da ISO que deseja instalar: "
set "ISO_NAME="
setlocal EnableDelayedExpansion
set "ISO_NAME=!ISO_%ISO_NUM%!"
endlocal & set "ISO_NAME=%ISO_NAME%"
if not defined ISO_NAME (
    echo [ERRO] Opcao invalida.
    pause
    exit /b 1
)
set "ISO_PATH=%ROOT_DIR%\%ISO_NAME%"

:: 2. Modo de boot
echo.
echo ====================================================================
echo   ESCOLHA O TIPO DE PARTICAO / MODO DE BOOT:
echo   [1] UEFI / GPT   (Recomendado para PCs modernos)
echo   [2] Legacy / MBR (Para PCs antigos sem UEFI)
echo ====================================================================
set "BOOT_MODE="
set /p "BOOT_MODE=Digite 1 para UEFI/GPT ou 2 para Legacy/MBR: "
if not "%BOOT_MODE%"=="1" if not "%BOOT_MODE%"=="2" (
    echo [ERRO] Escolha invalida. Digite apenas 1 ou 2.
    pause
    exit /b 1
)

:: 3. Nome e tamanho do VHDX
echo.
set "VHD_NAME="
set /p "VHD_NAME=Nome do arquivo VHDX (Enter para 'Windows.vhdx'): "
if not defined VHD_NAME set "VHD_NAME=Windows.vhdx"
if /i not "%VHD_NAME:~-5%"==".vhdx" set "VHD_NAME=%VHD_NAME%.vhdx"
set "VHD_PATH=%ROOT_DIR%\%VHD_NAME%"

if exist "%VHD_PATH%" (
    echo [ERRO] O arquivo "%VHD_PATH%" ja existe.
    pause
    exit /b 1
)

set "TAMANHO_GB="
set /p "TAMANHO_GB=Tamanho em GB (Enter para 40 GB): "
if not defined TAMANHO_GB set "TAMANHO_GB=40"
set /a "TAMANHO_MB=%TAMANHO_GB% * 1024" 2>nul
if %TAMANHO_MB% LSS 20480 (
    echo [ERRO] Tamanho invalido. Use um numero de GB igual ou maior que 20.
    pause
    exit /b 1
)

echo.
echo   TIPO DO VHDX:
echo   [1] Fixo      (mais estavel, demora varios minutos para criar)
echo   [2] Dinamico  (cria na hora e ocupa pouco espaco, cresce com o uso)
set "VHD_TIPO="
set /p "VHD_TIPO=Digite 1 ou 2 (Enter para 1 - Fixo): "
set "VHD_TYPE=fixed"
set "VHD_TIPO_NOME=fixo"
if "%VHD_TIPO%"=="2" set "VHD_TYPE=expandable"
if "%VHD_TIPO%"=="2" set "VHD_TIPO_NOME=dinamico"

:: 4. Abre a ISO (tenta ImDisk, depois PowerShell, depois extrai com 7-Zip)
echo.
echo [1/5] Abrindo a ISO "%ISO_NAME%"...
set "WIM_FILE="
set "IMD_FAIL="

call :MONTA_IMDISK
if not defined ISO_DRIVE call :MONTA_POWERSHELL
if not defined ISO_DRIVE call :EXTRAI_7ZIP

if defined WIM_FILE goto :TEM_WIM

if not defined ISO_DRIVE (
    echo.
    echo [AVISO] Nao foi possivel montar automaticamente.
    echo         Monte a ISO com botao direito ^> ImDisk Virtual Disk ^(tipo CD-ROM^).
    set /p "ISO_DRIVE=Digite apenas a LETRA da ISO montada (ex: Y): "
)
if not defined ISO_DRIVE goto :FIM_ERRO
set "ISO_DRIVE=%ISO_DRIVE:~0,1%"
echo ISO montada na unidade %ISO_DRIVE%:

:: 5. install.wim ou install.esd
set "WIM_FILE=%ISO_DRIVE%:\sources\install.wim"
if not exist "%WIM_FILE%" set "WIM_FILE=%ISO_DRIVE%:\sources\install.esd"

:TEM_WIM
if not exist "%WIM_FILE%" (
    echo [ERRO] install.wim ou install.esd nao encontrado.
    goto :FIM_ERRO
)
echo Imagem: %WIM_FILE%

:: 6. Edicoes
echo.
echo ====================================================================
echo   EDICOES DISPONIVEIS NA ISO (anote o numero do Index):
echo ====================================================================
dism /Get-WimInfo /WimFile:"%WIM_FILE%"
echo.
set "INDEX="
set /p "INDEX=Digite o numero do INDEX da edicao desejada (Enter para 1): "
if not defined INDEX set "INDEX=1"

:: 7. Letras livres
set "EFI_DRV="
set "WIN_DRV="
for %%L in (W V U T R Q P O N M L K J I H G) do (
    if not exist "%%L:\" (
        if not defined WIN_DRV (
            set "WIN_DRV=%%L"
        ) else if not defined EFI_DRV (
            set "EFI_DRV=%%L"
        )
    )
)

:: 8. Cria o VHDX e descobre QUAL disco ele virou (seguranca: so mexe nesse disco)
echo.
echo [2/5] Criando %VHD_NAME% (%TAMANHO_GB% GB %VHD_TIPO_NOME%) em %WIN_DRV%: / %EFI_DRV%:
if "%VHD_TYPE%"=="fixed" echo AVISO: disco FIXO demora varios minutos sem mexer a tela. Aguarde.

(
echo create vdisk file="%VHD_PATH%" maximum=%TAMANHO_MB% type=%VHD_TYPE%
echo select vdisk file="%VHD_PATH%"
echo attach vdisk
echo detail vdisk
) > "%TEMP%\dp_create.txt"

set "VHD_ATTACHED=1"
diskpart /s "%TEMP%\dp_create.txt" > "%TEMP%\dp_create.out"
type "%TEMP%\dp_create.out"
del "%TEMP%\dp_create.txt" >nul 2>&1

set "VDISK_NUM="
for /f "tokens=2 delims=:" %%A in ('findstr /i /c:"disk#" "%TEMP%\dp_create.out"') do set "VDISK_NUM=%%A"
del "%TEMP%\dp_create.out" >nul 2>&1
if defined VDISK_NUM set "VDISK_NUM=%VDISK_NUM: =%"
set "VDISK_OK="
if defined VDISK_NUM (echo %VDISK_NUM%| findstr /r "^[0-9][0-9]*$" >nul && set "VDISK_OK=1")
if not defined VDISK_OK (
    echo [ERRO] Nao consegui descobrir qual disco e o VHDX. Por seguranca, nada foi formatado.
    goto :FIM_ERRO
)
echo O VHDX virou o Disco %VDISK_NUM%. So esse disco sera particionado.

if "%BOOT_MODE%"=="1" (
    (
    echo select disk %VDISK_NUM%
    echo convert gpt
    echo create partition efi size=100
    echo format quick fs=fat32 label="System"
    echo assign letter=%EFI_DRV%
    echo create partition msr size=16
    echo create partition primary
    echo format quick fs=ntfs label="Windows_VHD"
    echo assign letter=%WIN_DRV%
    ) > "%TEMP%\dp_vhd.txt"
) else (
    (
    echo select disk %VDISK_NUM%
    echo convert mbr
    echo create partition primary
    echo format quick fs=ntfs label="Windows_VHD"
    echo active
    echo assign letter=%WIN_DRV%
    ) > "%TEMP%\dp_vhd.txt"
)

diskpart /s "%TEMP%\dp_vhd.txt"
del "%TEMP%\dp_vhd.txt" >nul 2>&1

if not exist "%WIN_DRV%:\" (
    echo [ERRO] Falha ao montar a particao do VHDX na letra %WIN_DRV%:
    goto :FIM_ERRO
)

:: 9. Aplica a imagem
echo.
echo [3/5] Instalando o Windows (Index %INDEX%) em %WIN_DRV%:\ ...
dism /Apply-Image /ImageFile:"%WIM_FILE%" /Index:%INDEX% /ApplyDir:%WIN_DRV%:\
if errorlevel 1 (
    echo [ERRO] O DISM encontrou um erro ao aplicar a imagem.
    goto :FIM_ERRO
)

:: 9b. Tira a etapa do BCD do Specialize (falha 0xC000000F no Ventoy)
set "XML=%WIN_DRV%:\Windows\System32\Sysprep\ActionFiles\Specialize.xml"
takeown /f "%XML%" >nul
icacls "%XML%" /grant *S-1-5-18:F *S-1-5-32-544:F >nul
powershell -NoProfile -Command "$f='%XML%'; $t=[IO.File]::ReadAllText($f); $n=[regex]::Replace($t,'(?s)<([\w:]+)\b[^<>]*Sysprep_Online_Specialize_Bcd[^<>]*?(?:/>|>.*?</\1>)',''); if($n -eq $t){exit 1}; [IO.File]::WriteAllText($f,$n)"
if errorlevel 1 (
    echo [ERRO] Nao consegui tirar a etapa do BCD. Precisa de PowerShell no WinPE.
    goto :FIM_ERRO
)

:: 10. Bootloader
echo.
echo [4/5] Configurando o Bootloader...
if "%BOOT_MODE%"=="1" (
    bcdboot %WIN_DRV%:\Windows /s %EFI_DRV%: /f UEFI
) else (
    bcdboot %WIN_DRV%:\Windows /s %WIN_DRV%: /f BIOS
)
if errorlevel 1 (
    echo [ERRO] O bcdboot falhou.
    goto :FIM_ERRO
)

:: 11. Finaliza
echo.
echo [5/5] Finalizando e desmontando discos virtuais...
call :CLEANUP

echo.
echo ====================================================================
echo   TUDO PRONTO. INSTALACAO CONCLUIDA COM SUCESSO.
echo   Reinicie o PC, abra o Ventoy e selecione: %VHD_NAME%
echo ====================================================================
pause
exit /b 0

:FIM_ERRO
call :CLEANUP
echo.
echo O VHDX pode ter ficado incompleto: %VHD_PATH%
echo Apague-o antes de tentar de novo.
pause
exit /b 1

:CLEANUP
if defined VHD_ATTACHED (
    (
    echo select vdisk file="%VHD_PATH%"
    echo detach vdisk
    ) > "%TEMP%\dp_detach.txt"
    diskpart /s "%TEMP%\dp_detach.txt" >nul 2>&1
    del "%TEMP%\dp_detach.txt" >nul 2>&1
    set "VHD_ATTACHED="
)
if defined ISO_MOUNTED (
    "%IMDISK%" -D -m %ISO_DRIVE%: >nul 2>&1
    set "ISO_MOUNTED="
)
if defined ISO_PS (
    powershell -NoProfile -Command "Dismount-DiskImage -ImagePath '%ISO_PATH%'" >nul 2>&1
    set "ISO_PS="
)
if defined ISO_EXTRACT (
    rmdir /s /q "%ROOT_DIR%\_iso_tmp" >nul 2>&1
    set "ISO_EXTRACT="
)
exit /b 0

:: ------------------------------------------------------------------
::  Metodo 1: ImDisk (como CD-ROM, senao o Windows nao le o ISO)
:: ------------------------------------------------------------------
:MONTA_IMDISK
set "IMDISK="
where imdisk.exe >nul 2>&1 && set "IMDISK=imdisk.exe"
if not defined IMDISK if exist "%SystemRoot%\System32\imdisk.exe" set "IMDISK=%SystemRoot%\System32\imdisk.exe"
if not defined IMDISK (
    echo   [ImDisk] nao encontrado.
    exit /b 1
)
echo   [ImDisk] iniciando o driver...
sc start imdisk >nul 2>&1
net start imdsksvc >nul 2>&1
for %%L in (Z Y V U T R Q P O N M) do if not defined ISO_DRIVE if not defined IMD_FAIL call :TENTA_IMDISK %%L
exit /b 0

:TENTA_IMDISK
if exist "%1:\" exit /b 0
echo   [ImDisk] montando em %1: ...
"%IMDISK%" -a -t file -f "%ISO_PATH%" -o ro,cd -m %1:
if errorlevel 1 (
    echo   [ImDisk] falhou ao criar o dispositivo.
    set "IMD_FAIL=1"
    exit /b 1
)
set "ESPERA=0"
:ESPERA_IMD
if exist "%1:\sources\" goto :IMD_OK
set /a ESPERA+=1
if %ESPERA% GEQ 10 goto :IMD_TIMEOUT
ping -n 2 127.0.0.1 >nul
goto :ESPERA_IMD
:IMD_OK
set "ISO_DRIVE=%1"
set "ISO_MOUNTED=1"
echo   [ImDisk] ISO montada em %1:
exit /b 0
:IMD_TIMEOUT
echo   [ImDisk] montou, mas nao achei a pasta sources em %1: - desmontando.
"%IMDISK%" -D -m %1:
set "IMD_FAIL=1"
exit /b 1

:: ------------------------------------------------------------------
::  Metodo 2: PowerShell Mount-DiskImage (se existir no WinPE)
:: ------------------------------------------------------------------
:MONTA_POWERSHELL
where powershell >nul 2>&1
if errorlevel 1 exit /b 1
echo   [PowerShell] tentando Mount-DiskImage...
set "PSLETRA="
for /f %%D in ('powershell -NoProfile -Command "try{Mount-DiskImage -ImagePath '%ISO_PATH%' -ErrorAction Stop|Out-Null;(Get-DiskImage -ImagePath '%ISO_PATH%'|Get-Volume).DriveLetter}catch{}" 2^>nul') do set "PSLETRA=%%D"
if not defined PSLETRA exit /b 1
if not exist "%PSLETRA%:\sources\" exit /b 1
set "ISO_DRIVE=%PSLETRA%"
set "ISO_PS=1"
echo   [PowerShell] ISO montada em %ISO_DRIVE%:
exit /b 0

:: ------------------------------------------------------------------
::  Metodo 3: 7-Zip extrai so o install.wim/esd para o HD externo
:: ------------------------------------------------------------------
:EXTRAI_7ZIP
set "SEVENZ="
where 7z.exe >nul 2>&1 && set "SEVENZ=7z.exe"
for %%P in ("%SystemDrive%\Program Files\7-Zip\7z.exe" "%ProgramFiles%\7-Zip\7z.exe" "X:\Program Files\7-Zip\7z.exe" "%ROOT_DIR%\7z.exe") do if not defined SEVENZ if exist %%P set "SEVENZ=%%~P"
if not defined SEVENZ (
    echo   [7-Zip] nao encontrado.
    exit /b 1
)
set "TMP_EXTRACT=%ROOT_DIR%\_iso_tmp"
mkdir "%TMP_EXTRACT%" >nul 2>&1
set "ISO_EXTRACT=1"
echo   [7-Zip] extraindo install.wim/esd para %TMP_EXTRACT%
echo           Copia alguns GB, pode demorar. Aguarde.
"%SEVENZ%" e "%ISO_PATH%" sources\install.wim sources\install.esd -o"%TMP_EXTRACT%" -y
if exist "%TMP_EXTRACT%\install.wim" set "WIM_FILE=%TMP_EXTRACT%\install.wim"
if not defined WIM_FILE if exist "%TMP_EXTRACT%\install.esd" set "WIM_FILE=%TMP_EXTRACT%\install.esd"
if not defined WIM_FILE exit /b 1
exit /b 0

:: ------------------------------------------------------------------
::  Finalizar VHDX que deu erro no 1o boot
:: ------------------------------------------------------------------
:FINALIZAR
setlocal EnableDelayedExpansion
set N=0
for %%F in ("%ROOT_DIR%\*.vhdx") do (
    set /a N+=1
    set "V!N!=%%~fF"
    echo   [!N!] %%~nxF
)
set "E="
set /p "E=Numero do VHDX: "
set "VHD=!V%E%!"
if not defined VHD echo Opcao invalida. & pause & exit /b 1

set "ANTES="
for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%L:\ set "ANTES=!ANTES!%%L"
(echo select vdisk file="!VHD!"
echo attach vdisk) > "%TEMP%\a.txt"
diskpart /s "%TEMP%\a.txt"
ping -n 6 127.0.0.1 >nul
set "W="
for %%L in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do (
    if "!ANTES:%%L=!"=="!ANTES!" if exist %%L:\Windows\System32\config\SAM set "W=%%L"
)
if not defined W echo Nao achei o Windows do VHDX. & goto :F_SOLTA

reg load HKLM\VHDSYS "!W!:\Windows\System32\config\SYSTEM"
if errorlevel 1 echo Nao consegui abrir o SYSTEM. & goto :F_SOLTA
reg load HKLM\VHDSAM "!W!:\Windows\System32\config\SAM"
if errorlevel 1 echo Nao consegui abrir o SAM. & reg unload HKLM\VHDSYS & goto :F_SOLTA

:: ativa o Administrador (byte 0x38 do valor F)
set "K=HKLM\VHDSAM\SAM\Domains\Account\Users\000001F4"
set "F="
for /f "tokens=3" %%A in ('reg query "!K!" /v F ^| findstr REG_BINARY') do set "F=%%A"
if not defined F echo Conta Administrador nao encontrada. & goto :F_FECHA
set "LO=!F:~113,1!"
for %%P in (1:0 3:2 5:4 7:6 9:8 B:A D:C F:E) do for /f "tokens=1,2 delims=:" %%a in ("%%P") do if /i "!F:~113,1!"=="%%a" set "LO=%%b"
reg add "!K!" /v F /t REG_BINARY /d !F:~0,113!!LO!!F:~114! /f

:: sai do modo de instalacao
for %%V in (SetupType SystemSetupInProgress OOBEInProgress SetupPhase) do reg add HKLM\VHDSYS\Setup /v %%V /t REG_DWORD /d 0 /f
reg add HKLM\VHDSYS\Setup /v CmdLine /t REG_SZ /d "" /f
echo Terminado. Abra o VHDX pelo Ventoy. Usuario: Administrador, sem senha.

:F_FECHA
reg unload HKLM\VHDSAM
reg unload HKLM\VHDSYS
:F_SOLTA
(echo select vdisk file="!VHD!"
echo detach vdisk) > "%TEMP%\a.txt"
diskpart /s "%TEMP%\a.txt"
del "%TEMP%\a.txt" >nul 2>&1
pause
exit /b 0
