# Manual RNDT DAPS

Adaptacao do sovity-daps (Keycloak + Dynamic Attribute Provisioning Service)
para a Rede Nacional de Dados de Transporte (RNDT) do Ministerio dos Transportes
do Brasil, com suporte a certificados ICP-Brasil.

---

## Indice

- [Quick Start](#quick-start)
- [Como Funciona](#como-funciona)
- [Passo a Passo Detalhado](#passo-a-passo-detalhado)
- [Desenvolvimento vs Producao](#desenvolvimento-vs-producao)
- [Compilacao e Build](#compilacao-e-build)
- [Deploy Kubernetes / Helm](#deploy-kubernetes--helm)
- [Troubleshooting](#troubleshooting)
- [FAQ](#faq)
- [Referencias](#referencias)

---

## Quick Start

```bash
# 1. Subir Keycloak (portas 8080 HTTP + 8443 HTTPS)
docker compose down -v && docker compose up -d
# Aguardar ~30s ate ver "Keycloak ... Started" nos logs
docker compose logs -f keycloak

# 2. Registrar cliente DNIT (gera client_id + client_secret)
KEYCLOAK_URL="https://localhost:8443" \
ADMIN_PASS="example-password" \
./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem ativo publico

# 3. Obter token (use o client_secret exibido no passo 2)
curl -s -k -X POST "https://localhost:8443/realms/RNDT-DAPS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "client_secret=SEU-SECRET" \
  -d "scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES" | jq .

# 4. Validar claims RNDT no payload
curl -s -k -X POST "https://localhost:8443/realms/RNDT-DAPS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "client_secret=SEU-SECRET" | jq -r '.access_token' | cut -d. -f2 | base64 -d 2>/dev/null | jq .
```

**Esperado:**
```json
{
  "sub": "urn:govbr:cnpj:04892707000100",
  "iss": "urn:govbr:cnpj:04892707000100",
  "orgao": "DNIT",
  "rndtStatus": "ativo",
  "securityClearance": "publico",
  "@context": "https://w3id.org/idsa/contexts/context.jsonld",
  "@type": "ids:DatPayload"
}
```

---

## Como Funciona

### Arquitetura

O projeto adapta o DAPS (Dynamic Attribute Provisioning Service) para emitir
tokens DAT (Dynamic Attribute Tokens) no padrao IDS-G, com claims brasileiras
da RNDT e suporte a certificados ICP-Brasil (e-CNPJ).

Dois modos de operacao:

**DEV (client-secret):** O CNPJ e extraido do atributo `x509.subjectdn`
salvo no cliente durante o onboarding. O conector se autentica com
`client_id` + `client_secret` via HTTP ou HTTPS.

**PROD (ICP-Brasil):** O conector apresenta seu certificado e-CNPJ ICP-Brasil
no handshake mTLS. O `RndtDatMapper` extrai o CNPJ diretamente do certificado
(pelo SAN OID 2.16.76.1.3.3 ou Subject DN) e gera o token com as claims RNDT.

```
+---------------------------+     +-----------------------------+
|   Onboarding (admin)      |     |  Conector EDC              |
|   Cria cliente no Keycloak|     |                             |
|   com atributos RNDT      |     |  DEV: client_id + secret   |
|   (orgao, status, etc.)   |     |  PROD: certificado ICP-Brasil|
+-----------+---------------+     +-------------+---------------+
            |                                   |
            v                                   v
+-----------+-------------------+     +---------+-------------------+
|  Keycloak Admin API           |     |  Keycloak Token Endpoint    |
|  Cria client com:             |     |  Valida autenticacao:       |
|  - clientAuthenticatorType    |     |  DEV: client_secret_post   |
|  - client_secret (via API)    |     |  PROD: client-x509 (mTLS)  |
|  - atributos: orgao, status   |     |                             |
|  - x509.subjectdn (do cert)   |     |  Chama RndtDatMapper que    |
|  - protocolMapper rndt-dat    |     |  extrai CNPJ:               |
+---------------+-----------+   |     |  DEV: do atributo do cliente|
                |   |       |   |     |  PROD: do certificado (SAN) |
                v   v       v   v     +-------------+---------------+
          +-----+---+---+---+---+                   |
          | Atributos salvos no cliente:             v
          | - orgao: DNIT                    +-------+--------+
          | - rndtStatus: ativo              | RndtDatMapper  |
          | - securityClearance: publico     | Injeta claims: |
          | - x509.subjectdn (DN do cert)    | - sub (CNPJ)   |
          +----------------------------------+ - orgao         |
                                              | - rndtStatus   |
                                              | - clearance    |
                                              | - @context     |
                                              | - @type        |
                                              +----------------+
```

### Fluxo de Autenticacao

**DEV (atual, testado):**
- `clientAuthenticatorType: client-secret`
- Admin cria cliente via HTTPS com user/password
- Conector solicita token com `client_id` + `client_secret`
- `KC_HTTPS_CLIENT_AUTH: "request"` (certificado opcional no TLS)
- CNPJ extraido do atributo `x509.subjectdn` do cliente

**PROD (ICP-Brasil, nao testado):**
- `clientAuthenticatorType: client-x509`
- Conector apresenta certificado e-CNPJ ICP-Brasil no mTLS
- Keycloak valida a cadeia de confianca ICP-Brasil
- `KC_HTTPS_CLIENT_AUTH: "required"` (certificado obrigatorio)
- CNPJ extraido do certificado via SAN OID 2.16.76.1.3.3 ou Subject DN
- Ver `Modo Producao (ICP-Brasil)` para detalhes do que falta configurar

### RndtDatMapper

Adaptacao do `DatMapper` original (sovity) para o ecossistema RNDT/ICP-Brasil.

**Por que existe?** A `DatMapper` original e generica para o padrao IDS-G
europeu — usa `clientId` como `sub` e nao tem claims brasileiras. A
`RndtDatMapper` adapta para o Brasil:

| O que | `DatMapper` | `RndtDatMapper` |
|-------|-------------|-----------------|
| `sub` | `clientId` do Keycloak | `urn:govbr:cnpj:{14_digitos}` |
| `iss` | nao seta | mesmo valor do `sub` |
| CNPJ | nao extrai | SAN (OID 2.16.76.1.3.3) → Subject DN → atributo |
| Claims RNDT | nenhuma | `orgao`, `rndtStatus`, `securityClearance` |
| Scope | `idsc:IDS_CONNECTOR_ATTRIBUTES_ALL` | + `rndt:BR_CONNECTOR_ATTRIBUTES` |

Claims injetadas no token:

| Claim | Origem | Exemplo |
|-------|--------|---------|
| `sub` | CNPJ extraido do certificado OU do atributo `x509.subjectdn` | `urn:govbr:cnpj:04892707000100` |
| `iss` | Mesmo valor do `sub` | `urn:govbr:cnpj:04892707000100` |
| `orgao` | Atributo do cliente | `DNIT` |
| `rndtStatus` | Atributo do cliente | `ativo` |
| `securityClearance` | Atributo do cliente | `publico` |
| `@context` | Fixo | `https://w3id.org/idsa/contexts/context.jsonld` |
| `@type` | Fixo | `ids:DatPayload` |
| `securityProfile` | Configuravel | `idsc:BASE_SECURITY_PROFILE` |

Em DEV (sem mTLS), o CNPJ e extraido do atributo `x509.subjectdn` do cliente.
Em PROD (com ICP-Brasil), o CNPJ e extraido do certificado apresentado no mTLS.

---

## Passo a Passo Detalhado

### Pre-requisitos

- Docker e docker compose v2
- OpenSSL
- jq
- Java 17+ (para compilar o mapper)
- Maven (para compilar o mapper)

### 1. Gerar certificados de desenvolvimento

Os certificados ficam organizados em `certs/` por orgao:

```bash
mkdir -p certs/server certs/dnit certs/admin

# Certificado do servidor (para HTTPS local)
openssl req -x509 -newkey rsa:4096 -keyout certs/server/server.key \
  -out certs/server/server.crt -days 365 -nodes \
  -subj "/CN=localhost/O=RNDT/C=BR"

# Keystore PKCS#12 para o Keycloak
openssl pkcs12 -export -in certs/server/server.crt \
  -inkey certs/server/server.key \
  -out certs/server/keystore.p12 -name keycloak -passout pass:password

# Certificado do cliente DNIT (contem CNPJ no Subject DN)
openssl req -new -x509 -nodes -keyout certs/dnit/dnit-key.pem \
  -out certs/dnit/dnit-cert.pem -days 365 \
  -subj "/CN=DNIT RNDT Homolog/OU=CNPJ: 04.892.707/0001-00/O=DNIT/C=BR"

# Certificado do cliente PRF (CNPJ real: 00.394.494/0104-41)
mkdir -p certs/prf
openssl req -new -x509 -nodes -keyout certs/prf/prf-key.pem \
  -out certs/prf/prf-cert.pem -days 365 \
  -subj "/CN=PRF Conector RNDT/OU=CNPJ: 00394494010441/O=PRF/C=BR"

# Truststore (opcional, para teste de mTLS)
keytool -import -alias dnit-client -file certs/dnit/dnit-cert.pem \
  -keystore certs/truststore.p12 -storepass password -noprompt
```

Para gerar automaticamente, use o script:
```bash
./scripts/setup-https-mtls.sh
```

### 2. Compilar o mapper (se alterou codigo Java)

```bash
mvn clean package
# Gera target/dat-extension.jar
```

### 3. Subir Keycloak

```bash
docker compose down -v && docker compose up -d

# Acompanhar logs
docker compose logs -f keycloak
# Aguardar: "Keycloak 26.0.7 ... Started"
```

### 4. Registrar participante

```bash
KEYCLOAK_URL="https://localhost:8443" \
ADMIN_PASS="example-password" \
./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem ativo publico
```

O script:
1. Valida o CNPJ (algoritmo dos digitos verificadores)
2. Extrai o Subject DN do certificado PEM
3. Autentica no Keycloak como admin
4. Cria o cliente com atributos RNDT
5. Gera um `client_secret` via endpoint admin proprio
6. Exibe o comando curl para obter o token

### 5. Obter token DAT

```bash
# Copie o client_secret exibido no passo anterior
SECRET="SEU-SECRET-AQUI"

# Via HTTPS
curl -s -k -X POST "https://localhost:8443/realms/RNDT-DAPS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "client_secret=$SECRET" \
  -d "scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES" | jq .

# Via HTTP (alternativa)
curl -s -X POST "http://localhost:8080/realms/RNDT-DAPS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "client_secret=$SECRET" | jq .
```

### 6. Validar payload

```bash
TOKEN=$(curl -s -k -X POST "https://localhost:8443/realms/RNDT-DAPS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "client_secret=$SECRET" | jq -r '.access_token')
echo "$TOKEN" | cut -d. -f2 | base64 -d 2>/dev/null | jq .
```

### 7. Registrar PRF (exemplo com CNPJ real)

```bash
KEYCLOAK_URL="https://localhost:8443" ADMIN_PASS="example-password" \
  ./scripts/onboarding.sh onboard 00394494010441 PRF ./certs/prf/prf-cert.pem ativo publico
```

### 8. Criar multiplos participantes

```bash
for CNPJ in 04892707000101 00394494010441; do
  KEYCLOAK_URL="https://localhost:8443" ADMIN_PASS="example-password" \
    ./scripts/onboarding.sh onboard $CNPJ ORGAO ./certs/dnit/dnit-cert.pem ativo publico
done
```

### 9. Modo MTLS (client-x509, realm RNDT-DAPS-MTLS)

O realm `RNDT-DAPS-MTLS` usa `clientAuthenticatorType: client-x509` — o
cliente se autentica apresentando o certificado no handshake TLS, sem
necessidade de `client_secret`. Ideal para simular producao com ICP-Brasil.

```bash
# Registrar cliente no realm MTLS
KEYCLOAK_URL="https://localhost:8443" \
ADMIN_PASS="example-password" \
REALM="RNDT-DAPS-MTLS" \
MODE="mtls" \
./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/dnit/dnit-cert.pem ativo publico

# Obter token via mTLS (apresentando o certificado)
curl -s -k --cert ./certs/dnit/dnit-cert.pem --key ./certs/dnit/dnit-key.pem \
  -X POST "https://localhost:8443/realms/RNDT-DAPS-MTLS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES" | jq .
```

**Diferencas para o modo DEV:**

| Aspecto | DEV (RNDT-DAPS) | MTLS (RNDT-DAPS-MTLS) |
|---------|----------------|----------------------|
| `clientAuthenticatorType` | `client-secret` | `client-x509` |
| Autenticacao | `client_id` + `client_secret` | Certificado TLS |
| `serviceAccountsEnabled` | `true` | `true` |
| Gera secret? | Sim | Nao |
| Realm `x509` config | Nao configurado | `subjectdn.regexp: (.*)` |

O `RndtDatMapper` funciona identicamente em ambos os modos: extrai o CNPJ
do atributo `x509.subjectdn` do cliente (que e populado com o Subject DN
do certificado durante o onboarding).

### 10. Modo ICP-Brasil (SAN OID 2.16.76.1.3.3, realm RNDT-DAPS-ICPBR)

O realm `RNDT-DAPS-ICPBR` simula o ambiente de producao com certificados
ICP-Brasil. A diferenca para o MTLS e que os certificados possuem o **CNPJ
no campo Subject Alternative Name (OID 2.16.76.1.3.3)**, que e o padrao
oficial ICP-Brasil para e-CNPJ.

O `RndtDatMapper` neste modo utiliza a **estrategia 1**: extrai o CNPJ
diretamente do SAN OID 2.16.76.1.3.3 do certificado apresentado no TLS,
em vez de extrair do Subject DN ou do atributo do cliente.

```bash
# 1. Gerar certificados de teste com SAN OID
./scripts/setup-icpbr-certs.sh

# 2. Registrar cliente no realm ICPBR
KEYCLOAK_URL="https://localhost:8443" \
ADMIN_PASS="example-password" \
REALM="RNDT-DAPS-ICPBR" \
MODE="icpbr" \
./scripts/onboarding.sh onboard 04892707000100 DNIT ./certs/icpbr/dnit-icpbr-cert.pem ativo publico

# 3. Obter token via mTLS (certificado com SAN OID 2.16.76.1.3.3)
curl -s -k --cert ./certs/icpbr/dnit-icpbr-cert.pem --key ./certs/icpbr/dnit-icpbr-key.pem \
  -X POST "https://localhost:8443/realms/RNDT-DAPS-ICPBR/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES" | jq .
```

**Diferencas entre os modos com certificado:**

| Aspecto | MTLS (RNDT-DAPS-MTLS) | ICPBR (RNDT-DAPS-ICPBR) |
|---------|----------------------|------------------------|
| Extracao CNPJ | Subject DN (estrategia 2) ou atributo | SAN OID 2.16.76.1.3.3 (estrategia 1) |
| Certificado gerado por | `setup-https-mtls.sh` | `setup-icpbr-certs.sh` |
| Subject DN do cert | Contem `CNPJ: XX.XXX.XXX/XXXX-XX` | Nao contem CNPJ (apenas SAN) |
| `x509.ca.enabled` | `false` | `true` (simula validacao) |
| Simula | mTLS basico | ICP-Brasil (e-CNPJ) |

Para producao real com ICP-Brasil, consulte a secao abaixo.

---

## Modo Producao (ICP-Brasil)

### Status atual

O `RndtDatMapper` contem a logica para extracao de CNPJ de certificados
ICP-Brasil (SAN OID 2.16.76.1.3.3 e Subject DN). O **fluxo mTLS com
certificados auto-assinados** ja e testavel localmente via realm
`RNDT-DAPS-MTLS` (client-x509).

O fluxo com certificados simulando ICP-Brasil e testavel via realm `RNDT-DAPS-ICPBR`.
O fluxo com certificados reais ICP-Brasil ainda precisa ser testado.

| Aspecto | DEV (RNDT-DAPS) | MTLS (RNDT-DAPS-MTLS) | ICPBR Simulado (RNDT-DAPS-ICPBR) | PROD ICP-Brasil |
|---------|----------------|----------------------|--------------------------------|-----------------|
| `clientAuthenticatorType` | `client-secret` | `client-x509` | `client-x509` | `client-x509` |
| Autenticacao | `client_id` + `secret` | Certificado TLS | Certificado TLS c/ SAN OID | Certificado ICP-Brasil |
| Extracao CNPJ | Atributo do cliente | Subject DN do cert | SAN OID 2.16.76.1.3.3 | SAN OID 2.16.76.1.3.3 |
| `KC_HTTPS_CLIENT_AUTH` | `request` | `request` | `request` | `required` |
| `x509.ca.enabled` | — | `false` | `true` | `true` |
| Truststore | — | Auto-assinados | Auto-assinados c/ SAN | Cadeia ICP-Brasil |
| Porta HTTP | 8080 | So HTTPS | So HTTPS | So HTTPS |

### O que o RndtDatMapper suporta

A extracao de CNPJ do certificado funciona em 3 estrategias (testadas):

1. **SAN (OID 2.16.76.1.3.3)** — O **Subject Alternative Name** é uma extensão
   do certificado X.509 que permite associar múltiplas identidades a um mesmo
   certificado. O **OID** (Object Identifier) **2.16.76.1.3.3** é o número
   padronizado pela ICP-Brasil (ITI) para representar o CNPJ dentro do
   certificado e-CNPJ — uma "etiqueta" que qualquer sistema pode consultar
   para extrair o CNPJ independente do fabricante ou aplicação.
   **Testado via realm RNDT-DAPS-ICPBR**
2. **Subject DN** — campo `OU=CNPJ: XX.XXX.XXX/XXXX-XX` no Distinguished Name.
   **Testado via realm RNDT-DAPS-MTLS**
3. **Atributo do cliente** — fallback para o `x509.subjectdn` salvo no cliente.
   **Testado via realm RNDT-DAPS** (modo dev)

### Ja implementado (testavel localmente)

- **Realm `RNDT-DAPS-ICPBR`** — testa extracao via SAN OID 2.16.76.1.3.3
- **Realm `RNDT-DAPS-MTLS`** — testa extracao via Subject DN do cert
- **Realm `RNDT-DAPS`** — testa extracao via atributo do cliente (dev)
- **`onboarding.sh`** suporta `MODE=dev|mtls|icpbr`
- **`setup-icpbr-certs.sh`** — gera certificados com SAN OID 2.16.76.1.3.3

### O que falta para producao com ICP-Brasil real

1. **Truststore com ICP-Brasil** — Importar a cadeia de certificados ICP-Brasil
   (AC Raiz, ACs intermediarias) no truststore do Keycloak
2. **`KC_HTTPS_CLIENT_AUTH: "required"`** — Forcar apresentacao de certificado
   no handshake TLS (requer truststore validada)
3. **Testar com certificado real** — Validar que o mapper extrai o CNPJ
   do SAN OID 2.16.76.1.3.3 de um e-CNPJ real
4. **Remover porta HTTP** — Em producao, desabilitar `KC_HTTP_ENABLED` e porta 8080

### Exemplo teorico (producao com ICP-Brasil)

Quando estiver tudo configurado, o fluxo deve ser:

```bash
# Registrar cliente (admin via HTTPS)
KEYCLOAK_URL="https://daps.rndt.gov.br" \
ADMIN_PASS="senha-admin" \
REALM="RNDT-DAPS-MTLS" \
MODE="mtls" \
./scripts/onboarding.sh onboard 04892707000100 DNIT ./certificado-icp.pem ativo publico

# Conector solicita token via mTLS (apresentando o certificado ICP-Brasil)
curl -s --cert certificado-icp.pem --key chave-icp.pem \
  -X POST "https://daps.rndt.gov.br/realms/RNDT-DAPS-MTLS/protocol/openid-connect/token" \
  -d "grant_type=client_credentials" \
  -d "client_id=RNDT-DNIT-04892707000100" \
  -d "scope=idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES" | jq .

# O RndtDatMapper extrai o CNPJ do SAN/Subject DN do certificado
# e o token retorna com as claims RNDT
```

---

## Compilacao e Build

```bash
# Compilar
mvn clean package

# A imagem Docker ja compila automaticamente no docker compose up
# O Dockerfile faz: mvn package -> copia jar para /opt/keycloak/providers/
```

---

## Deploy Kubernetes / Helm

```bash
# Chart em helm/sovity-daps-rndt/
helm upgrade --install daps ./helm/sovity-daps-rndt -n daps-namespace
```

Requisitos:
- Ingress controller com `ssl-passthrough: "true"` (NGINX)
- Certificado TLS para o dominio
- Para ICP-Brasil: truststore com cadeia completa

---

## Troubleshooting

### "invalid_client" ao solicitar token

**Causa:** Client secret incorreto ou cliente nao encontrado.

**Solucao:** Recupere o secret ou recrie o cliente:

```bash
# Recuperar secret
AT=$(curl -s -k -X POST "https://localhost:8443/realms/master/protocol/openid-connect/token" \
  -d "username=admin&password=example-password&grant_type=password&client_id=admin-cli" | jq -r '.access_token')
CID=$(curl -s -k "https://localhost:8443/admin/realms/RNDT-DAPS/clients?clientId=RNDT-DNIT-04892707000100" \
  -H "Authorization: Bearer $AT" | jq -r '.[0].id')
curl -s -k "https://localhost:8443/admin/realms/RNDT-DAPS/clients/$CID/client-secret" \
  -H "Authorization: Bearer $AT" | jq -r '.value'
```

### "unauthorized_client"

**Causa:** Keycloak 26 ignora o campo `secret` no JSON de criacao do cliente.

**Solucao:** Use a versao corrigida do `onboarding.sh` (ja faz POST no endpoint
`/admin/clients/{id}/client-secret` apos criar o cliente).

### Admin auth falha em HTTPS

**Causa:** `KC_HTTPS_CLIENT_AUTH` estava `required` (exigia certificado ate para admin).

**Solucao:** Deve estar `request` (opcional) em dev. Verifique `docker-compose.yml`.

### Token nao contem claims RNDT

**Causa:** Protocol mapper `rndt-dat-mapper` nao foi associado ao cliente,
ou o cliente nao tem os atributos `orgao`, `rndtStatus`, `securityClearance`.

**Solucao:** Verifique no Keycloak admin:
```bash
AT=$(curl -s -k -X POST "https://localhost:8443/realms/master/protocol/openid-connect/token" \
  -d "username=admin&password=example-password&grant_type=password&client_id=admin-cli" | jq -r '.access_token')

# Cliente existe?
curl -s -k "https://localhost:8443/admin/realms/RNDT-DAPS/clients?clientId=RNDT-DNIT-04892707000100" \
  -H "Authorization: Bearer $AT" | jq '.[] | {clientId, clientAuthenticatorType, attributes}'

# Mapper instalado?
curl -s -k "https://localhost:8443/admin/realms/RNDT-DAPS/clients" \
  -H "Authorization: Bearer $AT" | jq '.[] | select(.protocolMappers != null) | {clientId, protocolMappers}'
```

### "sslv3 alert bad certificate"

**Causa:** Acessou HTTPS sem apresentar certificado quando `KC_HTTPS_CLIENT_AUTH=required`.

**Solucao:** Use `client-secret` (nao precisa de certificado) ou mude para `request`.

### mTLS: "Client not found" ou "invalid_client" no realm MTLS

**Causa:** O Subject DN do certificado nao corresponde ao atributo
`x509.subjectdn` do cliente, ou o cliente nao foi criado com
`clientAuthenticatorType: client-x509`.

**Solucao:**
```bash
# Verificar Subject DN do certificado
openssl x509 -in ./certs/dnit/dnit-cert.pem -subject -noout

# Verificar atributos do cliente
AT=$(curl -s -k -X POST "https://localhost:8443/realms/master/protocol/openid-connect/token" \
  -d "username=admin&password=example-password&grant_type=password&client_id=admin-cli" | jq -r '.access_token')
curl -s -k "https://localhost:8443/admin/realms/RNDT-DAPS-MTLS/clients?clientId=RNDT-DNIT-04892707000100" \
  -H "Authorization: Bearer $AT" | jq '.[] | {clientId, clientAuthenticatorType, attributes}'
```

O `x509.subjectdn` do cliente deve conter EXATAMENTE o Subject DN do
certificado (incluindo espacos, virgulas, etc). O onboarding.sh extrai
automaticamente do arquivo .pem.

### mTLS: "Peer's Certificate issuer is not recognized"

**Causa:** O certificado do cliente nao esta na truststore do Keycloak.

**Solucao:** Execute `./scripts/setup-https-mtls.sh` para importar os
certificados dos clientes na truststore, ou importe manualmente:
```bash
keytool -import -alias dnit -file ./certs/dnit/dnit-cert.pem \
  -keystore ./certs/truststore.p12 -storepass password -noprompt
```

---

## FAQ

**O que e DAPS?** Dynamic Attribute Provisioning Service - servico que emite
tokens DAT (Dynamic Attribute Tokens) para conectores EDC no ecossistema
International Data Spaces (IDS).

**O que e RNDT?** Rede Nacional de Dados de Transporte - plataforma de dados
do Ministerio dos Transportes do Brasil, baseada em IDS/EDC.

**O que faz o RndtDatMapper?** Protocol Mapper do Keycloak que injeta claims
especificas RNDT (CNPJ, orgao, status, clearance) no token DAT.

**Por que client-secret e nao client-x509 em dev?** Porque:
1. O realm nao tinha configuracao X.509 (`x509: null`), necessario para
   o autenticador `client-x509` funcionar
2. `KC_HTTPS_CLIENT_AUTH=required` impedia admin auth sem certificado
3. Certificados auto-assinados sao rejeitados no TLS handshake

**O token funciona tambem via HTTP?** Sim, porta 8080 disponivel para dev (apenas realm RNDT-DAPS).

**Perdi o client_secret. Como recupero?** Veja Troubleshooting acima.

**Como testar mTLS com certificados auto-assinados?** Use o realm `RNDT-DAPS-MTLS`
com `MODE=mtls` no onboarding. O fluxo e testavel local sem certificados reais.

**Qual a diferenca entre os realms?** `RNDT-DAPS` usa `client-secret` (DEV, testado).
`RNDT-DAPS-MTLS` usa `client-x509` (simula producao, testavel local). Ambos
compartilham o mesmo `RndtDatMapper` e scopes.

**Posso usar certificado ICP-Brasil real agora?** Sim, no realm `RNDT-DAPS-MTLS`
com `KC_HTTPS_CLIENT_AUTH=required`. O mapper extrai o CNPJ automaticamente
do SAN OID 2.16.76.1.3.3 ou Subject DN.

---

## Referencias

- [sovity DAPS original](https://github.com/sovity/sovity-daps)
- [Keycloak HTTPS](https://www.keycloak.org/server/https)
- [Keycloak X.509 Auth](https://www.keycloak.org/docs/latest/server_admin/#x509-client-authentication)
- [Keycloak Client X.509 Authenticator](https://www.keycloak.org/docs/latest/securing_apps/#x509-client-authentication)
- [ICP-Brasil](https://www.gov.br/iti/pt-br)
- [EDC](https://eclipse-edc.github.io/)
- [IDS RAM](https://internationaldataspaces.org/)
