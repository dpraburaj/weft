pub mod Weft.Auth {
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Csrf
    use Weft.Handler
    use Weft.HttpError
    use Weft.OptionalAuth
    use Weft.Random
    use Weft.Req
    use Weft.Response
    use Weft.Session

    ///
    /// Capability effect representing an authenticated caller.
    ///
    pub eff Auth {
        def principal(): Principal
    }

    ///
    /// Authenticated identity provided by the `Auth` effect.
    ///
    pub enum Principal {
        case Principal({
            id    = String,
            name  = String,
            roles = List[String]
        })
    }

    instance Eq[Principal] {
        pub def eq(a: Principal, b: Principal): Bool =
            let Principal.Principal(x) = a;
            let Principal.Principal(y) = b;
            x#id == y#id and x#name == y#name and x#roles == y#roles
    }

    pub def makePrincipal(id: String, name: String, roles: List[String]): Principal =
        Principal.Principal({ id = id, name = name, roles = roles })

    pub def principalId(p: Principal): String          = let Principal.Principal(r) = p; r#id
    pub def principalName(p: Principal): String        = let Principal.Principal(r) = p; r#name
    pub def principalRoles(p: Principal): List[String] = let Principal.Principal(r) = p; r#roles
    pub def principalHasRole(role: String, p: Principal): Bool = List.memberOf(role, principalRoles(p))

    ///
    /// Default session key storing the logged-in user's ID.
    ///
    pub def sessionUserIdKey(): String = "_weft_auth_user_id"

    pub def current(): Principal \ Auth             = Auth.principal()
    pub def userId(): String \ Auth                 = principalId(Auth.principal())
    pub def userName(): String \ Auth               = principalName(Auth.principal())
    pub def roles(): List[String] \ Auth            = principalRoles(Auth.principal())
    pub def hasRole(role: String): Bool \ Auth      = principalHasRole(role, Auth.principal())

    ///
    /// Ensures the authenticated principal has `role`, raising `403 Forbidden` otherwise.
    ///
    pub def requireRole(role: String): Unit \ {Auth, HttpError} =
        if (hasRole(role))
            ()
        else
            HttpError.forbidden("Missing required role '${role}'")

    ///
    /// Logs a user into the current `Session`, rotating the session ID first to prevent
    /// session fixation while preserving pre-login session data (such as a guest cart).
    ///
    pub def loginSession(uid: String): Unit \ Session = {
        let _ = Session.regenerate();
        Session.put(sessionUserIdKey(), uid)
    }

    ///
    /// Logs a user into the current `Session`, rotating BOTH the session ID and the active
    /// CSRF synchronizer token to prevent pre-login CSRF token fixation.
    ///
    pub def loginSessionWithCsrfRotation(uid: String): Unit \ {Session, Random} = {
        loginSession(uid);
        let _ = Csrf.rotateToken();
        ()
    }

    ///
    /// Logs out the current user by destroying the active `Session`.
    ///
    pub def logoutSession(): Unit \ Session =
        Session.destroy()

    ///
    /// Discharges `Auth` by supplying a known `Principal` (ideal for tests and internal calls).
    ///
    pub def runWithPrincipal(p: Principal, f: Unit -> a \ ef): a \ (ef - Auth) =
        run {
            f()
        } with handler Auth {
            def principal(k) = k(p)
        }

    ///
    /// Discharges `Auth` by invoking a generic principal loader `load`, raising
    /// `401 Unauthorized` via `HttpError` if `None` is returned.
    ///
    pub def runWithLoader(
        load: Unit -> Option[Principal] \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - Auth) + HttpError + ef2 = {
        let p = load() |> HttpError.orUnauthorized("Authentication required");
        runWithPrincipal(p, f)
    }

    ///
    /// Discharges `Auth` by extracting a Bearer token from `Req`, verifying it with `verify`,
    /// and raising `401 Unauthorized` via `HttpError` if missing or rejected.
    ///
    pub def runWithBearer(verify: String -> Option[Principal] \ ef2, f: Unit -> a \ ef1): a \ (ef1 - Auth) + {Req, HttpError} + ef2 =
        let token = Req.requireBearerToken();
        let p = verify(token) |> HttpError.orUnauthorized("Invalid or expired Bearer token");
        runWithPrincipal(p, f)

    ///
    /// Discharges `Auth` by reading the logged-in user ID from `Session` (under `sessionUserIdKey()`),
    /// resolving it via `loadUser`, and raising `401 Unauthorized` if absent or unknown.
    ///
    pub def runWithSession(
        loadUser: String -> Option[Principal] \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - Auth) + {Session, HttpError} + ef2 =
        runWithSessionKey(sessionUserIdKey(), loadUser, f)

    ///
    /// Like `runWithSession`, using a custom session key for the user ID.
    ///
    pub def runWithSessionKey(
        key: String,
        loadUser: String -> Option[Principal] \ ef2,
        f: Unit -> a \ ef1
    ): a \ (ef1 - Auth) + {Session, HttpError} + ef2 = {
        let uid = Session.get(key) |> HttpError.orUnauthorized("Authentication required");
        let p = loadUser(uid) |> HttpError.orUnauthorized("Invalid or expired user session");
        runWithPrincipal(p, f)
    }

    // --- Route Middleware (for `Router.withMiddleware`) ---

    ///
    /// Route middleware discharging `Auth` by verifying a Bearer token from `Req`.
    /// Raises `401 Unauthorized` via `HttpError` if missing or invalid.
    ///
    pub def bearer(
        verify: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Req, HttpError} + ef2] = () ->
        runWithBearer(verify, h)

    ///
    /// Route middleware discharging `Auth` from the active `Session`, resolving the stored
    /// user ID via `loadUser` or raising `401 Unauthorized`.
    ///
    pub def session(
        loadUser: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + {Session, HttpError} + ef2] = () ->
        runWithSession(loadUser, h)

    ///
    /// SSR route middleware discharging `Auth` from the active `Session`, redirecting
    /// unauthenticated users with `303 See Other` to `loginUrl`.
    ///
    pub def sessionOrRedirect(
        loginUrl: String,
        loadUser: String -> Option[Principal] \ ef2,
        h: Handler[ef1]
    ): Handler[(ef1 - Auth) + Session + ef2] = () -> {
        let pOpt = match Session.get(sessionUserIdKey()) {
            case Some(uid) => loadUser(uid)
            case None      => None
        };
        match pOpt {
            case Some(p) => runWithPrincipal(p, h)
            case None    => Response.seeOther(loginUrl)
        }
    }

    ///
    /// Route middleware discharging `Auth` from an ambient `OptionalAuth` effect
    /// (raising `401 Unauthorized` for anonymous visitors).
    ///
    pub def fromOptional(h: Handler[ef]): Handler[(ef - Auth) + {OptionalAuth, HttpError}] = () -> {
        let p = OptionalAuth.requireAuth();
        runWithPrincipal(p, h)
    }

    ///
    /// SSR route middleware discharging `Auth` from an ambient `OptionalAuth` effect,
    /// redirecting anonymous visitors with `303 See Other` to `loginUrl`.
    ///
    pub def fromOptionalOrRedirect(loginUrl: String, h: Handler[ef]): Handler[(ef - Auth) + OptionalAuth] = () ->
        match OptionalAuth.current() {
            case Some(p) => runWithPrincipal(p, h)
            case None    => Response.seeOther(loginUrl)
        }

    ///
    /// Route middleware guarding a route or sub-router by requiring a specific role (`403 Forbidden`).
    ///
    pub def guardRole(role: String, h: Handler[ef]): Handler[ef + {Auth, HttpError}] = () -> {
        requireRole(role);
        checked_ecast(h())
    }

}
