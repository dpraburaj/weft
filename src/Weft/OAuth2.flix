pub mod Weft.OAuth2 {
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.JArray
    use Weft.Body
    use Weft.Cache
    use Weft.Crypto
    use Weft.HttpClient
    use Weft.Jwt
    use Weft.Jwt.JwtClaims
    use Weft.OAuth2
    use Weft.OAuth2.OAuth2Config
    use Weft.OAuth2.OAuth2Token
    use Weft.OAuth2.PkceChallenge
    use Weft.Random
    use Weft.Url
    use Time.Clock

    ///
    /// OAuth 2.0 / OpenID Connect client configuration.
    ///
    pub enum OAuth2Config {
        case OAuth2Config({
            clientId     = String,
            clientSecret = String,
            authorizeUrl = String,
            tokenUrl     = String,
            userInfoUrl  = Option[String],
            issuer       = Option[String],
            jwksUrl      = Option[String],
            redirectUri  = String,
            scopes       = List[String]
        })
    }

    ///
    /// RFC 7636 PKCE (`S256`) verifier/challenge pair.
    ///
    pub enum PkceChallenge {
        case PkceChallenge({
            verifier  = String,
            challenge = String,
            method    = String
        })
    }

    ///
    /// Parsed OAuth 2.0 / OIDC token endpoint response.
    ///
    pub enum OAuth2Token {
        case OAuth2Token({
            accessToken  = String,
            tokenType    = String,
            expiresInSec = Option[Int64],
            refreshToken = Option[String],
            idToken      = Option[String],
            scope        = Option[String],
            raw          = Json
        })
    }

    // --- Config Constructors & Provider Presets ---

    pub def make(
        clientId: String,
        clientSecret: String,
        authorizeUrl: String,
        tokenUrl: String,
        redirectUri: String,
        scopes: List[String]
    ): OAuth2Config =
        OAuth2Config.OAuth2Config({
            clientId     = clientId,
            clientSecret = clientSecret,
            authorizeUrl = authorizeUrl,
            tokenUrl     = tokenUrl,
            userInfoUrl  = None,
            issuer       = None,
            jwksUrl      = None,
            redirectUri  = redirectUri,
            scopes       = scopes
        })

    pub def withUserInfoUrl(url: String, cfg: OAuth2Config): OAuth2Config =
        let OAuth2Config.OAuth2Config(r) = cfg;
        OAuth2Config.OAuth2Config({ userInfoUrl = Some(url) | r })

    ///
    /// Configures the expected OIDC `iss` (issuer) claim for ID token verification.
    ///
    pub def withIssuer(iss: String, cfg: OAuth2Config): OAuth2Config =
        let OAuth2Config.OAuth2Config(r) = cfg;
        OAuth2Config.OAuth2Config({ issuer = Some(iss) | r })

    ///
    /// Configures the OIDC provider's JWKS endpoint URL for ID token signature verification.
    ///
    pub def withJwksUrl(url: String, cfg: OAuth2Config): OAuth2Config =
        let OAuth2Config.OAuth2Config(r) = cfg;
        OAuth2Config.OAuth2Config({ jwksUrl = Some(url) | r })

    pub def issuer(cfg: OAuth2Config): Option[String]  = let OAuth2Config.OAuth2Config(r) = cfg; r#issuer
    pub def jwksUrl(cfg: OAuth2Config): Option[String] = let OAuth2Config.OAuth2Config(r) = cfg; r#jwksUrl

    pub def withScopes(scopes: List[String], cfg: OAuth2Config): OAuth2Config =
        let OAuth2Config.OAuth2Config(r) = cfg;
        OAuth2Config.OAuth2Config({ scopes = scopes | r })

    ///
    /// Ready-to-use GitHub OAuth 2.0 preset.
    ///
    pub def github(clientId: String, clientSecret: String, redirectUri: String): OAuth2Config =
        make(
            clientId,
            clientSecret,
            "https://github.com/login/oauth/authorize",
            "https://github.com/login/oauth/access_token",
            redirectUri,
            "read:user" :: "user:email" :: Nil
        ) |> withUserInfoUrl("https://api.github.com/user")

    ///
    /// Ready-to-use Google OAuth 2.0 / OIDC preset.
    ///
    pub def google(clientId: String, clientSecret: String, redirectUri: String): OAuth2Config =
        make(
            clientId,
            clientSecret,
            "https://accounts.google.com/o/oauth2/v2/auth",
            "https://oauth2.googleapis.com/token",
            redirectUri,
            "openid" :: "email" :: "profile" :: Nil
        )
            |> withUserInfoUrl("https://openidconnect.googleapis.com/v1/userinfo")
            |> withIssuer("https://accounts.google.com")
            |> withJwksUrl("https://www.googleapis.com/oauth2/v3/certs")

    // --- Accessors ---

    pub def pkceVerifier(p: PkceChallenge): String  = let PkceChallenge.PkceChallenge(r) = p; r#verifier
    pub def pkceChallenge(p: PkceChallenge): String = let PkceChallenge.PkceChallenge(r) = p; r#challenge
    pub def pkceMethod(p: PkceChallenge): String    = let PkceChallenge.PkceChallenge(r) = p; r#method

    pub def accessToken(t: OAuth2Token): String          = let OAuth2Token.OAuth2Token(r) = t; r#accessToken
    pub def tokenType(t: OAuth2Token): String            = let OAuth2Token.OAuth2Token(r) = t; r#tokenType
    pub def expiresInSec(t: OAuth2Token): Option[Int64]  = let OAuth2Token.OAuth2Token(r) = t; r#expiresInSec
    pub def refreshToken(t: OAuth2Token): Option[String] = let OAuth2Token.OAuth2Token(r) = t; r#refreshToken
    pub def idToken(t: OAuth2Token): Option[String]      = let OAuth2Token.OAuth2Token(r) = t; r#idToken
    pub def tokenScope(t: OAuth2Token): Option[String]   = let OAuth2Token.OAuth2Token(r) = t; r#scope
    pub def tokenRawJson(t: OAuth2Token): Json           = let OAuth2Token.OAuth2Token(r) = t; r#raw

    // --- PKCE & Authorization URL ---

    ///
    /// Generates an RFC 7636 PKCE `S256` verifier & SHA-256 Base64URL challenge using `Random`.
    ///
    pub def generatePkce(): PkceChallenge \ Random = {
        let verifier = Random.tokenBase64Url(48);
        let challenge = Crypto.base64UrlEncode(Crypto.sha256(Body.utf8Bytes(verifier)));
        PkceChallenge.PkceChallenge({
            verifier  = verifier,
            challenge = challenge,
            method    = "S256"
        })
    }

    ///
    /// Generates a cryptographically random OIDC `nonce` to bind an ID token to the browser session
    /// and prevent token replay attacks.
    ///
    pub def generateNonce(): String \ Random =
        Random.tokenBase64Url(24)

    ///
    /// Verifies an ID token's `nonce` claim against `expectedNonce` in constant time.
    ///
    pub def verifyNonce(expectedNonce: String, receivedNonce: String): Bool =
        not String.isEmpty(expectedNonce) and Crypto.constantTimeEq(expectedNonce, receivedNonce)

    ///
    /// Starts an OAuth 2.0 Authorization Code + PKCE (`S256`) flow, returning
    /// `(authorizationUrl, state, pkce)`. Store `state` and `pkceVerifier(pkce)` in the
    /// user's `Session` and redirect the browser (`303 See Other`) to `authorizationUrl`.
    ///
    /// For OpenID Connect (`openid` scope) where you verify `id_token`, prefer `startOidcAuth`
    /// which also generates and binds a replay-preventing `nonce`.
    ///
    pub def startAuth(cfg: OAuth2Config): (String, String, PkceChallenge) \ Random = {
        let state = Random.tokenBase64Url(24);
        let pkce = generatePkce();
        let url = authorizationUrl(cfg, state, Some(pkce));
        (url, state, pkce)
    }

    ///
    /// Starts an OpenID Connect Authorization Code + PKCE (`S256`) + `nonce` flow, returning
    /// `(authorizationUrl, state, pkce, nonce)`. Store `state`, `pkceVerifier(pkce)`, and `nonce`
    /// in the user's `Session`, then verify the returned ID token via `OAuth2.verifyIdToken`.
    ///
    pub def startOidcAuth(cfg: OAuth2Config): (String, String, PkceChallenge, String) \ Random = {
        let state = Random.tokenBase64Url(24);
        let pkce = generatePkce();
        let nonce = generateNonce();
        let url = authorizationUrlWithNonce(cfg, state, Some(pkce), Some(nonce));
        (url, state, pkce, nonce)
    }

    ///
    /// Builds the provider authorization URL with `state` and optional PKCE `S256` challenge.
    ///
    pub def authorizationUrl(cfg: OAuth2Config, state: String, pkceOpt: Option[PkceChallenge]): String =
        authorizationUrlWithNonce(cfg, state, pkceOpt, None)

    ///
    /// Builds the provider authorization URL with `state`, optional PKCE `S256` challenge,
    /// and optional OIDC `nonce`.
    ///
    pub def authorizationUrlWithNonce(
        cfg: OAuth2Config,
        state: String,
        pkceOpt: Option[PkceChallenge],
        nonceOpt: Option[String]
    ): String = {
        let OAuth2Config.OAuth2Config(c) = cfg;
        let baseParams =
            ("response_type", "code") ::
            ("client_id",     c#clientId) ::
            ("redirect_uri",  c#redirectUri) ::
            ("state",         state) ::
            Nil;
        let withScope = if (List.isEmpty(c#scopes))
            baseParams
        else
            List.append(baseParams, ("scope", String.intercalate(" ", c#scopes)) :: Nil);
        let withPkce = match pkceOpt {
            case None => withScope
            case Some(p) =>
                List.append(
                    withScope,
                    ("code_challenge", pkceChallenge(p)) ::
                    ("code_challenge_method", pkceMethod(p)) ::
                    Nil
                )
        };
        let allParams = match nonceOpt {
            case Some(n) if not String.isEmpty(n) => List.append(withPkce, ("nonce", n) :: Nil)
            case _                                => withPkce
        };
        let qs = Url.encodeQuery(allParams);
        let sep = if (String.contains({substr = "?"}, c#authorizeUrl)) "&" else "?";
        "${c#authorizeUrl}${sep}${qs}"
    }

    ///
    /// Verifies the callback `state` parameter against the session-stored `expectedState`
    /// in constant time to prevent OAuth login CSRF.
    ///
    pub def verifyState(expectedState: String, receivedState: String): Bool =
        not String.isEmpty(expectedState) and Crypto.constantTimeEq(expectedState, receivedState)

    // --- Token Exchange & UserInfo (over `Weft.HttpClient` — 100% pure-testable!) ---

    ///
    /// Exchanges an authorization `code` (and optional PKCE `code_verifier`) at `tokenUrl`
    /// for an `OAuth2Token`.
    ///
    pub def exchangeCode(
        cfg: OAuth2Config,
        code: String,
        pkceVerifierOpt: Option[String]
    ): Result[String, OAuth2Token] \ HttpClient = {
        let OAuth2Config.OAuth2Config(c) = cfg;
        let baseFields =
            ("grant_type",    "authorization_code") ::
            ("code",          code) ::
            ("redirect_uri",  c#redirectUri) ::
            ("client_id",     c#clientId) ::
            ("client_secret", c#clientSecret) ::
            Nil;
        let fields = match pkceVerifierOpt {
            case Some(v) if not String.isEmpty(v) => List.append(baseFields, ("code_verifier", v) :: Nil)
            case _                                => baseFields
        };
        let req = HttpClient.postFormReq(c#tokenUrl, fields)
            |> HttpClient.withHeader("Accept", "application/json");
        match HttpClient.send(req) {
            case Err(e) => Err("OAuth2 token request failed: ${e}")
            case Ok(resp) =>
                if (not HttpClient.resIsSuccess(resp))
                    Err("OAuth2 token endpoint returned HTTP ${HttpClient.resStatus(resp)}: ${HttpClient.resBody(resp)}")
                else
                    match HttpClient.resParseJson(resp) {
                        case Err(e) => Err("Invalid OAuth2 token JSON: ${e}")
                        case Ok(j) =>
                            match (Result.toOption(FromJson.decodeAtKey("access_token", j)): Option[String]) {
                                case None => Err("OAuth2 token response missing 'access_token'")
                                case Some(tok) =>
                                    Ok(OAuth2Token.OAuth2Token({
                                        accessToken  = tok,
                                        tokenType    = Option.getWithDefault("Bearer", Result.toOption(FromJson.decodeAtKey("token_type", j))),
                                        expiresInSec = Result.toOption(FromJson.decodeAtKey("expires_in", j)),
                                        refreshToken = Result.toOption(FromJson.decodeAtKey("refresh_token", j)),
                                        idToken      = Result.toOption(FromJson.decodeAtKey("id_token", j)),
                                        scope        = Result.toOption(FromJson.decodeAtKey("scope", j)),
                                        raw          = j
                                    }))
                            }
                    }
        }
    }

    ///
    /// Fetches the authenticated user's profile JSON from `userInfoUrl` using `accessToken`.
    ///
    pub def fetchUserInfo(cfg: OAuth2Config, accessTokenStr: String): Result[String, Json] \ HttpClient = {
        let OAuth2Config.OAuth2Config(c) = cfg;
        match c#userInfoUrl {
            case None => Err("No userInfoUrl configured on OAuth2Config")
            case Some(url) =>
                let req = HttpClient.getReq(url)
                    |> HttpClient.withBearer(accessTokenStr)
                    |> HttpClient.withHeader("Accept", "application/json");
                match HttpClient.send(req) {
                    case Err(e) => Err("OAuth2 userinfo request failed: ${e}")
                    case Ok(resp) =>
                        if (not HttpClient.resIsSuccess(resp))
                            Err("OAuth2 userinfo returned HTTP ${HttpClient.resStatus(resp)}: ${HttpClient.resBody(resp)}")
                        else
                            Result.mapErr(e -> "${e}", HttpClient.resParseJson(resp))
                }
        }
    }

    // --- OIDC ID Token Verification ---

    ///
    /// Verifies the `id_token` inside `token` per OpenID Connect Core §3.1.3.7:
    /// - Cryptographic signature against `cfg`'s configured `jwksUrl` (cached in `Cache` for 1 hour)
    /// - Mandatory `exp` (and `nbf` if present)
    /// - Exact `iss` matching `cfg`'s configured `issuer`
    /// - `aud` containing `cfg`'s `clientId`, plus `azp == clientId` when `aud` has multiple entries
    /// - Constant-time `nonce` verification whenever `expectedNonceOpt` is `Some(nonce)`
    ///
    pub def verifyIdToken(
        cfg: OAuth2Config,
        expectedNonceOpt: Option[String],
        token: OAuth2Token
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} =
        verifyIdTokenWithCacheTtl(cfg, 3600000i64, expectedNonceOpt, token)

    ///
    /// Like `verifyIdToken`, with an explicit JWKS cache TTL in milliseconds.
    ///
    pub def verifyIdTokenWithCacheTtl(
        cfg: OAuth2Config,
        jwksCacheTtlMs: Int64,
        expectedNonceOpt: Option[String],
        token: OAuth2Token
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} =
        match idToken(token) {
            case None      => Err("OAuth2 token response does not contain an 'id_token'")
            case Some(raw) => verifyIdTokenStr(cfg, jwksCacheTtlMs, expectedNonceOpt, raw)
        }

    ///
    /// Verifies a raw OIDC `id_token` JWT string against `cfg` (`jwksUrl`, `issuer`, `clientId`,
    /// `azp` on multi-audience tokens, mandatory `exp`, and optional `expectedNonceOpt`).
    ///
    pub def verifyIdTokenStr(
        cfg: OAuth2Config,
        jwksCacheTtlMs: Int64,
        expectedNonceOpt: Option[String],
        rawIdToken: String
    ): Result[String, JwtClaims] \ {HttpClient, Cache, Clock} = {
        let OAuth2Config.OAuth2Config(c) = cfg;
        match (c#jwksUrl, c#issuer) {
            case (None, _) => Err("No jwksUrl configured on OAuth2Config (call OAuth2.withJwksUrl)")
            case (_, None) => Err("No issuer configured on OAuth2Config (call OAuth2.withIssuer)")
            case (Some(jwks), Some(iss)) =>
                let validation = Jwt.defaultValidation()
                    |> Jwt.withExpectedIssuer(iss)
                    |> Jwt.withExpectedAudience(c#clientId)
                    |> Jwt.withRequireExpiration(true);
                match Jwt.verifyWithJwksUrl(jwks, jwksCacheTtlMs, validation, rawIdToken) {
                    case Err(e) => Err("OIDC ID token verification failed: ${e}")
                    case Ok(claims) =>
                        let payload = Jwt.rawJson(claims);
                        let isMultiAud = match FromJson.getAtKey("aud", payload) {
                            case Ok(JArray(auds)) => Vector.length(auds) > 1
                            case _                => false
                        };
                        let azpOk = match FromJson.getAtKey("azp", payload) {
                            case Ok(azpJson) =>
                                (FromJson.fromJson(azpJson): Result[_, String]) == Ok(c#clientId)
                            case Err(_) =>
                                not isMultiAud
                        };
                        if (not azpOk)
                            Err("OIDC ID token verification failed: 'azp' claim must match client_id")
                        else
                            match expectedNonceOpt {
                                case None => Ok(claims)
                                case Some(expectedNonce) =>
                                    match Jwt.claimString("nonce", claims) {
                                        case Some(receivedNonce) if verifyNonce(expectedNonce, receivedNonce) =>
                                            Ok(claims)
                                        case Some(_) =>
                                            Err("OIDC ID token verification failed: 'nonce' mismatch")
                                        case None =>
                                            Err("OIDC ID token verification failed: missing required 'nonce' claim")
                                    }
                            }
                }
        }
    }

}
