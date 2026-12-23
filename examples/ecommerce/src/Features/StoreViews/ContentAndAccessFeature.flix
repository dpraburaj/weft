pub mod Features.StoreViews.ContentAndAccessFeature {
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.PostPurchaseStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.ContentAndAccessViews
    use Features.StoreViews.StorefrontExtrasFeature
    use Features.StoreViews.StoreViewStore
    use Shared.CartContext
    use Shared.Domain
    use Shared.Money
    use weft::Weft.App
    use weft::Weft.Auth
    use weft::Weft.Crypto
    use weft::Weft.Csrf
    use weft::Weft.View
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.OptionalAuth
    use weft::Weft.Page
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Status

    ///
    /// Public storefront read routes: Journal/Blog, Legal Policies, Contact Us, Password Gate,
    /// Abandoned Checkout Recovery, Shareable Discount Links, and Predictive Live Search JSON API.
    ///
    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, CollectionStore, InventoryStore, StoreSettingsStore, CartStore, PostPurchaseStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.get("/blog", blogIndex)
            |> Router.get("/blog/:slug", blogDetail)
            |> Router.get("/policies/:kind", policyDetail)
            |> Router.get("/contact", contactPage)
            |> Router.get("/password", passwordPage)
            |> Router.get("/checkout/recover/:token", recoverAbandonedCheckout)
            |> Router.get("/discount/:code", applyShareableDiscountLink)
            |> Router.get("/gift-cards/balance", checkGiftCardBalanceJson)
            |> Router.get("/search/suggest.json", predictiveSearchJson)

    ///
    /// Public CSRF-protected storefront mutations: Blog comments, Contact inquiries, Password Gate unlock,
    /// Abandoned checkout snapshot, Cart Store Credit toggle, and Cart Selling Plan selection.
    ///
    pub def writeRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore, StoreViewStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.post("/blog/:slug/comments", postBlogComment)
            |> Router.post("/contact", postContactInquiry)
            |> Router.post("/password", postPasswordUnlock)
            |> Router.post("/checkout/save-progress", saveCheckoutProgress)
            |> Router.post("/cart/store-credit", toggleStoreCredit)
            |> Router.post("/cart/selling-plan", selectSellingPlan)

    ///
    /// Authenticated customer routes: Subscription contract self-service management.
    ///
    pub def customerRoutes(): Router[{Req, HttpError, Auth, Session, Random, StoreSettingsStore, CartStore, StoreCreditAndSegmentStore, SubscriptionStore}] =
        Router.empty()
            |> Router.get("/account/subscriptions", customerSubscriptionsPage)
            |> Router.post("/account/subscriptions/:id/pause", () -> customerUpdateSubStatus("paused"))
            |> Router.post("/account/subscriptions/:id/resume", () -> customerUpdateSubStatus("active"))
            |> Router.post("/account/subscriptions/:id/skip", customerSkipSub)
            |> Router.post("/account/subscriptions/:id/cancel", () -> customerUpdateSubStatus("cancelled"))

    ///
    /// Password-Protected Storefront App wrapper: when enabled, redirects unauthenticated/locked
    /// storefront visitors to `/password`, while keeping `/password`, `/login`, `/admin`, `/api`,
    /// `/graphql`, `/webhooks`, `/health*`, `/readyz`, `/metrics`, `/_behaviors`, `/_docs`, and static assets open.
    ///
    pub def passwordGateWrapper(
        inner: App[ef]
    ): App[ef + {Session, ContentAndAccessStore}] = req -> {
        // Capture marketing UTM attribution parameters on any landing request
        match Request.queryParam("utm_source", req) {
            case Some(src) if not String.isEmpty(String.trim(src)) =>
                Session.put("utm_source", String.trim(src));
                Option.forEach(m -> Session.put("utm_medium", String.trim(m)), Request.queryParam("utm_medium", req));
                Option.forEach(c -> Session.put("utm_campaign", String.trim(c)), Request.queryParam("utm_campaign", req));
                Session.put("landing_path", Request.path(req))
            case _ => ()
        };
        let p = Request.path(req);
        let exempt =
            p == "/password" or p == "/login" or p == "/login/2fa" or p == "/logout" or p == "/setup" or
            String.startsWith({prefix = "/admin"}, p) or
            String.startsWith({prefix = "/api"}, p) or
            String.startsWith({prefix = "/graphql"}, p) or
            String.startsWith({prefix = "/webhooks"}, p) or
            String.startsWith({prefix = "/health"}, p) or
            p == "/readyz" or p == "/metrics" or
            String.startsWith({prefix = "/_behaviors"}, p) or
            String.startsWith({prefix = "/_docs"}, p) or
            String.startsWith({prefix = "/public"}, p) or
            String.startsWith({prefix = "/static"}, p) or
            String.startsWith({prefix = "/media"}, p);
        if (exempt) inner(req)
        else {
            let acc = ContentAndAccessStore.getStorefrontAccess();
            if (not acc#passwordEnabled) inner(req)
            else if (Session.get("storefront_unlocked") == Some("1") or Option.nonEmpty(Session.get("user_id"))) inner(req)
            else Response.seeOther("/password")
        }
    }

    // --- Blog & Policies ---

    def blogIndex(): View \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore, ContentAndAccessStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let arts = ContentAndAccessStore.listBlogArticles(false);
        ContentAndAccessViews.blogIndexPage(settings, Csrf.token(), OptionalAuth.current(), CartContext.currentCount(), arts, Session.takeFlash("ok"))
    }

    def blogDetail(): View \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore, ContentAndAccessStore} = {
        let slug = Req.requireParam("slug");
        let art = ContentAndAccessStore.findBlogArticleBySlug(slug, false) |> HttpError.orNotFound("Article '${slug}' not found");
        let comments = ContentAndAccessStore.listBlogComments(art#id, false);
        let settings = StoreSettingsStore.getStoreSettings();
        let csrfTok = Csrf.token();
        ContentAndAccessViews.blogDetailPage(settings, OptionalAuth.current(), CartContext.currentCount(), csrfTok, art, comments, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    def postBlogComment(): Response \ {Req, HttpError, Session, ContentAndAccessStore} = {
        let slug = Req.requireParam("slug");
        let art = ContentAndAccessStore.findBlogArticleBySlug(slug, false) |> HttpError.orNotFound("Article '${slug}' not found");
        let authorName = Req.optionalFormField("author_name") |> Option.getWithDefault("Reader") |> String.trim;
        let authorEmail = Req.optionalFormField("author_email") |> Option.getWithDefault("") |> String.trim;
        let body = Req.optionalFormField("body") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(body)) {
            Session.putFlash("err", "Please enter a comment before posting.");
            Response.seeOther("/blog/${slug}")
        } else {
            let _ = ContentAndAccessStore.addBlogComment(art#id, if (String.isEmpty(authorName)) "Reader" else authorName, authorEmail, body);
            Session.putFlash("ok", "Comment published.");
            Response.seeOther("/blog/${slug}")
        }
    }

    def policyDetail(): View \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore, ContentAndAccessStore} = {
        let kind = Req.requireParam("kind");
        let pol = ContentAndAccessStore.findPolicy(kind) |> HttpError.orNotFound("Policy '${kind}' not found");
        let all = ContentAndAccessStore.listPolicies();
        let settings = StoreSettingsStore.getStoreSettings();
        ContentAndAccessViews.policyPage(settings, Csrf.token(), OptionalAuth.current(), CartContext.currentCount(), pol, all)
    }

    // --- Password Gate ---

    def passwordPage(): View \ {Session, Random, StoreSettingsStore, ContentAndAccessStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let acc = ContentAndAccessStore.getStorefrontAccess();
        let csrfTok = Csrf.token();
        ContentAndAccessViews.passwordGatePage(settings, acc, csrfTok, Session.takeFlash("err"))
    }

    def postPasswordUnlock(): Response \ {Req, HttpError, Session, Random, StoreSettingsStore, ContentAndAccessStore} = {
        let acc = ContentAndAccessStore.getStorefrontAccess();
        let pass = Req.optionalFormField("passphrase") |> Option.getWithDefault("") |> String.trim;
        let ok = if (not acc#passwordEnabled) true
            else if (String.isEmpty(acc#passwordHash)) false
            else Crypto.verifyPassword(pass, acc#passwordHash);
        if (ok) {
            Session.put("storefront_unlocked", "1");
            Response.seeOther("/")
        } else {
            let settings = StoreSettingsStore.getStoreSettings();
            let csrfTok = Csrf.token();
            IntoResponse.intoResponse(
                ContentAndAccessViews.passwordGatePage(settings, acc, csrfTok, Some("Incorrect storefront passphrase."))
            ) |> Response.withStatus(Status.unauthorized())
        }
    }

    // --- Abandoned Checkout Capture & Recovery ---

    def saveCheckoutProgress(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CartStore, StoreViewStore, PostPurchaseStore} = {
        let email = Req.optionalFormField("customer_email") |> Option.getWithDefault("") |> String.trim;
        let owner = CartContext.ensureOwner();
        let lines = CartStore.getLines(owner);
        if (String.isEmpty(email) or List.isEmpty(lines)) {
            Response.withStatus(Status.badRequest(), Response.text("Email and non-empty cart required"))
        } else {
            let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
            let itemsJson = Json.toCompactString(JArray(List.toVector(List.map(l ->
                JObject(Map#{
                    "productId" => ToJson.toJson(l#productId),
                    "variantId" => ToJson.toJson(l#variantId),
                    "quantity"  => ToJson.toJson(l#quantity)
                })
            , lines))));
            let sub = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, lines);
            let activeView = StorefrontExtrasFeature.activeStoreView();
            let rec = PostPurchaseStore.saveAbandonedCheckout(uidOpt, email, itemsJson, sub, activeView#currencyCode);
            Session.put("abandoned_token", rec#recoveryToken);
            Response.encodeJson(JObject(Map#{
                "id"            => ToJson.toJson(rec#id),
                "recoveryToken" => JString(rec#recoveryToken),
                "status"        => JString(rec#status)
            }))
        }
    }

    def recoverAbandonedCheckout(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, CartStore, PostPurchaseStore} = {
        let tok = Req.requireParam("token");
        let rec = PostPurchaseStore.findAbandonedByToken(tok) |> HttpError.orNotFound("Recovery link not found or expired");
        let owner = CartContext.ensureOwner();
        CartStore.clear(owner);
        match Json.parse(rec#itemsJson) {
            case Ok(JArray(arr)) =>
                Vector.forEach(item -> {
                    let vidOpt: Option[Int64] = Result.toOption(FromJson.decodeAtKey("variantId", item));
                    let pidOpt: Option[Int64] = Result.toOption(FromJson.decodeAtKey("productId", item));
                    let qty = Result.toOption(FromJson.decodeAtKey("quantity", item))
                        |> Option.map(n -> Int64.clampToInt32(min = 1, max = 99, n))
                        |> Option.getWithDefault(1);
                    match (pidOpt, vidOpt) {
                        case (Some(pid), Some(vid)) =>
                            let _ = CatalogStore.findById(pid);
                            let _ = InventoryStore.findVariantById(vid);
                            CartStore.addVariantItem(owner, vid, pid, qty)
                        case _ => ()
                    }
                }, arr)
            case _ => ()
        };
        Session.put("abandoned_token", tok);
        Session.putFlash("ok", "Your saved cart has been restored! Complete your checkout below.");
        Response.seeOther("/checkout")
    }

    // --- Cart Store Credit & Selling Plan ---

    def toggleStoreCredit(): Response \ {Req, HttpError, Session} = {
        let apply = Req.optionalFormField("apply") |> Option.getWithDefault("1");
        if (apply == "1" or apply == "true") {
            Session.put("apply_store_credit", "1");
            Session.putFlash("ok", "Store credit will be applied at checkout.")
        } else {
            Session.remove("apply_store_credit");
            Session.putFlash("ok", "Store credit removed from checkout.")
        };
        let ret = Req.optionalFormField("return_to") |> Option.getWithDefault("/cart");
        Response.seeOther(ret)
    }

    def selectSellingPlan(): Response \ {Req, HttpError, Session, SubscriptionStore} = {
        let spIdOpt = Req.optionalInt64FormField("selling_plan_id");
        match spIdOpt |> Option.flatMap(SubscriptionStore.findSellingPlan) {
            case Some(plan) if plan#active =>
                Session.put("selling_plan_id", "${plan#id}");
                Session.putFlash("ok", "Selected '${plan#name}' (${plan#discountPct}% Subscribe & Save discount).")
            case _ =>
                Session.remove("selling_plan_id");
                Session.putFlash("ok", "Switched to one-time purchase.")
        };
        let ret = Req.optionalFormField("return_to") |> Option.getWithDefault("/cart");
        Response.seeOther(ret)
    }

    // --- Customer Subscriptions Self-Service ---

    def customerSubscriptionsPage(): View \ {Auth, Session, Random, StoreSettingsStore, CartStore, StoreCreditAndSegmentStore, SubscriptionStore} = {
        let uid = Int64.fromString(Auth.userId()) |> Option.getWithDefault(0i64);
        let settings = StoreSettingsStore.getStoreSettings();
        let subs = SubscriptionStore.listSubscriptionsForUser(uid);
        let plans = SubscriptionStore.listSellingPlans(false);
        let creditBal = StoreCreditAndSegmentStore.getStoreCreditBalance(uid);
        let csrfTok = Csrf.token();
        let principalOpt = Some(Auth.current());
        let cartCount = CartStore.getLines("user:${uid}") |> List.foldLeft((acc, l) -> acc + l#quantity, 0);
        ContentAndAccessViews.subscriptionsPage(settings, principalOpt, cartCount, csrfTok, subs, plans, creditBal, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    def customerUpdateSubStatus(nextStatus: String): Response \ {Req, HttpError, Auth, Session, SubscriptionStore} = {
        let sid = Req.requireInt64Param("id");
        let uid = Int64.fromString(Auth.userId()) |> Option.getWithDefault(0i64);
        let owned = SubscriptionStore.listSubscriptionsForUser(uid) |> List.exists(s -> s#id == sid);
        if (not owned) HttpError.forbidden("You do not own subscription #${sid}")
        else {
            let _ = SubscriptionStore.updateSubscriptionStatus(sid, nextStatus);
            Session.putFlash("ok", "Subscription #${sid} status updated to '${nextStatus}'.");
            Response.seeOther("/account/subscriptions")
        }
    }

    def customerSkipSub(): Response \ {Req, HttpError, Auth, Session, SubscriptionStore} = {
        let sid = Req.requireInt64Param("id");
        let uid = Int64.fromString(Auth.userId()) |> Option.getWithDefault(0i64);
        let owned = SubscriptionStore.listSubscriptionsForUser(uid) |> List.exists(s -> s#id == sid);
        if (not owned) HttpError.forbidden("You do not own subscription #${sid}")
        else {
            let _ = SubscriptionStore.skipNextSubscriptionCycle(sid);
            Session.putFlash("ok", "Skipped next billing cycle for subscription #${sid}.");
            Response.seeOther("/account/subscriptions")
        }
    }

    // --- Contact Us Form ---

    def contactPage(): View \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        ContentAndAccessViews.contactPage(settings, Csrf.token(), OptionalAuth.current(), CartContext.currentCount(), Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    def postContactInquiry(): Response \ {Req, HttpError, Session, ContentAndAccessStore} = {
        let nm = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let em = Req.optionalFormField("email") |> Option.getWithDefault("") |> String.trim;
        let sb = Req.optionalFormField("subject") |> Option.getWithDefault("General Inquiry") |> String.trim;
        let ms = Req.optionalFormField("message") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(nm) or String.isEmpty(em) or String.isEmpty(ms)) {
            Session.putFlash("err", "Please complete your name, email, and message.");
            Response.seeOther("/contact")
        } else {
            let _ = ContentAndAccessStore.createContactInquiry(nm, em, sb, ms);
            Session.putFlash("ok", "Thank you! Your inquiry has been received and our team will respond shortly.");
            Response.seeOther("/contact")
        }
    }

    // --- Shareable Discount Links (`/discount/:code?redirect=/...`) ---

    def applyShareableDiscountLink(): Response \ {Req, HttpError, Session, CartStore} = {
        let code = Req.requireParam("code") |> String.trim |> String.toUpperCase;
        let rawRedir = Req.queryParam("redirect") |> Option.getWithDefault("/") |> String.trim;
        let safeRedir = if (String.startsWith({prefix = "/"}, rawRedir) and not String.startsWith({prefix = "//"}, rawRedir)) rawRedir else "/";
        match CartStore.findPromo(code) {
            case Some(p) if p#active =>
                if (p#kind == "free_shipping" or p#freeShip) Session.put("free_ship_code", p#code)
                else Session.put("promo_code", p#code);
                Session.putFlash("ok", "Discount '${p#code}' (${p#description}) automatically applied to your bag!")
            case _ =>
                Session.putFlash("err", "Discount link '${code}' is invalid or expired.")
        };
        Response.seeOther(safeRedir)
    }

    // --- Gift Card Balance Checker (`/gift-cards/balance?code=...`) ---

    def checkGiftCardBalanceJson(): Response \ {Req, StoreSettingsStore, CartStore} = {
        let code = Req.queryParam("code") |> Option.getWithDefault("") |> String.trim;
        let sym = StoreSettingsStore.getStoreSettings()#currencySymbol;
        match CartStore.findGiftCard(code) {
            case Some(gc) if gc#active =>
                Response.encodeJson(JObject(Map#{
                    "found"            => JBool(true),
                    "code"             => JString(gc#code),
                    "balanceCents"     => ToJson.toJson(gc#balanceCents),
                    "initialCents"     => ToJson.toJson(gc#initialCents),
                    "formattedBalance" => JString(Money.formatCentsIn(sym, gc#balanceCents))
                }))
            case _ =>
                Response.encodeJsonWithStatus(Status.notFound(), JObject(Map#{
                    "found"        => JBool(false),
                    "code"         => JString(code),
                    "balanceCents" => ToJson.toJson(0i64)
                }))
        }
    }

    // --- Predictive Live Search JSON API (`/search/suggest.json?q=...`) ---

    def predictiveSearchJson(): Response \ {Req, HttpError, CatalogStore, CollectionStore, StoreSettingsStore, ContentAndAccessStore} = {
        let q = Req.queryParam("q") |> Option.getWithDefault("") |> String.trim;
        let qLow = String.toLowerCase(q);
        let limit = Req.optionalIntQuery("limit") |> Option.getWithDefault(5) |> Int32.max(1) |> Int32.min(20);
        if (String.isEmpty(qLow)) {
            Response.encodeJson(JObject(Map#{
                "resources" => JObject(Map#{"results" => JObject(Map#{
                    "products"    => JArray(Vector.empty()),
                    "collections" => JArray(Vector.empty()),
                    "pages"       => JArray(Vector.empty()),
                    "articles"    => JArray(Vector.empty())
                })})
            }))
        } else {
            let filter = { search = Some(q), page = 1 | Domain.defaultCatalogFilter(limit) };
            let prods = Page.items(CatalogStore.listProducts(filter)) |> List.map(p ->
                JObject(Map#{
                    "id"         => ToJson.toJson(p#id),
                    "title"      => JString(p#name),
                    "handle"     => JString(p#slug),
                    "url"        => JString("/products/${p#slug}"),
                    "priceCents" => ToJson.toJson(p#priceCents),
                    "sku"        => JString(p#sku)
                })
            );
            let cols = CollectionStore.listCollections()
                |> List.filter(c -> String.contains({substr = qLow}, String.toLowerCase(c#title)) or String.contains({substr = qLow}, String.toLowerCase(c#description)))
                |> List.take(limit)
                |> List.map(c -> JObject(Map#{"title" => JString(c#title), "handle" => JString(c#handle), "url" => JString("/collections/${c#handle}")}));
            let pgs = StoreSettingsStore.listCmsPages(false)
                |> List.filter(pg -> String.contains({substr = qLow}, String.toLowerCase(pg#title)) or String.contains({substr = qLow}, String.toLowerCase(pg#body)))
                |> List.take(limit)
                |> List.map(pg -> JObject(Map#{"title" => JString(pg#title), "handle" => JString(pg#handle), "url" => JString("/pages/${pg#handle}")}));
            let arts = ContentAndAccessStore.listBlogArticles(false)
                |> List.filter(a -> String.contains({substr = qLow}, String.toLowerCase(a#title)) or String.contains({substr = qLow}, String.toLowerCase(a#body)) or String.contains({substr = qLow}, String.toLowerCase(a#tags)))
                |> List.take(limit)
                |> List.map(a -> JObject(Map#{"title" => JString(a#title), "handle" => JString(a#slug), "url" => JString("/blog/${a#slug}")}));
            Response.encodeJson(JObject(Map#{
                "query"     => JString(q),
                "resources" => JObject(Map#{"results" => JObject(Map#{
                    "products"    => JArray(List.toVector(prods)),
                    "collections" => JArray(List.toVector(cols)),
                    "pages"       => JArray(List.toVector(pgs)),
                    "articles"    => JArray(List.toVector(arts))
                })})
            }))
        }
    }
}
