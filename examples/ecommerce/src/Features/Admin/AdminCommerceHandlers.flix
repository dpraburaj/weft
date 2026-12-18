pub mod Features.Admin.AdminCommerceHandlers {
    use Features.Admin.AdminCommerceViews
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.OrderStore
    use Features.Checkout.WebhookStore
    use Shared.Domain.{PromoCode, StoreSettings}
    use Shared.Money
    use Time.Clock
    use weft::Weft.Auth
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Jwt
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    pub def routes(jwtSecret: String): Router[{Req, HttpError, Auth, Session, Random, Clock, CatalogStore, ShippingTaxStore, StoreSettingsStore, OrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, StoreCreditAndSegmentStore}] =
        Router.empty()
            |> Router.get("/customers", customersPage)
            |> Router.get("/customers/:id", customerDetailPage)
            |> Router.post("/customers/:id", updateCustomerCrm)
            |> Router.post("/customers/:id/role", updateUserRole)
            |> Router.get("/discounts", discountsPage)
            |> Router.post("/discounts", createDiscount)
            |> Router.post("/discounts/:code/toggle", toggleDiscount)
            |> Router.post("/discounts/:code/delete", deleteDiscount)
            |> Router.get("/gift-cards", giftCardsPage)
            |> Router.post("/gift-cards", createGiftCard)
            |> Router.post("/gift-cards/:id/toggle", toggleGiftCard)
            |> Router.get("/analytics", analyticsPage)
            |> Router.get("/pages", pagesAdmin)
            |> Router.post("/pages", saveCmsPage)
            |> Router.get("/shipping", shippingAndTaxAdmin)
            |> Router.post("/shipping/rates", saveShippingRate)
            |> Router.post("/shipping/rates/:id/delete", deleteShippingRate)
            |> Router.post("/shipping/taxes", saveTaxRule)
            |> Router.post("/shipping/taxes/:id/delete", deleteTaxRule)
            |> Router.get("/settings", settingsAdmin)
            |> Router.post("/settings", updateSettings)
            |> Router.post("/settings/token", () -> generateApiToken(jwtSecret))
            |> Router.get("/webhooks", webhooksAdmin)
            |> Router.post("/webhooks", createWebhook)
            |> Router.post("/webhooks/:id/toggle", toggleWebhook)
            |> Router.post("/webhooks/:id/delete", deleteWebhook)

    // =========================================================================
    // Customers CRM & Staff Role Management
    // =========================================================================

    pub def customersPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, UserStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let insights = UserStore.listCustomerInsights();
        AdminCommerceViews.customersPage(settings, Some(Auth.current()), prods, orders, insights, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def customerDetailPage(): HtmlDoc \ {Req, HttpError, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, UserStore, StoreCreditAndSegmentStore} = {
        let uid = Req.requireInt64Param("id");
        let cust = UserStore.findById(uid) |> HttpError.orNotFound("Customer #${uid} not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let allOrders = OrderStore.listAllOrders();
        let addrs = UserStore.listAddresses(uid);
        let custOrders = OrderStore.listOrdersForUser(uid);
        let creditBal = StoreCreditAndSegmentStore.getStoreCreditBalance(uid);
        AdminCommerceViews.customerDetailPage(settings, Some(Auth.current()), prods, allOrders, cust, addrs, custOrders, creditBal, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def updateCustomerCrm(): Response \ {Req, HttpError, Session, UserStore} = {
        let uid = Req.requireInt64Param("id");
        let tags = Req.optionalFormField("tags") |> Option.getWithDefault("");
        let notes = Req.optionalFormField("notes") |> Option.getWithDefault("");
        let _ = UserStore.updateCustomerCrm(uid, tags, notes);
        Session.putFlash("ok", "Customer CRM profile saved.");
        Response.seeOther("/admin/customers/${uid}")
    }

    pub def updateUserRole(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, UserStore} = {
        let uid = Req.requireInt64Param("id");
        let role = Req.optionalFormField("role") |> Option.getWithDefault("customer");
        let safeRole = if (role == "admin") "admin" else "customer";
        let _ = UserStore.updateUserRole(uid, safeRole);
        StoreSettingsStore.recordAudit(Auth.userName(), "staff.role", "user:${uid}", "Set role to ${safeRole}");
        Session.putFlash("ok", "Updated user #${uid} role to '${safeRole}'.");
        Response.seeOther("/admin/customers/${uid}")
    }

    // =========================================================================
    // Discounts & Gift Cards
    // =========================================================================

    pub def discountsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let discounts = CartStore.listAllDiscounts();
        AdminCommerceViews.discountsPage(settings, Some(Auth.current()), prods, orders, discounts, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createDiscount(): Response \ {Req, HttpError, Session, CartStore} = {
        let code = Req.requireNonEmptyFormField("code") |> String.toUpperCase;
        let kind = Req.optionalFormField("kind") |> Option.getWithDefault("percentage");
        let pct = Req.optionalIntFormField("percent_off") |> Option.getWithDefault(0);
        let valC = Req.optionalInt64FormField("value_cents") |> Option.getWithDefault(0i64);
        let minSub = Req.optionalInt64FormField("min_subtotal_cents") |> Option.getWithDefault(0i64);
        let usageLim = Req.optionalIntFormField("usage_limit") |> Option.filter(n -> n > 0);
        let expiresAt = Req.optionalFormField("expires_at") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("Promotional discount");
        let isAuto = Option.nonEmpty(Req.optionalFormField("automatic"));
        let spec: PromoCode = {
            code = code, kind = kind, valueCents = valC, percentOff = pct,
            freeShip = kind == "free_shipping", minSubtotalCents = minSub,
            usageLimit = usageLim, usageCount = 0, expiresAt = expiresAt,
            automatic = isAuto, active = true, description = desc
        };
        CartStore.createDiscount(spec);
        Session.putFlash("ok", "Created discount '${code}'.");
        Response.seeOther("/admin/discounts")
    }

    pub def toggleDiscount(): Response \ {Req, HttpError, Session, CartStore} = {
        let code = Req.requireParam("code");
        let _ = CartStore.toggleDiscount(code) |> HttpError.orNotFound("Discount '${code}' not found");
        Session.putFlash("ok", "Toggled discount '${code}'.");
        Response.seeOther("/admin/discounts")
    }

    pub def deleteDiscount(): Response \ {Req, HttpError, Session, CartStore} = {
        let code = Req.requireParam("code");
        let _ = CartStore.deleteDiscount(code);
        Session.putFlash("ok", "Deleted discount '${code}'.");
        Response.seeOther("/admin/discounts")
    }

    pub def giftCardsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let gcs = CartStore.listGiftCards();
        AdminCommerceViews.giftCardsPage(settings, Some(Auth.current()), prods, orders, gcs, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createGiftCard(): Response \ {Req, HttpError, Session, Random, CartStore} = {
        let rawCode = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let code = if (String.isEmpty(rawCode)) "GIFT-" + String.toUpperCase(Random.tokenHex(4)) else String.toUpperCase(rawCode);
        let amt = Req.requireInt64FormField("initial_cents");
        let email = Req.optionalFormField("recipient_email") |> Option.getWithDefault("");
        let note = Req.optionalFormField("note") |> Option.getWithDefault("");
        if (amt <= 0i64) {
            Session.putFlash("err", "Gift card value must be positive.");
            Response.seeOther("/admin/gift-cards")
        } else {
            let _ = CartStore.createGiftCard(code, amt, email, note);
            Session.putFlash("ok", "Issued gift card ${code} (${Money.formatCents(amt)}).");
            Response.seeOther("/admin/gift-cards")
        }
    }

    pub def toggleGiftCard(): Response \ {Req, HttpError, Session, CartStore} = {
        let id = Req.requireInt64Param("id");
        let _ = CartStore.toggleGiftCard(id);
        Session.putFlash("ok", "Updated gift card status.");
        Response.seeOther("/admin/gift-cards")
    }

    // =========================================================================
    // Analytics, CMS Pages, Shipping & Tax Rules, Store Settings & Webhooks
    // =========================================================================

    pub def analyticsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, AnalyticsStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let analytics = AnalyticsStore.computeStoreAnalytics();
        AdminCommerceViews.analyticsPage(settings, Some(Auth.current()), prods, orders, analytics, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def pagesAdmin(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let pages = StoreSettingsStore.listCmsPages(true);
        AdminCommerceViews.pagesAdminView(settings, Some(Auth.current()), prods, orders, pages, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def saveCmsPage(): Response \ {Req, HttpError, Session, StoreSettingsStore} = {
        let rawHandle = Req.requireNonEmptyFormField("handle");
        let handle = Money.slugify(rawHandle);
        let title = Req.requireNonEmptyFormField("title");
        let body = Req.requireNonEmptyFormField("body");
        let published = Option.nonEmpty(Req.optionalFormField("published"));
        let _ = StoreSettingsStore.saveCmsPage(handle, title, body, published);
        Session.putFlash("ok", "Saved page '/pages/${handle}'.");
        Response.seeOther("/admin/pages")
    }

    pub def shippingAndTaxAdmin(): HtmlDoc \ {Auth, Session, Random, CatalogStore, ShippingTaxStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let rates = ShippingTaxStore.listShippingRates(false);
        let rules = ShippingTaxStore.listTaxRules(false);
        AdminCommerceViews.shippingAndTaxView(settings, Some(Auth.current()), prods, orders, rates, rules, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def saveShippingRate(): Response \ {Req, HttpError, Auth, Session, ShippingTaxStore, StoreSettingsStore} = {
        let code = Req.requireNonEmptyFormField("code");
        let name = Req.requireNonEmptyFormField("name");
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("");
        let price = Req.optionalInt64FormField("price_cents") |> Option.getWithDefault(0i64);
        let freeOver = Req.optionalInt64FormField("free_over_cents") |> Option.filter(c -> c > 0i64);
        let _ = ShippingTaxStore.saveShippingRate(code, name, desc, price, freeOver, true);
        StoreSettingsStore.recordAudit(Auth.userName(), "shipping.save", "rate:${code}", "Saved shipping rate '${name}' (${Money.formatCents(price)})");
        Session.putFlash("ok", "Saved shipping rate '${name}'.");
        Response.seeOther("/admin/shipping")
    }

    pub def deleteShippingRate(): Response \ {Req, HttpError, Session, ShippingTaxStore} = {
        let id = Req.requireInt64Param("id");
        let _ = ShippingTaxStore.deleteShippingRate(id);
        Session.putFlash("ok", "Removed shipping rate.");
        Response.seeOther("/admin/shipping")
    }

    pub def saveTaxRule(): Response \ {Req, HttpError, Auth, Session, ShippingTaxStore, StoreSettingsStore} = {
        let country = Req.requireNonEmptyFormField("country");
        let stReg = Req.optionalFormField("region") |> Option.getWithDefault("");
        let name = Req.requireNonEmptyFormField("name");
        let rateBps = Req.requireInt64FormField("rate_bps");
        let _ = ShippingTaxStore.saveTaxRule(country, stReg, name, Int64.max(0i64, rateBps), true);
        StoreSettingsStore.recordAudit(Auth.userName(), "tax.save", "tax:${country}/${stReg}", "Saved tax rule '${name}' (${Money.formatBps(rateBps)})");
        Session.putFlash("ok", "Saved tax rule '${name}'.");
        Response.seeOther("/admin/shipping")
    }

    pub def deleteTaxRule(): Response \ {Req, HttpError, Session, ShippingTaxStore} = {
        let id = Req.requireInt64Param("id");
        let _ = ShippingTaxStore.deleteTaxRule(id);
        Session.putFlash("ok", "Removed tax rule.");
        Response.seeOther("/admin/shipping")
    }

    pub def settingsAdmin(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let settings = StoreSettingsStore.getStoreSettings();
        let auditLog = StoreSettingsStore.listAuditLog(20);
        let tokOpt = Session.takeFlash("api_jwt");
        AdminCommerceViews.settingsAdminView(settings, Some(Auth.current()), prods, orders, auditLog, tokOpt, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def updateSettings(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore} = {
        let cur = StoreSettingsStore.getStoreSettings();
        let storeName = Req.requireNonEmptyFormField("store_name");
        let tagline = Req.optionalFormField("tagline") |> Option.getWithDefault(cur#tagline);
        let ann = Req.optionalFormField("announcement_text") |> Option.getWithDefault(cur#announcementText);
        let thresh = Req.optionalInt64FormField("free_ship_threshold_cents") |> Option.getWithDefault(cur#freeShipThresholdCents);
        let email = Req.optionalFormField("support_email") |> Option.getWithDefault(cur#supportEmail);
        let storeAddr = Req.optionalFormField("store_address") |> Option.getWithDefault(cur#storeAddress);
        let currencyCode = Req.optionalFormField("currency_code") |> Option.getWithDefault(cur#currencyCode) |> String.toUpperCase;
        let currencySymbol = Money.currencySymbolFor(currencyCode);
        let heroKicker = Req.optionalFormField("hero_kicker") |> Option.getWithDefault(cur#heroKicker);
        let heroTitle = Req.optionalFormField("hero_title") |> Option.getWithDefault(cur#heroTitle);
        let heroSubtitle = Req.optionalFormField("hero_subtitle") |> Option.getWithDefault(cur#heroSubtitle);
        let accentColor = Req.optionalFormField("accent_color") |> Option.getWithDefault(cur#accentColor);
        let paymentMode = Req.optionalFormField("payment_mode") |> Option.getWithDefault(cur#paymentMode);
        let guestEnabled = Req.optionalFormField("guest_checkout_enabled") != Some("0");
        let s: StoreSettings = {
            storeName = storeName, tagline = tagline, announcementText = ann,
            freeShipThresholdCents = Int64.max(0i64, thresh), supportEmail = email,
            storeAddress = storeAddr, currencyCode = currencyCode, currencySymbol = currencySymbol,
            heroKicker = heroKicker, heroTitle = heroTitle, heroSubtitle = heroSubtitle,
            accentColor = accentColor, paymentMode = paymentMode, guestCheckoutEnabled = guestEnabled
        };
        StoreSettingsStore.updateStoreSettings(s);
        StoreSettingsStore.recordAudit(Auth.userName(), "settings.update", "store_settings", "Updated '${storeName}' (${currencyCode}, ${paymentMode})");
        Session.putFlash("ok", "Store settings updated.");
        Response.seeOther("/admin/settings")
    }

    pub def generateApiToken(jwtSecret: String): Response \ {Auth, Session, Clock, StoreSettingsStore} = {
        let nowSec = Clock.now() / 1000i64;
        let claims = Jwt.claims()
            |> Jwt.withSubject(Auth.userId())
            |> Jwt.withIssuer("weft-electronics")
            |> Jwt.withIssuedAt(nowSec)
            |> Jwt.withExpiresAt(nowSec + 86400i64)
            |> Jwt.withClaim("name", Json.str(Auth.userName()))
            |> Jwt.withClaim("roles", Json.arr(Json.str("admin") :: Nil));
        let token = Jwt.signHs256(jwtSecret, claims);
        StoreSettingsStore.recordAudit(Auth.userName(), "api.token", "jwt", "Issued 24h Admin API JWT");
        Session.putFlash("api_jwt", token);
        Session.putFlash("ok", "Generated signed 24-hour HS256 Admin API JWT.");
        Response.seeOther("/admin/settings")
    }

    pub def webhooksAdmin(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, WebhookStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let hooks = WebhookStore.listWebhooks();
        let deliveries = WebhookStore.listWebhookDeliveries(25);
        AdminCommerceViews.webhooksAdminView(settings, Some(Auth.current()), prods, orders, hooks, deliveries, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createWebhook(): Response \ {Req, HttpError, Session, WebhookStore} = {
        let topic = Req.requireNonEmptyFormField("topic");
        let targetUrl = Req.requireNonEmptyFormField("target_url");
        let secret = Req.requireNonEmptyFormField("secret");
        let _ = WebhookStore.createWebhook(topic, targetUrl, secret);
        Session.putFlash("ok", "Subscribed webhook for '${topic}'.");
        Response.seeOther("/admin/webhooks")
    }

    pub def toggleWebhook(): Response \ {Req, HttpError, Session, WebhookStore} = {
        let id = Req.requireInt64Param("id");
        let _ = WebhookStore.toggleWebhook(id);
        Session.putFlash("ok", "Updated webhook state.");
        Response.seeOther("/admin/webhooks")
    }

    pub def deleteWebhook(): Response \ {Req, HttpError, Session, WebhookStore} = {
        let id = Req.requireInt64Param("id");
        let _ = WebhookStore.deleteWebhook(id);
        Session.putFlash("ok", "Deleted webhook subscription.");
        Response.seeOther("/admin/webhooks")
    }

}
