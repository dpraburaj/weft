pub mod Features.Cart.CartFeature {
    use Features.Cart
    use Features.Cart.CartStore
    use Features.Cart.CartViews
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Pricing.PricingRuleStore
    use Shared.ModifierEngine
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
    use weft::Weft.Status

    // --- Slice Route Builders ---

    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore}] =
        Router.empty()
            |> Router.get("/cart", viewCart)

    pub def mutationRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore}] =
        Router.empty()
            |> Router.post("/cart/items", addItem)
            |> Router.post("/cart/grouped", addGroupedItems)
            |> Router.post("/cart/items/:id/qty", updateItemQty)
            |> Router.delete("/cart/items/:id", removeItem)
            |> Router.post("/cart/items/:id/remove", removeItem)
            |> Router.post("/cart/promo", applyPromo)
            |> Router.post("/cart/gift-card", applyGiftCard)
            |> Router.post("/cart/shipping", updateShippingMethod)
            |> Router.post("/cart/note", updateCartNote)

    // --- Handlers ---

    pub def viewCart(): HtmlDoc \ {OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let baseShipRates = ShippingTaxStore.listShippingRates(true);
        let taxRules = ShippingTaxStore.listTaxRules(true);
        let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
        let (summary, allRates) = match Shared.CartContext.existingOwner() {
            case None =>
                let s = Shared.Domain.summarizeCheckoutWithRates(
                    Nil, Cart.activePromo(), CartStore.listActiveAutomaticDiscounts(),
                    Cart.activeShippingMethod(), "", "", Cart.activeGiftCard(),
                    settings#freeShipThresholdCents, baseShipRates, taxRules, Cart.activeCartNote()
                );
                (s, baseShipRates)
            case Some(owner) =>
                let (s, _, ratesWithTr, _, _) = Cart.summaryForOwnerWithPricingRules(
                    uidOpt, owner, Cart.activeShippingMethod(), "", "",
                    settings#freeShipThresholdCents, baseShipRates, taxRules
                );
                (s, ratesWithTr)
        };
        let inCartPids = List.map(l -> l#productId, summary#lines);
        let crossSellIds = summary#lines
            |> List.flatMap(l -> ProductExtrasStore.listProductLinks(l#productId, "crosssell"))
            |> List.map(lk -> lk#linkedProductId)
            |> List.filter(pid -> not List.memberOf(pid, inCartPids))
            |> dedupInt64
            |> List.take(3);
        let crossSells = List.filterMap(CatalogStore.findById, crossSellIds);
        let flashOk = Session.takeFlash("ok");
        let flashErr = Session.takeFlash("err");
        CartViews.cartPage(settings, allRates, OptionalAuth.current(), summary, crossSells, flashOk, flashErr)
    }

    def dedupInt64(xs: List[Int64]): List[Int64] =
        List.foldLeft((acc, x) -> if (List.memberOf(x, acc)) acc else List.append(acc, x :: Nil), Nil, xs)

    pub def addItem(): Response \ {Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, StoreSettingsStore, CartStore, ProductExtrasStore, ModifierStore} = {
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
        let meta = ProductExtrasStore.getProductMeta(variant#productId);
        if (qty < meta#minSaleQty)
            Response.text("Minimum order quantity for '${prodName}' is ${meta#minSaleQty}") |> Response.withStatus(Status.unprocessableEntity())
        else if (qty > meta#maxSaleQty)
            Response.text("Maximum order quantity for '${prodName}' is ${meta#maxSaleQty}") |> Response.withStatus(Status.unprocessableEntity())
        else if (variant#trackInventory and not meta#allowBackorders and variant#stock < qty)
            HttpError.conflict("Only ${variant#stock} units of '${prodName} (${variant#title})' are in stock")
        else {
            let settings = StoreSettingsStore.getStoreSettings();
            let modGroups = ModifierStore.listModifierGroupsForProduct(variant#productId);
            let selectedModIds = parseSelectedModifierIds();
            match ModifierEngine.validateAndPriceModifiers(modGroups, selectedModIds, settings#currencySymbol) {
                case Err(errMsg) =>
                    Response.text(errMsg) |> Response.withStatus(Status.unprocessableEntity())
                case Ok((modSig, modSum, modDelta)) =>
                    let owner = Shared.CartContext.ensureOwner();
                    CartStore.addVariantItemWithModifiers(owner, variant#id, variant#productId, qty, modSig, modSum, modDelta);
                    Metrics.inc("shop_cart_adds_total", ("sku", variant#sku) :: Nil);
                    let totalCount = Shared.CartContext.countForOwner(owner);
                    if (Htmx.wantsFragment())
                        Htmx.fragment(Shared.Layout.cartBadgeSpan(totalCount, false))
                            |> Htmx.withTrigger("cart:updated")
                    else {
                        let modHint = if (String.isEmpty(modSum)) "" else " [${modSum}]";
                        Session.putFlash("ok", "Added ${prodName} (${variant#title})${modHint} to your bag.");
                        Response.seeOther("/cart")
                    }
            }
        }
    }

    pub def addGroupedItems(): Response \ {Req, HttpError, OptionalAuth, Session, Random, Metrics, CatalogStore, InventoryStore, CartStore} = {
        let allParams = Req.formParams();
        let owner = Shared.CartContext.ensureOwner();
        let added = Map.toList(allParams) |> List.foldLeft((acc, kv) -> {
            let (k, vStr) = kv;
            if (String.startsWith({prefix = "qty_"}, k)) {
                match (Int64.fromString(String.drop(4, k)), Int32.fromString(String.trim(vStr))) {
                    case (Some(childPid), Some(q)) if q > 0 =>
                        match InventoryStore.findDefaultVariant(childPid) {
                            case Some(v) if (not v#trackInventory) or v#stock >= q =>
                                CartStore.addVariantItem(owner, v#id, v#productId, q);
                                Metrics.inc("shop_cart_adds_total", ("sku", v#sku) :: Nil);
                                acc + q
                            case _ => acc
                        }
                    case _ => acc
                }
            } else acc
        }, 0);
        if (added <= 0) {
            Session.putFlash("err", "Please select a quantity of at least 1 item from the group.");
            Response.seeOther("/cart")
        } else {
            Session.putFlash("ok", "Added ${added} grouped item(s) to your bag.");
            Response.seeOther("/cart")
        }
    }

    def parseSelectedModifierIds(): List[Int64] \ {Req, HttpError} = {
        let allMap = Req.formParamsAll();
        let direct = Map.getWithDefault("modifier_option", Nil, allMap)
            |> List.filterMap(s -> Int64.fromString(String.trim(s)));
        let csvStr = Req.optionalFormField("modifier_options") |> Option.getWithDefault("");
        let fromCsv = String.splitOn({substr = ","}, csvStr)
            |> List.filterMap(s -> Int64.fromString(String.trim(s)));
        let perGroup = Map.toList(allMap) |> List.flatMap(kv -> {
            let (k, vs) = kv;
            if (String.startsWith({prefix = "mod_group_"}, k))
                List.filterMap(s -> Int64.fromString(String.trim(s)), vs)
            else Nil
        });
        List.flatten(direct :: fromCsv :: perGroup :: Nil)
    }

    pub def updateItemQty(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let idParam = Req.requireInt64Param("id");
        let qty = Req.requireIntFormField("quantity");
        let owner = Shared.CartContext.ensureOwner();
        let (okOpt, errOpt) =
            if (qty <= 0) {
                CartStore.removeItem(owner, idParam);
                (Some("Item removed from cart."), None)
            } else {
                let lines = CartStore.getLines(owner);
                let resolvedVar = match List.find(l -> l#lineId == idParam, lines) {
                    case Some(l) => InventoryStore.findVariantById(l#variantId)
                    case None =>
                        match InventoryStore.findVariantById(idParam) {
                            case Some(v) => Some(v)
                            case None    => InventoryStore.findDefaultVariant(idParam)
                        }
                };
                match resolvedVar {
                    case None => (None, Some("Product variant not found."))
                    case Some(v) =>
                        let meta = ProductExtrasStore.getProductMeta(v#productId);
                        if (qty < meta#minSaleQty)
                            (None, Some("Minimum order quantity for '${v#sku}' is ${meta#minSaleQty}."))
                        else if (qty > meta#maxSaleQty)
                            (None, Some("Maximum order quantity for '${v#sku}' is ${meta#maxSaleQty}."))
                        else if (v#trackInventory and not meta#allowBackorders and qty > v#stock)
                            (None, Some("Only ${v#stock} units of '${v#sku}' available."))
                        else {
                            CartStore.setQuantity(owner, idParam, qty);
                            (Some("Updated quantity."), None)
                        }
                }
            };
        respondCartPanel(owner, okOpt, errOpt)
    }

    pub def removeItem(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let idParam = Req.requireInt64Param("id");
        let owner = Shared.CartContext.ensureOwner();
        CartStore.removeItem(owner, idParam);
        respondCartPanel(owner, Some("Item removed."), None)
    }

    pub def applyPromo(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let rawCode = Req.optionalFormField("code") |> Option.getWithDefault("") |> String.trim;
        let owner = Shared.CartContext.ensureOwner();
        let settings = StoreSettingsStore.getStoreSettings();
        let (okOpt, errOpt) =
            if (String.isEmpty(rawCode)) {
                Session.remove("promo_code");
                Session.remove("free_ship_code");
                (Some("Promo code cleared."), None)
            } else {
                match CartStore.findPromo(rawCode) {
                    case Some(p) =>
                        if (p#kind == "free_shipping" or p#freeShip) {
                            Session.put("free_ship_code", p#code);
                            let stackedWith = Session.get("promo_code") |> Option.map(c -> " (combined with ${c})") |> Option.getWithDefault("");
                            (Some("Shipping promo '${p#code}' applied: ${p#description}${stackedWith}"), None)
                        } else {
                            Session.put("promo_code", p#code);
                            let minHint = if (p#minSubtotalCents > 0i64) " (min ${Money.formatCentsIn(settings#currencySymbol, p#minSubtotalCents)})" else "";
                            let stackedWith = Session.get("free_ship_code") |> Option.map(c -> " (combined with ${c})") |> Option.getWithDefault("");
                            (Some("Promo '${p#code}' applied: ${p#description}${minHint}${stackedWith}"), None)
                        }
                    case None =>
                        (None, Some("Unknown promo code '${rawCode}'. Try WELCOME10, SAVE15, or FREESHIP."))
                }
            };
        respondCartPanel(owner, okOpt, errOpt)
    }

    pub def applyGiftCard(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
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

    pub def updateShippingMethod(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let m = Req.optionalFormField("shipping_method") |> Option.getWithDefault("standard") |> String.trim;
        let rates = ShippingTaxStore.listShippingRates(true);
        let valid = List.exists(r -> r#code == m, rates) or m == "standard" or m == "express" or m == "pickup" or m == "tablerate";
        let chosen = if (valid) m else "standard";
        Session.put("shipping_method", chosen);
        let owner = Shared.CartContext.ensureOwner();
        respondCartPanel(owner, Some("Shipping method updated to ${chosen}."), None)
    }

    pub def updateCartNote(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let note = Req.optionalFormField("note") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(note)) Session.remove("cart_note")
        else Session.put("cart_note", note);
        let owner = Shared.CartContext.ensureOwner();
        respondCartPanel(owner, Some("Order note saved."), None)
    }

    def respondCartPanel(owner: String, okOpt: Option[String], errOpt: Option[String]): Response \ {Req, OptionalAuth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, ShippingTaxStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let baseShipRates = ShippingTaxStore.listShippingRates(true);
        let taxRules = ShippingTaxStore.listTaxRules(true);
        let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
        let (summary, allRates) = {
            let (s, _, r, _, _) = Cart.summaryForOwnerWithPricingRules(uidOpt, owner, Cart.activeShippingMethod(), "", "", settings#freeShipThresholdCents, baseShipRates, taxRules);
            (s, r)
        };
        if (Htmx.wantsFragment())
            Htmx.fragment(CartViews.cartPanelPartial(settings, allRates, summary, okOpt, errOpt))
                |> Htmx.withTrigger("cart:updated")
        else {
            Option.forEach(m -> Session.putFlash("ok", m), okOpt);
            Option.forEach(m -> Session.putFlash("err", m), errOpt);
            Response.seeOther("/cart")
        }
    }

}
