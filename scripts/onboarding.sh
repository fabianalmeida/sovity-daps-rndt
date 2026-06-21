#!/bin/bash
#===============================================================================
# RNDT DAPS Onboarding Script
# Registra novos participantes na RNDT com validação de CNPJ e certificado
# Suporta autenticação mTLS para HTTPS
#===============================================================================

set -euo pipefail

# Configurações
KEYCLOAK_URL="${KEYCLOAK_URL:-https://daps.rndt.gov.br}"
REALM="${REALM:-RNDT-DAPS}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-}"
ADMIN_CERT="${ADMIN_CERT:-}" # Certificado do admin para mTLS (opcional)
ADMIN_KEY="${ADMIN_KEY:-}"   # Chave privada do admin para mTLS (opcional)
MODE="${MODE:-dev}"          # "dev" (client-secret), "mtls" (client-x509) ou "icpbr" (client-x509 com SAN OID)

# Cores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Função auxiliar para fazer requisições HTTP/HTTPS com mTLS
curl_with_mtls() {
    local method="$1"
    local url="$2"
    local data="${3:-}"
    local extra_headers="${4:-}"
    
    local curl_args=(-s -k -X "$method")
    
    # Se for HTTPS e temos certificado/chave, usa mTLS
    if [[ "$url" == https://* ]]; then
        if [[ -n "$ADMIN_CERT" && -f "$ADMIN_CERT" && -n "$ADMIN_KEY" && -f "$ADMIN_KEY" ]]; then
            curl_args+=(--cert "$ADMIN_CERT" --key "$ADMIN_KEY")
        fi
    fi
    
    # Adiciona headers extras se fornecidos
    if [[ -n "$extra_headers" ]]; then
        # Dividir headers por espaço (assumindo formato: "-H 'Header: value' -H 'Header2: value2'")
        eval "curl_args+=($extra_headers)"
    fi
    
    # Adiciona dados se fornecidos
    if [[ -n "$data" ]]; then
        curl_args+=(--data "$data")
    fi
    
    # Adiciona URL
    curl_args+=("$url")
    
    # Executa curl com array de argumentos (mais seguro que eval)
    curl "${curl_args[@]}"
}

# Função: validar CNPJ (algoritmo dos dígitos verificadores)
validate_cnpj() {
    local cnpj="$1"
    cnpj=$(echo "$cnpj" | tr -d '[:punct:][:space:]')

    if [[ ${#cnpj} -ne 14 ]]; then
        echo -e "${RED}ERRO: CNPJ deve ter 14 dígitos${NC}"
        return 1
    fi

    # Algoritmo de validação dos dígitos verificadores
    local weights1=(5 4 3 2 9 8 7 6 5 4 3 2)
    local weights2=(6 5 4 3 2 9 8 7 6 5 4 3 2)

    local sum=0
    for i in {0..11}; do
        sum=$((sum + ${cnpj:$i:1} * ${weights1[$i]}))
    done
    local dig1=$((11 - (sum % 11)))
    [[ $dig1 -ge 10 ]] && dig1=0

    sum=0
    for i in {0..12}; do
        sum=$((sum + ${cnpj:$i:1} * ${weights2[$i]}))
    done
    local dig2=$((11 - (sum % 11)))
    [[ $dig2 -ge 10 ]] && dig2=0

    if [[ "${cnpj:12:1}" != "$dig1" ]] || [[ "${cnpj:13:1}" != "$dig2" ]]; then
        echo -e "${RED}ERRO: CNPJ inválido (dígitos verificadores incorretos)${NC}"
        return 1
    fi

    echo "$cnpj"
}

# Função: extrair CNPJ do certificado
extract_cnpj_from_cert() {
    local cert_file="$1"

    if [[ ! -f "$cert_file" ]]; then
        echo -e "${RED}ERRO: Certificado não encontrado: $cert_file${NC}"
        return 1
    fi

    # Tentar extrair do Subject DN
    local subject=$(openssl x509 -in "$cert_file" -noout -subject -nameopt RFC2253 2>/dev/null || echo "")
    local cnpj=$(echo "$subject" | grep -oP 'OU=CNPJ:\s*\K[0-9]{2}\.[0-9]{3}\.[0-9]{3}/[0-9]{4}-[0-9]{2}' || echo "")

    if [[ -z "$cnpj" ]]; then
        # Tentar extrair do Subject Alternative Name (OID 2.16.76.1.3.3)
        local san=$(openssl x509 -in "$cert_file" -noout -text 2>/dev/null | grep -A1 "2.16.76.1.3.3" || echo "")
        cnpj=$(echo "$san" | grep -oP '[0-9]{14}' || echo "")
    fi

    if [[ -z "$cnpj" ]]; then
        echo -e "${RED}ERRO: Não foi possível extrair o CNPJ do certificado${NC}"
        return 1
    fi

    echo "$cnpj"
}

# Função: criar cliente no Keycloak
create_participant() {
    local cnpj="$1"
    local orgao="$2"
    local cert_file="$3"
    local status="${4:-ativo}"
    local clearance="${5:-publico}"
    local mode="${6:-$MODE}"

    local client_id="RNDT-${orgao}-${cnpj}"
    
    # EXTRAÇÃO DINÂMICA: Obtém o Subject DN real do arquivo .pem
    # O comando abaixo lê o certificado e extrai o campo "subject" exatamente como ele é
    
    local actual_subject=$(openssl x509 -in "$cert_file" -subject -noout -nameopt RFC2253 | sed 's/subject=//' | sed 's/,/, /g')
    # Usa RFC2253 (com espaços após vírgulas) compatível com Java X500Principal.getName()
    # Formato OpenSSL padrão tem ordem inversa e espaços diferentes
    
    echo -e "${YELLOW}Registrando participante:${NC}"
    echo "  Client ID: $client_id"
    echo "  Subject DN extraído: $actual_subject"

    if [[ -z "$ADMIN_PASS" ]]; then
        echo -e "${RED}ERRO: Variável ADMIN_PASS não definida${NC}"
        return 1
    fi

    # Obter token de admin
    # NOTA: Autenticação admin usa username/password, não requer mTLS
    # mTLS é apenas para clientes de serviço com certificados X.509
    echo -e "${BLUE}[*] Autenticando no Keycloak: ${KEYCLOAK_URL}${NC}"
    
    local token_url="${KEYCLOAK_URL}/realms/master/protocol/openid-connect/token"
    local token_data="username=${ADMIN_USER}&password=${ADMIN_PASS}&grant_type=password&client_id=admin-cli"
    
    # Requisição SEM mTLS (admin usa credentials, não certificado)
    local response=$(curl -s -k -X POST \
        -H "Content-Type: application/x-www-form-urlencoded" \
        -d "$token_data" \
        "$token_url")
    
    local admin_token=$(echo "$response" | jq -r '.access_token' 2>/dev/null || echo "")
    
    if [[ -z "$admin_token" || "$admin_token" == "null" ]]; then
        echo -e "${RED}ERRO: Falha ao obter token de autenticação${NC}"
        echo -e "${RED}Resposta do servidor:${NC}"
        echo "$response"
        return 1
    fi
    
    echo -e "${GREEN}✓ Autenticado com sucesso${NC}"

    # Criação do cliente com o atributo dinâmico
    # NOTA: Usa token de admin para autorização, não requer mTLS
    echo -e "${BLUE}[*] Criando cliente no Keycloak (modo: ${mode})...${NC}"

    if [[ "$mode" == "mtls" || "$mode" == "icpbr" ]]; then
        # Modo mTLS/ICPBR: autenticação via certificado X.509
        local client_data="{
            \"clientId\": \"${client_id}\",
            \"name\": \"${orgao} - Participante RNDT\",
            \"protocol\": \"openid-connect\",
            \"clientAuthenticatorType\": \"client-x509\",
            \"publicClient\": false,
            \"serviceAccountsEnabled\": true,
            \"attributes\": {
                \"x509.subjectdn\": \"${actual_subject}\",
                \"rndtStatus\": \"${status}\",
                \"orgao\": \"${orgao}\",
                \"securityClearance\": \"${clearance}\"
            },
            \"protocolMappers\": [{
                \"name\": \"RNDT-DAT-Mapper\",
                \"protocol\": \"openid-connect\",
                \"protocolMapper\": \"rndt-dat-mapper\"
            }]
        }"
    else
        # Modo DEV: autenticação via client_id + client_secret
        local client_data="{
            \"clientId\": \"${client_id}\",
            \"name\": \"${orgao} - Participante RNDT\",
            \"protocol\": \"openid-connect\",
            \"clientAuthenticatorType\": \"client-secret\",
            \"publicClient\": false,
            \"serviceAccountsEnabled\": true,
            \"directAccessGrantsEnabled\": true,
            \"standardFlowEnabled\": true,
            \"attributes\": {
                \"x509.subjectdn\": \"${actual_subject}\",
                \"rndtStatus\": \"${status}\",
                \"orgao\": \"${orgao}\",
                \"securityClearance\": \"${clearance}\"
            },
            \"protocolMappers\": [{
                \"name\": \"RNDT-DAT-Mapper\",
                \"protocol\": \"openid-connect\",
                \"protocolMapper\": \"rndt-dat-mapper\"
            }]
        }"
    fi

    local client_url="${KEYCLOAK_URL}/admin/realms/${REALM}/clients"
    
    # Criar cliente usando token de admin (sem mTLS necessário)
    local create_response=$(curl -s -k -X POST \
        -H "Authorization: Bearer ${admin_token}" \
        -H "Content-Type: application/json" \
        -d "$client_data" \
        "$client_url")
    
    if echo "$create_response" | grep -q "error"; then
        echo -e "${RED}ERRO: Falha ao criar cliente${NC}"
        echo "$create_response"
        return 1
    fi
    
    echo -e "${GREEN}✓ Participante ${client_id} registrado com sucesso${NC}"
    echo -e "${GREEN}✓ Subject DN: ${actual_subject}${NC}"

    if [[ "$mode" == "mtls" || "$mode" == "icpbr" ]]; then
        # Modo mTLS/ICPBR: sem client-secret, autenticação via certificado
        local cert_dir="${orgao,,}"
        [[ "$mode" == "icpbr" ]] && cert_dir="icpbr"
        echo ""
        echo -e "${YELLOW}Para obter um token DAT (${mode}):${NC}"
        echo -e "  curl -s -k --cert ./certs/${cert_dir}/${orgao,,}-icpbr-cert.pem --key ./certs/${cert_dir}/${orgao,,}-icpbr-key.pem \\"
        echo -e "    -X POST \"\${KEYCLOAK_URL}/realms/${REALM}/protocol/openid-connect/token\" \\"
        echo -e "    -H \"Content-Type: application/x-www-form-urlencoded\" \\"
        echo -e "    -d \"grant_type=client_credentials\" \\"
        echo -e "    -d \"client_id=${client_id}\" \\"
        echo -e "    -d \"scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES\" | jq ."
    else
        # Modo DEV: No Keycloak 26, o secret deve ser gerado via endpoint específico
        local search_url="${KEYCLOAK_URL}/admin/realms/${REALM}/clients?clientId=${client_id}"
        local search_response=$(curl -s -k -X GET \
            -H "Authorization: Bearer ${admin_token}" \
            "$search_url")
        local client_uuid=$(echo "$search_response" | jq -r '.[0].id // empty')
        
        if [[ -z "$client_uuid" ]]; then
            echo -e "${RED}ERRO: Não foi possível encontrar o UUID do cliente criado${NC}"
            return 1
        fi

        local secret_url="${KEYCLOAK_URL}/admin/realms/${REALM}/clients/${client_uuid}/client-secret"
        local secret_response=$(curl -s -k -X POST \
            -H "Authorization: Bearer ${admin_token}" \
            "$secret_url")
        local client_secret=$(echo "$secret_response" | jq -r '.value // empty')

        if [[ -z "$client_secret" ]]; then
            echo -e "${RED}ERRO: Não foi possível gerar o client secret${NC}"
            return 1
        fi

        echo ""
        echo -e "${YELLOW}Client Secret: ${client_secret}${NC}"
        echo ""
        echo -e "${YELLOW}Para obter um token DAT:${NC}"
        echo -e "  curl -s -X POST \"\${KEYCLOAK_URL}/realms/${REALM}/protocol/openid-connect/token\" \\"
        echo -e "    -H \"Content-Type: application/x-www-form-urlencoded\" \\"
        echo -e "    -d \"grant_type=client_credentials\" \\"
        echo -e "    -d \"client_id=${client_id}\" \\"
        echo -e "    -d \"client_secret=${client_secret}\" \\"
        echo -e "    -d \"scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES\" | jq ."
    fi
}

