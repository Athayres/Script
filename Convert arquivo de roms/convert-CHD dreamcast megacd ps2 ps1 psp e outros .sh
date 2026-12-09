#!/bin/bash

#################################################################
# Script:       convert-CHD.sh
# Descrição:    Converte arquivos .gdi .cue .iso para (.chd)
# Autor:        Athayres Oliveira Miranda
# Data:         19/02/2026
# Versão:       1.0
#################################################################


# Diretório base (padrão é o atual)
TARGET_DIR="${1:-.}"

# Encontra arquivos .cue, .gdi, .iso e converte para .chd (case insensitive)
find "$TARGET_DIR" -type f \( -iname "*.cue" -o -iname "*.iso" -o -iname "*.gdi" \) | while read -r file; do
   

echo "--------------------------------------------------------------"

    nome_file=$(basename "$file")
    echo "Processando: $nome_file"


    # Define o nome do arquivo de saída CHD
    chd_file="${file%.*}.chd"
    
    # Verifica se o CHD já existe
    if [ -f "$chd_file" ]; then
        echo "CHD já existe, pulando: $chd_file"
        continue
    fi

    
    # Executa chdman. 
    # Use 'createcd' para PS1/CDs e 'createdvd' para PS2/PSP
    # O "|| true" é usado para não parar o loop se um arquivo falhar
    
    if [[ "$file" == *.gdi ]]; then
        chdman createcd -i "$file" -o "$chd_file"
        
    elif [[ "$file" == *.iso ]]; then          
        chdman createdvd -i "$file" -o "$chd_file" -c zstd 
       
    else
        chdman createcd -i "$file" -o "$chd_file" 
    fi

      
        chdman verify -i "$chd_file" 
    
    # Tratamento de erro: Verifica se o arquivo .chd foi criado    
    if [ $? -eq 0 ]; then

        nome_chd_file=$(basename "$chd_file")
        echo "Sucesso: $nome_chd_file criado."

      # Opcional: Apagar originais (descomente com cuidado)
              
      # Remove os arquivos .bin associados ao .cue    
        parent_dir=$(dirname "$(readlink -f "$file")")
        [[ "$file" == *.cue ]] && grep -oP "(?<=FILE \").*?(?=\" BINARY)" "$file" | xargs -I {} rm "$parent_dir/{}"
       
      # Remove os arquivos .bin .raw associados ao .gdi
        parent_dir=$(dirname "$(readlink -f "$file")")
        [[ "$file" == *.gdi ]] && cut -d '"' -f2 "$file" | while read -r f_bin; do rm -f "$parent_dir/$f_bin"; done
       
       
      # echo "Removendo originais..."
         rm "$file"

    else
        echo "ERRO ao converter: $file" >> ERRO_CHD.log
        echo "========================" >> ERRO_CHD.log
        # Remove arquivo chd corrompido se a conversão falhar
        [ -f "$chd_file" ] && rm "$chd_file"
    fi
done

echo "--------------------------------------------------------------"
echo "Processo finalizado."