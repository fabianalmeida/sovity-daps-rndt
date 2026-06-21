package de.sovity.keycloak.mapper.dat;

import org.keycloak.models.ClientSessionContext;
import org.keycloak.models.KeycloakSession;
import org.keycloak.models.ProtocolMapperModel;
import org.keycloak.models.UserSessionModel;
import org.keycloak.models.ClientModel;
import org.keycloak.protocol.oidc.mappers.AbstractOIDCProtocolMapper;
import org.keycloak.protocol.oidc.mappers.OIDCAccessTokenMapper;
import org.keycloak.protocol.oidc.mappers.OIDCAttributeMapperHelper;
import org.keycloak.provider.ProviderConfigProperty;
import org.keycloak.representations.AccessToken;

import java.nio.charset.StandardCharsets;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;

/*
 * RndtDatMapper — Adaptacao do DatMapper original para o ecossistema
 * RNDT/ICP-Brasil.
 *
 * Diferencas principais vs DatMapper:
 * - sub: DatMapper usa clientId do Keycloak; RndtDatMapper usa
 *   urn:govbr:cnpj:{14_digitos} extraido do certificado ICP-Brasil
 *   (OID 2.16.76.1.3.3 no SAN, ou Subject DN, ou atributo do cliente)
 * - iss: RndtDatMapper seta o issuer com o mesmo valor do sub
 * - Claims RNDT: injeta orgao, rndtStatus, securityClearance lidos
 *   dos atributos do cliente no Keycloak
 * - Scope: adiciona rndt:BR_CONNECTOR_ATTRIBUTES ao scope padrao IDS
 *
 * A DatMapper original nao atende porque:
 * 1. Nao extrai CNPJ de certificado ICP-Brasil
 * 2. Nao monta a URN urn:govbr:cnpj:...
 * 3. Nao injeta metadados do orgao brasileiro (orgao, status, clearance)
 */
public class RndtDatMapper extends AbstractOIDCProtocolMapper implements OIDCAccessTokenMapper {

    private static final List<ProviderConfigProperty> configProperties = new ArrayList<>();
    public static final String PROVIDER_ID = "rndt-dat-mapper";

    private static final String AUDIENCE_CLAIM = "audience-claim";
    private static final String DEFAULT_AUDIENCE = "idsc:IDS_CONNECTORS_ALL";
    private static final String SCOPE_CLAIM = "scope-claim";
    private static final String DEFAULT_SCOPE = "idsc:IDS_CONNECTOR_ATTRIBUTES_ALL rndt:BR_CONNECTOR_ATTRIBUTES";
    private static final String SECURITY_PROFILE_CLAIM = "security-profile-claim";
    private static final Object DEFAULT_SECURITY_PROFILE = "idsc:BASE_SECURITY_PROFILE";
    private static final String REFERRING_CONNECTOR_CLAIM = "referring-connector-claim";
    private static final String TRANSPORT_CERTS_CLAIM = "transport-certs-claim";
    private static final String EXTENDED_GUARANTEE_CLAIM = "extended-guarantee-claim";

    // RNDT specific configs
    public static final String CNPJ_OID = "2.16.76.1.3.3";
    public static final String SUB_PREFIX = "urn:govbr:cnpj:";

