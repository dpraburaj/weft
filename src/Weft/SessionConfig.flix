pub mod Weft.SessionConfig {
    use Weft.SameSite
    use Weft.SessionConfig

    ///
    /// Configuration for signed cookie-backed sessions (`Middleware.session`).
    ///
    pub enum SessionConfig {
        case SessionConfig({
            cookieName            = String,
            secret                = String,
            previousSecrets       = List[String],
            ttlSeconds            = Int32,
            slidingExpiration     = Bool,
            slidingRefreshSeconds = Option[Int32],
            path                  = String,
            domain                = Option[String],
            httpOnly              = Bool,
            secure                = Bool,
            sameSite              = SameSite
        })
    }

    ///
    /// Creates a `SessionConfig` signed with `secret` and sensible defaults:
    /// - cookie `"weft_session"`, `Path=/`, `HttpOnly=true`, `SameSite=Lax`
    /// - 7-day TTL (`604800` seconds)
    /// - `Secure=false` by default for local HTTP dev (call `withSecure(true)` in HTTPS prod!)
    /// - Zero-downtime key rotation via `withPreviousSecret` / `withPreviousSecrets`
    /// - Optional sliding expiration via `withSlidingExpiration` / `withSlidingRefreshSeconds`
    ///
    pub def default(secret: String): SessionConfig =
        SessionConfig.SessionConfig({
            cookieName            = "weft_session",
            secret                = secret,
            previousSecrets       = Nil,
            ttlSeconds            = 604800,
            slidingExpiration     = false,
            slidingRefreshSeconds = None,
            path                  = "/",
            domain                = None,
            httpOnly              = true,
            secure                = false,
            sameSite              = SameSite.Lax
        })

    pub def cookieName(cfg: SessionConfig): String            = let SessionConfig.SessionConfig(r) = cfg; r#cookieName
    pub def secret(cfg: SessionConfig): String                = let SessionConfig.SessionConfig(r) = cfg; r#secret
    pub def previousSecrets(cfg: SessionConfig): List[String] = let SessionConfig.SessionConfig(r) = cfg; r#previousSecrets
    pub def ttlSeconds(cfg: SessionConfig): Int32             = let SessionConfig.SessionConfig(r) = cfg; r#ttlSeconds
    pub def slidingExpiration(cfg: SessionConfig): Bool       = let SessionConfig.SessionConfig(r) = cfg; r#slidingExpiration
    pub def slidingRefreshSeconds(cfg: SessionConfig): Int32 =
        let SessionConfig.SessionConfig(r) = cfg;
        match r#slidingRefreshSeconds {
            case Some(secs) => Int32.max(0, secs)
            case None       => Int32.max(1, r#ttlSeconds / 2)
        }
    pub def path(cfg: SessionConfig): String                  = let SessionConfig.SessionConfig(r) = cfg; r#path
    pub def domain(cfg: SessionConfig): Option[String]        = let SessionConfig.SessionConfig(r) = cfg; r#domain
    pub def httpOnly(cfg: SessionConfig): Bool                = let SessionConfig.SessionConfig(r) = cfg; r#httpOnly
    pub def secure(cfg: SessionConfig): Bool                  = let SessionConfig.SessionConfig(r) = cfg; r#secure
    pub def sameSite(cfg: SessionConfig): SameSite            = let SessionConfig.SessionConfig(r) = cfg; r#sameSite

    pub def withCookieName(name: String, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ cookieName = name | r })

    ///
    /// Appends a retired signing secret so existing session cookies remain valid and are
    /// transparently re-signed with the primary `secret` on the user's next request.
    ///
    pub def withPreviousSecret(oldSecret: String, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        if (String.isEmpty(oldSecret))
            cfg
        else
            SessionConfig.SessionConfig({ previousSecrets = List.append(r#previousSecrets, oldSecret :: Nil) | r })

    ///
    /// Sets the ordered list of retired signing secrets accepted during key rotation.
    ///
    pub def withPreviousSecrets(oldSecrets: List[String], cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        let nonEmpty = List.filter(s -> not String.isEmpty(s), oldSecrets);
        SessionConfig.SessionConfig({ previousSecrets = nonEmpty | r })

    pub def withTtlSeconds(secs: Int32, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ ttlSeconds = secs | r })

    ///
    /// Enables or disables sliding session expiration. When enabled, active sessions have
    /// their TTL and cookie `Max-Age` automatically extended once `slidingRefreshSeconds`
    /// (default: half of `ttlSeconds`) have elapsed since the last save.
    ///
    pub def withSlidingExpiration(flag: Bool, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ slidingExpiration = flag | r })

    ///
    /// Enables sliding session expiration and sets the minimum interval (in seconds) between
    /// automatic TTL extensions (use `0` to extend on every authenticated request).
    ///
    pub def withSlidingRefreshSeconds(secs: Int32, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({
            slidingExpiration     = true,
            slidingRefreshSeconds = Some(Int32.max(0, secs))
            | r
        })

    pub def withPath(p: String, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ path = p | r })

    pub def withDomain(d: String, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ domain = Some(d) | r })

    pub def withHttpOnly(flag: Bool, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ httpOnly = flag | r })

    pub def withSecure(flag: Bool, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ secure = flag | r })

    pub def withSameSite(ss: SameSite, cfg: SessionConfig): SessionConfig =
        let SessionConfig.SessionConfig(r) = cfg;
        SessionConfig.SessionConfig({ sameSite = ss | r })

}
