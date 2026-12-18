pub mod Features.StoreViews.StorefrontExtrasFeature {
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.StoreSettingsStore
    use Features.Pricing.PricingRuleStore
    use Features.StoreViews.StorefrontExtrasViews
    use Features.StoreViews.StorefrontExtrasViews.CompareProductBundle
    use Features.StoreViews.StoreViewStore
    use Shared.Domain.StoreSettings
    use Shared.PricingEngine
    use Shared.PricingEngine.StoreView
    use weft::Weft.App
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Method
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Status

    // --- Routes ---

    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, StoreSettingsStore, CartStore, StoreViewStore, ProductExtrasStore, PricingRuleStore}] =
        Router.empty()
            |> Router.get("/compare", comparePage)
            |> Router.get("/newsletter/unsubscribe/:token", unsubscribeNewsletter)

    pub def mutationRoutes(): Router[{Req, HttpError, Session, Random, CatalogStore, StoreViewStore, ProductExtrasStore}] =
        Router.empty()
            |> Router.post("/store/switch", switchStoreView)
            |> Router.post("/compare/add", compareAdd)
            |> Router.post("/compare/remove", compareRemove)
            |> Router.post("/newsletter/subscribe", subscribeNewsletter)
            |> Router.post("/products/:id/alerts", subscribeStockAlert)

    ///
    /// Commerce URL Rewrite App wrapper: intercepts GET requests matching an active
    /// `url_rewrites` record (e.g., `/audio-cable` -> 301 `/products/braided-ofc-audio-cable`)
    /// even when the legacy path is not a registered route.
    ///
    pub def applyUrlRewrites(app: App[ef]): App[ef + {StoreViewStore}] =
        req -> {
            let reqMethod = Request.method(req);
            let path = Request.path(req);
            let skip = reqMethod != Method.Get
                or path == "/"
                or String.startsWith({prefix = "/admin"}, path)
                or String.startsWith({prefix = "/api"}, path)
                or String.startsWith({prefix = "/static"}, path)
                or String.startsWith({prefix = "/media"}, path)
                or String.startsWith({prefix = "/_specs"}, path)
                or String.startsWith({prefix = "/graphql"}, path);
            if (skip) app(req)
            else match StoreViewStore.findUrlRewrite(path) {
                case Some(rw) =>
                    let st = if (rw#redirectCode == 301) Status.movedPermanently() else Status.found();
                    Response.text("")
                        |> Response.withStatus(st)
                        |> Response.withHeader("Location", rw#targetPath)
                case None => app(req)
            }
        }

    // --- Shared Storefront Session Helpers ---

    pub def activeStoreView(): StoreView \ {Session, StoreViewStore} = {
        let fallback = List.head(StoreViewStore.listStoreViews(true))
            |> Option.getWithDefault(List.head(PricingEngine.defaultStoreViews()) |> Option.getWithDefault({
                id = 1i64, code = "default", name = "US Store (USD)", locale = "en_US",
                currencyCode = "USD", currencySymbol = "$", rateBps = 10000i64, isDefault = true, active = true
            }));
        match Session.get("store_view") {
            case Some(code) =>
                StoreViewStore.findStoreViewByCode(code)
                    |> Option.filter(v -> v#active)
                    |> Option.getWithDefault(fallback)
            case None => fallback
        }
    }

    pub def applyStoreViewSettings(settings: StoreSettings, sv: StoreView): StoreSettings = {
        currencyCode           = sv#currencyCode,
        currencySymbol         = sv#currencySymbol,
        freeShipThresholdCents = PricingEngine.convertCurrencyCents(settings#freeShipThresholdCents, sv#rateBps)
        | settings
    }

    pub def parseSessionIds(key: String): List[Int64] \ {Session} =
        match Session.get(key) {
            case None => Nil
            case Some(raw) =>
                String.splitOn({substr = ","}, raw)
                    |> List.filterMap(s -> Int64.fromString(String.trim(s)))
        }

    pub def saveSessionIds(key: String, ids: List[Int64]): Unit \ {Session} = {
        let s = List.map(i -> "${i}", ids) |> String.intercalate(",");
        Session.put(key, s)
    }

    pub def recordRecentlyViewed(pid: Int64): List[Int64] \ {Session} = {
        let prev = parseSessionIds("recent_ids") |> List.filter(x -> x != pid);
        let updated = List.take(5, pid :: prev);
        saveSessionIds("recent_ids", updated);
        List.filter(x -> x != pid, updated)
    }

    // --- Handlers ---

    pub def switchStoreView(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let code = Req.optionalFormField("store_view") |> Option.getWithDefault("default");
        let ret  = safeReturnTo(Req.optionalFormField("return_to"));
        match StoreViewStore.findStoreViewByCode(code) {
            case Some(sv) if sv#active =>
                Session.put("store_view", sv#code);
                Session.putFlash("ok", "Store view switched to ${sv#name} (${sv#currencyCode}).");
                Response.seeOther(ret)
            case _ =>
                Session.putFlash("err", "Selected store view is not available.");
                Response.seeOther(ret)
        }
    }

    pub def comparePage(): HtmlDoc \ {OptionalAuth, Session, Random, CatalogStore, StoreSettingsStore, CartStore, StoreViewStore, ProductExtrasStore, PricingRuleStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let sv = activeStoreView();
        let effSettings = applyStoreViewSettings(settings, sv);
        let ids = parseSessionIds("compare_ids");
        let bundles: List[CompareProductBundle] = List.filterMap(pid ->
            CatalogStore.findById(pid) |> Option.map(p -> {
                product    = p,
                meta       = ProductExtrasStore.getProductMeta(pid),
                attributes = ProductExtrasStore.listAttributes(pid),
                tiers      = PricingRuleStore.listTierPrices(pid)
            })
        , ids);
        StorefrontExtrasViews.comparePage(
            effSettings, sv, OptionalAuth.current(), Shared.CartContext.currentCount(),
            bundles, Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    pub def compareAdd(): Response \ {Req, HttpError, Session, CatalogStore} = {
        let ret = safeReturnTo(Req.optionalFormField("return_to"));
        match Option.flatMap(Int64.fromString, Req.optionalFormField("product_id")) {
            case None =>
                Session.putFlash("err", "Invalid product for comparison.");
                Response.seeOther(ret)
            case Some(pid) =>
                match CatalogStore.findById(pid) {
                    case None =>
                        Session.putFlash("err", "Product not found.");
                        Response.seeOther(ret)
                    case Some(p) =>
                        let prev = parseSessionIds("compare_ids") |> List.filter(x -> x != pid);
                        let updated = List.take(4, pid :: prev);
                        saveSessionIds("compare_ids", updated);
                        Session.putFlash("ok", "Added '${p#name}' to product comparison (${List.length(updated)}/4).");
                        Response.seeOther("/compare")
                }
        }
    }

    pub def compareRemove(): Response \ {Req, HttpError, Session} = {
        match Option.flatMap(Int64.fromString, Req.optionalFormField("product_id")) {
            case Some(pid) =>
                let updated = parseSessionIds("compare_ids") |> List.filter(x -> x != pid);
                saveSessionIds("compare_ids", updated);
                Session.putFlash("ok", "Removed product from comparison list.");
                Response.seeOther("/compare")
            case None =>
                Response.seeOther("/compare")
        }
    }

    pub def subscribeNewsletter(): Response \ {Req, HttpError, Session, Random, StoreViewStore} = {
        let email = Req.optionalFormField("email") |> Option.getWithDefault("") |> String.trim;
        let name  = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let ret   = safeReturnTo(Req.optionalFormField("return_to"));
        if (String.isEmpty(email) or not String.contains({substr = "@"}, email)) {
            Session.putFlash("err", "Please enter a valid email address.");
            Response.seeOther(ret)
        } else {
            let tok = Random.tokenHex(16);
            let _ = StoreViewStore.subscribeNewsletter(email, name, tok);
            Session.putFlash("ok", "Subscribed ${email} to our newsletter.");
            Response.seeOther(ret)
        }
    }

    pub def unsubscribeNewsletter(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let tok = Req.requireParam("token");
        let ok = StoreViewStore.unsubscribeNewsletter(tok);
        if (ok) Session.putFlash("ok", "You have been unsubscribed from the newsletter.")
        else Session.putFlash("err", "Unsubscribe link is invalid or already used.");
        Response.seeOther("/")
    }

    pub def subscribeStockAlert(): Response \ {Req, HttpError, Session, CatalogStore, ProductExtrasStore} = {
        let pid = Req.requireInt64Param("id");
        let prod = CatalogStore.findById(pid)
            |> HttpError.orNotFound("Product #${pid} not found");
        let email = Req.optionalFormField("email") |> Option.getWithDefault("") |> String.trim;
        let alertType = match Req.optionalFormField("alert_type") {
            case Some("price") => "price"
            case _             => "stock"
        };
        if (String.isEmpty(email) or not String.contains({substr = "@"}, email)) {
            Session.putFlash("err", "Please provide a valid email for product alerts.");
            Response.seeOther("/products/${prod#slug}")
        } else {
            let _ = ProductExtrasStore.subscribeStockAlert(pid, email, alertType);
            Session.putFlash("ok", "Alert registered: we'll notify ${email} for ${alertType} updates on ${prod#name}.");
            Response.seeOther("/products/${prod#slug}")
        }
    }

    def safeReturnTo(opt: Option[String]): String =
        match opt {
            case Some(p) if String.startsWith({prefix = "/"}, p) and not String.startsWith({prefix = "//"}, p) => p
            case _ => "/"
        }
}
