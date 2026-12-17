pub mod Support.Fixtures {
    use Shared.Domain.{
        CmsPage, Collection, GiftCard, Product, ProductVariant, PromoCode, User
    }
    use weft::Weft.Body
    use weft::Weft.Crypto
    use weft::Weft.Random

    pub def testSecret(): String = "test-session-secret-0123456789-abcdef"
    pub def testPaymentWebhookSecret(): String = "whsec_test_payment_secret_0123456789"
    pub def testBaseUrl(): String = "https://shop.example.com"

    pub def defaultStaticAssets(): Map[String, Vector[Int8]] =
        Map#{
            "styles.css"     => Body.utf8Bytes("body { margin: 0; font-family: sans-serif; background: #f6f4ef; }"),
            "brand-mark.svg" => Body.utf8Bytes("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
        }

    pub def pureSeedProducts(): List[Product] =
        {
            id = 1i64, sku = "COF-ETH-01", slug = "ethiopia-yirgacheffe",
            name = "Ethiopia Yirgacheffe Washed", category = "coffee",
            vendor = "Weft Roasters", status = "active", tags = "single-origin,washed,pour-over",
            description = "Floral jasmine, bergamot zest, and white peach notes.",
            metaTitle = "Ethiopia Yirgacheffe Washed", metaDescription = "Floral jasmine pour-over lot.",
            priceCents = 2200i64, compareAtPriceCents = None, stock = 24,
            hasImage = false, imageKey = None, defaultVariantId = 1i64, variantCount = 2
        } ::
        {
            id = 2i64, sku = "COF-COL-02", slug = "colombia-huila-pink-bourbon",
            name = "Colombia Huila Pink Bourbon", category = "coffee",
            vendor = "Weft Roasters", status = "active", tags = "single-origin,seasonal",
            description = "Silky blood orange and panela sweetness.",
            metaTitle = "Colombia Huila Pink Bourbon", metaDescription = "Silky blood orange single-origin.",
            priceCents = 2400i64, compareAtPriceCents = Some(2800i64), stock = 18,
            hasImage = false, imageKey = None, defaultVariantId = 3i64, variantCount = 1
        } ::
        {
            id = 3i64, sku = "GRD-BUR-01", slug = "precision-flat-burr-grinder",
            name = "Precision 64mm Flat Burr Grinder", category = "grinders",
            vendor = "Atelier Millworks", status = "active", tags = "hardware,espresso",
            description = "Low-retention single-dose electric grinder.",
            metaTitle = "Precision 64mm Flat Burr Grinder", metaDescription = "Single-dose flat burr grinder.",
            priceCents = 34900i64, compareAtPriceCents = Some(38900i64), stock = 4,
            hasImage = false, imageKey = None, defaultVariantId = 4i64, variantCount = 1
        } ::
        {
            id = 9i64, sku = "ACC-SCL-01", slug = "barista-flow-scale",
            name = "Barista Flow-Rate Digital Scale", category = "accessories",
            vendor = "Kuro Studio", status = "active", tags = "hardware,espresso,pour-over,scale",
            description = "0.1g resolution waterproof scale with real-time pour rate indicator.",
            metaTitle = "Barista Flow-Rate Digital Scale", metaDescription = "Precision coffee scale.",
            priceCents = 6400i64, compareAtPriceCents = None, stock = 15,
            hasImage = false, imageKey = None, defaultVariantId = 9i64, variantCount = 1
        } ::
        {
            id = 11i64, sku = "DIG-BREW-01", slug = "master-dial-in-handbook",
            name = "Master Dial-In Brewing Handbook (Digital)", category = "brewers",
            vendor = "Weft Roasters", status = "active", tags = "digital,downloadable,guide,pour-over,espresso",
            description = "Instant downloadable digital guide covering water chemistry, extraction yield charts, and 24 pour-over & espresso recipes.",
            metaTitle = "Master Dial-In Brewing Handbook (Digital Download)", metaDescription = "Downloadable coffee extraction & brewing handbook.",
            priceCents = 1400i64, compareAtPriceCents = None, stock = 999,
            hasImage = false, imageKey = None, defaultVariantId = 11i64, variantCount = 1
        } ::
        {
            id = 12i64, sku = "BND-START-01", slug = "home-barista-starter-bundle",
            name = "Home Barista Starter Bundle", category = "brewers",
            vendor = "Weft Roasters", status = "active", tags = "bundle,pour-over,gift",
            description = "Configurable starter bundle with a ceramic pour-over dripper and your choice of coffee lot.",
            metaTitle = "Home Barista Starter Bundle", metaDescription = "Build-your-own coffee starter bundle.",
            priceCents = 4900i64, compareAtPriceCents = Some(5600i64), stock = 20,
            hasImage = false, imageKey = None, defaultVariantId = 12i64, variantCount = 1
        } ::
        {
            id = 13i64, sku = "GRP-FLIGHT-01", slug = "tasting-flight-grouped",
            name = "Roaster's Tasting Flight (Grouped)", category = "coffee",
            vendor = "Weft Roasters", status = "active", tags = "grouped,coffee,flight",
            description = "Pick individual bag quantities across our signature single-origin & espresso lots in one step.",
            metaTitle = "Roaster's Tasting Flight", metaDescription = "Grouped coffee tasting flight.",
            priceCents = 1950i64, compareAtPriceCents = None, stock = 25,
            hasImage = false, imageKey = None, defaultVariantId = 13i64, variantCount = 1
        } ::
        Nil

    pub def pureSeedVariants(): List[ProductVariant] =
        {
            id = 1i64, productId = 1i64, title = "250g / Whole Bean", sku = "COF-ETH-01",
            option1 = "250g", option2 = "Whole Bean", priceCents = 2200i64,
            compareAtPriceCents = None, costCents = 1100i64, stock = 24, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        {
            id = 2i64, productId = 1i64, title = "1kg / Whole Bean", sku = "COF-ETH-01-1KG",
            option1 = "1kg", option2 = "Whole Bean", priceCents = 7200i64,
            compareAtPriceCents = None, costCents = 3600i64, stock = 8, committed = 0,
            trackInventory = true, weightGrams = 1000, position = 2
        } ::
        {
            id = 3i64, productId = 2i64, title = "250g / Whole Bean", sku = "COF-COL-02",
            option1 = "250g", option2 = "Whole Bean", priceCents = 2400i64,
            compareAtPriceCents = Some(2800i64), costCents = 1200i64, stock = 18, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        {
            id = 4i64, productId = 3i64, title = "Obsidian Matte", sku = "GRD-BUR-01",
            option1 = "Obsidian Matte", option2 = "", priceCents = 34900i64,
            compareAtPriceCents = Some(38900i64), costCents = 18000i64, stock = 4, committed = 0,
            trackInventory = true, weightGrams = 3200, position = 1
        } ::
        {
            id = 9i64, productId = 9i64, title = "Standard", sku = "ACC-SCL-01",
            option1 = "Standard", option2 = "", priceCents = 6400i64,
            compareAtPriceCents = None, costCents = 3200i64, stock = 15, committed = 0,
            trackInventory = true, weightGrams = 420, position = 1
        } ::
        {
            id = 11i64, productId = 11i64, title = "Instant Digital Download", sku = "DIG-BREW-01",
            option1 = "Digital", option2 = "", priceCents = 1400i64,
            compareAtPriceCents = None, costCents = 0i64, stock = 999, committed = 0,
            trackInventory = false, weightGrams = 0, position = 1
        } ::
        {
            id = 12i64, productId = 12i64, title = "Starter Bundle Base", sku = "BND-START-01",
            option1 = "Base", option2 = "", priceCents = 4900i64,
            compareAtPriceCents = Some(5600i64), costCents = 2400i64, stock = 20, committed = 0,
            trackInventory = true, weightGrams = 700, position = 1
        } ::
        {
            id = 13i64, productId = 13i64, title = "Grouped Set", sku = "GRP-FLIGHT-01",
            option1 = "Grouped", option2 = "", priceCents = 1950i64,
            compareAtPriceCents = None, costCents = 950i64, stock = 25, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        Nil

    pub def pureSeedCollections(): List[Collection] =
        {
            id = 1i64, handle = "single-origin", title = "Single-Origin Lots",
            description = "Automated single-origin lots.", collectionType = "smart",
            ruleField = Some("tag"), ruleValue = Some("single-origin"), productCount = 2
        } ::
        {
            id = 2i64, handle = "on-sale", title = "Seasonal Offers",
            description = "Items with compare-at sale pricing.", collectionType = "smart",
            ruleField = Some("on_sale"), ruleValue = Some("true"), productCount = 2
        } ::
        {
            id = 3i64, handle = "under-40", title = "Under $40",
            description = "Items under $40.", collectionType = "smart",
            ruleField = Some("price_under"), ruleValue = Some("4000"), productCount = 2
        } ::
        Nil

    pub def pureSeedPages(): List[CmsPage] =
        {
            id = 1i64, handle = "our-story", title = "Our Sourcing & Quality Ethos",
            body = "Small-batch direct-trade goods dispatched fresh.",
            published = true, updatedAt = "2026-01-01"
        } ::
        {
            id = 2i64, handle = "secret-draft", title = "Unpublished Preview",
            body = "Not yet public.", published = false, updatedAt = "2026-01-01"
        } ::
        Nil

    pub def pureSeedPromos(): List[PromoCode] =
        {
            code = "WELCOME10", kind = "percentage", valueCents = 0i64, percentOff = 10,
            freeShip = false, minSubtotalCents = 0i64, usageLimit = None, usageCount = 0,
            expiresAt = None, automatic = false, active = true, description = "10% off your order"
        } ::
        {
            code = "FREESHIP", kind = "free_shipping", valueCents = 0i64, percentOff = 0,
            freeShip = true, minSubtotalCents = 0i64, usageLimit = None, usageCount = 0,
            expiresAt = None, automatic = false, active = true, description = "Complimentary shipping"
        } ::
        {
            code = "SAVE15", kind = "fixed_amount", valueCents = 1500i64, percentOff = 0,
            freeShip = false, minSubtotalCents = 6000i64, usageLimit = Some(100), usageCount = 0,
            expiresAt = None, automatic = false, active = true, description = "$15 off orders $60+"
        } ::
        Nil

    pub def pureSeedGiftCards(): List[GiftCard] =
        {
            id = 1i64, code = "GIFT-WR-5000", initialCents = 5000i64, balanceCents = 5000i64,
            recipientEmail = "ada@example.com", note = "Enjoy fresh items!", active = true, createdAt = "2026-01-01"
        } ::
        Nil

    pub def pureSeedUsers(): List[User] \ Random = {
        let custHash = Crypto.hashPasswordWithIterations(1000, "coffee123");
        let adminHash = Crypto.hashPasswordWithIterations(1000, "admin123");
        {
            id = 1i64, email = "ada@example.com", name = "Ada Lovelace", passwordHash = custHash,
            role = "customer", phone = "", tags = "pour-over", marketingOptIn = true,
            notes = "Prefers washed light roasts.", createdAt = "2026-01-01"
        } ::
        {
            id = 2i64, email = "admin@weftroasters.com", name = "Store Admin", passwordHash = adminHash,
            role = "admin", phone = "", tags = "staff", marketingOptIn = false,
            notes = "", createdAt = "2026-01-01"
        } ::
        Nil
    }

    pub def pureCatalogLookup(vid: Int64): Option[(Int64, String, String, String, String, Int64, Int32)] =
        match List.find(v -> v#id == vid, pureSeedVariants()) {
            case None => None
            case Some(v) =>
                List.find(p -> p#id == v#productId, pureSeedProducts())
                    |> Option.map(p -> (p#id, v#title, v#sku, p#slug, p#name, v#priceCents, v#stock))
        }

}
