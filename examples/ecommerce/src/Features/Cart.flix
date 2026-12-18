pub mod Features.Cart {
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Pricing.PricingRuleStore
    use Shared.Domain
    use Shared.Domain.{CartLine, CartSummary, GiftCard, PromoCode, ShippingRate, TaxRule}
    use Shared.ModifierEngine
    use Shared.PricingEngine
    use weft::Weft.OptionalAuth
    use weft::Weft.Session

    pub def activePromo(): Option[PromoCode] \ {Session, CartStore} = {
        let mainOpt = Session.get("promo_code") |> Option.flatMap(CartStore.findPromo);
        let shipOpt = Session.get("free_ship_code") |> Option.flatMap(CartStore.findPromo);
        match (mainOpt, shipOpt) {
            case (Some(m), Some(s)) if m#code != s#code =>
                Some({ code = "${m#code}+${s#code}", freeShip = true, description = "${m#description} + ${s#description}" | m })
            case (Some(m), _) => Some(m)
            case (None, Some(s)) => Some(s)
            case (None, None) => None
        }
    }

    pub def activeGiftCard(): Option[GiftCard] \ {Session, CartStore} =
        match Session.get("gift_card_code") {
            case None    => None
            case Some(c) => CartStore.findGiftCard(c)
        }

    pub def activeShippingMethod(): String \ Session =
        Session.get("shipping_method") |> Option.getWithDefault("standard")

    pub def activeCartNote(): String \ Session =
        Session.get("cart_note") |> Option.getWithDefault("")

    ///
    /// Applies Enterprise Commerce Catalog Price Rules and Volume Tier Pricing to cart lines
    /// based on the customer's Customer Group and line quantity.
    ///
    pub def applyPricingRulesToLines(userIdOpt: Option[Int64], lines: List[CartLine]): List[CartLine] \ {CatalogStore, PricingRuleStore} = {
        let groupId = match userIdOpt {
            case Some(uid) => PricingRuleStore.getUserCustomerGroupId(uid)
            case None      => 1i64
        };
        let activeRules = PricingRuleStore.listCatalogPriceRules(true);
        List.map(line -> {
            let cat = CatalogStore.findById(line#productId) |> Option.map(p -> p#category) |> Option.getWithDefault("");
            let baseOnly = Int64.max(1i64, line#unitCents - line#modifierDeltaCents);
            let afterCatalog = PricingEngine.applyCatalogPriceRules(baseOnly, cat, Some(groupId), activeRules);
            let tiers = PricingRuleStore.listTierPrices(line#productId);
            let discountedBase = PricingEngine.resolveTierUnitPrice(afterCatalog, line#quantity, Some(groupId), tiers);
            let finalUnit = discountedBase + line#modifierDeltaCents;
            if (finalUnit == line#unitCents) line
            else {
                unitCents      = finalUnit,
                lineTotalCents = finalUnit * Int32.toInt64(line#quantity)
                | line
            }
        }, lines)
    }

    pub def appendTableRateOption(
        shippingRates: List[ShippingRate],
        country: String,
        stateRegion: String,
        lines: List[CartLine]
    ): List[ShippingRate] \ {InventoryStore, PricingRuleStore} = {
        let tableRules = PricingRuleStore.listTableRates(true);
        if (List.isEmpty(tableRules)) shippingRates
        else {
            let totalWeight = List.foldLeft((acc, l) -> {
                let unitGrams = InventoryStore.findVariantById(l#variantId)
                    |> Option.map(v -> v#weightGrams)
                    |> Option.filter(w -> w > 0)
                    |> Option.getWithDefault(250);
                acc + Int32.toInt64(l#quantity) * Int32.toInt64(unitGrams)
            }, 0i64, lines);
            let subCents = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, lines);
            match PricingEngine.resolveTableRateShipping(subCents, totalWeight, country, stateRegion, tableRules) {
                case None => shippingRates
                case Some(priceCents) =>
                    let trRate: ShippingRate = {
                        id            = 9999i64,
                        code          = "tablerate",
                        name          = "Table Rate (Weight/Region Matrix)",
                        description   = "Calculated from destination & package weight",
                        priceCents    = priceCents,
                        freeOverCents = None,
                        active        = true,
                        position      = 99
                    };
                    List.append(shippingRates, trRate :: Nil)
            }
        }
    }

    pub def isDigitalOnlyCart(lines: List[CartLine]): Bool \ {ProductExtrasStore} =
        not List.isEmpty(lines) and List.forAll(l -> {
            let pt = ProductExtrasStore.getProductMeta(l#productId)#productType;
            pt == "virtual" or pt == "downloadable"
        }, lines)

    pub def evaluateCartRulePromo(lines: List[CartLine]): Option[PromoCode] \ {CatalogStore, ModifierStore} = {
        let rules = ModifierStore.listCartPriceRules(true);
        let (discCents, lblOpt) = ModifierEngine.computeCartPriceRulesDiscount(
            lines,
            pid -> CatalogStore.findById(pid) |> Option.map(p -> p#category) |> Option.getWithDefault(""),
            rules
        );
        if (discCents <= 0i64) None
        else Some({
            code             = "CART-RULE",
            kind             = "fixed_amount",
            valueCents       = discCents,
            percentOff       = 0,
            freeShip         = false,
            minSubtotalCents = 0i64,
            usageLimit       = None,
            usageCount       = 0,
            expiresAt        = None,
            automatic        = true,
            active           = true,
            description      = Option.getWithDefault("Cart Price Rule", lblOpt)
        })
    }

    pub def summaryForOwnerWithPricingRules(
        userIdOpt: Option[Int64],
        ownerKey: String,
        shippingMethod: String,
        country: String,
        stateRegion: String,
        freeShipThresholdCents: Int64,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule]
    ): (CartSummary, List[CartLine], List[ShippingRate], Bool, Option[PromoCode]) \ {Session, CatalogStore, InventoryStore, CartStore, PricingRuleStore, ProductExtrasStore, ModifierStore} = {
        let rawLines = CartStore.getLines(ownerKey);
        let pricedLines = applyPricingRulesToLines(userIdOpt, rawLines);
        let digitalOnly = isDigitalOnlyCart(pricedLines);
        let digitalRate: ShippingRate = {
            id = 9998i64, code = "digital", name = "Instant Digital Delivery",
            description = "No physical shipping required", priceCents = 0i64,
            freeOverCents = None, active = true, position = 0
        };
        let allRates = if (digitalOnly) digitalRate :: Nil
            else appendTableRateOption(shippingRates, country, stateRegion, pricedLines);
        let effShipMethod = if (digitalOnly) "digital" else shippingMethod;
        // Check if customer group is tax-exempt
        let groupId = match userIdOpt {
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
        let bogoPromoOpt = evaluateCartRulePromo(pricedLines);
        let baseAutos = CartStore.listActiveAutomaticDiscounts();
        let allAutos = match bogoPromoOpt {
            case Some(bp) => bp :: baseAutos
            case None     => baseAutos
        };
        let summary = Domain.summarizeCheckoutWithTaxClasses(
            pricedLines,
            activePromo(),
            allAutos,
            effShipMethod,
            country,
            stateRegion,
            activeGiftCard(),
            freeShipThresholdCents,
            allRates,
            effTaxRules,
            activeCartNote(),
            pid -> ProductExtrasStore.getProductMeta(pid)#taxClass
        );
        (summary, pricedLines, allRates, digitalOnly, bogoPromoOpt)
    }

    pub def summaryForOwnerWithRates(
        ownerKey: String,
        shippingMethod: String,
        country: String,
        stateRegion: String,
        freeShipThresholdCents: Int64,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule]
    ): CartSummary \ {Session, CartStore} =
        Domain.summarizeCheckoutWithRates(
            CartStore.getLines(ownerKey),
            activePromo(),
            CartStore.listActiveAutomaticDiscounts(),
            shippingMethod,
            country,
            stateRegion,
            activeGiftCard(),
            freeShipThresholdCents,
            shippingRates,
            taxRules,
            activeCartNote()
        )

    pub def summaryForOwnerWithGeo(
        ownerKey: String,
        shippingMethod: String,
        country: String,
        stateRegion: String,
        freeShipThresholdCents: Int64
    ): CartSummary \ {Session, CartStore} =
        summaryForOwnerWithRates(ownerKey, shippingMethod, country, stateRegion, freeShipThresholdCents, Nil, Nil)

    pub def summaryForOwner(ownerKey: String): CartSummary \ {Session, CartStore} =
        summaryForOwnerWithGeo(ownerKey, activeShippingMethod(), "", "", 7500i64)

    pub def currentSummary(): CartSummary \ {OptionalAuth, Session, CartStore} =
        match Shared.CartContext.existingOwner() {
            case None =>
                Domain.summarizeCheckout(
                    Nil,
                    activePromo(),
                    CartStore.listActiveAutomaticDiscounts(),
                    activeShippingMethod(),
                    "",
                    "",
                    activeGiftCard(),
                    7500i64,
                    activeCartNote()
                )
            case Some(owner) => summaryForOwner(owner)
        }

}
