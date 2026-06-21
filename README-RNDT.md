# sovity-daps RNDT Edition

Adaptacao do sovity-daps para a Rede Nacional de Dados de Transporte (RNDT)
com suporte a certificados ICP-Brasil.

**Consulte o manual completo:** [MANUAL-RNDT.md](MANUAL-RNDT.md)

## Principais Modificacoes

### RndtDatMapper
Protocol Mapper que injeta claims RNDT no token DAT:
- `sub`: `urn:govbr:cnpj:{CNPJ}`
- `orgao`, `rndtStatus`, `securityClearance`

### Script de Onboarding
`scripts/onboarding.sh` - registro automatizado de participantes com
validacao de CNPJ e extracao de Subject DN do certificado.

### Realm RNDT-DAPS
Pre-configurado com client scopes IDS e autenticacao flexivel
(`client-secret` em dev, `client-x509` em producao).
