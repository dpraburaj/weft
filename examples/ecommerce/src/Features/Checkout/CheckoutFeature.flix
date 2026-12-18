pub mod Features.Checkout.CheckoutFeature {
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Cart
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.CheckoutViews
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Checkout.ReturnStore
    use Features.Checkout.SalesDocStore
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StorefrontExtrasFeature
    use Features.StoreViews.StoreViewStore
    use Shared.Codecs
    use Shared.Domain
    use Shared.Domain.{CartLine, CartSummary, CheckoutInput, PlaceOrderError, PromoCode, SellingPlan, ShippingRate, TaxRule, User}
    use Shared.PricingEngine
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.CsrfConfig
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.Middleware
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Status
    use weft::Weft.ValidationErrors

    // --- Slice Route Builders ---

    ///
    /// Guest + Authenticated checkout, public order tracking (`/track`), and tokenized guest receipt routes.
    ///
    pub def publicCheckoutRoutes(csrfCfg: CsrfConfig): Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, OrderStore, ReturnStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] = {
        let base: Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, OrderStore, ReturnStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.get("/checkout", checkoutPage)
                |> Router.get("/checkout/summary", checkoutSummaryPartial)
                |> Router.post("/checkout", checkoutPost)
                |> Router.get("/track", trackPage)
                |> Router.post("/track", trackPost)
                |> Router.get("/orders/t/:token", guestOrderDetail)
                |> Router.get("/orders/t/:token/invoice", guestOrderInvoice)
                |> Router.post("/orders/t/:token/return", guestOrderReturnPost);
        let withCsrf: Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, OrderStore, ReturnStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore}] =
            base |> Router.withMiddleware(Middleware.csrf(csrfCfg));
        withCsrf |> Router.withMiddleware(Middleware.optionalSessionAuth(Features.Auth.loadPrincipalByIdStr))
    }

    ///
    /// Authenticated customer order history, receipt, invoice, reorder & return request routes.
    ///
    pub def authOrderRoutes(csrfCfg: CsrfConfig): Router[{Req, HttpError, Session, Random, StoreSettingsStore, OrderStore, ReturnStore, CartStore, UserStore, SalesDocStore}] = {
        let base: Router[{Req, HttpError, Auth, Session, Random, StoreSettingsStore, OrderStore, ReturnStore, CartStore, SalesDocStore}] =
            Router.empty()
                |> Router.get("/orders", ordersList)
                |> Router.get("/orders/:id", orderDetail)
                |> Router.get("/orders/:id/invoice", orderInvoice)
                |> Router.post("/orders/:id/return", orderReturnPost)
                |> Router.post("/orders/:id/reorder", reorderPost);
        let withCsrf: Router[{Req, HttpError, Auth, Session, Random, StoreSettingsStore, OrderStore, ReturnStore, CartStore, SalesDocStore}] =
            base |> Router.withMiddleware(Middleware.csrf(csrfCfg));
        withCsrf |> Router.withMiddleware(Middleware.sessionAuthOrRedirect("/login", Features.Auth.loadPrincipalByIdStr))
    }

    // --- Checkout Handlers (Guest + Signed-In) ---

    def activeSellingPlan(): Option[SellingPlan] \ {Session, SubscriptionStore} =
        Session.get("selling_plan_id")
            |> Option.flatMap(Int64.fromString)
            |> Option.flatMap(SubscriptionStore.findSellingPlan)
            |> Option.filter(p -> p#active)

    def applyPlanToLines(planOpt: Option[SellingPlan], lines: List[CartLine]): List[CartLine] =
        match planOpt {
            case None => lines
            case Some(plan) =>
                List.map(l -> {
                    let discUnit = SubscriptionStore.applySellingPlanDiscount(l#unitCents, plan);
                    { unitCents = discUnit, lineTotalCents = discUnit * Int32.toInt64(l#quantity) | l }
                }, lines)
        }

    def adjustSummaryForPlanAndCredit(
        summary: CartSummary,
        planOpt: Option[SellingPlan],
        creditToApply: Int64
    ): CartSummary = {
        let planLines = applyPlanToLines(planOpt, summary#lines);
        let newSub = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, planLines);
        let newDisc = Int64.min(newSub, summary#discountCents + creditToApply);
        let afterDisc = Int64.max(0i64, newSub - newDisc);
        let newTotal = Int64.max(0i64, afterDisc + summary#shippingCents + summary#taxCents - summary#giftCardCents);
        {
            lines         = planLines,
            subtotalCents = newSub,
            discountCents = newDisc,
            totalCents    = newTotal
            | summary
        }
    }

    def resolveMarketDutyTaxRules(country: String, stateRegion: String, baseTaxRules: List[TaxRule]): List[TaxRule] \ ContentAndAccessStore = {
        let cNorm = String.toLowerCase(String.trim(country));
        if (String.isEmpty(cNorm)) baseTaxRules
        else {
            let dutyOpt = ContentAndAccessStore.listMarkets() |> List.find(m -> {
                let countries = String.splitOn({substr = ","}, m#countriesCsv) |> List.map(s -> String.toLowerCase(String.trim(s)));
                not m#taxInclusive and m#dutyRateBps > 0i64 and List.memberOf(cNorm, countries)
            });
            match dutyOpt {
                case None => baseTaxRules
                case Some(mkt) =>
                    let baseBps = Domain.resolveTaxRateBps(country, stateRegion, baseTaxRules);
                    let combinedRule: TaxRule = {
                        id = 0i64, country = String.trim(country), stateRegion = String.trim(stateRegion),
                        name = "Tax & Import Duty (${mkt#storeViewCode})", rateBps = baseBps + mkt#dutyRateBps, active = true
                    };
                    combinedRule :: baseTaxRules
            }
        }
    }

    pub def checkoutPage(): Response \ {HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore, StoreCreditAndSegmentStore, SubscriptionStore, ContentAndAccessStore} = {
        let baseSettings = StoreSettingsStore.getStoreSettings();
        let activeView = StorefrontExtrasFeature.activeStoreView();
        let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
        let userOpt = loadOptionalUser();
        if (Option.isEmpty(userOpt) and not settings#guestCheckoutEnabled) {
            Session.putFlash("err", "Please sign in to complete checkout.");
            Response.seeOther("/login")
        } else {
            let owner = Shared.CartContext.ensureOwner();
            let shipRates = ShippingTaxStore.listShippingRates(true);
            let taxRules = ShippingTaxStore.listTaxRules(true);
            let defaultAddrOpt = Option.flatMap(u -> UserStore.findDefaultAddress(u#id), userOpt);
            let shipMethod = Cart.activeShippingMethod();
            let idemKey = Random.tokenHex(12);
            let defaults: CheckoutInput = match (userOpt, defaultAddrOpt) {
                case (Some(u), Some(a)) => {
                    customerEmail  = u#email,
                    shippingName   = a#shippingName,
                    address        = a#address,
                    city           = a#city,
                    stateRegion    = a#stateRegion,
                    postalCode     = a#postalCode,
                    country        = a#country,
                    shippingMethod = shipMethod,
                    paymentMethod  = if (settings#paymentMode == "manual") "manual" else "card",
                    paymentToken   = "tok_visa_ok",
                    idempotencyKey = Some(idemKey),
                    customerNote   = Cart.activeCartNote()
                }
                case (Some(u), None) => {
                    customerEmail  = u#email,
                    shippingName   = u#name,
                    address        = "",
                    city           = "",
                    stateRegion    = "",
                    postalCode     = "",
                    country        = "United States",
                    shippingMethod = shipMethod,
                    paymentMethod  = if (settings#paymentMode == "manual") "manual" else "card",
                    paymentToken   = "tok_visa_ok",
                    idempotencyKey = Some(idemKey),
                    customerNote   = Cart.activeCartNote()
                }
                case (None, _) => {
                    customerEmail  = "",
                    shippingName   = "",
                    address        = "",
                    city           = "",
                    stateRegion    = "",
                    postalCode     = "",
                    country        = "United States",
                    shippingMethod = shipMethod,
                    paymentMethod  = if (settings#paymentMode == "manual") "manual" else "card",
                    paymentToken   = "tok_visa_ok",
                    idempotencyKey = Some(idemKey),
                    customerNote   = Cart.activeCartNote()
                }
            };
            let uidOpt = Option.map(u -> u#id, userOpt);
            let taxRulesWithDuty = resolveMarketDutyTaxRules(defaults#country, defaults#stateRegion, taxRules);
            let (baseSummary, _, allRates, digitalOnly, _) = Cart.summaryForOwnerWithPricingRules(
                uidOpt, owner, defaults#shippingMethod, defaults#country, defaults#stateRegion,
                settings#freeShipThresholdCents, shipRates, taxRulesWithDuty
            );
            let planOpt = activeSellingPlan();
            let creditBal = match uidOpt {
                case Some(uid) => StoreCreditAndSegmentStore.getStoreCreditBalance(uid)
                case None      => 0i64
            };
            let applyCredit = Session.get("apply_store_credit") == Some("1") and creditBal > 0i64;
            let planSub = applyPlanToLines(planOpt, baseSummary#lines) |> List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64);
            let creditPreview = if (applyCredit) Int64.min(creditBal, Int64.max(0i64, planSub - baseSummary#discountCents)) else 0i64;
            let summary = adjustSummaryForPlanAndCredit(baseSummary, planOpt, creditPreview);
            let effDefaults = if (digitalOnly)
                {
                    shippingMethod = "digital",
                    address        = if (String.isEmpty(defaults#address)) "Digital Delivery" else defaults#address,
                    city           = if (String.isEmpty(defaults#city)) "Online" else defaults#city,
                    postalCode     = if (String.isEmpty(defaults#postalCode)) "00000" else defaults#postalCode
                    | defaults
                }
            else defaults;
            if (List.isEmpty(summary#lines)) {
                Session.putFlash("err", "Add at least one item to your cart before checking out.");
                Response.seeOther("/cart")
            } else {
                let fv = FormView.fromValue(Codecs.checkoutInputCodec(), effDefaults, ValidationErrors.empty())
                    |> FormView.withSessionCsrf
                    |> FormView.withIdPrefix("chk-");
                let flashOk = Session.takeFlash("ok");
                IntoResponse.intoResponse(
                    CheckoutViews.checkoutPage(
                        settings, OptionalAuth.current(), Option.isEmpty(userOpt), allRates, summary, fv, None,
                        creditBal, applyCredit, planOpt, flashOk
                    )
                )
            }
        }
    }

    pub def checkoutSummaryPartial(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, ModifierStore, StoreCreditAndSegmentStore, SubscriptionStore, ContentAndAccessStore} = {
        let owner = Shared.CartContext.ensureOwner();
        let baseSettings = StoreSettingsStore.getStoreSettings();
        let activeView = StorefrontExtrasFeature.activeStoreView();
        let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
        let shipRates = ShippingTaxStore.listShippingRates(true);
        let baseTaxRules = ShippingTaxStore.listTaxRules(true);
        let shipMethod = Req.queryParam("shipping_method") |> Option.getWithDefault(Cart.activeShippingMethod());
        let country = Req.queryParam("country") |> Option.getWithDefault("");
        let stateRegion = Req.queryParam("region") |> Option.getWithDefault("");
        let tipCents = Req.optionalInt64Query("tip_cents") |> Option.getWithDefault(0i64) |> Int64.max(0i64);
        let taxRules = resolveMarketDutyTaxRules(country, stateRegion, baseTaxRules);
        let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
        let (rawSummary, rawLines, _, _, _) = Cart.summaryForOwnerWithPricingRules(uidOpt, owner, shipMethod, country, stateRegion, settings#freeShipThresholdCents, shipRates, taxRules);
        let planOpt = activeSellingPlan();
        let creditBal = match uidOpt {
            case Some(uid) => StoreCreditAndSegmentStore.getStoreCreditBalance(uid)
            case None      => 0i64
        };
        let applyCredit = Session.get("apply_store_credit") == Some("1") and creditBal > 0i64;
        let pricedLines = convertLinesForRate(activeView#rateBps, applyPlanToLines(planOpt, rawLines));
        let baseDisc = if (activeView#rateBps == 10000i64) rawSummary#discountCents else PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#discountCents);
        let planSub = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, pricedLines);
        let creditToApply = if (applyCredit) Int64.min(creditBal, Int64.max(0i64, planSub - baseDisc)) else 0i64;
        let summary0 = if (activeView#rateBps == 10000i64) rawSummary
            else {
                subtotalCents = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#subtotalCents),
                discountCents = baseDisc,
                shippingCents = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#shippingCents),
                taxCents      = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#taxCents),
                totalCents    = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#totalCents),
                lines         = pricedLines
                | rawSummary
            };
        let summary1 = adjustSummaryForPlanAndCredit(summary0, planOpt, creditToApply);
        let summary = if (tipCents > 0i64) { totalCents = summary1#totalCents + tipCents | summary1 } else summary1;
        Htmx.fragment(CheckoutViews.checkoutSummaryPartial(settings, summary))
    }

    pub def checkoutPost(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, OrderStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore, ContentAndAccessStore} = {
        let baseSettings = StoreSettingsStore.getStoreSettings();
        let activeView = StorefrontExtrasFeature.activeStoreView();
        let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
        let userOpt = loadOptionalUser();
        if (Option.isEmpty(userOpt) and not settings#guestCheckoutEnabled) {
            Response.seeOther("/login")
        } else {
            let rawForm0 = Req.formParams();
            let owner = Shared.CartContext.ensureOwner();
            let shipRates = ShippingTaxStore.listShippingRates(true);
            let baseTaxRules = ShippingTaxStore.listTaxRules(true);
            let shipMethodRaw = Map.getWithDefault("shipping_method", Cart.activeShippingMethod(), rawForm0);
            let countryRaw = Map.getWithDefault("country", "", rawForm0);
            let regionRaw = Map.getWithDefault("region", "", rawForm0);
            let taxRules = resolveMarketDutyTaxRules(countryRaw, regionRaw, baseTaxRules);
            let uidOpt = Option.map(u -> u#id, userOpt);
            let planOpt = activeSellingPlan();
            let creditBal = match uidOpt {
                case Some(uid) => StoreCreditAndSegmentStore.getStoreCreditBalance(uid)
                case None      => 0i64
            };
            let applyCredit = Session.get("apply_store_credit") == Some("1") and creditBal > 0i64;
            let (rawSummary, rawPricedLines0, rawAllRates, digitalOnly, bogoPromoOpt) = Cart.summaryForOwnerWithPricingRules(uidOpt, owner, shipMethodRaw, countryRaw, regionRaw, settings#freeShipThresholdCents, shipRates, taxRules);
            let rawPricedLines = applyPlanToLines(planOpt, rawPricedLines0);
            let pricedLines = convertLinesForRate(activeView#rateBps, rawPricedLines);
            let allRates = convertRatesForRate(activeView#rateBps, rawAllRates);
            let effSettings = if (activeView#rateBps == 10000i64) settings
                else { freeShipThresholdCents = PricingEngine.convertCurrencyCents(activeView#rateBps, settings#freeShipThresholdCents) | settings };
            let planSub = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, pricedLines);
            let baseDisc = if (activeView#rateBps == 10000i64) rawSummary#discountCents else PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#discountCents);
            let creditToApply = if (applyCredit) Int64.min(creditBal, Int64.max(0i64, planSub - baseDisc)) else 0i64;
            let summary0 = if (activeView#rateBps == 10000i64) rawSummary
                else {
                    subtotalCents = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#subtotalCents),
                    discountCents = baseDisc,
                    shippingCents = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#shippingCents),
                    taxCents      = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#taxCents),
                    totalCents    = PricingEngine.convertCurrencyCents(activeView#rateBps, rawSummary#totalCents),
                    lines         = pricedLines
                    | rawSummary
                };
            let summary = adjustSummaryForPlanAndCredit(summary0, planOpt, creditToApply);
            // Virtual & Downloadable-only carts auto-waive shipping address & shipping fee!
            let rawForm = if (digitalOnly)
                rawForm0
                    |> fillIfBlank("shipping_name", Option.map(u -> u#name, userOpt) |> Option.getWithDefault("Digital Customer"))
                    |> fillIfBlank("address", "Digital Delivery")
                    |> fillIfBlank("city", "Online")
                    |> fillIfBlank("postal_code", "00000")
                    |> fillIfBlank("country", "Digital")
                    |> Map.insert("shipping_method", "digital")
            else rawForm0;
            if (List.isEmpty(summary#lines)) {
                Session.putFlash("err", "Your cart is empty.");
                Response.seeOther("/cart")
            } else {
                let codec = Codecs.checkoutInputCodec();
                match Codec.decodeFormMap(codec, rawForm) {
                    case Err(errs) =>
                        let fv = FormView.fromMap(codec, rawForm, errs)
                            |> FormView.withSessionCsrf
                            |> FormView.withIdPrefix("chk-");
                        let doc = CheckoutViews.checkoutPage(settings, OptionalAuth.current(), Option.isEmpty(userOpt), allRates, summary, fv, None, creditBal, applyCredit, planOpt, None);
                        IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
                    case Ok(input) =>
                        let guestEmailBad = Option.isEmpty(userOpt) and (String.isEmpty(String.trim(input#customerEmail)) or not String.contains({substr = "@"}, input#customerEmail));
                        if (guestEmailBad) {
                            let errs = ValidationErrors.add("customer_email", "A valid email address is required for guest order confirmation & tracking", ValidationErrors.empty());
                            let fv = FormView.fromMap(codec, rawForm, errs)
                                |> FormView.withSessionCsrf
                                |> FormView.withIdPrefix("chk-");
                            let doc = CheckoutViews.checkoutPage(settings, OptionalAuth.current(), true, allRates, summary, fv, None, creditBal, applyCredit, planOpt, None);
                            IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
                        } else {
                            let basePromoOpt = match Cart.activePromo() {
                                case Some(p) => Some(p)
                                case None    => bogoPromoOpt
                            };
                            let promoOpt: Option[PromoCode] = if (creditToApply > 0i64) {
                                let (pCode, pDesc) = match basePromoOpt {
                                    case Some(p) => ("${p#code}+CREDIT", "${p#description} + Store Credit")
                                    case None    => ("STORE-CREDIT", "Store Credit Redeemed")
                                };
                                let totalFixed = baseDisc + creditToApply;
                                Some({
                                    code = pCode, kind = "fixed_amount", valueCents = totalFixed, percentOff = 0,
                                    freeShip = Option.map(p -> p#freeShip, basePromoOpt) |> Option.getWithDefault(false),
                                    minSubtotalCents = 0i64, usageLimit = None, usageCount = 0,
                                    expiresAt = None, automatic = false, active = true, description = pDesc
                                })
                            } else basePromoOpt;
                            let gcOpt = Cart.activeGiftCard();
                            let groupId = match uidOpt {
                                case Some(uid) => PricingRuleStore.getUserCustomerGroupId(uid)
                                case None      => 1i64
                            };
                            let isTaxExempt = PricingRuleStore.listCustomerGroups()
                                |> List.find(g -> g#id == groupId)
                                |> Option.map(g -> g#taxExempt)
                                |> Option.getWithDefault(false);
                            let effTaxRules = if (isTaxExempt)
                                ({ id = 0i64, country = "*", stateRegion = "", name = "Tax Exempt (Customer Group)", rateBps = 0i64, active = true } :: Nil)
                            else taxRules;
                            match OrderStore.placeOrderAtomic(userOpt, owner, input, promoOpt, gcOpt, effSettings, allRates, effTaxRules, pricedLines) {
                                case Err(PlaceOrderError.EmptyCart) =>
                                    HttpError.badRequest("Your cart is empty")
                                case Err(PlaceOrderError.InsufficientStock(itemName, requested)) =>
                                    HttpError.conflict("Insufficient stock for '${itemName}' (requested ${requested})")
                                case Err(PlaceOrderError.InsufficientGiftCardBalance(code)) =>
                                    HttpError.conflict("Gift card '${code}' balance changed during checkout")
                                case Err(PlaceOrderError.PaymentDeclined(reason)) =>
                                    let fv = FormView.fromMap(codec, rawForm, ValidationErrors.empty())
                                        |> FormView.withSessionCsrf
                                        |> FormView.withIdPrefix("chk-");
                                    let doc = CheckoutViews.checkoutPage(settings, OptionalAuth.current(), Option.isEmpty(userOpt), allRates, summary, fv, Some("Payment declined: ${reason}"), creditBal, applyCredit, planOpt, None);
                                    IntoResponse.intoResponse(doc) |> Response.withStatus(Status.unprocessableEntity())
                                case Err(PlaceOrderError.OrderReloadFailed(oid)) =>
                                    HttpError.raise(Status.internalServerError(), "Failed to reload created order #${oid}")
                                case Ok(order) =>
                                    finalizePlacedOrder(order, userOpt, owner, input, rawForm0, activeView, pricedLines, creditToApply, planOpt)
                            }
                        }
                }
            }
        }
    }

    def finalizePlacedOrder(
        order: Shared.Domain.Order,
        userOpt: Option[User],
        owner: String,
        input: CheckoutInput,
        rawForm0: Map[String, String],
        activeView: Shared.PricingEngine.StoreView,
        pricedLines: List[CartLine],
        creditAppliedCents: Int64,
        planOpt: Option[SellingPlan]
    ): Response \ {Session, Random, OrderStore, CartStore, ProductExtrasStore, SalesDocStore, StoreCreditAndSegmentStore, PostPurchaseStore, SubscriptionStore} = {
        let bAddrRaw = Map.getWithDefault("billing_address", "", rawForm0) |> String.trim;
        let bSameFlag = Map.getWithDefault("billing_same_as_shipping", "1", rawForm0) == "1";
        let useSeparateBilling = (not String.isEmpty(bAddrRaw)) and ((not bSameFlag) or (not String.isEmpty(bAddrRaw)));
        let (bName, bAddr, bCity, bReg, bPost, bCountry) =
            if (useSeparateBilling) (
                Map.getWithDefault("billing_name", input#shippingName, rawForm0) |> String.trim,
                bAddrRaw,
                Map.getWithDefault("billing_city", "", rawForm0) |> String.trim,
                Map.getWithDefault("billing_region", "", rawForm0) |> String.trim,
                Map.getWithDefault("billing_postal_code", "", rawForm0) |> String.trim,
                Map.getWithDefault("billing_country", input#country, rawForm0) |> String.trim
            ) else ("", "", "", "", "", "");
        SalesDocStore.setOrderBillingAndCurrency(
            order#id, activeView#currencyCode, activeView#rateBps,
            bName, bAddr, bCity, bReg, bPost, bCountry
        );
        // Optional Checkout Tip & Marketing UTM Attribution Persistence (run BEFORE invoice generation so invoice total includes tip!)
        let tipCents = Map.getWithDefault("tip_cents", "0", rawForm0) |> String.trim |> Int64.fromString |> Option.getWithDefault(0i64) |> Int64.max(0i64);
        let effOrder = if (tipCents > 0i64) OrderStore.addOrderTip(order#id, tipCents) |> Option.getWithDefault(order) else order;
        if (effOrder#financialStatus == "paid") {
            let _ = SalesDocStore.createInvoiceForOrder(effOrder#id, effOrder#subtotalCents, effOrder#taxCents, effOrder#shippingCents, effOrder#totalCents);
            ()
        } else ();
        let utmSrc = Session.get("utm_source") |> Option.getWithDefault("");
        let utmMed = Session.get("utm_medium") |> Option.getWithDefault("");
        let utmCamp = Session.get("utm_campaign") |> Option.getWithDefault("");
        let landPath = Session.get("landing_path") |> Option.getWithDefault("");
        if (tipCents > 0i64 or not String.isEmpty(utmSrc)) {
            let _ = PostPurchaseStore.saveOrderAttribution(effOrder#id, utmSrc, utmMed, utmCamp, landPath, tipCents, "");
            ()
        } else ();
        // Debit applied Store Credit ledger entry
        match (userOpt, creditAppliedCents) {
            case (Some(u), amt) if amt > 0i64 =>
                let _ = StoreCreditAndSegmentStore.adjustStoreCredit(u#id, 0i64 - amt, "redemption", "Redeemed on order ${effOrder#orderNumber}", u#email);
                ()
            case _ => ()
        };
        // Create Subscription Contracts if a Selling Plan was selected
        Option.forEach(plan -> {
            List.forEach(l -> {
                let _ = SubscriptionStore.createSubscription(effOrder#userId, effOrder#customerEmail, l#productId, l#variantId, plan#id, l#quantity, l#unitCents);
                ()
            }, pricedLines)
        }, planOpt);
        // Mark any Abandoned Checkout as recovered
        Option.forEach(tok -> PostPurchaseStore.markAbandonedRecovered(tok), Session.get("abandoned_token"));
        PostPurchaseStore.markAbandonedRecovered(effOrder#customerEmail);
        let prodPairs = List.map(l -> (l#productId, l#name), pricedLines);
        let grantedDownloads = ProductExtrasStore.grantDownloadsForOrder(effOrder#userId, effOrder#id, prodPairs, Random.tokenHex(8));
        CartStore.clear(owner);
        Session.remove("promo_code");
        Session.remove("free_ship_code");
        Session.remove("gift_card_code");
        Session.remove("cart_note");
        Session.remove("apply_store_credit");
        Session.remove("selling_plan_id");
        Session.remove("abandoned_token");
        let dlNote = if (List.isEmpty(grantedDownloads)) ""
            else " ${List.length(grantedDownloads)} digital download(s) unlocked in Account -> Downloads.";
        let subNote = match planOpt {
            case Some(p) => " Subscription '${p#name}' activated in Account -> Subscriptions."
            case None    => ""
        };
        let tipNote = if (tipCents > 0i64) " Thank you for your ${Shared.Money.formatCents(tipCents)} tip!" else "";
        Session.putFlash("ok", "Order ${effOrder#orderNumber} confirmed!${dlNote}${subNote}${tipNote}");
        match userOpt {
            case Some(_) => Response.seeOther("/orders/${effOrder#id}")
            case None    => Response.seeOther("/orders/t/${effOrder#accessToken}")
        }
    }

    // --- Public Order Tracking & Tokenized Guest Order Portal ---

    pub def trackPage(): HtmlDoc \ {OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        CheckoutViews.trackOrderPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), "", "", None, Session.takeFlash("err"))
    }

    pub def trackPost(): Response \ {Req, OptionalAuth, Session, Random, StoreSettingsStore, OrderStore, CartStore, HttpError} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let num = Req.optionalFormField("order_number") |> Option.getWithDefault("") |> String.trim;
        let email = Req.optionalFormField("email") |> Option.getWithDefault("") |> String.trim;
        match OrderStore.findOrderByNumberAndEmail(num, email) {
            case Some(order) =>
                Response.seeOther("/orders/t/${order#accessToken}")
            case None =>
                let doc = CheckoutViews.trackOrderPage(
                    settings, OptionalAuth.current(), Shared.CartContext.currentCount(), num, email,
                    Some("No order found matching '${num}' and '${email}'. Please double-check your confirmation email."),
                    None
                );
                IntoResponse.intoResponse(doc) |> Response.withStatus(Status.notFound())
        }
    }

    pub def guestOrderDetail(): HtmlDoc \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, OrderStore, ReturnStore, CartStore, SalesDocStore} = {
        let tok = Req.requireParam("token");
        let order = OrderStore.findOrderByToken(tok) |> HttpError.orNotFound("Order link not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let items = OrderStore.listOrderItems(order#id);
        let fulfillments = OrderStore.listFulfillments(order#id);
        let refunds = OrderStore.listRefunds(order#id);
        let returns = ReturnStore.listReturnsForOrder(order#id);
        let events = OrderStore.listOrderEvents(order#id);
        let extras = SalesDocStore.getOrderExtras(order#id);
        let custEvents = SalesDocStore.listCustomerVisibleEvents(order#id);
        let flashOk = Session.takeFlash("ok");
        let flashErr = Session.takeFlash("err");
        CheckoutViews.orderReceiptPage(
            settings, OptionalAuth.current(), Shared.CartContext.currentCount(),
            order, items, fulfillments, refunds, returns, events, extras, custEvents,
            Some("/orders/t/${tok}"), flashOk, flashErr
        )
    }

    pub def guestOrderInvoice(): HtmlDoc \ {Req, HttpError, StoreSettingsStore, OrderStore} = {
        let tok = Req.requireParam("token");
        let order = OrderStore.findOrderByToken(tok) |> HttpError.orNotFound("Order invoice not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let items = OrderStore.listOrderItems(order#id);
        CheckoutViews.invoicePage(settings, order, items)
    }

    pub def guestOrderReturnPost(): Response \ {Req, HttpError, Session, OrderStore, ReturnStore} = {
        let tok = Req.requireParam("token");
        let order = OrderStore.findOrderByToken(tok) |> HttpError.orNotFound("Order not found");
        let reason = Req.optionalFormField("reason") |> Option.getWithDefault("") |> String.trim;
        if (String.length(reason) < 4) {
            Session.putFlash("err", "Please describe your return reason (at least 4 characters).");
            Response.seeOther("/orders/t/${tok}")
        } else {
            match ReturnStore.requestReturn(order#id, order#customerEmail, reason) {
                case Ok(rr) =>
                    Session.putFlash("ok", "Return request #${rr#id} submitted! Our team will review it shortly.");
                    Response.seeOther("/orders/t/${tok}")
                case Err(e) =>
                    Session.putFlash("err", e);
                    Response.seeOther("/orders/t/${tok}")
            }
        }
    }

    // --- Authenticated Customer Order History, Receipt, Invoice & Return ---

    pub def ordersList(): HtmlDoc \ {HttpError, Auth, Session, Random, StoreSettingsStore, OrderStore, CartStore} = {
        let uid = Int64.fromString(Auth.userId()) |> HttpError.orUnauthorized("Invalid user session");
        let settings = StoreSettingsStore.getStoreSettings();
        let orders = OrderStore.listOrdersForUser(uid);
        CheckoutViews.ordersHistoryPage(settings, Some(Auth.current()), Shared.CartContext.authCount(), orders)
    }

    pub def orderDetail(): HtmlDoc \ {Req, HttpError, Auth, Session, Random, StoreSettingsStore, OrderStore, ReturnStore, CartStore, SalesDocStore} = {
        let orderId = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(orderId) |> HttpError.orNotFound("Order #${orderId} not found");
        let isOwner = match order#userId {
            case Some(uid) => "${uid}" == Auth.userId()
            case None      => false
        };
        if (not isOwner and not Auth.hasRole("admin"))
            HttpError.forbidden("You do not have permission to view order #${orderId}")
        else {
            let settings = StoreSettingsStore.getStoreSettings();
            let items = OrderStore.listOrderItems(orderId);
            let fulfillments = OrderStore.listFulfillments(orderId);
            let refunds = OrderStore.listRefunds(orderId);
            let returns = ReturnStore.listReturnsForOrder(orderId);
            let events = OrderStore.listOrderEvents(orderId);
            let extras = SalesDocStore.getOrderExtras(orderId);
            let custEvents = SalesDocStore.listCustomerVisibleEvents(orderId);
            CheckoutViews.orderReceiptPage(
                settings, Some(Auth.current()), Shared.CartContext.authCount(),
                order, items, fulfillments, refunds, returns, events, extras, custEvents,
                None, Session.takeFlash("ok"), Session.takeFlash("err")
            )
        }
    }

    pub def orderInvoice(): HtmlDoc \ {Req, HttpError, Auth, StoreSettingsStore, OrderStore} = {
        let orderId = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(orderId) |> HttpError.orNotFound("Order #${orderId} not found");
        let isOwner = match order#userId {
            case Some(uid) => "${uid}" == Auth.userId()
            case None      => false
        };
        if (not isOwner and not Auth.hasRole("admin"))
            HttpError.forbidden("You do not have permission to view invoice #${orderId}")
        else {
            let settings = StoreSettingsStore.getStoreSettings();
            let items = OrderStore.listOrderItems(orderId);
            CheckoutViews.invoicePage(settings, order, items)
        }
    }

    pub def orderReturnPost(): Response \ {Req, HttpError, Auth, Session, OrderStore, ReturnStore} = {
        let orderId = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(orderId) |> HttpError.orNotFound("Order #${orderId} not found");
        let isOwner = match order#userId {
            case Some(uid) => "${uid}" == Auth.userId()
            case None      => false
        };
        if (not isOwner and not Auth.hasRole("admin"))
            HttpError.forbidden("You do not have permission to request a return for order #${orderId}")
        else {
            let reason = Req.optionalFormField("reason") |> Option.getWithDefault("") |> String.trim;
            if (String.length(reason) < 4) {
                Session.putFlash("err", "Please describe why you are returning this order.");
                Response.seeOther("/orders/${orderId}")
            } else {
                match ReturnStore.requestReturn(orderId, order#customerEmail, reason) {
                    case Ok(rr) =>
                        Session.putFlash("ok", "Return request #${rr#id} submitted!");
                        Response.seeOther("/orders/${orderId}")
                    case Err(e) =>
                        Session.putFlash("err", e);
                        Response.seeOther("/orders/${orderId}")
                }
            }
        }
    }

    pub def reorderPost(): Response \ {Req, HttpError, Auth, Session, OrderStore, CartStore} = {
        let orderId = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(orderId) |> HttpError.orNotFound("Order #${orderId} not found");
        let isOwner = match order#userId {
            case Some(uid) => "${uid}" == Auth.userId()
            case None      => false
        };
        if (not isOwner and not Auth.hasRole("admin"))
            HttpError.forbidden("You do not have permission to reorder #${orderId}")
        else {
            let items = OrderStore.listOrderItems(orderId);
            let ownerKey = "user:${Auth.userId()}";
            List.forEach(it ->
                CartStore.addVariantItem(ownerKey, it#variantId, it#productId, Int32.max(1, it#quantity))
            , items);
            Session.putFlash("ok", "Added ${List.length(items)} item(s) from ${order#orderNumber} back into your bag.");
            Response.seeOther("/cart")
        }
    }

    def convertLinesForRate(rateBps: Int64, lines: List[CartLine]): List[CartLine] =
        if (rateBps == 10000i64) lines
        else List.map(l -> {
            let u = PricingEngine.convertCurrencyCents(rateBps, l#unitCents);
            { unitCents = u, lineTotalCents = u * Int32.toInt64(l#quantity) | l }
        }, lines)

    def convertRatesForRate(rateBps: Int64, rates: List[ShippingRate]): List[ShippingRate] =
        if (rateBps == 10000i64) rates
        else List.map(r -> {
            priceCents = PricingEngine.convertCurrencyCents(rateBps, r#priceCents),
            freeOverCents = Option.map(c -> PricingEngine.convertCurrencyCents(rateBps, c), r#freeOverCents)
            | r
        }, rates)

    def fillIfBlank(key: String, fallbackVal: String, m: Map[String, String]): Map[String, String] =
        match Map.get(key, m) {
            case Some(v) if not String.isEmpty(String.trim(v)) => m
            case _ => Map.insert(key, fallbackVal, m)
        }

    def loadOptionalUser(): Option[User] \ {OptionalAuth, UserStore} =
        Option.flatMap(uidStr -> Option.flatMap(UserStore.findById, Int64.fromString(uidStr)), OptionalAuth.userId())

}
