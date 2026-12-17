pub mod Features.Cart.CartFeature {
    use Features.Cart
    use Features.Cart.CartStore
    use Features.Cart.CartViews
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Shared.Money
    use weft::Weft.HtmlDoc
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.Metrics
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    // --- Slice Route Builders ---

    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore}] =
        Router.empty()
            |> Router.get("/cart", viewCart)

    pub def mutationRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore}] =
        Router.empty()
            |> Router.post("/cart/items", addItem)
            |> Router.post("/cart/items/:id/qty", updateItemQty)
            |> Router.delete("/cart/items/:id", removeItem)
            |> Router.post("/cart/items/:id/remove", removeItem)
            |> Router.post("/cart/promo", applyPromo)
            |> Router.post("/cart/gift-card", applyGiftCard)
            |> Router.post("/cart/shipping", updateShippingMethod)
            |> Router.post("/cart/note", updateCartNote)

    // --- Handlers ---

    pub def viewCart(): HtmlDoc \ {OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let shipRates = ShippingTaxStore.listShippingRates(true);
        let taxRules = ShippingTaxStore.listTaxRules(true);
        let summary = match Shared.CartContext.existingOwner() {
            case None =>
                Shared.Domain.summarizeCheckoutWithRates(
                    Nil, Cart.activePromo(), CartStore.listActiveAutomaticDiscounts(),
                    Cart.activeShippingMethod(), "", "", Cart.activeGiftCard(),
                    settings#freeShipThresholdCents, shipRates, taxRules, Cart.activeCartNote()
                )
            case Some(owner) =>
                Cart.summaryForOwnerWithRates(owner, Cart.activeShippingMethod(), "", "", settings#freeShipThresholdCents, shipRates, taxRules)
        };
        let flashOk = Session.takeFlash("ok");
        let flashErr = Session.takeFlash("err");
        CartViews.cartPage(settings, shipRates, OptionalAuth.current(), summary, flashOk, flashErr)
    }

    pub def addItem(): Response \ {Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, CartStore} = {
        let qty = Req.optionalIntFormField("quantity") |> Option.getWithDefault(1) |> Int32.max(1);
        let variantIdOpt = Req.optionalInt64FormField("variant_id") |> Option.filter(id -> id > 0i64);
        let (variant, prodName) = match variantIdOpt {
            case Some(vid) =>
                let v = InventoryStore.findVariantById(vid)
                    |> HttpError.orNotFound("Variant #${vid} not found");
                let pName = CatalogStore.findById(v#productId)
                    |> Option.map(p -> p#name)
                    |> Option.getWithDefault(v#title);
                (v, pName)
            case None =>
                let pid = Req.requireInt64FormField("product_id");
                let prod = CatalogStore.findById(pid)
                    |> HttpError.orNotFound("Product #${pid} not found");
                let v = InventoryStore.findDefaultVariant(pid)
                    |> HttpError.orNotFound("No variants available for '${prod#name}'");
                (v, prod#name)
        };
        if (variant#trackInventory and variant#stock < qty)
            HttpError.conflict("Only ${variant#stock} units of '${prodName} (${variant#title})' are in stock")
        else {
            let owner = Shared.CartContext.ensureOwner();
            CartStore.addVariantItem(owner, variant#id, variant#productId, qty);
            Metrics.inc("shop_cart_adds_total", ("sku", variant#sku) :: Nil);
            let totalCount = Shared.CartContext.countForOwner(owner);
            if (Htmx.wantsFragment())
                Htmx.fragment(Shared.Layout.cartBadgeSpan(totalCount, false))
                    |> Htmx.withTrigger("cart:updated")
            else {
                Session.putFlash("ok", "Added ${prodName} (${variant#title}) to your bag.");
                Response.seeOther("/cart")
            }
        }
    }

    pub def updateItemQty(): Response \ {Req, HttpError, OptionalAuth, Session, Random, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let idParam = Req.requireInt64Param("id");
        let qty = Req.requireIntFormField("quantity");
        let owner = Shared.CartContext.ensureOwner();
        let (okOpt, errOpt) =
            if (qty <= 0) {
                CartStore.removeItem(owner, idParam);
                (Some("Item removed from cart."), None)
            } else {
                let resolvedVar = match InventoryStore.findVariantById(idParam) {
                    case Some(v) => Some(v)
                    case None    => InventoryStore.findDefaultVariant(idParam)
                };
                match resolvedVar {
                    case None => (None, Some("Product variant not found."))
                    case Some(v) =>
                        if (v#trackInventory and qty > v#stock)
                            (None, Some("Only ${v#stock} units of '${v#sku}' available."))
                        else {
                            CartStore.setQuantity(owner, idParam, qty);
                            (Some("Updated quantity."), None)
                        }
                }
            };
        respondCartPanel(owner, okOpt, errOpt)
    }

    pub def removeItem(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let idParam = Req.requireInt64Param("id");
        let owner = Shared.CartContext.ensureOwner();
        CartStore.removeItem(owner, idParam);
        respondCartPanel(owner, Some("Item removed."), None)
    }

    pub def applyPromo(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let rawCode = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let owner = Shared.CartContext.ensureOwner();
        let settings = StoreSettingsStore.getStoreSettings();
        let (okOpt, errOpt) =
            if (String.isEmpty(rawCode)) {
                Session.remove("promo_code");
                (Some("Promo code cleared."), None)
            } else {
                match CartStore.findPromo(rawCode) {
                    case Some(p) =>
                        Session.put("promo_code", p#code);
                        let minHint = if (p#minSubtotalCents > 0i64) " (min ${Money.formatCentsIn(settings#currencySymbol, p#minSubtotalCents)})" else "";
                        (Some("Promo '${p#code}' applied: ${p#description}${minHint}"), None)
                    case None =>
                        (None, Some("Unknown promo code '${rawCode}'. Try WELCOME10, SAVE15, or FREESHIP."))
                }
            };
        respondCartPanel(owner, okOpt, errOpt)
    }

    pub def applyGiftCard(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let rawCode = Req.optionalFormField("gift_card_code") |> Option.getWithDefault("") |> String.trim;
        let owner = Shared.CartContext.ensureOwner();
        let settings = StoreSettingsStore.getStoreSettings();
        let (okOpt, errOpt) =
            if (String.isEmpty(rawCode)) {
                Session.remove("gift_card_code");
                (Some("Gift card removed."), None)
            } else {
                match CartStore.findGiftCard(rawCode) {
                    case Some(gc) if gc#balanceCents > 0i64 =>
                        Session.put("gift_card_code", gc#code);
                        (Some("Gift card '${gc#code}' applied (${Money.formatCentsIn(settings#currencySymbol, gc#balanceCents)} balance available)."), None)
                    case Some(gc) =>
                        (None, Some("Gift card '${gc#code}' has a $0.00 balance."))
                    case None =>
                        (None, Some("Unknown or inactive gift card '${rawCode}'."))
                }
            };
        respondCartPanel(owner, okOpt, errOpt)
    }

    pub def updateShippingMethod(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let m = Req.optionalFormField("shipping_method") |> Option.getWithDefault("standard") |> String.trim;
        let rates = ShippingTaxStore.listShippingRates(true);
        let valid = List.exists(r -> r#code == m, rates) or m == "standard" or m == "express" or m == "pickup";
        let chosen = if (valid) m else "standard";
        Session.put("shipping_method", chosen);
        let owner = Shared.CartContext.ensureOwner();
        respondCartPanel(owner, Some("Shipping method updated to ${chosen}."), None)
    }

    pub def updateCartNote(): Response \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let note = Req.optionalFormField("note") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(note)) Session.remove("cart_note")
        else Session.put("cart_note", note);
        let owner = Shared.CartContext.ensureOwner();
        respondCartPanel(owner, Some("Order note saved."), None)
    }

    def respondCartPanel(owner: String, okOpt: Option[String], errOpt: Option[String]): Response \ {Req, Session, Random, StoreSettingsStore, ShippingTaxStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let shipRates = ShippingTaxStore.listShippingRates(true);
        let taxRules = ShippingTaxStore.listTaxRules(true);
        let summary = Cart.summaryForOwnerWithRates(owner, Cart.activeShippingMethod(), "", "", settings#freeShipThresholdCents, shipRates, taxRules);
        if (Htmx.wantsFragment())
            Htmx.fragment(CartViews.cartPanelPartial(settings, shipRates, summary, okOpt, errOpt))
                |> Htmx.withTrigger("cart:updated")
        else {
            Option.forEach(m -> Session.putFlash("ok", m), okOpt);
            Option.forEach(m -> Session.putFlash("err", m), errOpt);
            Response.seeOther("/cart")
        }
    }

}