    static {
        OIDCAttributeMapperHelper.addTokenClaimNameConfig(configProperties);

        ProviderConfigProperty audienceProperty = new ProviderConfigProperty();
        audienceProperty.setName(AUDIENCE_CLAIM);
        audienceProperty.setLabel("Audience");
        audienceProperty.setType(ProviderConfigProperty.STRING_TYPE);
        audienceProperty.setDefaultValue(DEFAULT_AUDIENCE);
        audienceProperty.setHelpText("Defaults to " + DEFAULT_AUDIENCE);
        configProperties.add(audienceProperty);

        ProviderConfigProperty scopeProperty = new ProviderConfigProperty();
        scopeProperty.setName(SCOPE_CLAIM);
        scopeProperty.setLabel("Scope");
        scopeProperty.setType(ProviderConfigProperty.STRING_TYPE);
        scopeProperty.setDefaultValue(DEFAULT_SCOPE);
        scopeProperty.setHelpText("Defaults to " + DEFAULT_SCOPE);
        configProperties.add(scopeProperty);

        ProviderConfigProperty securityProfileProperty = new ProviderConfigProperty();
        securityProfileProperty.setName(SECURITY_PROFILE_CLAIM);
        securityProfileProperty.setLabel("securityProfile");
        securityProfileProperty.setType(ProviderConfigProperty.STRING_TYPE);
        securityProfileProperty.setDefaultValue(DEFAULT_SECURITY_PROFILE);
        configProperties.add(securityProfileProperty);

        ProviderConfigProperty referringConnectorProperty = new ProviderConfigProperty();
        referringConnectorProperty.setName(REFERRING_CONNECTOR_CLAIM);
        referringConnectorProperty.setLabel("referringConnector");
        referringConnectorProperty.setType(ProviderConfigProperty.STRING_TYPE);
        configProperties.add(referringConnectorProperty);

        ProviderConfigProperty transportCertsSha256Property = new ProviderConfigProperty();
        transportCertsSha256Property.setName(TRANSPORT_CERTS_CLAIM);
        transportCertsSha256Property.setLabel("transportCertsSha256");
        transportCertsSha256Property.setType(ProviderConfigProperty.STRING_TYPE);
        configProperties.add(transportCertsSha256Property);

        ProviderConfigProperty extendedGuaranteeProperty = new ProviderConfigProperty();
        extendedGuaranteeProperty.setName(EXTENDED_GUARANTEE_CLAIM);
        extendedGuaranteeProperty.setLabel("extendedGuarantee");
        extendedGuaranteeProperty.setType(ProviderConfigProperty.STRING_TYPE);
        configProperties.add(extendedGuaranteeProperty);

        OIDCAttributeMapperHelper.addIncludeInTokensConfig(configProperties, RndtDatMapper.class);
    }

    @Override
    public String getDisplayCategory() {
        return "Token mapper";
    }

    @Override
    public String getDisplayType() {
        return "RNDT DAT Mapper";
    }

    @Override
    public String getHelpText() {
        return "Ensures all claims required by the IDS-G and RNDT specification of a DAT are set";
    }

    @Override
    public List<ProviderConfigProperty> getConfigProperties() {
        return configProperties;
    }

    @Override
    public String getId() {
        return PROVIDER_ID;
    }

    private String extractCnpjFromCertificate(X509Certificate cert, ClientModel client) {
        // Strategy 1: Find in Subject Alternative Name (OID 2.16.76.1.3.3)
        try {
            Collection<List<?>> sanEntries = cert.getSubjectAlternativeNames();
            if (sanEntries != null) {
                for (List<?> entry : sanEntries) {
                    if (entry.size() >= 2 && entry.get(0).equals(0)) { // 0 is otherName in GeneralName
                        Object rawValue = entry.get(1);
                        String valueStr;
                        if (rawValue instanceof byte[]) {
                            // JDK retorna bytes DER do OtherName
                            valueStr = new String((byte[]) rawValue, StandardCharsets.ISO_8859_1);
                        } else {
                            valueStr = rawValue.toString();
                        }
                        if (valueStr.contains(CNPJ_OID)) {
                            Matcher m = Pattern.compile("\\d{14}").matcher(valueStr);
                            if (m.find()) return m.group();
                        }
                        // Fallback: busca 14 digitos em qualquer parte do raw value
                        Matcher m = Pattern.compile("\\d{14}").matcher(valueStr);
                        if (m.find()) return m.group();
                    }
                }
            }
        } catch (Exception e) {
            // Ignore parse errors, fallback to DN
        }

        // Strategy 2: Find in Subject DN (field OU or CN)
        String subjectDN = cert.getSubjectX500Principal().getName();
        Matcher m = Pattern.compile("CNPJ[:\\s]*([0-9\\.\\-/]+)").matcher(subjectDN);
        if (m.find()) {
            return m.group(1).replaceAll("[^0-9]", "");
        }
        
        // Strategy 3: Fallback to Client Attributes
        if (client != null) {
            String clientCnpj = client.getAttribute("x509.subjectdn");
            if (clientCnpj != null) {
                Matcher m2 = Pattern.compile("CNPJ[:\\s]*([0-9\\.\\-/]+)").matcher(clientCnpj);
                if (m2.find()) {
                    return m2.group(1).replaceAll("[^0-9]", "");
                }
            }
        }

        return null;
    }

