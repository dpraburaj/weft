pub mod Features.Admin.AdminCommerceOpsHandlers {
    use Features.Admin.AdminCommerceOpsViews
    use Features.Admin.AdminSecurityStore
    use Features.Auth.UserStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.OrderStore
    use Features.Checkout.SalesDocStore
    use Features.Pricing.PricingRuleStore
    use Features.StoreViews.StoreViewStore
    use Shared.Totp
    use Time.Clock
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.View
    use weft::Weft.HttpError
    use weft::Weft.Auth.Principal
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    ///
    /// Enterprise Commerce Admin routes split into two clean sub-routers to stay well below JVM method limits.
    ///
    pub def pricingAndContentRoutes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, StoreSettingsStore, OrderStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore}] =
        Router.empty()
            |> Router.get("/pricing", pricingPage)
            |> Router.post("/pricing/groups", saveCustomerGroup)
            |> Router.post("/pricing/user-group", assignUserGroup)
            |> Router.post("/pricing/tiers", addTierPrice)
            |> Router.post("/pricing/tiers/:id/delete", deleteTierPrice)
            |> Router.post("/pricing/rules", createCatalogRule)
            |> Router.post("/pricing/rules/:id/toggle", toggleCatalogRule)
            |> Router.post("/pricing/rules/:id/delete", deleteCatalogRule)
            |> Router.post("/pricing/cart-rules", createCartRule)
            |> Router.post("/pricing/cart-rules/:id/toggle", toggleCartRule)
            |> Router.post("/pricing/cart-rules/:id/delete", deleteCartRule)
            |> Router.post("/pricing/table-rates", createTableRate)
            |> Router.post("/pricing/table-rates/:id/delete", deleteTableRate)
            |> Router.get("/stores", storesPage)
            |> Router.post("/stores", saveStoreView)
            |> Router.get("/cms-blocks", cmsBlocksPage)
            |> Router.post("/cms-blocks", saveCmsBlock)
            |> Router.post("/cms-blocks/:id/delete", deleteCmsBlock)
            |> Router.get("/url-rewrites", urlRewritesPage)
            |> Router.post("/url-rewrites", saveUrlRewrite)
            |> Router.post("/url-rewrites/:id/delete", deleteUrlRewrite)
            |> Router.get("/search", searchTermsPage)
            |> Router.post("/search", saveSearchTerm)
            |> Router.post("/search/:id/delete", deleteSearchTerm)
            |> Router.get("/newsletter", newsletterPage)
            |> Router.get("/products/:id/extras", productExtrasPage)
            |> Router.post("/products/:id/meta", saveProductMeta)
            |> Router.post("/products/:id/inventory-policy", saveProductInventoryPolicy)
            |> Router.post("/products/:id/attributes", saveProductAttribute)
            |> Router.post("/products/:id/attributes/:attrId/delete", deleteProductAttribute)
            |> Router.post("/products/:id/links", addProductLink)
            |> Router.post("/products/:id/links/:linkId/delete", deleteProductLink)
            |> Router.post("/products/:id/downloadables", addDownloadableLink)
            |> Router.post("/products/:id/downloadables/:dlId/delete", deleteDownloadableLink)
            |> Router.post("/products/:id/modifiers/groups", createModifierGroup)
            |> Router.post("/products/:id/modifiers/groups/:gid/delete", deleteModifierGroup)
            |> Router.post("/products/:id/modifiers/groups/:gid/options", addModifierOption)
            |> Router.post("/products/:id/modifiers/options/:oid/delete", deleteModifierOption)

    pub def salesAndSecurityRoutes(): Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, StoreSettingsStore, OrderStore, UserStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore}] =
        Router.empty()
            |> Router.get("/invoices", invoicesPage)
            |> Router.post("/invoices", createInvoiceFromForm)
            |> Router.post("/orders/:id/invoice", createInvoiceForOrder)
            |> Router.post("/invoices/:id/void", voidInvoice)
            |> Router.get("/credit-memos", creditMemosPage)
            |> Router.post("/credit-memos", createCreditMemoFromForm)
            |> Router.post("/orders/:id/credit-memo", createCreditMemoForOrder)
            |> Router.get("/security", securityPage)
            |> Router.post("/security/roles", saveAdminRole)
            |> Router.post("/security/assign-role", assignAdminRole)
            |> Router.post("/2fa/setup", setupTwoFactor)
            |> Router.post("/2fa/enable", enableTwoFactor)
            |> Router.post("/2fa/disable", disableTwoFactor)
            |> Router.get("/system", systemPage)
            |> Router.post("/system/cache/flush", flushCache)
            |> Router.post("/system/reindex-all", reindexAll)
            |> Router.post("/system/reindex/:code", reindexOne)
            |> Router.post("/system/alerts/:id/notify", notifyStockAlerts)

    // =========================================================================
    // Pricing, Customer Groups, Tier Prices, Catalog Rules & Table Rates
    // =========================================================================

    pub def pricingPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, UserStore, PricingRuleStore, ModifierStore} =
        AdminCommerceOpsViews.pricingPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            PricingRuleStore.listCustomerGroups(), PricingRuleStore.listAllTierPrices(),
            PricingRuleStore.listCatalogPriceRules(false), ModifierStore.listCartPriceRules(false),
            PricingRuleStore.listTableRates(false),
            UserStore.listCustomerInsights(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def saveCustomerGroup(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, PricingRuleStore} = {
        let code = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let name = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let taxEx = (Req.optionalFormField("tax_exempt") |> Option.getWithDefault("0")) == "1";
        let discPct = Req.optionalFormField("default_disc_pct") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(0);
        if (String.isEmpty(code) or String.isEmpty(name)) {
            Session.putFlash("err", "Group code and name are required.");
            Response.seeOther("/admin/pricing")
        } else {
            let _ = PricingRuleStore.saveCustomerGroup(code, name, taxEx, discPct);
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "pricing.group_saved", code, "Saved customer group '${name}'");
            Session.putFlash("ok", "Saved customer group '${name}'.");
            Response.seeOther("/admin/pricing")
        }
    }

    pub def assignUserGroup(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, PricingRuleStore} = {
        let uidOpt = Req.optionalFormField("user_id") |> Option.flatMap(Int64.fromString);
        let gidOpt = Req.optionalFormField("group_id") |> Option.flatMap(Int64.fromString);
        match (uidOpt, gidOpt) {
            case (Some(uid), Some(gid)) =>
                let _ = PricingRuleStore.setUserCustomerGroup(uid, gid);
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "pricing.user_group", "user:${uid}", "Assigned group #${gid}");
                Session.putFlash("ok", "Updated customer group assignment.");
                Response.seeOther("/admin/pricing")
            case _ =>
                Session.putFlash("err", "Valid customer and group are required.");
                Response.seeOther("/admin/pricing")
        }
    }

    pub def addTierPrice(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, PricingRuleStore} = {
        let pidOpt = Req.optionalFormField("product_id") |> Option.flatMap(Int64.fromString);
        let gidOpt = Req.optionalFormField("customer_group_id") |> Option.flatMap(Int64.fromString);
        let minQty = Req.optionalFormField("min_qty") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(3);
        let priceOpt = Req.optionalFormField("unit_price_cents") |> Option.flatMap(Int64.fromString);
        match (pidOpt, priceOpt) {
            case (Some(pid), Some(cents)) if cents > 0i64 =>
                let _ = PricingRuleStore.addTierPrice(pid, gidOpt, minQty, cents);
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "pricing.tier_added", "product:${pid}", "${minQty}+ @ ${cents}c");
                Session.putFlash("ok", "Volume tier price added.");
                Response.seeOther("/admin/pricing")
            case _ =>
                Session.putFlash("err", "Product and positive unit price (cents) are required.");
                Response.seeOther("/admin/pricing")
        }
    }

    pub def deleteTierPrice(): Response \ {Req, HttpError, Session, PricingRuleStore} = {
        let id = Req.requireInt64Param("id");
        let _ = PricingRuleStore.deleteTierPrice(id);
        Session.putFlash("ok", "Deleted tier price #${id}.");
        Response.seeOther("/admin/pricing")
    }

    pub def createCatalogRule(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, PricingRuleStore} = {
        let name = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let catOpt = Req.optionalFormField("category") |> Option.map(String.trim) |> Option.filter(s -> not String.isEmpty(s));
        let gidOpt = Req.optionalFormField("customer_group_id") |> Option.flatMap(Int64.fromString);
        let kind = Req.optionalFormField("discount_kind") |> Option.getWithDefault("percent");
        let valC = Req.optionalFormField("discount_value") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(10i64);
        if (String.isEmpty(name)) {
            Session.putFlash("err", "Rule name is required.");
            Response.seeOther("/admin/pricing")
        } else {
            let _ = PricingRuleStore.createCatalogPriceRule(name, catOpt, gidOpt, kind, valC, 10);
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "pricing.catalog_rule", name, "${kind}=${valC}");
            Session.putFlash("ok", "Created catalog price rule '${name}'.");
            Response.seeOther("/admin/pricing")
        }
    }

    pub def toggleCatalogRule(): Response \ {Req, HttpError, Session, PricingRuleStore} = {
        let id = Req.requireInt64Param("id");
        let _ = PricingRuleStore.toggleCatalogPriceRule(id);
        Session.putFlash("ok", "Toggled catalog price rule #${id}.");
        Response.seeOther("/admin/pricing")
    }

    pub def deleteCatalogRule(): Response \ {Req, HttpError, Session, PricingRuleStore} = {
        let id = Req.requireInt64Param("id");
        let _ = PricingRuleStore.deleteCatalogPriceRule(id);
        Session.putFlash("ok", "Deleted catalog price rule #${id}.");
        Response.seeOther("/admin/pricing")
    }

    pub def createCartRule(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ModifierStore} = {
        let name   = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let kind   = Req.optionalFormField("rule_kind") |> Option.getWithDefault("bogo");
        let catOpt = Req.optionalFormField("target_category") |> Option.map(String.trim) |> Option.filter(s -> not String.isEmpty(s));
        let skuOpt = Req.optionalFormField("target_sku") |> Option.map(String.trim) |> Option.filter(s -> not String.isEmpty(s));
        let buyQ   = Req.optionalFormField("buy_qty") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1);
        let getQ   = Req.optionalFormField("get_qty") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1);
        let pct    = Req.optionalFormField("discount_pct") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(100);
        let cents  = Req.optionalFormField("discount_cents") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
        if (String.isEmpty(name)) {
            Session.putFlash("err", "Cart rule name is required.");
            Response.seeOther("/admin/pricing")
        } else {
            let _ = ModifierStore.createCartPriceRule(name, kind, catOpt, skuOpt, buyQ, getQ, pct, cents);
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "pricing.cart_rule", name, kind);
            Session.putFlash("ok", "Created cart price rule '${name}'.");
            Response.seeOther("/admin/pricing")
        }
    }

    pub def toggleCartRule(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let id = Req.requireInt64Param("id");
        let _ = ModifierStore.toggleCartPriceRule(id);
        Session.putFlash("ok", "Toggled cart price rule #${id}.");
        Response.seeOther("/admin/pricing")
    }

    pub def deleteCartRule(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let id = Req.requireInt64Param("id");
        let _ = ModifierStore.deleteCartPriceRule(id);
        Session.putFlash("ok", "Deleted cart price rule #${id}.");
        Response.seeOther("/admin/pricing")
    }

    pub def createTableRate(): Response \ {Req, HttpError, Session, PricingRuleStore} = {
        let country = Req.optionalFormField("country") |> Option.getWithDefault("*") |> String.trim;
        let stReg   = Req.optionalFormField("region") |> Option.getWithDefault("*") |> String.trim;
        let cond    = Req.optionalFormField("condition_type") |> Option.getWithDefault("weight");
        let minC    = Req.optionalFormField("min_condition") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
        let maxC    = Req.optionalFormField("max_condition") |> Option.flatMap(Int64.fromString);
        let priceC  = Req.optionalFormField("price_cents") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(800i64);
        let _ = PricingRuleStore.createTableRate(country, stReg, cond, minC, maxC, priceC);
        Session.putFlash("ok", "Added table-rate shipping rule.");
        Response.seeOther("/admin/pricing")
    }

    pub def deleteTableRate(): Response \ {Req, HttpError, Session, PricingRuleStore} = {
        let id = Req.requireInt64Param("id");
        let _ = PricingRuleStore.deleteTableRate(id);
        Session.putFlash("ok", "Deleted table-rate rule #${id}.");
        Response.seeOther("/admin/pricing")
    }

    // =========================================================================
    // Store Views, CMS Blocks, URL Rewrites, Search Synonyms & Newsletter
    // =========================================================================

    pub def storesPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, StoreViewStore} =
        AdminCommerceOpsViews.storesPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            StoreViewStore.listStoreViews(false), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def saveStoreView(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, StoreViewStore} = {
        let code   = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let name   = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let locale = Req.optionalFormField("locale") |> Option.getWithDefault("en_US") |> String.trim;
        let cur    = Req.optionalFormField("currency_code") |> Option.getWithDefault("USD") |> String.trim |> String.toUpperCase;
        let bps    = Req.optionalFormField("rate_bps") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(10000i64);
        if (String.isEmpty(code) or String.isEmpty(name)) {
            Session.putFlash("err", "Store view code and name are required.");
            Response.seeOther("/admin/stores")
        } else {
            let _ = StoreViewStore.saveStoreView(code, name, locale, cur, Int64.max(100i64, bps), true);
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "stores.saved", code, "${name} (${cur})");
            Session.putFlash("ok", "Saved store view '${name}'.");
            Response.seeOther("/admin/stores")
        }
    }

    pub def cmsBlocksPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, StoreViewStore} =
        AdminCommerceOpsViews.cmsBlocksPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            StoreViewStore.listCmsBlocks(false), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def saveCmsBlock(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let ident   = Req.optionalFormField("identifier") |> Option.getWithDefault("") |> String.trim;
        let title   = Req.optionalFormField("title") |> Option.getWithDefault("") |> String.trim;
        let content = Req.optionalFormField("content") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(ident) or String.isEmpty(title)) {
            Session.putFlash("err", "Block identifier and title are required.");
            Response.seeOther("/admin/cms-blocks")
        } else {
            let _ = StoreViewStore.saveCmsBlock(ident, title, content, true);
            Session.putFlash("ok", "Saved CMS static block '${ident}'.");
            Response.seeOther("/admin/cms-blocks")
        }
    }

    pub def deleteCmsBlock(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let id = Req.requireInt64Param("id");
        let _ = StoreViewStore.deleteCmsBlock(id);
        Session.putFlash("ok", "Deleted CMS block #${id}.");
        Response.seeOther("/admin/cms-blocks")
    }

    pub def urlRewritesPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, StoreViewStore} =
        AdminCommerceOpsViews.urlRewritesPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            StoreViewStore.listUrlRewrites(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def saveUrlRewrite(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let reqPath = Req.optionalFormField("request_path") |> Option.getWithDefault("") |> String.trim;
        let tgtPath = Req.optionalFormField("target_path") |> Option.getWithDefault("") |> String.trim;
        let code    = Req.optionalFormField("redirect_code") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(301);
        let desc    = Req.optionalFormField("description") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(reqPath) or String.isEmpty(tgtPath)) {
            Session.putFlash("err", "Request path and target path are required.");
            Response.seeOther("/admin/url-rewrites")
        } else {
            let _ = StoreViewStore.saveUrlRewrite(reqPath, tgtPath, code, desc);
            Session.putFlash("ok", "Saved ${code} redirect: ${reqPath} -> ${tgtPath}.");
            Response.seeOther("/admin/url-rewrites")
        }
    }

    pub def deleteUrlRewrite(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let id = Req.requireInt64Param("id");
        let _ = StoreViewStore.deleteUrlRewrite(id);
        Session.putFlash("ok", "Deleted URL rewrite #${id}.");
        Response.seeOther("/admin/url-rewrites")
    }

    pub def searchTermsPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, StoreViewStore} =
        AdminCommerceOpsViews.searchTermsPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            StoreViewStore.listSearchTerms(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def saveSearchTerm(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let q   = Req.optionalFormField("query_text") |> Option.getWithDefault("") |> String.trim;
        let syn = Req.optionalFormField("synonym_for") |> Option.getWithDefault("") |> String.trim;
        let red = Req.optionalFormField("redirect_url") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(q)) {
            Session.putFlash("err", "Search query is required.");
            Response.seeOther("/admin/search")
        } else {
            let _ = StoreViewStore.saveSearchTerm(q, syn, red);
            Session.putFlash("ok", "Saved search term rule for '${q}'.");
            Response.seeOther("/admin/search")
        }
    }

    pub def deleteSearchTerm(): Response \ {Req, HttpError, Session, StoreViewStore} = {
        let id = Req.requireInt64Param("id");
        let _ = StoreViewStore.deleteSearchTerm(id);
        Session.putFlash("ok", "Deleted search term #${id}.");
        Response.seeOther("/admin/search")
    }

    pub def newsletterPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, StoreViewStore} =
        AdminCommerceOpsViews.newsletterPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            StoreViewStore.listNewsletterSubscribers(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    // =========================================================================
    // Product Extras (Type, Tax Class, EAV Attributes, Links & Downloadables)
    // =========================================================================

    pub def productExtrasPage(): View \ {Req, HttpError, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ProductExtrasStore, ModifierStore} = {
        let pid = Req.requireInt64Param("id");
        let prod = CatalogStore.findById(pid) |> HttpError.orNotFound("Product #${pid} not found");
        AdminCommerceOpsViews.productExtrasPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            prod,
            ProductExtrasStore.getProductMeta(pid),
            ProductExtrasStore.listAttributes(pid),
            ProductExtrasStore.listProductLinks(pid, "upsell"),
            ProductExtrasStore.listProductLinks(pid, "crosssell"),
            ProductExtrasStore.listDownloadableLinks(pid),
            ModifierStore.listModifierGroupsForProduct(pid),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    pub def createModifierGroup(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let pid = Req.requireInt64Param("id");
        let name = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let selType = Req.optionalFormField("selection_type") |> Option.getWithDefault("single");
        let req = (Req.optionalFormField("required") |> Option.getWithDefault("0")) == "1";
        let minS = Req.optionalFormField("min_select") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(0);
        let maxS = Req.optionalFormField("max_select") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1);
        if (String.isEmpty(name)) {
            Session.putFlash("err", "Modifier group name is required.");
            Response.seeOther("/admin/products/${pid}/extras")
        } else {
            let _ = ModifierStore.createModifierGroup(pid, name, selType, req, minS, maxS);
            Session.putFlash("ok", "Created modifier group '${name}'.");
            Response.seeOther("/admin/products/${pid}/extras")
        }
    }

    pub def deleteModifierGroup(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let pid = Req.requireInt64Param("id");
        let gid = Req.requireInt64Param("gid");
        let _ = ModifierStore.deleteModifierGroup(gid);
        Session.putFlash("ok", "Deleted modifier group #${gid}.");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def addModifierOption(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let pid = Req.requireInt64Param("id");
        let gid = Req.requireInt64Param("gid");
        let name = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let suf = Req.optionalFormField("sku_suffix") |> Option.getWithDefault("") |> String.trim;
        let deltaC = Req.optionalFormField("price_delta_cents") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
        if (String.isEmpty(name)) {
            Session.putFlash("err", "Option name is required.");
            Response.seeOther("/admin/products/${pid}/extras")
        } else {
            let _ = ModifierStore.addModifierOption(gid, name, suf, deltaC, false);
            Session.putFlash("ok", "Added modifier option '${name}'.");
            Response.seeOther("/admin/products/${pid}/extras")
        }
    }

    pub def deleteModifierOption(): Response \ {Req, HttpError, Session, ModifierStore} = {
        let pid = Req.requireInt64Param("id");
        let oid = Req.requireInt64Param("oid");
        let _ = ModifierStore.deleteModifierOption(oid);
        Session.putFlash("ok", "Deleted modifier option #${oid}.");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def saveProductMeta(): Response \ {Req, HttpError, Session, Cache, ProductExtrasStore} = {
        let pid = Req.requireInt64Param("id");
        let pt  = Req.optionalFormField("product_type") |> Option.getWithDefault("simple");
        let tc  = Req.optionalFormField("tax_class") |> Option.getWithDefault("taxable");
        ProductExtrasStore.setProductMeta(pid, pt, tc);
        Cache.clear();
        Session.putFlash("ok", "Updated product type (${pt}) and tax class (${tc}).");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def saveProductInventoryPolicy(): Response \ {Req, HttpError, Session, Cache, ProductExtrasStore} = {
        let pid = Req.requireInt64Param("id");
        let allowBo = Req.optionalFormField("allow_backorders") == Some("1");
        let minQ = Req.optionalFormField("min_sale_qty") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1) |> Int32.max(1);
        let maxQ = Req.optionalFormField("max_sale_qty") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(99) |> Int32.max(minQ);
        ProductExtrasStore.setProductInventoryPolicy(pid, allowBo, minQ, maxQ);
        Cache.clear();
        Session.putFlash("ok", "Saved inventory policy (backorders=${if (allowBo) "enabled" else "disabled"}, min=${minQ}, max=${maxQ}).");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def saveProductAttribute(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid   = Req.requireInt64Param("id");
        let code  = Req.optionalFormField("attr_code") |> Option.getWithDefault("") |> String.trim;
        let label = Req.optionalFormField("attr_label") |> Option.getWithDefault("") |> String.trim;
        let valS  = Req.optionalFormField("attr_value") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(code) or String.isEmpty(label) or String.isEmpty(valS)) {
            Session.putFlash("err", "Attribute code, label, and value are required.");
            Response.seeOther("/admin/products/${pid}/extras")
        } else {
            let _ = ProductExtrasStore.saveAttribute(pid, code, label, valS);
            Session.putFlash("ok", "Saved EAV attribute '${label}'.");
            Response.seeOther("/admin/products/${pid}/extras")
        }
    }

    pub def deleteProductAttribute(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid    = Req.requireInt64Param("id");
        let attrId = Req.requireInt64Param("attrId");
        let _ = ProductExtrasStore.deleteAttribute(attrId);
        Session.putFlash("ok", "Deleted product attribute.");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def addProductLink(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid = Req.requireInt64Param("id");
        let lt  = Req.optionalFormField("link_type") |> Option.getWithDefault("upsell");
        match Req.optionalFormField("linked_product_id") |> Option.flatMap(Int64.fromString) {
            case Some(linkedPid) =>
                let _ = ProductExtrasStore.addProductLink(pid, linkedPid, lt);
                Session.putFlash("ok", "Linked product #${linkedPid} as ${lt}.");
                Response.seeOther("/admin/products/${pid}/extras")
            case None =>
                Session.putFlash("err", "Choose a product to link.");
                Response.seeOther("/admin/products/${pid}/extras")
        }
    }

    pub def deleteProductLink(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid    = Req.requireInt64Param("id");
        let linkId = Req.requireInt64Param("linkId");
        let _ = ProductExtrasStore.deleteProductLink(linkId);
        Session.putFlash("ok", "Removed product link.");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    pub def addDownloadableLink(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid     = Req.requireInt64Param("id");
        let title   = Req.optionalFormField("title") |> Option.getWithDefault("") |> String.trim;
        let furl    = Req.optionalFormField("file_url") |> Option.getWithDefault("download.txt") |> String.trim;
        let content = Req.optionalFormField("file_content") |> Option.getWithDefault("");
        let maxDl   = Req.optionalFormField("max_downloads") |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(5);
        if (String.isEmpty(title)) {
            Session.putFlash("err", "Downloadable file title is required.");
            Response.seeOther("/admin/products/${pid}/extras")
        } else {
            let _ = ProductExtrasStore.addDownloadableLink(pid, title, furl, content, "text/plain; charset=utf-8", maxDl);
            Session.putFlash("ok", "Added downloadable deliverable '${title}'.");
            Response.seeOther("/admin/products/${pid}/extras")
        }
    }

    pub def deleteDownloadableLink(): Response \ {Req, HttpError, Session, ProductExtrasStore} = {
        let pid  = Req.requireInt64Param("id");
        let dlId = Req.requireInt64Param("dlId");
        let _ = ProductExtrasStore.deleteDownloadableLink(dlId);
        Session.putFlash("ok", "Deleted downloadable link.");
        Response.seeOther("/admin/products/${pid}/extras")
    }

    // =========================================================================
    // Formal Sales Documents: Invoices & Credit Memos
    // =========================================================================

    pub def invoicesPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, SalesDocStore} =
        AdminCommerceOpsViews.invoicesPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            SalesDocStore.listInvoices(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def createInvoiceFromForm(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} =
        match Req.optionalFormField("order_id") |> Option.flatMap(Int64.fromString) {
            case None =>
                Session.putFlash("err", "Select an order to invoice.");
                Response.seeOther("/admin/invoices")
            case Some(oid) =>
                issueInvoiceFor(oid, "/admin/invoices")
        }

    pub def createInvoiceForOrder(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} = {
        let oid = Req.requireInt64Param("id");
        issueInvoiceFor(oid, "/admin/orders/${oid}")
    }

    def issueInvoiceFor(oid: Int64, redirectPath: String): Response \ {Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} =
        match OrderStore.findOrderById(oid) {
            case None =>
                Session.putFlash("err", "Order #${oid} not found.");
                Response.seeOther(redirectPath)
            case Some(order) =>
                let inv = SalesDocStore.createInvoiceForOrder(order#id, order#subtotalCents, order#taxCents, order#shippingCents, order#totalCents);
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "invoice.created", inv#invoiceNumber, "Order ${order#orderNumber}");
                Session.putFlash("ok", "Issued formal invoice ${inv#invoiceNumber} for order ${order#orderNumber}.");
                Response.seeOther(redirectPath)
        }

    pub def voidInvoice(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, SalesDocStore} = {
        let id = Req.requireInt64Param("id");
        let ok = SalesDocStore.voidInvoice(id);
        if (ok) {
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "invoice.voided", "invoice:${id}", "Voided");
            Session.putFlash("ok", "Invoice #${id} voided.")
        } else {
            Session.putFlash("err", "Invoice #${id} could not be voided.")
        };
        Response.seeOther("/admin/invoices")
    }

    pub def creditMemosPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, SalesDocStore} =
        AdminCommerceOpsViews.creditMemosPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            SalesDocStore.listCreditMemos(), Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def createCreditMemoFromForm(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} =
        match Req.optionalFormField("order_id") |> Option.flatMap(Int64.fromString) {
            case None =>
                Session.putFlash("err", "Select an order for the credit memo.");
                Response.seeOther("/admin/credit-memos")
            case Some(oid) =>
                issueCreditMemoFor(oid, "/admin/credit-memos")
        }

    pub def createCreditMemoForOrder(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} = {
        let oid = Req.requireInt64Param("id");
        issueCreditMemoFor(oid, "/admin/orders/${oid}")
    }

    def issueCreditMemoFor(oid: Int64, redirectPath: String): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore, SalesDocStore} =
        match OrderStore.findOrderById(oid) {
            case None =>
                Session.putFlash("err", "Order #${oid} not found.");
                Response.seeOther(redirectPath)
            case Some(order) =>
                let subC   = Req.optionalFormField("subtotal_cents") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(order#totalCents);
                let adjPos = Req.optionalFormField("adjustment_positive") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
                let adjNeg = Req.optionalFormField("adjustment_negative") |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
                let reason = Req.optionalFormField("reason") |> Option.getWithDefault("Merchant credit memo") |> String.trim;
                let cm = SalesDocStore.createCreditMemoForOrder(oid, Int64.max(0i64, subC), Int64.max(0i64, adjPos), Int64.max(0i64, adjNeg), true, reason);
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "credit_memo.created", cm#memoNumber, "Order ${order#orderNumber} total=${cm#totalCents}c");
                Session.putFlash("ok", "Issued Credit Memo ${cm#memoNumber} for ${order#orderNumber}.");
                Response.seeOther(redirectPath)
        }

    // =========================================================================
    // Granular Admin ACL Roles, RFC 6238 TOTP 2FA & System Cache/Indexers
    // =========================================================================

    pub def securityPage(): View \ {HttpError, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, UserStore, AdminSecurityStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid admin session");
        let email = UserStore.findById(uid) |> Option.map(u -> u#email) |> Option.getWithDefault("admin@store.local");
        let roleCode = AdminSecurityStore.getUserAdminRole(uid);
        let twoFa = AdminSecurityStore.getTwoFactor(uid);
        AdminCommerceOpsViews.securityPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            AdminSecurityStore.listAdminRoles(), UserStore.listCustomerInsights(),
            email, roleCode, twoFa, Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    pub def saveAdminRole(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, AdminSecurityStore} = {
        let code  = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let name  = Req.optionalFormField("name") |> Option.getWithDefault("") |> String.trim;
        let perms = Req.optionalFormField("permissions") |> Option.getWithDefault("catalog,sales") |> String.trim;
        if (String.isEmpty(code) or String.isEmpty(name)) {
            Session.putFlash("err", "Role code and name are required.");
            Response.seeOther("/admin/security")
        } else {
            let _ = AdminSecurityStore.saveAdminRole(code, name, perms);
            StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "acl.role_saved", code, perms);
            Session.putFlash("ok", "Saved Admin ACL role '${name}'.");
            Response.seeOther("/admin/security")
        }
    }

    pub def assignAdminRole(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, AdminSecurityStore} = {
        let uidOpt = Req.optionalFormField("user_id") |> Option.flatMap(Int64.fromString);
        let role   = Req.optionalFormField("role_code") |> Option.getWithDefault("super_admin") |> String.trim;
        match uidOpt {
            case Some(uid) =>
                let _ = AdminSecurityStore.setUserAdminRole(uid, role);
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "acl.role_assigned", "user:${uid}", role);
                Session.putFlash("ok", "Assigned role '${role}' to user #${uid}.");
                Response.seeOther("/admin/security")
            case None =>
                Session.putFlash("err", "Invalid user selection.");
                Response.seeOther("/admin/security")
        }
    }

    pub def setupTwoFactor(): Response \ {HttpError, Auth, Session, Random, StoreSettingsStore, AdminSecurityStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid admin session");
        let rawBytes = Random.nextBytes(20);
        let secret = Totp.base32Encode(rawBytes);
        let recCodes = "${Random.tokenHex(4)}-${Random.tokenHex(4)}, ${Random.tokenHex(4)}-${Random.tokenHex(4)}, ${Random.tokenHex(4)}-${Random.tokenHex(4)}";
        let _ = AdminSecurityStore.setupTwoFactor(uid, secret, recCodes);
        StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "security.2fa_setup", "user:${uid}", "Generated TOTP secret");
        Session.putFlash("ok", "TOTP secret generated. Scan or enter it in your authenticator app and verify with a 6-digit code.");
        Response.seeOther("/admin/security")
    }

    pub def enableTwoFactor(): Response \ {Req, HttpError, Auth, Session, Clock, StoreSettingsStore, AdminSecurityStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid admin session");
        let code = Req.optionalFormField("totp_code") |> Option.getWithDefault("") |> String.trim;
        match AdminSecurityStore.getTwoFactor(uid) {
            case None =>
                Session.putFlash("err", "Generate a TOTP secret first.");
                Response.seeOther("/admin/security")
            case Some(tf) =>
                if (Totp.verifyCode(tf#secretBase32, code, Clock.now())) {
                    let _ = AdminSecurityStore.enableTwoFactor(uid);
                    StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "security.2fa_enabled", "user:${uid}", "RFC 6238 TOTP verified");
                    Session.putFlash("ok", "Two-Factor Authentication enabled and verified!");
                    Response.seeOther("/admin/security")
                } else {
                    Session.putFlash("err", "Invalid 6-digit TOTP code. Please try again.");
                    Response.seeOther("/admin/security")
                }
        }
    }

    pub def disableTwoFactor(): Response \ {HttpError, Auth, Session, StoreSettingsStore, AdminSecurityStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid admin session");
        let _ = AdminSecurityStore.disableTwoFactor(uid);
        StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "security.2fa_disabled", "user:${uid}", "Disabled TOTP 2FA");
        Session.putFlash("ok", "Two-Factor Authentication disabled.");
        Response.seeOther("/admin/security")
    }

    pub def systemPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ProductExtrasStore, AdminSecurityStore} =
        AdminCommerceOpsViews.systemPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            AdminSecurityStore.listIndexers(), ProductExtrasStore.listStockAlerts(None),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    pub def flushCache(): Response \ {Auth, Session, Cache, StoreSettingsStore} = {
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "system.cache_flushed", "cache", "Cleared all storefront & API caches");
        Session.putFlash("ok", "Storefront & API cache flushed.");
        Response.seeOther("/admin/system")
    }

    pub def reindexAll(): Response \ {Auth, Session, Cache, StoreSettingsStore, AdminSecurityStore} = {
        let idx = AdminSecurityStore.reindexAll();
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "system.reindex_all", "indexers", "Reindexed ${List.length(idx)} indexers");
        Session.putFlash("ok", "Successfully reindexed all ${List.length(idx)} catalog & inventory indexers.");
        Response.seeOther("/admin/system")
    }

    pub def reindexOne(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, AdminSecurityStore} = {
        let code = Req.requireParam("code");
        match AdminSecurityStore.reindexOne(code) {
            case Some(ix) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "system.reindex", code, "Records=${ix#recordCount}");
                Session.putFlash("ok", "Reindexed '${ix#title}' (${ix#recordCount} records).");
                Response.seeOther("/admin/system")
            case None =>
                Session.putFlash("err", "Unknown indexer '${code}'.");
                Response.seeOther("/admin/system")
        }
    }

    pub def notifyStockAlerts(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ProductExtrasStore} = {
        let pid = Req.requireInt64Param("id");
        let n = ProductExtrasStore.markStockAlertsNotified(pid);
        StoreSettingsStore.recordAudit(Auth.principalName(Auth.current()), "alerts.notified", "product:${pid}", "Notified ${n} subscribers");
        Session.putFlash("ok", "Dispatched stock/price alert notifications to ${n} subscriber(s).");
        Response.seeOther("/admin/system")
    }
}
