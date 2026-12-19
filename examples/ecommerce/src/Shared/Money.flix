pub mod Shared.Money {

    pub def defaultCategories(): List[(String, String, String)] =
        ("audio",       "Audio & Cables",     "Studio headphones, USB-C DACs, in-ear monitors, and braided cables.") ::
        ("keyboards",   "Keyboards & Input",  "CNC aluminum mechanical keyboards, hot-swap switches, and macro pads.") ::
        ("displays",    "Desk & Power",       "GaN wall chargers, Thunderbolt 4 docks, and desktop power stations.") ::
        ("accessories", "Accessories",        "OLED power meters, anodized laptop stands, and precision desk tools.") ::
        Nil

    pub def categories(): List[(String, String)] =
        List.map(match (s, n, _) -> (s, n), defaultCategories())

    pub def currencies(): List[(String, String, String)] =
        ("USD", "$",   "US Dollar ($)") ::
        ("EUR", "€",   "Euro (€)") ::
        ("GBP", "£",   "British Pound (£)") ::
        ("CAD", "CA$", "Canadian Dollar (CA$)") ::
        ("AUD", "A$",  "Australian Dollar (A$)") ::
        ("INR", "₹",   "Indian Rupee (₹)") ::
        Nil

    pub def currencySymbolFor(code: String): String =
        match String.toUpperCase(String.trim(code)) {
            case "EUR" => "€"
            case "GBP" => "£"
            case "CAD" => "CA$"
            case "AUD" => "A$"
            case "INR" => "₹"
            case _     => "$"
        }

    pub def paymentModes(): List[(String, String)] =
        ("sandbox",  "Instant Sandbox Gateway (Test cards & declines)") ::
        ("stripe",   "Stripe (STRIPE_SECRET_KEY)") ::
        ("razorpay", "Razorpay (RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET)") ::
        ("custom",   "Generic HTTP / Custom Gateway (PAYMENT_API_BASE_URL)") ::
        ("manual",   "Manual / Bank Transfer / Cash on Delivery") ::
        Nil

    pub def productStatuses(): List[String] =
        "active" :: "draft" :: "archived" :: Nil

    ///
    /// Legacy-compatible fulfillment pipeline stages (plus standard canonical statuses).
    ///
    pub def orderStatuses(): List[String] =
        "paid" :: "processing" :: "shipped" :: "delivered" :: Nil

    pub def financialStatuses(): List[String] =
        "pending" :: "authorized" :: "paid" :: "partially_refunded" :: "refunded" :: "voided" :: Nil

    pub def fulfillmentStatuses(): List[String] =
        "unfulfilled" :: "in_progress" :: "partially_fulfilled" :: "fulfilled" :: "cancelled" :: Nil

    pub def returnStatuses(): List[String] =
        "requested" :: "approved" :: "rejected" :: "refunded" :: Nil

    pub def restockTypes(): List[(String, String)] =
        ("no_restock", "Do not restock inventory") ::
        ("cancel",     "Cancel unfulfilled items (restock)") ::
        ("return",     "Returned items (restock to shelf)") ::
        Nil

    pub def shippingMethods(): List[(String, String, Int64, String)] =
        ("standard", "Standard Ground",   800i64,  "3-5 business days (Free $75+)") ::
        ("express",  "Express 2-Day Air", 1800i64, "2 business days") ::
        ("pickup",   "Local Pickup",      0i64,    "Ready in 2 hours · Store HQ") ::
        Nil

    pub def shippingRateCents(methodCode: String, discountedSubtotalCents: Int64, hasFreeShipPromo: Bool, freeThresholdCents: Int64): Int64 =
        match methodCode {
            case "pickup"  => 0i64
            case "express" => 1800i64
            case _ =>
                if (discountedSubtotalCents <= 0i64 or hasFreeShipPromo or discountedSubtotalCents >= freeThresholdCents)
                    0i64
                else
                    800i64
        }

    ///
    /// Pure region/country tax rate in basis points (e.g. 825 = 8.25%).
    /// Used as fallback when custom DB `tax_rules` are not passed.
    ///
    pub def taxRateBps(country: String, stateRegion: String): Int64 = {
        let c = String.toUpperCase(String.trim(country));
        let r = String.toUpperCase(String.trim(stateRegion));
        if (c == "UNITED STATES" or c == "US" or c == "USA") {
            match r {
                case "OR" => 0i64
                case "CA" => 825i64
                case "NY" => 888i64
                case "WA" => 650i64
                case "TX" => 625i64
                case ""   => 0i64
                case _    => 500i64
            }
        } else if (c == "UNITED KINGDOM" or c == "UK" or c == "GB") {
            if (String.isEmpty(r)) 0i64 else 2000i64
        } else if (c == "DENMARK" or c == "DK") {
            2500i64
        } else if (c == "GERMANY" or c == "DE" or c == "FRANCE" or c == "FR") {
            1900i64
        } else {
            0i64
        }
    }

    pub def calculateTaxFromBps(rateBps: Int64, taxableCents: Int64): Int64 =
        if (taxableCents <= 0i64 or rateBps <= 0i64) 0i64
        else (taxableCents * rateBps + 5000i64) / 10000i64

    pub def calculateTaxCents(country: String, stateRegion: String, taxableCents: Int64): Int64 =
        calculateTaxFromBps(taxRateBps(country, stateRegion), taxableCents)

    pub def discountKinds(): List[(String, String)] =
        ("percentage",    "Percentage off") ::
        ("fixed_amount",  "Fixed amount off") ::
        ("free_shipping", "Free shipping") ::
        Nil

    pub def carriers(): List[String] =
        "UPS" :: "USPS" :: "FedEx" :: "DHL" :: "Local Courier" :: Nil

    pub def webhookTopics(): List[String] =
        "orders/create" ::
        "orders/paid" ::
        "orders/fulfilled" ::
        "orders/cancelled" ::
        "refunds/create" ::
        "returns/requested" ::
        "products/create" ::
        "products/update" ::
        "inventory/update" ::
        Nil

    ///
    /// Formats integer cents into currency display string with custom symbol (e.g. `"€"`, `19900i64` -> `"€199.00"`).
    ///
    pub def formatCentsIn(symbol: String, cents: Int64): String = {
        let neg = cents < 0i64;
        let abs = if (neg) 0i64 - cents else cents;
        let dollars = abs / 100i64;
        let rem = Int64.modulo(abs, 100i64);
        let padRem = if (rem < 10i64) "0${rem}" else "${rem}";
        let sign = if (neg) "-" else "";
        "${sign}${symbol}${dollars}.${padRem}"
    }

    ///
    /// Formats integer cents into USD display string (e.g. `19900i64` -> `"$199.00"`).
    ///
    pub def formatCents(cents: Int64): String =
        formatCentsIn("$", cents)

    ///
    /// Formats basis points into readable percent (e.g. `825i64` -> `"8.25%"`).
    ///
    pub def formatBps(bps: Int64): String = {
        let whole = bps / 100i64;
        let frac = Int64.modulo(bps, 100i64);
        let padFrac = if (frac < 10i64) "0${frac}" else "${frac}";
        "${whole}.${padFrac}%"
    }

    ///
    /// Converts a display name into a URL-safe lowercase slug.
    ///
    pub def slugify(raw: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let lower = String.toLowerCase(String.trim(raw));
        let len = String.length(lower);
        def loop(i: Int32, lastDash: Bool): Unit \ {Read[rc], Write[rc]} = {
            if (i >= len) ()
            else {
                let c = String.charAt(i, lower);
                if (Char.isLetterOrDigit(c)) {
                    StringBuilder.append(c, sb);
                    loop(i + 1, false)
                } else if (not lastDash and StringBuilder.length(sb) > 0) {
                    StringBuilder.append('-', sb);
                    loop(i + 1, true)
                } else {
                    loop(i + 1, lastDash)
                }
            }
        };
        loop(0, false);
        let res = StringBuilder.toString(sb);
        match String.stripSuffix({substr = "-"}, res) {
            case Some(trimmed) => trimmed
            case None          => res
        }
    }

    pub def parseTags(raw: String): List[String] =
        String.splitOn({substr = ","}, raw)
            |> List.map(String.trim)
            |> List.filter(s -> not String.isEmpty(s))

}
