pub mod Shared.PricingEngine {

    ///
    /// Pure Enterprise Commerce pricing, volume tier pricing, catalog price rules,
    /// multi-currency store-view conversion, tax-class resolution, and table-rate shipping engine.
    ///

    pub type alias CustomerGroup = {
        id             = Int64,
        code           = String,
        name           = String,
        taxExempt      = Bool,
        defaultDiscPct = Int32
    }

    pub type alias TierPrice = {
        id              = Int64,
        productId       = Int64,
        customerGroupId = Option[Int64],
        minQty          = Int32,
        unitPriceCents  = Int64
    }

    pub type alias CatalogPriceRule = {
        id              = Int64,
        name            = String,
        category        = Option[String],
        customerGroupId = Option[Int64],
        discountKind    = String, // "percent" | "fixed"
        discountValue   = Int64,  // percent (e.g. 15) or cents (e.g. 500)
        priority        = Int32,
        active          = Bool
    }

    pub type alias TableRateRule = {
        id               = Int64,
        country          = String, // "*" or country name
        stateRegion      = String, // "*" or state/region code
        conditionType    = String, // "weight" | "subtotal"
        minCondition     = Int64,  // grams or cents
        maxCondition     = Option[Int64],
        priceCents       = Int64,
        active           = Bool
    }

    pub type alias StoreView = {
        id             = Int64,
        code           = String,  // "default" | "eu" | "uk"
        name           = String,
        locale         = String,  // "en_US" | "de_DE" | "en_GB"
        currencyCode   = String,
        currencySymbol = String,
        rateBps        = Int64,   // 10000 = 1.0000x base store currency
        isDefault      = Bool,
        active         = Bool
    }

    pub def defaultStoreViews(): List[StoreView] =
        { id = 1i64, code = "default", name = "US Store (USD)", locale = "en_US", currencyCode = "USD", currencySymbol = "$", rateBps = 10000i64, isDefault = true, active = true } ::
        { id = 2i64, code = "eu",      name = "EU Store (EUR)", locale = "de_DE", currencyCode = "EUR", currencySymbol = "€", rateBps = 9200i64,  isDefault = false, active = true } ::
        { id = 3i64, code = "uk",      name = "UK Store (GBP)", locale = "en_GB", currencyCode = "GBP", currencySymbol = "£", rateBps = 7900i64,  isDefault = false, active = true } ::
        Nil

    pub def defaultCustomerGroups(): List[CustomerGroup] =
        { id = 1i64, code = "general",   name = "General",   taxExempt = false, defaultDiscPct = 0 } ::
        { id = 2i64, code = "wholesale", name = "Wholesale", taxExempt = true,  defaultDiscPct = 15 } ::
        { id = 3i64, code = "vip",       name = "VIP Club",  taxExempt = false, defaultDiscPct = 10 } ::
        Nil

    ///
    /// Converts base-currency cents into a store view's currency using integer basis points (`rateBps / 10000`).
    ///
    pub def convertCurrencyCents(baseCents: Int64, rateBps: Int64): Int64 =
        if (rateBps <= 0i64 or rateBps == 10000i64) baseCents
        else (baseCents * rateBps + 5000i64) / 10000i64

    ///
    /// Applies matching active Catalog Price Rules (ordered by ascending `priority`) to a product's base price.
    ///
    pub def applyCatalogPriceRules(
        basePriceCents: Int64,
        category: String,
        customerGroupId: Option[Int64],
        rules: List[CatalogPriceRule]
    ): Int64 = {
        let matching = rules
            |> List.filter(r -> r#active)
            |> List.filter(r -> match r#category {
                case None    => true
                case Some(c) => String.toLowerCase(c) == String.toLowerCase(category)
            })
            |> List.filter(r -> match r#customerGroupId {
                case None      => true
                case Some(gid) => customerGroupId == Some(gid)
            })
            |> List.sortWith((a, b) -> a#priority <=> b#priority);
        List.foldLeft((price, r) -> {
            let next = match r#discountKind {
                case "percent" =>
                    let pct = Int64.min(95i64, Int64.max(0i64, r#discountValue));
                    price - ((price * pct) / 100i64)
                case "fixed" =>
                    price - Int64.max(0i64, r#discountValue)
                case _ => price
            };
            Int64.max(1i64, next)
        }, basePriceCents, matching)
    }

    ///
    /// Resolves the lowest applicable Commerce Tier Price for `(productId, qty, customerGroupId)`
    /// compared against the already-computed effective catalog price.
    ///
    pub def resolveTierUnitPrice(
        effectivePriceCents: Int64,
        qty: Int32,
        customerGroupId: Option[Int64],
        tierPrices: List[TierPrice]
    ): Int64 = {
        let applicable = tierPrices
            |> List.filter(tp -> qty >= tp#minQty)
            |> List.filter(tp -> match tp#customerGroupId {
                case None      => true
                case Some(gid) => customerGroupId == Some(gid)
            });
        List.foldLeft((best, tp) -> Int64.min(best, tp#unitPriceCents), effectivePriceCents, applicable)
    }

    ///
    /// Resolves Commerce Table-Rate Shipping matrix by destination (`country`, `stateRegion`) and
    /// weight (grams) or subtotal (cents), preferring most-specific destination matches.
    ///
    pub def resolveTableRateShipping(
        subtotalCents: Int64,
        totalWeightGrams: Int64,
        country: String,
        stateRegion: String,
        rules: List[TableRateRule]
    ): Option[Int64] = {
        let normC = String.toLowerCase(String.trim(country));
        let normR = String.toUpperCase(String.trim(stateRegion));
        let matchesCond = r -> {
            let metric = if (r#conditionType == "weight") totalWeightGrams else subtotalCents;
            let geMin = metric >= r#minCondition;
            let leMax = match r#maxCondition {
                case None    => true
                case Some(m) => metric <= m
            };
            geMin and leMax
        };
        let active = rules |> List.filter(r -> r#active and matchesCond(r));
        let exact = List.find(r ->
            String.toLowerCase(String.trim(r#country)) == normC and
            String.toUpperCase(String.trim(r#stateRegion)) == normR and
            not String.isEmpty(normR)
        , active);
        match exact {
            case Some(r) => Some(r#priceCents)
            case None =>
                let byCountry = List.find(r ->
                    String.toLowerCase(String.trim(r#country)) == normC and
                    (String.trim(r#stateRegion) == "*" or String.isEmpty(String.trim(r#stateRegion)))
                , active);
                match byCountry {
                    case Some(r) => Some(r#priceCents)
                    case None =>
                        List.find(r -> String.trim(r#country) == "*", active)
                            |> Option.map(r -> r#priceCents)
                }
        }
    }

    ///
    /// Resolves tax basis points adjusted for Commerce Product Tax Class (`taxable`, `reduced`, `exempt`)
    /// and Customer Group tax-exemption (e.g. Wholesale resale certificate).
    ///
    pub def adjustTaxBpsForClassAndGroup(
        baseTaxRateBps: Int64,
        taxClass: String,
        groupTaxExempt: Bool
    ): Int64 =
        if (groupTaxExempt) 0i64
        else match String.toLowerCase(String.trim(taxClass)) {
            case "exempt"  => 0i64
            case "none"    => 0i64
            case "reduced" => baseTaxRateBps / 2i64
            case _         => baseTaxRateBps
        }

}
