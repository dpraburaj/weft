pub mod Weft.OAuth2 {
    use Weft.Body
    use Weft.ClientRequest
    use Weft.ClientResponse
    use Weft.Crypto
    use Weft.HttpClient
    use Weft.Json
    use Weft.OAuth2
    use Weft.OAuth2.OAuth2Config
    use Weft.OAuth2.OAuth2Token
    use Weft.OAuth2.PkceChallenge
    use Weft.Random
    use Weft.Url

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
            redirectUri  = redirectUri,
            scopes       = scopes
        })

    pub def withUserInfoUrl(url: String, cfg: OAuth2Config): OAuth2Config =
        let OAuth2Config.OAuth2Config(r) = cfg;
        OAuth2Config.OAuth2Config({ userInfoUrl = Some(url) | r })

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
        ) |> withUserInfoUrl("https://openidconnect.googleapis.com/v1/userinfo")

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
    /// Starts an OAuth 2.0 / OIDC Authorization Code + PKCE (`S256`) flow, returning
    /// `(authorizationUrl, state, pkce)`. Store `state` and `pkceVerifier(pkce)` in the
    /// user's `Session` and redirect the browser (`303 See Other`) to `authorizationUrl`.
    ///
    pub def startAuth(cfg: OAuth2Config): (String, String, PkceChallenge) \ Random = {
        let state = Random.tokenBase64Url(24);
        let pkce = generatePkce();
        let url = authorizationUrl(cfg, state, Some(pkce));
        (url, state, pkce)
    }

    ///
    /// Builds the provider authorization URL with `state` and optional PKCE `S256` challenge.
    ///
    pub def authorizationUrl(cfg: OAuth2Config, state: String, pkceOpt: Option[PkceChallenge]): String = {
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
        let allParams = match pkceOpt {
            case None => withScope
            case Some(p) =>
                List.append(
                    withScope,
                    ("code_challenge", pkceChallenge(p)) ::
                    ("code_challenge_method", pkceMethod(p)) ::
                    Nil
                )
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
        let req = ClientRequest.postForm(c#tokenUrl, fields)
            |> ClientRequest.withHeader("Accept", "application/json");
        match HttpClient.send(req) {
            case Err(e) => Err("OAuth2 token request failed: ${e}")
            case Ok(resp) =>
                if (not ClientResponse.isSuccess(resp))
                    Err("OAuth2 token endpoint returned HTTP ${ClientResponse.status(resp)}: ${ClientResponse.body(resp)}")
                else
                    match ClientResponse.parseJson(resp) {
                        case Err(e) => Err("Invalid OAuth2 token JSON: ${e}")
                        case Ok(j) =>
                            match Option.flatMap(Json.asString, Json.getField("access_token", j)) {
                                case None => Err("OAuth2 token response missing 'access_token'")
                                case Some(tok) =>
                                    Ok(OAuth2Token.OAuth2Token({
                                        accessToken  = tok,
                                        tokenType    = Option.getWithDefault("Bearer", Option.flatMap(Json.asString, Json.getField("token_type", j))),
                                        expiresInSec = Option.flatMap(Json.asInt64, Json.getField("expires_in", j)),
                                        refreshToken = Option.flatMap(Json.asString, Json.getField("refresh_token", j)),
                                        idToken      = Option.flatMap(Json.asString, Json.getField("id_token", j)),
                                        scope        = Option.flatMap(Json.asString, Json.getField("scope", j)),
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
                let req = ClientRequest.get(url)
                    |> ClientRequest.withBearer(accessTokenStr)
                    |> ClientRequest.withHeader("Accept", "application/json");
                match HttpClient.send(req) {
                    case Err(e) => Err("OAuth2 userinfo request failed: ${e}")
                    case Ok(resp) =>
                        if (not ClientResponse.isSuccess(resp))
                            Err("OAuth2 userinfo returned HTTP ${ClientResponse.status(resp)}: ${ClientResponse.body(resp)}")
                        else
                            ClientResponse.parseJson(resp)
                }
        }
    }

}
