pub mod Features.Auth.AuthFeature {
    use Features.Admin.AdminSecurityStore
    use Features.Auth.AuthViews
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.StoreSettingsStore
    use Shared.Codecs
    use Shared.Domain
    use Shared.Domain.StoreSettings
    use Shared.Money
    use Shared.Totp
    use Time.Clock
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.Crypto
    use weft::Weft.CsrfConfig
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.Middleware
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.RateLimitConfig
    use weft::Weft.RateLimiter
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Status
    use weft::Weft.Validate
    use weft::Weft.ValidationErrors

    // --- Slice Route Builders ---

    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, UserStore, CartStore, ProductExtrasStore}] =
        Router.empty()
            |> Router.get("/setup", setupPage)
            |> Router.get("/login", loginPage)
            |> Router.get("/login/2fa", login2faPage)
            |> Router.get("/register", registerPage)
            |> Router.get("/forgot-password", forgotPasswordPage)
            |> Router.get("/reset-password/:token", resetPasswordPage)
            |> Router.get("/downloads/:token", downloadFile)

    pub def mutationRoutes(passwordIterations: Int32): Router[{Req, HttpError, OptionalAuth, Session, Random, RateLimiter, Clock, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore}] = {
        let authThrottle = RateLimitConfig.perMinute(10) |> RateLimitConfig.withPrefix("auth");
        let throttledAuth: Router[{Req, HttpError, OptionalAuth, Session, Random, RateLimiter, Clock, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore}] =
            Router.empty()
                |> Router.post("/setup", () -> setupPost(passwordIterations))
                |> Router.post("/login", loginPost)
                |> Router.post("/login/2fa", login2faPost)
                |> Router.post("/register", () -> registerPost(passwordIterations))
                |> Router.post("/forgot-password", forgotPasswordPost)
                |> Router.post("/reset-password/:token", () -> resetPasswordPost(passwordIterations))
                |> Router.withMiddleware(Middleware.throttleRoute(authThrottle, clientIpKey));
        throttledAuth |> Router.post("/logout", logoutPost)
    }

    pub def accountRoutes(csrfCfg: CsrfConfig, passwordIterations: Int32): Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, ProductExtrasStore, StoreCreditAndSegmentStore}] = {
        let base: Router[{Req, HttpError, Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, ProductExtrasStore, StoreCreditAndSegmentStore}] =
            Router.empty()
                |> Router.get("/account", accountPage)
                |> Router.get("/account/downloads", downloadsPage)
                |> Router.post("/account/profile", updateProfilePost)
                |> Router.post("/account/password", () -> changePasswordPost(passwordIterations))
                |> Router.post("/account/addresses", addAddressPost)
                |> Router.post("/account/addresses/:id/default", setDefaultAddressPost)
                |> Router.post("/account/addresses/:id/delete", deleteAddressPost)
                |> Router.get("/wishlist", wishlistPage)
                |> Router.get("/account/wishlist", wishlistPage)
                |> Router.post("/wishlist/toggle", toggleWishlistPost)
                |> Router.post("/wishlist/:pid/move-to-cart", moveWishlistItemToCartPost)
                |> Router.post("/wishlist/add-all-to-cart", addAllWishlistToCartPost);
        let withCsrf: Router[{Req, HttpError, Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, UserStore, CartStore, ProductExtrasStore, StoreCreditAndSegmentStore}] =
            base |> Router.withMiddleware(Middleware.csrf(csrfCfg));
        withCsrf |> Router.withMiddleware(Middleware.sessionAuthOrRedirect("/login", Features.Auth.loadPrincipalByIdStr))
    }

    pub def downloadsPage(): HtmlDoc \ {HttpError, Auth, Session, Random, StoreSettingsStore, CartStore, ProductExtrasStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let settings = StoreSettingsStore.getStoreSettings();
        let dls = ProductExtrasStore.listCustomerDownloads(uid);
        AuthViews.downloadsPage(settings, Some(Auth.current()), Shared.CartContext.authCount(), dls, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def downloadFile(): Response \ {Req, HttpError, ProductExtrasStore} = {
        let tok = Req.requireParam("token");
        match ProductExtrasStore.consumeDownload(tok) {
            case Err(msg) =>
                HttpError.forbidden(msg)
            case Ok((_, dl)) =>
                let fileName = if (String.isEmpty(String.trim(dl#fileUrl))) "download.txt" else dl#fileUrl;
                Response.text(dl#fileContent)
                    |> Response.withHeader("Content-Type", dl#mimeType)
                    |> Response.withHeader("Content-Disposition", "attachment; filename=\"${fileName}\"")
        }
    }

    def clientIpKey(): String \ Req =
        match Req.header("X-Forwarded-For") {
            case Some(raw) =>
                match List.head(String.splitOn({substr = ","}, raw)) {
                    case Some(first) if not String.isEmpty(String.trim(first)) => String.trim(first)
                    case _ => "local"
                }
            case None =>
                Option.getWithDefault("local", Req.header("X-Real-IP"))
        }

    // --- First-Run Setup Wizard (Active ONLY when no admin user exists!) ---

    pub def setupPage(): Response \ {Session, Random, UserStore} = {
        if (UserStore.hasAnyAdmin()) {
            Response.seeOther("/")
        } else {
            let initMap = Map#{ "currency_code" => "USD" };
            let fv = FormView.fromMap(Codecs.setupWizardCodec(), initMap, ValidationErrors.empty())
                |> FormView.withSessionCsrf
                |> FormView.withIdPrefix("setup-");
            IntoResponse.intoResponse(AuthViews.setupWizardPage(fv, Session.takeFlash("err")))
        }
    }

    pub def setupPost(passwordIterations: Int32): Response \ {Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, UserStore} = {
        if (UserStore.hasAnyAdmin()) {
            HttpError.forbidden("Store setup has already been completed")
        } else {
            let rawForm = Req.formParams();
            let codec = Codecs.setupWizardCodec();
            match Codec.decodeFormMap(codec, rawForm) {
                case Err(errs) =>
                    let fv = FormView.fromMap(codec, rawForm, errs)
                        |> FormView.withSessionCsrf
                        |> FormView.withIdPrefix("setup-");
                    IntoResponse.intoResponse(AuthViews.setupWizardPage(fv, None))
                        |> Response.withStatus(Status.unprocessableEntity())
                case Ok(inp) =>
                    let sym = Money.currencySymbolFor(inp#currencyCode);
                    let defSettings = Domain.defaultStoreSettings();
                    let newSettings: StoreSettings = {
                        storeName              = inp#storeName,
                        tagline                = "Official online storefront of ${inp#storeName}.",
                        announcementText       = "WELCOME TO ${String.toUpperCase(inp#storeName)} · FREE SHIPPING ON ORDERS OVER ${Money.formatCentsIn(sym, 7500i64)}",
                        freeShipThresholdCents = 7500i64,
                        supportEmail           = inp#supportEmail,
                        storeAddress           = "",
                        currencyCode           = inp#currencyCode,
                        currencySymbol         = sym,
                        heroKicker             = "OFFICIAL STORE",
                        heroTitle              = "Welcome to ${inp#storeName}.",
                        heroSubtitle           = "Browse our catalog with fast checkout and live order tracking.",
                        accentColor            = defSettings#accentColor,
                        paymentMode            = "sandbox",
                        guestCheckoutEnabled   = true
                    };
                    StoreSettingsStore.updateStoreSettings(newSettings);
                    if (List.isEmpty(CatalogStore.listCategories())) {
                        let _ = CatalogStore.createCategory("featured", "Featured", "Featured items");
                        ()
                    } else ();
                    if (List.isEmpty(InventoryStore.listLocations())) {
                        let _ = InventoryStore.createLocation("Main Warehouse", "Headquarters", "United States");
                        ()
                    } else ();
                    let hash = Crypto.hashPasswordWithIterations(passwordIterations, inp#adminPass);
                    let adminId = UserStore.createAdminUser(inp#adminEmail, inp#adminName, hash);
                    StoreSettingsStore.recordAudit(inp#adminName, "store.setup", "settings", "Initialized store '${inp#storeName}' (${inp#currencyCode})");
                    Auth.loginSession("${adminId}");
                    Session.putFlash("ok", "Store '${inp#storeName}' is ready! Start by adding products or importing a CSV.");
                    Response.seeOther("/admin")
            }
        }
    }

    // --- Public Auth & Password Reset Handlers ---

    pub def loginPage(): HtmlDoc \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let flashOk = Session.takeFlash("ok");
        let flashErr = Session.takeFlash("err");
        AuthViews.loginPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), "", None, flashOk, flashErr)
    }

    pub def loginPost(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore} = {
        let form = Req.formParams();
        let email = Map.getWithDefault("email", "", form) |> String.trim;
        let pass = Map.getWithDefault("password", "", form);
        let settings = StoreSettingsStore.getStoreSettings();
        match UserStore.findByEmail(email) {
            case Some(user) if Crypto.verifyPassword(pass, user#passwordHash) =>
                let needs2fa = user#role == "admin" and match AdminSecurityStore.getTwoFactor(user#id) {
                    case Some(tf) if tf#enabled => true
                    case _                      => false
                };
                if (needs2fa) {
                    Session.put("pending_2fa_uid", "${user#id}");
                    Response.seeOther("/login/2fa")
                } else {
                    let guestOpt = Session.get("guest_cart_key");
                    Option.forEach(gk -> CartStore.mergeGuestIntoUser(gk, "user:${user#id}"), guestOpt);
                    Session.remove("guest_cart_key");
                    Auth.loginSession("${user#id}");
                    Session.putFlash("ok", "Welcome back, ${user#name}!");
                    Response.seeOther("/")
                }
            case _ =>
                let doc = AuthViews.loginPage(
                    settings,
                    OptionalAuth.current(),
                    Shared.CartContext.currentCount(),
                    email,
                    Some("Invalid email or password."),
                    None,
                    None
                );
                IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
        }
    }

    pub def login2faPage(): Response \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} =
        match Session.get("pending_2fa_uid") {
            case None => Response.seeOther("/login")
            case Some(_) =>
                IntoResponse.intoResponse(
                    AuthViews.login2faPage(
                        StoreSettingsStore.getStoreSettings(),
                        OptionalAuth.current(),
                        Shared.CartContext.currentCount(),
                        Session.takeFlash("err")
                    )
                )
        }

    pub def login2faPost(): Response \ {Req, HttpError, OptionalAuth, Session, Random, Clock, StoreSettingsStore, UserStore, CartStore, AdminSecurityStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        match Option.flatMap(Int64.fromString, Session.get("pending_2fa_uid")) {
            case None => Response.seeOther("/login")
            case Some(uid) =>
                let code = Req.optionalFormField("totp_code") |> Option.getWithDefault("") |> String.trim;
                match (UserStore.findById(uid), AdminSecurityStore.getTwoFactor(uid)) {
                    case (Some(user), Some(tf)) =>
                        let recList = String.splitOn({substr = ","}, tf#recoveryCodes) |> List.map(String.trim);
                        let valid = Totp.verifyCode(tf#secretBase32, code, Clock.now()) or
                            (not String.isEmpty(code) and List.memberOf(code, recList));
                        if (valid) {
                            Session.remove("pending_2fa_uid");
                            let guestOpt = Session.get("guest_cart_key");
                            Option.forEach(gk -> CartStore.mergeGuestIntoUser(gk, "user:${user#id}"), guestOpt);
                            Session.remove("guest_cart_key");
                            Auth.loginSession("${user#id}");
                            Session.putFlash("ok", "2FA verified! Welcome back, ${user#name}.");
                            Response.seeOther("/admin")
                        } else {
                            let doc = AuthViews.login2faPage(
                                settings, OptionalAuth.current(), Shared.CartContext.currentCount(),
                                Some("Invalid 6-digit authenticator code.")
                            );
                            IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
                        }
                    case _ =>
                        Session.remove("pending_2fa_uid");
                        Response.seeOther("/login")
                }
        }
    }

    pub def registerPage(): HtmlDoc \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} =
        AuthViews.registerPage(StoreSettingsStore.getStoreSettings(), OptionalAuth.current(), Shared.CartContext.currentCount(), "", "", ValidationErrors.empty())

    pub def registerPost(passwordIterations: Int32): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, UserStore, CartStore} = {
        let form = Req.formParams();
        let settings = StoreSettingsStore.getStoreSettings();
        let ((name, email, pass), errs0) = Validate.collect(() -> {
            let n = Validate.requireNonEmpty("name", Map.get("name", form))
                |> Validate.minLength("name", 2);
            let e = Validate.requireEmail("email", Map.get("email", form));
            let pw = Validate.requireNonEmpty("password", Map.get("password", form))
                |> Validate.minLength("password", 6);
            (n, e, pw)
        });
        let errs =
            if (not String.isEmpty(email) and Option.nonEmpty(UserStore.findByEmail(email)))
                ValidationErrors.add("email", "An account with this email already exists", errs0)
            else
                errs0;

        if (not ValidationErrors.isEmpty(errs)) {
            let doc = AuthViews.registerPage(
                settings,
                OptionalAuth.current(),
                Shared.CartContext.currentCount(),
                Map.getWithDefault("name", "", form),
                Map.getWithDefault("email", "", form),
                errs
            );
            IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
        } else {
            let hash = Crypto.hashPasswordWithIterations(passwordIterations, pass);
            let uid = UserStore.createUser(email, name, hash);
            let guestOpt = Session.get("guest_cart_key");
            Option.forEach(gk -> CartStore.mergeGuestIntoUser(gk, "user:${uid}"), guestOpt);
            Session.remove("guest_cart_key");
            Auth.loginSession("${uid}");
            Session.putFlash("ok", "Account created! Welcome to ${settings#storeName}, ${name}.");
            Response.seeOther("/")
        }
    }

    pub def forgotPasswordPage(): HtmlDoc \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} =
        AuthViews.forgotPasswordPage(
            StoreSettingsStore.getStoreSettings(),
            OptionalAuth.current(),
            Shared.CartContext.currentCount(),
            Session.takeFlash("ok"),
            Session.takeFlash("err")
        )

    pub def forgotPasswordPost(): Response \ {Req, Session, Random, Clock, UserStore, HttpError} = {
        let email = Req.optionalFormField("email") |> Option.getWithDefault("") |> String.trim;
        if (not String.isEmpty(email)) {
            match UserStore.findByEmail(email) {
                case Some(u) =>
                    let rawTok = Random.tokenHex(24);
                    let expMs = Clock.now() + 3600000i64;
                    UserStore.createPasswordReset(u#id, u#email, u#name, rawTok, expMs)
                case None => ()
            }
        } else ();
        // Always return generic message so email enumeration is impossible
        Session.putFlash("ok", "If an account exists for that email, a password reset link has been sent.");
        Response.seeOther("/forgot-password")
    }

    pub def resetPasswordPage(): HtmlDoc \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
        let tok = Req.requireParam("token");
        AuthViews.resetPasswordPage(
            StoreSettingsStore.getStoreSettings(),
            OptionalAuth.current(),
            Shared.CartContext.currentCount(),
            tok,
            Session.takeFlash("err")
        )
    }

    pub def resetPasswordPost(passwordIterations: Int32): Response \ {Req, HttpError, Session, Random, Clock, UserStore} = {
        let tok = Req.requireParam("token");
        let newPass = Req.optionalFormField("password") |> Option.getWithDefault("");
        if (String.length(newPass) < 6) {
            Session.putFlash("err", "Password must be at least 6 characters.");
            Response.seeOther("/reset-password/${tok}")
        } else {
            match UserStore.consumePasswordReset(tok, Clock.now()) {
                case None =>
                    Session.putFlash("err", "This password reset link is invalid or has expired.");
                    Response.seeOther("/forgot-password")
                case Some(uid) =>
                    let hash = Crypto.hashPasswordWithIterations(passwordIterations, newPass);
                    let _ = UserStore.updatePasswordHash(uid, hash);
                    Session.putFlash("ok", "Your password has been updated. Please sign in.");
                    Response.seeOther("/login")
            }
        }
    }

    pub def logoutPost(): Response \ {Session} = {
        Auth.logoutSession();
        Response.seeOther("/")
    }

    // --- Customer Account Portal & Wishlist Handlers ---

    pub def accountPage(): HtmlDoc \ {HttpError, Auth, Session, Random, StoreSettingsStore, UserStore, CartStore, StoreCreditAndSegmentStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let user = UserStore.findById(uid) |> HttpError.orUnauthorized("Account not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let addrs = UserStore.listAddresses(uid);
        let creditBal = StoreCreditAndSegmentStore.getStoreCreditBalance(uid);
        let creditLedger = StoreCreditAndSegmentStore.listStoreCreditLedger(uid);
        let initMap = Map#{ "shipping_name" => user#name, "country" => "United States" };
        let addrForm = FormView.fromMap(Codecs.addressFormCodec(), initMap, ValidationErrors.empty())
            |> FormView.withSessionCsrf
            |> FormView.withIdPrefix("addr-");
        let flashOk = Session.takeFlash("ok");
        let flashErr = Session.takeFlash("err");
        AuthViews.accountPage(settings, Some(Auth.current()), Shared.CartContext.authCount(), user, addrs, creditBal, creditLedger, addrForm, flashOk, flashErr)
    }

    pub def updateProfilePost(): Response \ {Req, HttpError, Auth, Session, UserStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let form = Req.formParams();
        let name = Map.getWithDefault("name", "", form) |> String.trim;
        let phone = Map.getWithDefault("phone", "", form) |> String.trim;
        let optIn = Option.nonEmpty(Map.get("marketing_opt_in", form));
        if (String.length(name) < 2) {
            Session.putFlash("err", "Full name must be at least 2 characters.");
            Response.seeOther("/account")
        } else {
            let _ = UserStore.updateProfile(uid, name, phone, optIn);
            Session.putFlash("ok", "Profile preferences updated.");
            Response.seeOther("/account")
        }
    }

    pub def addAddressPost(): Response \ {Req, HttpError, Auth, Session, Random, StoreSettingsStore, UserStore, CartStore, StoreCreditAndSegmentStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let user = UserStore.findById(uid) |> HttpError.orUnauthorized("Account not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let rawForm = Req.formParams();
        let codec = Codecs.addressFormCodec();
        match Codec.decodeFormMap(codec, rawForm) {
            case Err(errs) =>
                let addrForm = FormView.fromMap(codec, rawForm, errs)
                    |> FormView.withSessionCsrf
                    |> FormView.withIdPrefix("addr-");
                let addrs = UserStore.listAddresses(uid);
                let creditBal = StoreCreditAndSegmentStore.getStoreCreditBalance(uid);
                let creditLedger = StoreCreditAndSegmentStore.listStoreCreditLedger(uid);
                let doc = AuthViews.accountPage(settings, Some(Auth.current()), Shared.CartContext.authCount(), user, addrs, creditBal, creditLedger, addrForm, None, None);
                IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
            case Ok(inp) =>
                let _ = UserStore.addAddress(uid, inp#label, inp#shippingName, inp#address, inp#city, inp#stateRegion, inp#postalCode, inp#country, false);
                Session.putFlash("ok", "Saved shipping address '${inp#label}'.");
                Response.seeOther("/account")
        }
    }

    pub def setDefaultAddressPost(): Response \ {Req, HttpError, Auth, Session, UserStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let aid = Req.requireInt64Param("id");
        let _ = UserStore.setDefaultAddress(uid, aid);
        Session.putFlash("ok", "Default shipping address updated.");
        Response.seeOther("/account")
    }

    pub def deleteAddressPost(): Response \ {Req, HttpError, Auth, Session, UserStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let aid = Req.requireInt64Param("id");
        let _ = UserStore.deleteAddress(uid, aid);
        Session.putFlash("ok", "Address removed.");
        Response.seeOther("/account")
    }

    pub def wishlistPage(): HtmlDoc \ {HttpError, Auth, Session, Random, CatalogStore, StoreSettingsStore, UserStore, CartStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let settings = StoreSettingsStore.getStoreSettings();
        let ids = UserStore.listWishlistProductIds(uid);
        let prods = List.filterMap(pid -> CatalogStore.findById(pid), ids);
        AuthViews.wishlistPage(settings, Some(Auth.current()), Shared.CartContext.authCount(), prods, Session.takeFlash("ok"))
    }

    pub def changePasswordPost(passwordIterations: Int32): Response \ {Req, HttpError, Auth, Session, Random, UserStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let user = UserStore.findById(uid) |> HttpError.orUnauthorized("Account not found");
        let curPass = Req.optionalFormField("current_password") |> Option.getWithDefault("");
        let newPass = Req.optionalFormField("new_password") |> Option.getWithDefault("");
        let confPass = Req.optionalFormField("confirm_password") |> Option.getWithDefault("");
        if (not Crypto.verifyPassword(curPass, user#passwordHash)) {
            Session.putFlash("err", "Current password is incorrect.");
            Response.seeOther("/account")
        } else if (String.length(newPass) < 8) {
            Session.putFlash("err", "New password must be at least 8 characters.");
            Response.seeOther("/account")
        } else if (newPass != confPass) {
            Session.putFlash("err", "New password and confirmation do not match.");
            Response.seeOther("/account")
        } else {
            let hash = Crypto.hashPasswordWithIterations(passwordIterations, newPass);
            let _ = UserStore.updatePasswordHash(uid, hash);
            Session.putFlash("ok", "Your password has been updated.");
            Response.seeOther("/account")
        }
    }

    pub def moveWishlistItemToCartPost(): Response \ {Req, HttpError, Auth, Session, InventoryStore, UserStore, CartStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let pid = Req.requireInt64Param("pid");
        let owner = "user:${uid}";
        match InventoryStore.findDefaultVariant(pid) {
            case None =>
                Session.putFlash("err", "Product #${pid} is unavailable.");
                Response.seeOther("/wishlist")
            case Some(v) =>
                CartStore.addVariantItem(owner, v#id, pid, 1);
                if (List.memberOf(pid, UserStore.listWishlistProductIds(uid))) {
                    let _ = UserStore.toggleWishlist(uid, pid);
                    ()
                } else ();
                Session.putFlash("ok", "Moved item from wishlist to your bag.");
                Response.seeOther("/cart")
        }
    }

    pub def addAllWishlistToCartPost(): Response \ {HttpError, Auth, Session, InventoryStore, UserStore, CartStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let ids = UserStore.listWishlistProductIds(uid);
        let owner = "user:${uid}";
        let moved = List.foldLeft((acc, pid) ->
            match InventoryStore.findDefaultVariant(pid) {
                case Some(v) =>
                    CartStore.addVariantItem(owner, v#id, pid, 1);
                    let _ = UserStore.toggleWishlist(uid, pid);
                    acc + 1
                case None => acc
            }
        , 0, ids);
        Session.putFlash("ok", "Moved ${moved} wishlist item(s) into your bag.");
        Response.seeOther("/cart")
    }

    pub def toggleWishlistPost(): Response \ {Req, HttpError, Auth, Session, UserStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid session");
        let pid = Req.requireInt64FormField("product_id");
        let retTo = Req.optionalFormField("return_to") |> Option.filter(s -> String.startsWith({prefix = "/"}, s)) |> Option.getWithDefault("/wishlist");
        let added = UserStore.toggleWishlist(uid, pid);
        Session.putFlash("ok", if (added) "Saved item to your wishlist." else "Removed item from your wishlist.");
        Response.seeOther(retTo)
    }

}
