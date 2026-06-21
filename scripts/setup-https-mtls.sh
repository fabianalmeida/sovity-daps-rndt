#!/bin/bash
# Setup HTTPS para Keycloak RNDT DAPS
# Gera certificados em certs/{server,dnit,admin}/

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERTS="$PROJECT_ROOT/certs"
SERVER="$CERTS/server"
DNIT="$CERTS/dnit"
PRF="$CERTS/prf"
ADMIN="$CERTS/admin"

mkdir -p "$SERVER" "$DNIT" "$PRF" "$ADMIN"

echo -e "${BLUE}=== Setup HTTPS para Keycloak RNDT DAPS ===${NC}\n"

echo -e "${YELLOW}[1/7] Verificando ferramentas...${NC}"
for tool in openssl keytool; do
    command -v $tool &>/dev/null || { echo -e "${RED}ERRO: $tool nao instalado${NC}"; exit 1; }
done
echo -e "${GREEN}OK${NC}\n"

echo -e "${YELLOW}[2/7] Certificados do servidor...${NC}"
if [[ ! -f "$SERVER/server.key" ]]; then
    openssl req -x509 -newkey rsa:4096 -keyout "$SERVER/server.key" \
        -out "$SERVER/server.crt" -days 365 -nodes \
        -subj "/CN=localhost/O=RNDT/C=BR"
    chmod 600 "$SERVER/server.key"
    echo -e "${GREEN}  Gerado${NC}"
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

echo -e "${YELLOW}[3/7] Keystore PKCS#12...${NC}"
if [[ ! -f "$SERVER/keystore.p12" ]]; then
    openssl pkcs12 -export -in "$SERVER/server.crt" \
        -inkey "$SERVER/server.key" \
        -out "$SERVER/keystore.p12" \
        -name keycloak -passout pass:password
    echo -e "${GREEN}  Gerado${NC}"
else
    echo -e "${GREEN}  Ja existe${NC}"
fi

echo -e "${YELLOW}[4/7] Truststore PKCS#12 com clientes confiados...${NC}"
TRUSTSTORE="$CERTS/truststore.p12"
if [[ ! -f "$TRUSTSTORE" ]]; then
    # Cria truststore vazia
    keytool -genkey -keyalg RSA -alias tmp -keystore "$TRUSTSTORE" \
        -storepass password -dname "CN=tmp" -noprompt
    keytool -delete -alias tmp -keystore "$TRUSTSTORE" -storepass password -noprompt
    echo -e "${GREEN}  Truststore vazia criada${NC}"
fi
# Importa certificados de cliente (para mTLS, se existirem)
for cert in "$DNIT/dnit-cert.pem" "$PRF/prf-cert.pem"; do
    if [[ -f "$cert" ]]; then
        alias_name=$(basename "$cert" -cert.pem)
        if ! keytool -list -alias "$alias_name" -keystore "$TRUSTSTORE" -storepass password &>/dev/null; then
            keytool -import -alias "$alias_name" -file "$cert" \
                -keystore "$TRUSTSTORE" -storepass password -noprompt
            echo -e "${GREEN}  Importado: $cert${NC}"
        else
            echo -e "${GREEN}  Ja existe: $alias_name${NC}"
        fi
    fi
done
echo -e "${GREEN}OK${NC}\n"

echo -e "${YELLOW}[5/7] Certificados de cliente DNIT...${NC}"
if [[ ! -f "$DNIT/dnit-key.pem" ]]; then
    openssl req -new -x509 -nodes \
        -keyout "$DNIT/dnit-key.pem" \
        -out "$DNIT/dnit-cert.pem" -days 365 \
        -subj "/CN=DNIT RNDT Homolog/OU=CNPJ: 04.892.707/0001-00/O=DNIT/C=BR"
    chmod 600 "$DNIT/dnit-key.pem" "$DNIT/dnit-cert.pem"
    echo -e "${GREEN}  Gerado${NC}"
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

echo -e "${YELLOW}[6/7] Certificados de admin (opcional)...${NC}"
if [[ ! -f "$ADMIN/admin-key.pem" ]]; then
    openssl genrsa -out "$ADMIN/admin-key.pem" 2048
    openssl req -new -x509 -key "$ADMIN/admin-key.pem" \
        -out "$ADMIN/admin-cert.pem" -days 365 \
        -subj "/CN=admin/OU=keycloak/O=admin/C=BR"
    chmod 600 "$ADMIN/admin-key.pem" "$ADMIN/admin-cert.pem"
    echo -e "${GREEN}  Gerado${NC}"
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

echo -e "${YELLOW}[7/7] Certificados de cliente PRF...${NC}"
if [[ ! -f "$PRF/prf-key.pem" ]]; then
    openssl req -new -x509 -nodes \
        -keyout "$PRF/prf-key.pem" \
        -out "$PRF/prf-cert.pem" -days 365 \
        -subj "/CN=PRF Conector RNDT/OU=CNPJ: 00394494010441/O=PRF/C=BR"
    chmod 600 "$PRF/prf-key.pem" "$PRF/prf-cert.pem"
    echo -e "${GREEN}  Gerado${NC}"
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

echo ""
echo -e "${BLUE}=== Resumo ===${NC}"
echo -e "  ${GREEN}server/${NC}    server.crt, server.key, keystore.p12"
echo -e "  ${GREEN}dnit/${NC}      dnit-cert.pem, dnit-key.pem"
echo -e "  ${GREEN}prf/${NC}       prf-cert.pem, prf-key.pem"
echo -e "  ${GREEN}admin/${NC}     admin-cert.pem, admin-key.pem"
echo ""
echo -e "${YELLOW}Para registrar participante (DEV - client-secret):${NC}"
echo -e "  KEYCLOAK_URL=\"https://localhost:8443\" \\\\"
echo -e "  ADMIN_PASS=\"example-password\" \\\\"
echo -e "  REALM=\"RNDT-DAPS\" \\\\"
echo -e "  ./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem ativo publico"
echo -e ""
echo -e "  KEYCLOAK_URL=\"https://localhost:8443\" \\\\"
echo -e "  ADMIN_PASS=\"example-password\" \\\\"
echo -e "  REALM=\"RNDT-DAPS\" \\\\"
echo -e "  ./scripts/onboarding.sh onboard 00394494010441 PRF ./certs/prf/prf-cert.pem ativo publico"
echo -e ""
echo -e "${YELLOW}Para registrar participante (MTLS - client-x509):${NC}"
echo -e "  KEYCLOAK_URL=\"https://localhost:8443\" \\\\"
echo -e "  ADMIN_PASS=\"example-password\" \\\\"
echo -e "  REALM=\"RNDT-DAPS-MTLS\" \\\\"
echo -e "  MODE=\"mtls\" \\\\"
echo -e "  ./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem ativo publico"
