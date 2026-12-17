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
            "styles.css"     => Body.utf8Bytes("body { margin: 0; font-family: sans-serif; background: #f4f6f9; }"),
            "brand-mark.svg" => Body.utf8Bytes("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
        }

    pub def pureSeedProducts(): List[Product] =
        {
            id = 1i64, sku = "AUD-DAC-01", slug = "pulse-usbc-dac-amp",
            name = "Pulse USB-C DAC & Headphone Amp", category = "audio",
            vendor = "Weft Electronics", status = "active", tags = "flagship-audio,usbc,dac,studio",
            description = "32-bit / 384kHz portable USB-C DAC and balanced headphone amplifier.",
            metaTitle = "Pulse USB-C DAC & Headphone Amp", metaDescription = "Portable 32-bit USB-C DAC amp.",
            priceCents = 2200i64, compareAtPriceCents = None, stock = 24,
            hasImage = false, imageKey = None, defaultVariantId = 1i64, variantCount = 2
        } ::
        {
            id = 2i64, sku = "AUD-IEM-02", slug = "nova-studio-in-ear-monitors",
            name = "Nova Studio In-Ear Monitors", category = "audio",
            vendor = "Weft Electronics", status = "active", tags = "flagship-audio,iem,studio",
            description = "Dual-driver reference in-ear monitors tuned for flat studio clarity.",
            metaTitle = "Nova Studio In-Ear Monitors", metaDescription = "Studio reference in-ear monitors.",
            priceCents = 2400i64, compareAtPriceCents = Some(2800i64), stock = 18,
            hasImage = false, imageKey = None, defaultVariantId = 3i64, variantCount = 1
        } ::
        {
            id = 3i64, sku = "KBD-CNC-01", slug = "apex-75-mechanical-keyboard",
            name = "Apex 75% CNC Mechanical Keyboard", category = "keyboards",
            vendor = "Monolith Labs", status = "active", tags = "hardware,keyboard,qmk",
            description = "Gasket-mounted CNC aluminum 75% mechanical keyboard with QMK/VIA firmware.",
            metaTitle = "Apex 75% CNC Mechanical Keyboard", metaDescription = "CNC aluminum mechanical keyboard.",
            priceCents = 34900i64, compareAtPriceCents = Some(38900i64), stock = 4,
            hasImage = false, imageKey = None, defaultVariantId = 4i64, variantCount = 1
        } ::
        {
            id = 9i64, sku = "ACC-PWR-01", slug = "oled-usbc-power-meter",
            name = "OLED USB-C Power Meter & Tester", category = "accessories",
            vendor = "VoltWorks", status = "active", tags = "hardware,usb-c,charger,tester",
            description = "Real-time voltage, amperage, and wattage OLED analyzer up to 240W.",
            metaTitle = "OLED USB-C Power Meter & Tester", metaDescription = "Precision USB-C power meter.",
            priceCents = 6400i64, compareAtPriceCents = None, stock = 15,
            hasImage = false, imageKey = None, defaultVariantId = 9i64, variantCount = 1
        } ::
        {
            id = 11i64, sku = "DIG-DSP-01", slug = "qmk-firmware-dsp-manual",
            name = "QMK Firmware & Audio DSP Manual (Digital)", category = "displays",
            vendor = "Weft Electronics", status = "active", tags = "digital,downloadable,guide,firmware,audio",
            description = "Instant downloadable engineering manual covering QMK keymap flashing, parametric EQ profiles, and USB-C PD diagnostics.",
            metaTitle = "QMK Firmware & Audio DSP Manual (Digital Download)", metaDescription = "Downloadable QMK firmware & audio DSP manual.",
            priceCents = 1400i64, compareAtPriceCents = None, stock = 999,
            hasImage = false, imageKey = None, defaultVariantId = 11i64, variantCount = 1
        } ::
        {
            id = 12i64, sku = "BND-DESK-01", slug = "creator-desk-starter-bundle",
            name = "Creator Desk Starter Bundle", category = "displays",
            vendor = "Weft Electronics", status = "active", tags = "bundle,charger,gift",
            description = "Configurable workspace bundle with a 65W compact GaN charger and your choice of audio module.",
            metaTitle = "Creator Desk Starter Bundle", metaDescription = "Build-your-own creator desk electronics bundle.",
            priceCents = 4900i64, compareAtPriceCents = Some(5600i64), stock = 20,
            hasImage = false, imageKey = None, defaultVariantId = 12i64, variantCount = 1
        } ::
        {
            id = 13i64, sku = "GRP-AUD-01", slug = "studio-audio-essentials-grouped",
            name = "Studio Audio Essentials Pack (Grouped)", category = "audio",
            vendor = "Weft Electronics", status = "active", tags = "grouped,audio,studio",
            description = "Pick individual quantities across our flagship DAC, in-ear monitors, and OFC cables in one step.",
            metaTitle = "Studio Audio Essentials Pack", metaDescription = "Grouped studio audio hardware set.",
            priceCents = 1950i64, compareAtPriceCents = None, stock = 25,
            hasImage = false, imageKey = None, defaultVariantId = 13i64, variantCount = 1
        } ::
        Nil

    pub def pureSeedVariants(): List[ProductVariant] =
        {
            id = 1i64, productId = 1i64, title = "USB-C / Matte Black", sku = "AUD-DAC-01",
            option1 = "USB-C", option2 = "Matte Black", priceCents = 2200i64,
            compareAtPriceCents = None, costCents = 1100i64, stock = 24, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        {
            id = 2i64, productId = 1i64, title = "Pro 2m Studio Kit", sku = "AUD-DAC-01-PRO",
            option1 = "Pro Kit", option2 = "Matte Black", priceCents = 7200i64,
            compareAtPriceCents = None, costCents = 3600i64, stock = 8, committed = 0,
            trackInventory = true, weightGrams = 1000, position = 2
        } ::
        {
            id = 3i64, productId = 2i64, title = "USB-C / Matte Black", sku = "AUD-IEM-02",
            option1 = "USB-C", option2 = "Matte Black", priceCents = 2400i64,
            compareAtPriceCents = Some(2800i64), costCents = 1200i64, stock = 18, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        {
            id = 4i64, productId = 3i64, title = "Space Gray", sku = "KBD-CNC-01",
            option1 = "Space Gray", option2 = "", priceCents = 34900i64,
            compareAtPriceCents = Some(38900i64), costCents = 18000i64, stock = 4, committed = 0,
            trackInventory = true, weightGrams = 3200, position = 1
        } ::
        {
            id = 9i64, productId = 9i64, title = "Standard", sku = "ACC-PWR-01",
            option1 = "Standard", option2 = "", priceCents = 6400i64,
            compareAtPriceCents = None, costCents = 3200i64, stock = 15, committed = 0,
            trackInventory = true, weightGrams = 420, position = 1
        } ::
        {
            id = 11i64, productId = 11i64, title = "Instant Digital Download", sku = "DIG-DSP-01",
            option1 = "Digital", option2 = "", priceCents = 1400i64,
            compareAtPriceCents = None, costCents = 0i64, stock = 999, committed = 0,
            trackInventory = false, weightGrams = 0, position = 1
        } ::
        {
            id = 12i64, productId = 12i64, title = "Starter Bundle Base", sku = "BND-DESK-01",
            option1 = "Base", option2 = "", priceCents = 4900i64,
            compareAtPriceCents = Some(5600i64), costCents = 2400i64, stock = 20, committed = 0,
            trackInventory = true, weightGrams = 700, position = 1
        } ::
        {
            id = 13i64, productId = 13i64, title = "Grouped Set", sku = "GRP-AUD-01",
            option1 = "Grouped", option2 = "", priceCents = 1950i64,
            compareAtPriceCents = None, costCents = 950i64, stock = 25, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        } ::
        Nil

    pub def pureSeedCollections(): List[Collection] =
        {
            id = 1i64, handle = "flagship-audio", title = "Flagship Audio",
            description = "Automated flagship audio gear.", collectionType = "smart",
            ruleField = Some("tag"), ruleValue = Some("flagship-audio"), productCount = 2
        } ::
        {
            id = 2i64, handle = "on-sale", title = "Seasonal Deals",
            description = "Items with compare-at sale pricing.", collectionType = "smart",
            ruleField = Some("on_sale"), ruleValue = Some("true"), productCount = 2
        } ::
        {
            id = 3i64, handle = "under-40", title = "Tech Under $40",
            description = "Items under $40.", collectionType = "smart",
            ruleField = Some("price_under"), ruleValue = Some("4000"), productCount = 2
        } ::
        Nil

    pub def pureSeedPages(): List[CmsPage] =
        {
            id = 1i64, handle = "our-story", title = "Our Engineering & Quality Ethos",
            body = "Repairable open-firmware electronics QA bench-tested before dispatch.",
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
            id = 1i64, code = "GIFT-WE-5000", initialCents = 5000i64, balanceCents = 5000i64,
            recipientEmail = "ada@example.com", note = "Upgrade your desk setup!", active = true, createdAt = "2026-01-01"
        } ::
        Nil

    pub def pureSeedUsers(): List[User] \ Random = {
        let custHash = Crypto.hashPasswordWithIterations(1000, "tech123");
        let adminHash = Crypto.hashPasswordWithIterations(1000, "admin123");
        {
            id = 1i64, email = "ada@example.com", name = "Ada Lovelace", passwordHash = custHash,
            role = "customer", phone = "", tags = "audio", marketingOptIn = true,
            notes = "Prefers tactile mechanical switches.", createdAt = "2026-01-01"
        } ::
        {
            id = 2i64, email = "admin@weftelectronics.com", name = "Store Admin", passwordHash = adminHash,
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