# Uso
usage() {
    cat << EOF
Uso: $0 [comando] [opções]

Comandos:
  onboard <cnpj> <orgao> <cert.pem> [status] [clearance]  Registrar novo participante
  validate <cnpj>                                          Validar CNPJ
  extract <cert.pem>                                       Extrair CNPJ do certificado

Variáveis de Ambiente:
  KEYCLOAK_URL         - URL do Keycloak (default: https://daps.rndt.gov.br)
  ADMIN_USER           - Usuário admin (default: admin)
  ADMIN_PASS           - Senha do admin (OBRIGATÓRIO)
  ADMIN_CERT           - Certificado do admin para mTLS em HTTPS (opcional)
  ADMIN_KEY            - Chave privada do admin para mTLS em HTTPS (opcional)
  REALM                - Nome do realm (default: RNDT-DAPS)
  MODE                 - Modo de autenticação: "dev" (client-secret), "mtls" (client-x509) ou "icpbr" (client-x509 c/ SAN OID) (default: dev)

Exemplos:
  # DEV - client-secret (realm RNDT-DAPS, porta 8080 HTTP)
  KEYCLOAK_URL="http://localhost:8080" \
  ADMIN_PASS="example-password" \
  $0 onboard 00000000000100 PRF ./prf-cert.pem

  # DEV - client-secret (realm RNDT-DAPS, porta 8443 HTTPS)
  KEYCLOAK_URL="https://localhost:8443" \
  ADMIN_PASS="example-password" \
  $0 onboard 00000000000100 PRF ./prf-cert.pem

  # MTLS - client-x509 (realm RNDT-DAPS-MTLS, porta 8443 HTTPS)
  KEYCLOAK_URL="https://localhost:8443" \
  ADMIN_PASS="example-password" \
  REALM="RNDT-DAPS-MTLS" \
  MODE="mtls" \
  $0 onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem

  # ICPBR - client-x509 com SAN OID 2.16.76.1.3.3 (realm RNDT-DAPS-ICPBR)
  KEYCLOAK_URL="https://localhost:8443" \
  ADMIN_PASS="example-password" \
  REALM="RNDT-DAPS-ICPBR" \
  MODE="icpbr" \
  $0 onboard 04892707000100 DNIT ./certs/icpbr/dnit-icpbr-cert.pem

  # Validar CNPJ
  $0 validate 00000000000100

  # Extrair CNPJ do certificado
  $0 extract ./prf-cert.pem
EOF
}

# Main
case "${1:-}" in
    onboard)
        [[ $# -lt 4 ]] && { usage; exit 1; }
        cnpj=$(validate_cnpj "$2") || exit 1
        create_participant "$cnpj" "$3" "$4" "${5:-ativo}" "${6:-publico}" "$MODE"
        ;;
    validate)
        [[ $# -lt 2 ]] && { usage; exit 1; }
        validate_cnpj "$2" && echo -e "${GREEN}✓ CNPJ válido${NC}"
        ;;
    extract)
        [[ $# -lt 2 ]] && { usage; exit 1; }
        extract_cnpj_from_cert "$2"
        ;;
    *)
        usage
        exit 1
        ;;
esac