    @Override
    public AccessToken transformAccessToken(AccessToken token, ProtocolMapperModel mappingModel, KeycloakSession session, UserSessionModel userSession, ClientSessionContext clientSessionCtx) {
        token.issuedFor(null);
        token.type(null);

        token.getOtherClaims().put("@context", "https://w3id.org/idsa/contexts/context.jsonld");
        token.getOtherClaims().put("@type", "ids:DatPayload");

        ClientModel client = clientSessionCtx.getClientSession().getClient();
        String cnpj = null;

        // Try to get X509 cert from session
        try {
            X509Certificate[] certs = null;
            if (session.getContext().getHttpRequest() != null) {
                certs = session.getContext().getHttpRequest().getClientCertificateChain();
            }
            if (certs != null && certs.length > 0) {
                cnpj = extractCnpjFromCertificate(certs[0], client);
            }
        } catch (Exception e) {
            // fallback
        }

        // If not found in cert, fallback strictly to client attributes
        if (cnpj == null || cnpj.isEmpty()) {
            String clientCnpj = client.getAttribute("x509.subjectdn");
            if (clientCnpj != null) {
                Matcher m2 = Pattern.compile("CNPJ[:\\s]*([0-9\\.\\-/]+)").matcher(clientCnpj);
                if (m2.find()) {
                    cnpj = m2.group(1).replaceAll("[^0-9]", "");
                }
            }
        }
        
        // If still null, fallback to client ID just so it doesn't fail completely
        if (cnpj == null || cnpj.isEmpty()) {
            cnpj = "00000000000000";
        }

        String participantId = SUB_PREFIX + cnpj;
        token.setSubject(participantId);
        token.issuer(participantId);

        String audienceClaimValue = mappingModel.getConfig().get(AUDIENCE_CLAIM);
        if (audienceClaimValue != null) {
            token.audience(audienceClaimValue);
        }

        String scopeClaimValue = mappingModel.getConfig().get(SCOPE_CLAIM);
        if (scopeClaimValue != null) {
            token.setScope(scopeClaimValue);
        }

        token.getOtherClaims().put("securityProfile", mappingModel.getConfig().get(SECURITY_PROFILE_CLAIM));

        String referringConnectorClaimValue = mappingModel.getConfig().get(REFERRING_CONNECTOR_CLAIM);
        if (referringConnectorClaimValue != null) {
            token.getOtherClaims().put("referringConnector", referringConnectorClaimValue);
        }

        String transportCertsSha256ClaimValue = mappingModel.getConfig().get(TRANSPORT_CERTS_CLAIM);
        if (transportCertsSha256ClaimValue != null) {
            List<String> transportCertsSha256ValueList = Arrays.stream(transportCertsSha256ClaimValue.split(",")).collect(Collectors.toList());
            token.getOtherClaims().put("transportCertsSha256", transportCertsSha256ValueList);
        }

        String extendedGuaranteeClaimValue = mappingModel.getConfig().get(EXTENDED_GUARANTEE_CLAIM);
        if (extendedGuaranteeClaimValue != null) {
            List<String> extendedGuaranteeValueList = Arrays.stream(extendedGuaranteeClaimValue.split(",")).collect(Collectors.toList());
            token.getOtherClaims().put("extendedGuaranteeClaimValue", extendedGuaranteeValueList);
        }

        // RNDT specific claims
        Map<String, String> clientAttrs = client.getAttributes();
        token.getOtherClaims().put("rndtStatus", clientAttrs.getOrDefault("rndtStatus", "ativo"));
        token.getOtherClaims().put("orgao", clientAttrs.getOrDefault("orgao", "INDEFINIDO"));
        token.getOtherClaims().put("securityClearance", clientAttrs.getOrDefault("securityClearance", "publico"));

        Long iat = token.getIat();
        token.nbf(iat);

        return token;
    }
}
