#!/bin/bash
#===============================================================================
# Gera certificados de teste com OID ICP-Brasil 2.16.76.1.3.3 (CNPJ no SAN)
# Para testar a extracao de CNPJ via Subject Alternative Name (estrategia 1
# do RndtDatMapper), simulando certificados e-CNPJ reais.
#
# Os certificados gerados NAO sao validos ICP-Brasil -- apenas simulam
# a estrutura de Subject Alternative Name com o OID padrao.
#===============================================================================

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERTS="$PROJECT_ROOT/certs"
ICPBR="$CERTS/icpbr"

mkdir -p "$ICPBR"

echo -e "${BLUE}=== Certificados de teste ICP-Brasil (SAN OID 2.16.76.1.3.3) ===${NC}\n"

echo -e "${YELLOW}[1/2] Certificado DNIT (CNPJ 04.892.707/0001-00)...${NC}"
if [[ ! -f "$ICPBR/dnit-icpbr-key.pem" ]]; then
    # Config OpenSSL com SAN contendo OID ICP-Brasil
    cat > /tmp/openssl-icpbr-dnit.cnf << 'CONF'
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no
utf8 = yes

[req_distinguished_name]
CN = DNIT RNDT ICP-Brasil
OU = ICP-Brasil
O = DNIT
C = BR

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, nonRepudiation, keyEncipherment
subjectAltName = @san

[san]
otherName.0 = 2.16.76.1.3.3;UTF8:04892707000100
CONF

    openssl req -x509 -newkey rsa:2048 -nodes \
        -config /tmp/openssl-icpbr-dnit.cnf \
        -keyout "$ICPBR/dnit-icpbr-key.pem" \
        -out "$ICPBR/dnit-icpbr-cert.pem" \
        -days 365 2>/dev/null

    chmod 600 "$ICPBR/dnit-icpbr-key.pem" "$ICPBR/dnit-icpbr-cert.pem"

    # Verifica se o SAN OID foi inserido
    SAN_CHECK=$(openssl x509 -in "$ICPBR/dnit-icpbr-cert.pem" -noout -text 2>/dev/null | grep -c "2.16.76.1.3.3" || true)
    if [[ "$SAN_CHECK" -gt 0 ]]; then
        echo -e "${GREEN}  Gerado com SAN OID 2.16.76.1.3.3: OK${NC}"
    else
        echo -e "${RED}  AVISO: SAN OID pode nao ter sido inserido corretamente${NC}"
    fi
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

echo -e "${YELLOW}[2/2] Certificado PRF (CNPJ 00.394.494/0104-41)...${NC}"
if [[ ! -f "$ICPBR/prf-icpbr-key.pem" ]]; then
    cat > /tmp/openssl-icpbr-prf.cnf << 'CONF'
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no
utf8 = yes

[req_distinguished_name]
CN = PRF RNDT ICP-Brasil
OU = ICP-Brasil
O = PRF
C = BR

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, nonRepudiation, keyEncipherment
subjectAltName = @san

[san]
otherName.0 = 2.16.76.1.3.3;UTF8:00394494010441
CONF

    openssl req -x509 -newkey rsa:2048 -nodes \
        -config /tmp/openssl-icpbr-prf.cnf \
        -keyout "$ICPBR/prf-icpbr-key.pem" \
        -out "$ICPBR/prf-icpbr-cert.pem" \
        -days 365 2>/dev/null

    chmod 600 "$ICPBR/prf-icpbr-key.pem" "$ICPBR/prf-icpbr-cert.pem"

    SAN_CHECK=$(openssl x509 -in "$ICPBR/prf-icpbr-cert.pem" -noout -text 2>/dev/null | grep -c "2.16.76.1.3.3" || true)
    if [[ "$SAN_CHECK" -gt 0 ]]; then
        echo -e "${GREEN}  Gerado com SAN OID 2.16.76.1.3.3: OK${NC}"
    else
        echo -e "${RED}  AVISO: SAN OID pode nao ter sido inserido corretamente${NC}"
    fi
else
    echo -e "${GREEN}  Ja existem${NC}"
fi

# Importa ICPBR certs na truststore
TRUSTSTORE="$CERTS/truststore.p12"
if [[ -f "$TRUSTSTORE" ]]; then
    for cert in "$ICPBR/dnit-icpbr-cert.pem" "$ICPBR/prf-icpbr-cert.pem"; do
        if [[ -f "$cert" ]]; then
            alias_name="icpbr-$(basename "$cert" -cert.pem)"
            if ! keytool -list -alias "$alias_name" -keystore "$TRUSTSTORE" -storepass password &>/dev/null; then
                keytool -import -alias "$alias_name" -file "$cert" \
                    -keystore "$TRUSTSTORE" -storepass password -noprompt 2>/dev/null
                echo -e "${GREEN}  Truststore: $alias_name importado${NC}"
            fi
        fi
    done
fi

echo ""
echo -e "${BLUE}=== Resumo ===${NC}"
echo -e "  ${GREEN}icpbr/${NC}    dnit-icpbr-cert.pem, dnit-icpbr-key.pem"
echo -e "  ${GREEN}icpbr/${NC}    prf-icpbr-cert.pem, prf-icpbr-key.pem"
echo ""
echo -e "${YELLOW}Para testar extracao via SAN OID:${NC}"
echo -e "  KEYCLOAK_URL=\"https://localhost:8443\" \\\\"
echo -e "  ADMIN_PASS=\"example-password\" \\\\"
echo -e "  REALM=\"RNDT-DAPS-ICPBR\" \\\\"
echo -e "  MODE=\"icpbr\" \\\\"
echo -e "  ./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/icpbr/dnit-icpbr-cert.pem ativo publico"
echo -e ""
echo -e "  curl -s -k --cert ./certs/icpbr/dnit-icpbr-cert.pem --key ./certs/icpbr/dnit-icpbr-key.pem \\\\"
echo -e "    -X POST \"https://localhost:8443/realms/RNDT-DAPS-ICPBR/protocol/openid-connect/token\" \\\\"
echo -e "    -d \"grant_type=client_credentials\" \\\\"
echo -e "    -d \"client_id=RNDT-DNIT-04892707000100\" \\\\"
echo -e "    -d \"scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES\" | jq ."
