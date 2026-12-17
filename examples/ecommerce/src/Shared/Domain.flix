pub mod Shared.Domain {
    use Shared.Money
    use weft::Weft.Json

    // =========================================================================
    // Catalog, Categories, Variants, Gallery Images, Collections & Reviews
    // =========================================================================

    pub type alias Category = {
        id          = Int64,
        slug        = String,
        name        = String,
        description = String,
        position    = Int32,
        parentId    = Option[Int64]
    }

    pub type alias ProductImageMeta = {
        id        = Int64,
        productId = Int64,
        imageKey  = String,
        mime      = String,
        altText   = String,
        position  = Int32
    }

    pub type alias ProductVariant = {
        id                  = Int64,
        productId           = Int64,
        title               = String,
        sku                 = String,
        option1             = String,
        option2             = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        costCents           = Int64,
        stock               = Int32,
        committed           = Int32,
        trackInventory      = Bool,
        weightGrams         = Int32,
        position            = Int32
    }

    pub type alias Product = {
        id                  = Int64,
        sku                 = String,
        slug                = String,
        name                = String,
        category            = String,
        vendor              = String,
        status              = String,
        tags                = String,
        description         = String,
        metaTitle           = String,
        metaDescription     = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        stock               = Int32,
        hasImage            = Bool,
        imageKey            = Option[String],
        defaultVariantId    = Int64,
        variantCount        = Int32
    }

    pub type alias ProductImage = {
        mime = String,
        data = Vector[Int8]
    }

    pub type alias CatalogFilter = {
        search        = Option[String],
        category      = Option[String],
        collection    = Option[String],
        tag           = Option[String],
        minPriceCents = Option[Int64],
        maxPriceCents = Option[Int64],
        inStockOnly   = Bool,
        sort          = String,
        page          = Int32,
        perPage       = Int32
    }

    pub def defaultCatalogFilter(perPage: Int32): CatalogFilter = {
        search        = None,
        category      = None,
        collection    = None,
        tag           = None,
        minPriceCents = None,
        maxPriceCents = None,
        inStockOnly   = false,
        sort          = "featured",
        page          = 1,
        perPage       = perPage
    }

    pub type alias NewProduct = {
        sku                 = String,
        slug                = String,
        name                = String,
        category            = String,
        vendor              = String,
        status              = String,
        tags                = String,
        description         = String,
        metaTitle           = String,
        metaDescription     = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        stock               = Int32,
        image               = Option[ProductImage]
    }

    pub type alias UpdateProductInput = {
        name                = String,
        category            = String,
        vendor              = String,
        status              = String,
        tags                = String,
        description         = String,
        metaTitle           = String,
        metaDescription     = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64]
    }

    pub type alias NewVariant = {
        productId           = Int64,
        title               = String,
        sku                 = String,
        option1             = String,
        option2             = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        costCents           = Int64,
        stock               = Int32,
        trackInventory      = Bool,
        weightGrams         = Int32
    }

    pub type alias UpdateVariantInput = {
        title               = String,
        sku                 = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        costCents           = Int64,
        stock               = Int32,
        trackInventory      = Bool,
        weightGrams         = Int32
    }

    pub type alias Collection = {
        id             = Int64,
        handle         = String,
        title          = String,
        description    = String,
        collectionType = String,
        ruleField      = Option[String],
        ruleValue      = Option[String],
        productCount   = Int32
    }

    pub type alias NewCollection = {
        handle         = String,
        title          = String,
        description    = String,
        collectionType = String,
        ruleField      = Option[String],
        ruleValue      = Option[String]
    }

    pub type alias ProductReview = {
        id            = Int64,
        productId     = Int64,
        productName   = String,
        userId        = Option[Int64],
        authorName    = String,
        rating        = Int32,
        title         = String,
        body          = String,
        verifiedBuyer = Bool,
        status        = String,
        createdAt     = String
    }

    pub type alias InventoryLocation = {
        id        = Int64,
        name      = String,
        city      = String,
        country   = String,
        isDefault = Bool
    }

    pub type alias InventoryAdjustment = {
        id           = Int64,
        variantId    = Int64,
        productName  = String,
        variantTitle = String,
        sku          = String,
        locationName = String,
        delta        = Int32,
        newQty       = Int32,
        reason       = String,
        note         = String,
        createdAt    = String
    }

    pub type alias CsvImportReport = {
        created = Int32,
        updated = Int32,
        errors  = List[String]
    }

    pub def variantToJson(v: ProductVariant): Json =
        Json.obj(
            ("id",             Json.int64(v#id)) ::
            ("productId",      Json.int64(v#productId)) ::
            ("title",          Json.str(v#title)) ::
            ("sku",            Json.str(v#sku)) ::
            ("option1",        Json.str(v#option1)) ::
            ("option2",        Json.str(v#option2)) ::
            ("priceCents",     Json.int64(v#priceCents)) ::
            ("price",          Json.str(Money.formatCents(v#priceCents))) ::
            ("compareAtPriceCents", match v#compareAtPriceCents {
                case Some(c) => Json.int64(c)
                case None    => Json.nullValue()
            }) ::
            ("costCents",      Json.int64(v#costCents)) ::
            ("stock",          Json.int(v#stock)) ::
            ("committed",      Json.int(v#committed)) ::
            ("trackInventory", Json.bool(v#trackInventory)) ::
            ("weightGrams",    Json.int(v#weightGrams)) ::
            Nil
        )

    pub def productToJson(p: Product): Json =
        Json.obj(
            ("id",              Json.int64(p#id)) ::
            ("sku",             Json.str(p#sku)) ::
            ("slug",            Json.str(p#slug)) ::
            ("name",            Json.str(p#name)) ::
            ("category",        Json.str(p#category)) ::
            ("vendor",          Json.str(p#vendor)) ::
            ("status",          Json.str(p#status)) ::
            ("tags",            Json.arr(List.map(Json.str, Money.parseTags(p#tags)))) ::
            ("description",     Json.str(p#description)) ::
            ("metaTitle",       Json.str(p#metaTitle)) ::
            ("metaDescription", Json.str(p#metaDescription)) ::
            ("priceCents",      Json.int64(p#priceCents)) ::
            ("price",           Json.str(Money.formatCents(p#priceCents))) ::
            ("compareAtPriceCents", match p#compareAtPriceCents {
                case Some(c) => Json.int64(c)
                case None    => Json.nullValue()
            }) ::
            ("stock",            Json.int(p#stock)) ::
            ("defaultVariantId", Json.int64(p#defaultVariantId)) ::
            ("variantCount",     Json.int(p#variantCount)) ::
            ("imageUrl",         if (p#hasImage) Json.str("/media/products/${p#id}") else Json.nullValue()) ::
            Nil
        )

    pub def collectionToJson(c: Collection): Json =
        Json.obj(
            ("id",             Json.int64(c#id)) ::
            ("handle",         Json.str(c#handle)) ::
            ("title",          Json.str(c#title)) ::
            ("description",    Json.str(c#description)) ::
            ("collectionType", Json.str(c#collectionType)) ::
            ("productCount",   Json.int(c#productCount)) ::
            Nil
        )

    // =========================================================================
    // Shipping Rates & Regional Tax Rules (DB-Driven, Merchant Configurable)
    // =========================================================================

    pub type alias ShippingRate = {
        id            = Int64,
        code          = String,
        name          = String,
        description   = String,
        priceCents    = Int64,
        freeOverCents = Option[Int64],
        active        = Bool,
        position      = Int32
    }

    pub type alias TaxRule = {
        id          = Int64,
        country     = String,
        stateRegion = String,
        name        = String,
        rateBps     = Int64,
        active      = Bool
    }

    pub def defaultShippingRates(freeShipThresholdCents: Int64): List[ShippingRate] =
        {
            id = 1i64, code = "standard", name = "Standard Ground",
            description = "3-5 business days", priceCents = 800i64,
            freeOverCents = Some(freeShipThresholdCents), active = true, position = 1
        } ::
        {
            id = 2i64, code = "express", name = "Express 2-Day Air",
            description = "2 business days", priceCents = 1800i64,
            freeOverCents = None, active = true, position = 2
        } ::
        {
            id = 3i64, code = "pickup", name = "Local Store Pickup",
            description = "Ready in 2 hours", priceCents = 0i64,
            freeOverCents = None, active = true, position = 3
        } ::
        Nil

    pub def defaultTaxRules(): List[TaxRule] =
        { id = 1i64, country = "United States", stateRegion = "OR", name = "Oregon Sales Tax",   rateBps = 0i64,    active = true } ::
        { id = 2i64, country = "United States", stateRegion = "CA", name = "California Tax",     rateBps = 825i64,  active = true } ::
        { id = 3i64, country = "United States", stateRegion = "NY", name = "New York Sales Tax", rateBps = 888i64,  active = true } ::
        { id = 4i64, country = "United States", stateRegion = "WA", name = "Washington Tax",     rateBps = 650i64,  active = true } ::
        { id = 5i64, country = "United States", stateRegion = "TX", name = "Texas Sales Tax",    rateBps = 625i64,  active = true } ::
        { id = 6i64, country = "Denmark",       stateRegion = "",   name = "Denmark VAT",        rateBps = 2500i64, active = true } ::
        { id = 7i64, country = "Germany",       stateRegion = "",   name = "Germany VAT",        rateBps = 1900i64, active = true } ::
        { id = 8i64, country = "United Kingdom",stateRegion = "UK", name = "UK VAT",             rateBps = 2000i64, active = true } ::
        Nil

    pub def resolveShippingCents(
        methodCode: String,
        discountedSubtotalCents: Int64,
        hasFreeShipPromo: Bool,
        freeThresholdCents: Int64,
        rates: List[ShippingRate]
    ): Int64 =
        if (discountedSubtotalCents <= 0i64) 0i64
        else {
            let activeRates = List.filter(r -> r#active, rates);
            match List.find(r -> r#code == methodCode, activeRates) {
                case Some(rate) =>
                    if (rate#priceCents <= 0i64) 0i64
                    else if (hasFreeShipPromo and rate#code != "express") 0i64
                    else match rate#freeOverCents {
                        case Some(thr) if thr > 0i64 and discountedSubtotalCents >= thr => 0i64
                        case _ => rate#priceCents
                    }
                case None =>
                    Money.shippingRateCents(methodCode, discountedSubtotalCents, hasFreeShipPromo, freeThresholdCents)
            }
        }

    pub def resolveTaxRateBps(country: String, stateRegion: String, rules: List[TaxRule]): Int64 = {
        let c = String.toUpperCase(String.trim(country));
        let r = String.toUpperCase(String.trim(stateRegion));
        if (List.isEmpty(rules))
            Money.taxRateBps(country, stateRegion)
        else {
            let active = List.filter(t -> t#active, rules);
            let exactOpt = List.find(t ->
                countryMatches(t#country, c) and String.toUpperCase(String.trim(t#stateRegion)) == r and not String.isEmpty(r)
            , active);
            match exactOpt {
                case Some(rule) => rule#rateBps
                case None =>
                    let countryWideOpt = List.find(t ->
                        countryMatches(t#country, c) and String.isEmpty(String.trim(t#stateRegion))
                    , active);
                    match countryWideOpt {
                        case Some(rule) => rule#rateBps
                        case None =>
                            match List.find(t -> String.trim(t#country) == "*", active) {
                                case Some(rule) => rule#rateBps
                                case None       => Money.taxRateBps(country, stateRegion)
                            }
                    }
            }
        }
    }

    def countryMatches(ruleCountry: String, upperInput: String): Bool = {
        let rc = String.toUpperCase(String.trim(ruleCountry));
        rc == upperInput or
        ((rc == "UNITED STATES" or rc == "US" or rc == "USA") and (upperInput == "UNITED STATES" or upperInput == "US" or upperInput == "USA")) or
        ((rc == "UNITED KINGDOM" or rc == "UK" or rc == "GB") and (upperInput == "UNITED KINGDOM" or upperInput == "UK" or upperInput == "GB")) or
        ((rc == "DENMARK" or rc == "DK") and (upperInput == "DENMARK" or upperInput == "DK")) or
        ((rc == "GERMANY" or rc == "DE") and (upperInput == "GERMANY" or upperInput == "DE")) or
        ((rc == "FRANCE" or rc == "FR") and (upperInput == "FRANCE" or upperInput == "FR"))
    }

    // =========================================================================
    // Cart, Discounts, Gift Cards, Shipping & Tax Domain Types
    // =========================================================================

    pub type alias CartLine = {
        lineId             = Int64,
        variantId          = Int64,
        variantTitle       = String,
        productId          = Int64,
        sku                = String,
        slug               = String,
        name               = String,
        unitCents          = Int64,
        quantity           = Int32,
        stock              = Int32,
        modifiersSummary   = String,
        modifierDeltaCents = Int64,
        lineTotalCents     = Int64
    }

    pub type alias PromoCode = {
        code             = String,
        kind             = String,
        valueCents       = Int64,
        percentOff       = Int32,
        freeShip         = Bool,
        minSubtotalCents = Int64,
        usageLimit       = Option[Int32],
        usageCount       = Int32,
        expiresAt        = Option[String],
        automatic        = Bool,
        active           = Bool,
        description      = String
    }

    pub type alias GiftCard = {
        id             = Int64,
        code           = String,
        initialCents   = Int64,
        balanceCents   = Int64,
        recipientEmail = String,
        note           = String,
        active         = Bool,
        createdAt      = String
    }

    pub type alias CartSummary = {
        lines               = List[CartLine],
        itemCount           = Int32,
        subtotalCents       = Int64,
        discountCents       = Int64,
        autoDiscountLabel   = Option[String],
        shippingMethod      = String,
        shippingCents       = Int64,
        taxCents            = Int64,
        giftCardCode        = Option[String],
        giftCardCents       = Int64,
        totalCents          = Int64,
        promo               = Option[PromoCode],
        note                = String
    }

    pub def discountAmountForPromo(subtotalCents: Int64, promo: PromoCode): Int64 =
        if (not promo#active) 0i64
        else if (subtotalCents < promo#minSubtotalCents) 0i64
        else match promo#usageLimit {
            case Some(lim) if lim > 0 and promo#usageCount >= lim => 0i64
            case _ =>
                match promo#kind {
                    case "fixed_amount"  => Int64.min(subtotalCents, Int64.max(0i64, promo#valueCents))
                    case "free_shipping" => 0i64
                    case _ =>
                        if (promo#percentOff > 0)
                            (subtotalCents * Int32.toInt64(promo#percentOff)) / 100i64
                        else 0i64
                }
        }

    pub def promoWaivesShipping(subtotalCents: Int64, promo: PromoCode): Bool =
        if (not promo#active) false
        else if (subtotalCents < promo#minSubtotalCents) false
        else match promo#usageLimit {
            case Some(lim) if lim > 0 and promo#usageCount >= lim => false
            case _ => promo#freeShip or promo#kind == "free_shipping"
        }

    ///
    /// Pure checkout pricing calculation supporting merchant-configured shipping rates & tax rules.
    ///
    pub def summarizeCheckoutWithRates(
        lines: List[CartLine],
        promoOpt: Option[PromoCode],
        autoDiscounts: List[PromoCode],
        shippingMethod: String,
        country: String,
        stateRegion: String,
        giftCardOpt: Option[GiftCard],
        freeShipThresholdCents: Int64,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule],
        note: String
    ): CartSummary =
        summarizeCheckoutWithTaxClasses(
            lines, promoOpt, autoDiscounts, shippingMethod, country, stateRegion,
            giftCardOpt, freeShipThresholdCents, shippingRates, taxRules, note, _ -> "taxable"
        )

    ///
    /// Pure checkout pricing calculation with per-product tax classes (`taxable` = 100%, `reduced` = 50%, `exempt` = 0%),
    /// merchant-configured shipping rates, regional tax rules, promo codes, automatic discounts, and gift cards.
    ///
    pub def summarizeCheckoutWithTaxClasses(
        lines: List[CartLine],
        promoOpt: Option[PromoCode],
        autoDiscounts: List[PromoCode],
        shippingMethod: String,
        country: String,
        stateRegion: String,
        giftCardOpt: Option[GiftCard],
        freeShipThresholdCents: Int64,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule],
        note: String,
        taxClassForProduct: Int64 -> String \ ef
    ): CartSummary \ ef = {
        let itemCount = List.foldLeft((acc, l) -> acc + l#quantity, 0, lines);
        let subtotal = List.foldLeft((acc, l) -> acc + l#lineTotalCents, 0i64, lines);

        let (discount, hasFreeShipPromo, autoLabel) = match promoOpt {
            case Some(p) =>
                (discountAmountForPromo(subtotal, p), promoWaivesShipping(subtotal, p), None)
            case None =>
                let bestAuto = List.foldLeft((bestOpt, d) -> {
                    let amt = discountAmountForPromo(subtotal, d);
                    if (amt <= 0i64) bestOpt
                    else match bestOpt {
                        case None => Some((d, amt))
                        case Some((_, prevAmt)) => if (amt > prevAmt) Some((d, amt)) else bestOpt
                    }
                }, None, autoDiscounts);
                match bestAuto {
                    case Some((d, amt)) => (amt, promoWaivesShipping(subtotal, d), Some("${d#code} (${d#description})"))
                    case None           => (0i64, false, None)
                }
        };

        let discounted = Int64.max(0i64, subtotal - discount);
        let shipping =
            if (List.isEmpty(lines)) 0i64
            else resolveShippingCents(shippingMethod, discounted, hasFreeShipPromo, freeShipThresholdCents, shippingRates);
        let taxBps = resolveTaxRateBps(country, stateRegion, taxRules);
        let rawTaxableBase = List.foldLeft((acc, l) -> {
            let tc = taxClassForProduct(l#productId);
            if (tc == "exempt") acc
            else if (tc == "reduced") acc + (l#lineTotalCents / 2i64)
            else acc + l#lineTotalCents
        }, 0i64, lines);
        let effectiveTaxableBase =
            if (subtotal <= 0i64 or rawTaxableBase <= 0i64) 0i64
            else (rawTaxableBase * discounted) / subtotal;
        let tax =
            if (List.isEmpty(lines)) 0i64
            else Money.calculateTaxFromBps(taxBps, effectiveTaxableBase);
        let preGiftTotal = discounted + shipping + tax;
        let (gcCode, gcApplied) = match giftCardOpt {
            case Some(gc) if gc#active and gc#balanceCents > 0i64 and preGiftTotal > 0i64 =>
                (Some(gc#code), Int64.min(preGiftTotal, gc#balanceCents))
            case _ =>
                (None, 0i64)
        };
        let finalTotal = Int64.max(0i64, preGiftTotal - gcApplied);
        {
            lines             = lines,
            itemCount         = itemCount,
            subtotalCents     = subtotal,
            discountCents     = discount,
            autoDiscountLabel = autoLabel,
            shippingMethod    = shippingMethod,
            shippingCents     = shipping,
            taxCents          = tax,
            giftCardCode      = gcCode,
            giftCardCents     = gcApplied,
            totalCents        = finalTotal,
            promo             = promoOpt,
            note              = note
        }
    }

    pub def summarizeCheckout(
        lines: List[CartLine],
        promoOpt: Option[PromoCode],
        autoDiscounts: List[PromoCode],
        shippingMethod: String,
        country: String,
        stateRegion: String,
        giftCardOpt: Option[GiftCard],
        freeShipThresholdCents: Int64,
        note: String
    ): CartSummary =
        summarizeCheckoutWithRates(
            lines, promoOpt, autoDiscounts, shippingMethod, country, stateRegion,
            giftCardOpt, freeShipThresholdCents, Nil, Nil, note
        )

    pub def summarizeCart(lines: List[CartLine], promoOpt: Option[PromoCode]): CartSummary =
        summarizeCheckout(lines, promoOpt, Nil, "standard", "", "", None, 7500i64, "")

    // =========================================================================
    // Auth / Customers / Addresses / Password Reset / Wishlist
    // =========================================================================

    pub type alias User = {
        id             = Int64,
        email          = String,
        name           = String,
        passwordHash   = String,
        role           = String,
        phone          = String,
        tags           = String,
        marketingOptIn = Bool,
        notes          = String,
        createdAt      = String
    }

    pub type alias CustomerAddress = {
        id           = Int64,
        userId       = Int64,
        label        = String,
        shippingName = String,
        address      = String,
        city         = String,
        stateRegion  = String,
        postalCode   = String,
        country      = String,
        isDefault    = Bool
    }

    pub type alias CustomerInsight = {
        userId             = Int64,
        email              = String,
        name               = String,
        role               = String,
        tags               = String,
        marketingOptIn     = Bool,
        orderCount         = Int64,
        lifetimeSpendCents = Int64,
        aovCents           = Int64,
        spendRank          = Int64,
        tier               = String,
        createdAt          = String
    }

    pub type alias PasswordResetRecord = {
        id          = Int64,
        userId      = Int64,
        tokenHash   = String,
        expiresAtMs = Int64,
        used        = Bool
    }

    // =========================================================================
    // Orders, Payments, Fulfillments, Refunds, Returns/RMA, Timeline & Drafts
    // =========================================================================

    pub type alias Order = {
        id                = Int64,
        orderNumber       = String,
        userId            = Option[Int64],
        customerEmail     = String,
        accessToken       = String,
        idempotencyKey    = Option[String],
        paymentMethod     = String,
        currencyCode      = String,
        shippingName      = String,
        address           = String,
        city              = String,
        stateRegion       = String,
        postalCode        = String,
        country           = String,
        shippingMethod    = String,
        promoCode         = Option[String],
        giftCardCode      = Option[String],
        subtotalCents     = Int64,
        discountCents     = Int64,
        shippingCents     = Int64,
        taxCents          = Int64,
        giftCardCents     = Int64,
        totalCents        = Int64,
        refundedCents     = Int64,
        status            = String,
        financialStatus   = String,
        fulfillmentStatus = String,
        customerNote      = String,
        internalNote      = String,
        createdAt         = String
    }

    pub type alias OrderItem = {
        id                = Int64,
        orderId           = Int64,
        productId         = Int64,
        variantId         = Int64,
        variantTitle      = String,
        sku               = String,
        productName       = String,
        unitCents         = Int64,
        quantity          = Int32,
        fulfilledQuantity = Int32,
        refundedQuantity  = Int32,
        lineTotalCents    = Int64
    }

    pub type alias PaymentTransaction = {
        id           = Int64,
        orderId      = Int64,
        kind         = String,
        gateway      = String,
        gatewayRef   = String,
        amountCents  = Int64,
        currencyCode = String,
        status       = String,
        errorMessage = String,
        createdAt    = String
    }

    pub type alias Fulfillment = {
        id             = Int64,
        orderId        = Int64,
        carrier        = String,
        trackingNumber = String,
        status         = String,
        itemCount      = Int32,
        createdAt      = String
    }

    pub type alias Refund = {
        id          = Int64,
        orderId     = Int64,
        amountCents = Int64,
        restockType = String,
        reason      = String,
        createdAt   = String
    }

    pub type alias ReturnRequest = {
        id             = Int64,
        orderId        = Int64,
        orderNumber    = String,
        customerEmail  = String,
        reason         = String,
        status         = String,
        refundCents    = Int64,
        restock        = Bool,
        resolutionNote = String,
        createdAt      = String
    }

    pub type alias OrderEvent = {
        id        = Int64,
        orderId   = Int64,
        eventType = String,
        message   = String,
        actor     = String,
        createdAt = String
    }

    pub type alias DraftOrder = {
        id               = Int64,
        draftNumber      = String,
        customerEmail    = String,
        customerName     = String,
        status           = String,
        note             = String,
        subtotalCents    = Int64,
        shippingCents    = Int64,
        totalCents       = Int64,
        convertedOrderId = Option[Int64],
        createdAt        = String
    }

    pub type alias DraftOrderItem = {
        id             = Int64,
        draftOrderId   = Int64,
        productId      = Int64,
        variantId      = Int64,
        sku            = String,
        title          = String,
        unitCents      = Int64,
        quantity       = Int32,
        lineTotalCents = Int64
    }

    pub type alias CheckoutInput = {
        customerEmail  = String,
        shippingName   = String,
        address        = String,
        city           = String,
        stateRegion    = String,
        postalCode     = String,
        country        = String,
        shippingMethod = String,
        paymentMethod  = String,
        paymentToken   = String,
        idempotencyKey = Option[String],
        customerNote   = String
    }

    pub enum PlaceOrderError with Eq {
        case EmptyCart
        case InsufficientStock(String, Int32)
        case InsufficientGiftCardBalance(String)
        case PaymentDeclined(String)
        case OrderReloadFailed(Int64)
    }

    pub enum RefundError with Eq {
        case OrderNotFound(Int64)
        case InvalidAmount(String)
        case ExceedsRefundableBalance(Int64)
        case AlreadyRefunded
    }

    pub enum FulfillError with Eq {
        case OrderNotFound(Int64)
        case OrderCancelled
        case AlreadyFulfilled
        case InvalidFulfillment(String)
    }

    pub enum DraftOrderError with Eq {
        case DraftNotFound(Int64)
        case AlreadyCompleted
        case EmptyDraft
        case InsufficientStock(String, Int32)
    }

    pub def orderToJson(o: Order): Json =
        Json.obj(
            ("id",                Json.int64(o#id)) ::
            ("orderNumber",       Json.str(o#orderNumber)) ::
            ("customerEmail",     Json.str(o#customerEmail)) ::
            ("paymentMethod",     Json.str(o#paymentMethod)) ::
            ("currencyCode",      Json.str(o#currencyCode)) ::
            ("shippingName",      Json.str(o#shippingName)) ::
            ("shippingMethod",    Json.str(o#shippingMethod)) ::
            ("subtotalCents",     Json.int64(o#subtotalCents)) ::
            ("discountCents",     Json.int64(o#discountCents)) ::
            ("shippingCents",     Json.int64(o#shippingCents)) ::
            ("taxCents",          Json.int64(o#taxCents)) ::
            ("giftCardCents",     Json.int64(o#giftCardCents)) ::
            ("totalCents",        Json.int64(o#totalCents)) ::
            ("refundedCents",     Json.int64(o#refundedCents)) ::
            ("total",             Json.str(Money.formatCentsIn(Money.currencySymbolFor(o#currencyCode), o#totalCents))) ::
            ("status",            Json.str(o#status)) ::
            ("financialStatus",   Json.str(o#financialStatus)) ::
            ("fulfillmentStatus", Json.str(o#fulfillmentStatus)) ::
            ("createdAt",         Json.str(o#createdAt)) ::
            Nil
        )

    pub def fulfillmentToJson(f: Fulfillment): Json =
        Json.obj(
            ("id",             Json.int64(f#id)) ::
            ("orderId",        Json.int64(f#orderId)) ::
            ("carrier",        Json.str(f#carrier)) ::
            ("trackingNumber", Json.str(f#trackingNumber)) ::
            ("status",         Json.str(f#status)) ::
            ("itemCount",      Json.int(f#itemCount)) ::
            ("createdAt",      Json.str(f#createdAt)) ::
            Nil
        )

    pub def refundToJson(r: Refund): Json =
        Json.obj(
            ("id",          Json.int64(r#id)) ::
            ("orderId",     Json.int64(r#orderId)) ::
            ("amountCents", Json.int64(r#amountCents)) ::
            ("restockType", Json.str(r#restockType)) ::
            ("reason",      Json.str(r#reason)) ::
            ("createdAt",   Json.str(r#createdAt)) ::
            Nil
        )

    pub def nextFinancialStatus(totalPaid: Int64, alreadyRefunded: Int64, refundAmt: Int64): Result[String, String] =
        if (refundAmt <= 0i64)
            Err("Refund amount must be positive")
        else if (alreadyRefunded >= totalPaid)
            Err("Order is already fully refunded")
        else if (alreadyRefunded + refundAmt > totalPaid)
            Err("Refund exceeds remaining refundable balance")
        else if (alreadyRefunded + refundAmt == totalPaid)
            Ok("refunded")
        else
            Ok("partially_refunded")

    pub def restockDelta(restockType: String, itemQty: Int32): Int32 =
        match restockType {
            case "cancel" => Int32.max(0, itemQty)
            case "return" => Int32.max(0, itemQty)
            case _        => 0
        }

    // =========================================================================
    // Online Store CMS, White-Label Settings, Webhooks, Audit & Analytics
    // =========================================================================

    pub type alias CmsPage = {
        id        = Int64,
        handle    = String,
        title     = String,
        body      = String,
        published = Bool,
        updatedAt = String
    }

    pub type alias StoreSettings = {
        storeName              = String,
        tagline                = String,
        announcementText       = String,
        freeShipThresholdCents = Int64,
        supportEmail           = String,
        storeAddress           = String,
        currencyCode           = String,
        currencySymbol         = String,
        heroKicker             = String,
        heroTitle              = String,
        heroSubtitle           = String,
        accentColor            = String,
        paymentMode            = String,
        guestCheckoutEnabled   = Bool
    }

    pub def defaultStoreSettings(): StoreSettings = {
        storeName              = "Weft Electronics",
        tagline                = "Precision audio, mechanical keyboards & modular desktop hardware.",
        announcementText       = "FREE SHIPPING OVER $75  ·  CODE WELCOME10 FOR 10% OFF  ·  SAVE15 ON $60+",
        freeShipThresholdCents = 7500i64,
        supportEmail           = "support@weftelectronics.com",
        storeAddress           = "548 Market St, San Francisco, CA 94104",
        currencyCode           = "USD",
        currencySymbol         = "$",
        heroKicker             = "HARDWARE DROP · SERIES 04",
        heroTitle              = "Precision electronics built for focused workspaces.",
        heroSubtitle           = "Studio-grade audio DACs, CNC mechanical keyboards, and compact GaN power gear — shipped direct with real-time inventory and effortless checkout.",
        accentColor            = "#1d4ed8",
        paymentMode            = "sandbox",
        guestCheckoutEnabled   = true
    }

    pub type alias AdminAuditEntry = {
        id        = Int64,
        actor     = String,
        action    = String,
        resource  = String,
        detail    = String,
        createdAt = String
    }

    pub type alias WebhookSubscription = {
        id        = Int64,
        topic     = String,
        targetUrl = String,
        secret    = String,
        active    = Bool,
        createdAt = String
    }

    pub type alias WebhookDelivery = {
        id             = Int64,
        subscriptionId = Int64,
        topic          = String,
        targetUrl      = String,
        statusCode     = Int32,
        success        = Bool,
        durationMs     = Int64,
        payloadPreview = String,
        createdAt      = String
    }

    pub type alias ProductRevenueRank = {
        rank         = Int64,
        productId    = Int64,
        productName  = String,
        category     = String,
        unitsSold    = Int64,
        revenueCents = Int64,
        runningTotal = Int64
    }

    pub type alias CategoryPerformance = {
        category     = String,
        orderCount   = Int64,
        unitsSold    = Int64,
        revenueCents = Int64
    }

    pub type alias StoreAnalytics = {
        grossSalesCents    = Int64,
        discountsCents     = Int64,
        refundsCents       = Int64,
        netSalesCents      = Int64,
        taxCollectedCents  = Int64,
        orderCount         = Int64,
        aovCents           = Int64,
        customerCount      = Int64,
        returningCustomers = Int64,
        topProducts        = List[ProductRevenueRank],
        byCategory         = List[CategoryPerformance]
    }

    pub def webhookToJson(w: WebhookSubscription): Json =
        Json.obj(
            ("id",        Json.int64(w#id)) ::
            ("topic",     Json.str(w#topic)) ::
            ("targetUrl", Json.str(w#targetUrl)) ::
            ("active",    Json.bool(w#active)) ::
            ("createdAt", Json.str(w#createdAt)) ::
            Nil
        )

    pub def analyticsToJson(a: StoreAnalytics): Json =
        Json.obj(
            ("grossSalesCents",    Json.int64(a#grossSalesCents)) ::
            ("discountsCents",     Json.int64(a#discountsCents)) ::
            ("refundsCents",       Json.int64(a#refundsCents)) ::
            ("netSalesCents",      Json.int64(a#netSalesCents)) ::
            ("taxCollectedCents",  Json.int64(a#taxCollectedCents)) ::
            ("orderCount",         Json.int64(a#orderCount)) ::
            ("aovCents",           Json.int64(a#aovCents)) ::
            ("customerCount",      Json.int64(a#customerCount)) ::
            ("returningCustomers", Json.int64(a#returningCustomers)) ::
            ("topProducts",        Json.arr(List.map(p -> Json.obj(
                ("rank",         Json.int64(p#rank)) ::
                ("productId",    Json.int64(p#productId)) ::
                ("productName",  Json.str(p#productName)) ::
                ("category",     Json.str(p#category)) ::
                ("unitsSold",    Json.int64(p#unitsSold)) ::
                ("revenueCents", Json.int64(p#revenueCents)) ::
                ("runningTotal", Json.int64(p#runningTotal)) ::
                Nil
            ), a#topProducts))) ::
            ("byCategory",         Json.arr(List.map(c -> Json.obj(
                ("category",     Json.str(c#category)) ::
                ("orderCount",   Json.int64(c#orderCount)) ::
                ("unitsSold",    Json.int64(c#unitsSold)) ::
                ("revenueCents", Json.int64(c#revenueCents)) ::
                Nil
            ), a#byCategory))) ::
            Nil
        )

    // =========================================================================
    // Magento CE 2.4.x Domain Records (Attributes, Links, Downloads, Alerts,
    // Store Views, CMS Blocks, URL Rewrites, Search, Newsletter, Invoices,
    // Credit Memos, Granular Admin ACL, TOTP 2FA & Indexers)
    // =========================================================================

    pub type alias ProductAttribute = {
        id        = Int64,
        productId = Int64,
        attrCode  = String,
        attrLabel = String,
        attrValue = String
    }

    pub type alias ProductLink = {
        id              = Int64,
        productId       = Int64,
        linkedProductId = Int64,
        linkType        = String, // "upsell" | "crosssell" | "bundle" | "grouped"
        position        = Int32
    }

    pub type alias DownloadableLink = {
        id           = Int64,
        productId    = Int64,
        title        = String,
        fileUrl      = String,
        fileContent  = String,
        mimeType     = String,
        maxDownloads = Int32
    }

    pub type alias CustomerDownload = {
        id            = Int64,
        userId        = Option[Int64],
        orderId       = Int64,
        linkId        = Int64,
        productName   = String,
        linkTitle     = String,
        downloadsUsed = Int32,
        maxDownloads  = Int32,
        accessToken   = String,
        createdAt     = String
    }

    pub type alias StockAlert = {
        id        = Int64,
        productId = Int64,
        email     = String,
        alertType = String, // "stock" | "price"
        notified  = Bool,
        createdAt = String
    }

    pub type alias ProductMetaInfo = {
        productId       = Int64,
        productType     = String, // "simple" | "configurable" | "virtual" | "downloadable" | "bundle" | "grouped"
        taxClass        = String, // "taxable" | "reduced" | "exempt"
        allowBackorders = Bool,
        minSaleQty      = Int32,
        maxSaleQty      = Int32
    }

    pub type alias OrderExtras = {
        orderId           = Int64,
        currencyCode      = String,
        exchangeRateBps   = Int64,
        billingName       = String,
        billingAddress    = String,
        billingCity       = String,
        billingRegion     = String,
        billingPostalCode = String,
        billingCountry    = String
    }

    pub type alias CmsBlock = {
        id         = Int64,
        identifier = String,
        title      = String,
        content    = String,
        active     = Bool,
        updatedAt  = String
    }

    pub type alias UrlRewrite = {
        id           = Int64,
        requestPath  = String,
        targetPath   = String,
        redirectCode = Int32, // 301 | 302
        description  = String
    }

    pub type alias SearchTerm = {
        id          = Int64,
        queryText   = String,
        synonymFor  = String,
        redirectUrl = String,
        hits        = Int32,
        updatedAt   = String
    }

    pub type alias NewsletterSubscriber = {
        id        = Int64,
        email     = String,
        name      = String,
        status    = String, // "subscribed" | "unsubscribed"
        token     = String,
        createdAt = String
    }

    pub type alias SalesInvoice = {
        id            = Int64,
        invoiceNumber = String,
        orderId       = Int64,
        status        = String, // "paid" | "open" | "voided"
        subtotalCents = Int64,
        taxCents      = Int64,
        shippingCents = Int64,
        totalCents    = Int64,
        createdAt     = String
    }

    pub type alias CreditMemo = {
        id                 = Int64,
        memoNumber         = String,
        orderId            = Int64,
        subtotalCents      = Int64,
        adjustmentPositive = Int64,
        adjustmentNegative = Int64,
        totalCents         = Int64,
        restock            = Bool,
        reason             = String,
        createdAt          = String
    }

    pub type alias AdminRole = {
        id          = Int64,
        code        = String,
        name        = String,
        permissions = String // comma-separated: "all" or "catalog,sales,customers,marketing,content,stores,system"
    }

    pub type alias AdminTwoFactor = {
        userId        = Int64,
        secretBase32  = String,
        enabled       = Bool,
        recoveryCodes = String,
        updatedAt     = String
    }

    pub type alias SystemIndexer = {
        code        = String,
        title       = String,
        status      = String, // "ready" | "reindex_required"
        lastRunAt   = String,
        recordCount = Int64
    }

    pub def defaultAdminRoles(): List[AdminRole] =
        { id = 1i64, code = "super_admin",     name = "Super Administrator", permissions = "all" } ::
        { id = 2i64, code = "catalog_manager", name = "Catalog Manager",     permissions = "catalog,content,marketing" } ::
        { id = 3i64, code = "sales_manager",   name = "Sales & Fulfillment", permissions = "sales,customers" } ::
        { id = 4i64, code = "support_agent",   name = "Customer Support",    permissions = "sales,customers" } ::
        Nil

    pub def roleHasPermission(perm: String, role: AdminRole): Bool = {
        let perms = String.splitOn({substr = ","}, role#permissions) |> List.map(s -> String.toLowerCase(String.trim(s)));
        List.memberOf("all", perms) or List.memberOf(String.toLowerCase(String.trim(perm)), perms)
    }

    pub def defaultIndexers(): List[SystemIndexer] =
        { code = "catalog_product_price",  title = "Product Price & Catalog Rules", status = "ready", lastRunAt = "2026-01-01", recordCount = 10i64 } ::
        { code = "catalog_category_tree",  title = "Category Hierarchy & Flat Tree", status = "ready", lastRunAt = "2026-01-01", recordCount = 4i64 } ::
        { code = "catalog_search_fulltext", title = "Catalog Search & Synonyms",     status = "ready", lastRunAt = "2026-01-01", recordCount = 10i64 } ::
        { code = "inventory_stock_ledger", title = "Multi-Location Inventory Stock", status = "ready", lastRunAt = "2026-01-01", recordCount = 24i64 } ::
        Nil

}
