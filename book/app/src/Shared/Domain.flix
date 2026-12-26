pub mod Shared.Domain {
    use weft::Weft.Codec

    // ANCHOR: domain_types
    pub type alias Product = {
        id         = Int64,
        slug       = String,
        title      = String,
        priceCents = Int64,
        stock      = Int32,
        active     = Bool
    }

    pub type alias ProductInput = {
        slug       = String,
        title      = String,
        priceCents = Int64,
        stock      = Int32
    }

    pub type alias User = {
        id           = Int64,
        email        = String,
        name         = String,
        passwordHash = String,
        role         = String
    }

    pub type alias Order = {
        id                = Int64,
        orderNumber       = String,
        customerEmail     = String,
        productId         = Int64,
        quantity          = Int32,
        subtotalCents     = Int64,
        discountCents     = Int64,
        totalCents        = Int64,
        financialStatus   = String,
        fulfillmentStatus = String,
        gatewayRef        = String,
        trackingNumber    = String,
        idempotencyKey    = String
    }
    // ANCHOR_END: domain_types

    pub type alias SetupInput = {
        storeName = String,
        email     = String,
        password  = String
    }

    pub type alias CheckoutInput = {
        customerEmail  = String,
        productId      = Int64,
        quantity       = Int32,
        promoCode      = String,
        paymentToken   = String,
        idempotencyKey = String
    }

    pub type alias TokenRequest = {
        email    = String,
        password = String
    }

    pub type alias TokenResponse = {
        token     = String,
        tokenType = String,
        expiresIn = Int64
    }

    pub type alias FulfillInput = {
        carrier        = String,
        trackingNumber = String
    }

    pub type alias PricingSummary = {
        subtotalCents = Int64,
        discountCents = Int64,
        totalCents    = Int64
    }

    // ANCHOR: pricing_engine
    /// Pure pricing engine: 10% volume discount for 3+ units, plus optional WELCOME10 (-10%).
    pub def computeTotals(unitPriceCents: Int64, quantity: Int32, promoCode: String): PricingSummary = {
        let qty64 = Int32.toInt64(Int32.max(0, quantity));
        let rawSubtotal = unitPriceCents * qty64;
        let volumeDiscount = if (quantity >= 3) (rawSubtotal * 10i64) / 100i64 else 0i64;
        let afterVolume = rawSubtotal - volumeDiscount;
        let normPromo = String.toUpperCase(String.trim(promoCode));
        let promoDiscount = if (normPromo == "WELCOME10") (afterVolume * 10i64) / 100i64 else 0i64;
        let totalDiscount = volumeDiscount + promoDiscount;
        {
            subtotalCents = rawSubtotal,
            discountCents = totalDiscount,
            totalCents    = Int64.max(0i64, rawSubtotal - totalDiscount)
        }
    }
    // ANCHOR_END: pricing_engine

    pub def formatUsd(cents: Int64): String = {
        let sign = if (cents < 0i64) "-" else "";
        let abs = Int64.abs(cents);
        let dollars = abs / 100i64;
        let rem = abs `Int64.modulo` 100i64;
        let pad = if (rem < 10i64) "0${rem}" else "${rem}";
        "${sign}$${dollars}.${pad}"
    }

    // =========================================================================
    // Unified Codecs (JSON + HTML Forms + OpenAPI 3.1 + ContractFuzz)
    // =========================================================================

    // ANCHOR: product_codecs
    pub def productInputCodec(): Codec[ProductInput] =
        Codec.obj("ProductInput", slug -> title -> price -> stock -> {
            slug = slug, title = title, priceCents = price, stock = stock
        })
            |> Codec.reqField("slug", r -> r#slug, Codec.nonEmptyString() |> Codec.maxLength(64))
            |> Codec.reqField("title", r -> r#title, Codec.nonEmptyString() |> Codec.maxLength(120))
            |> Codec.reqField("priceCents", r -> r#priceCents, Codec.int64() |> Codec.minInt64(100i64))
            |> Codec.reqField("stock", r -> r#stock, Codec.int32() |> Codec.minInt(0))
            |> Codec.finish

    pub def productCodec(): Codec[Product] =
        Codec.obj("Product", id -> slug -> title -> price -> stock -> active -> {
            id = id, slug = slug, title = title, priceCents = price, stock = stock, active = active
        })
            |> Codec.reqField("id", r -> r#id, Codec.int64())
            |> Codec.reqField("slug", r -> r#slug, Codec.nonEmptyString())
            |> Codec.reqField("title", r -> r#title, Codec.nonEmptyString())
            |> Codec.reqField("priceCents", r -> r#priceCents, Codec.int64())
            |> Codec.reqField("stock", r -> r#stock, Codec.int32())
            |> Codec.reqField("active", r -> r#active, Codec.bool())
            |> Codec.finish
    // ANCHOR_END: product_codecs

    pub def setupCodec(): Codec[SetupInput] =
        Codec.obj("SetupInput", store -> email -> pw -> {
            storeName = store, email = email, password = pw
        })
            |> Codec.reqField("storeName", r -> r#storeName, Codec.nonEmptyString())
            |> Codec.reqField("email", r -> r#email, Codec.email())
            |> Codec.reqField("password", r -> r#password, Codec.nonEmptyString() |> Codec.minLength(8))
            |> Codec.finish

    pub def checkoutCodec(): Codec[CheckoutInput] =
        Codec.obj("CheckoutInput", email -> pid -> qty -> promoOpt -> tok -> idemOpt -> {
            customerEmail  = email,
            productId      = pid,
            quantity       = qty,
            promoCode      = Option.getWithDefault("", promoOpt),
            paymentToken   = tok,
            idempotencyKey = Option.getWithDefault("", idemOpt)
        })
            |> Codec.reqField("customerEmail", r -> r#customerEmail, Codec.email())
            |> Codec.reqField("productId", r -> r#productId, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("quantity", r -> r#quantity, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(20))
            |> Codec.optField("promoCode", r -> Some(r#promoCode), Codec.string())
            |> Codec.reqField("paymentToken", r -> r#paymentToken, Codec.nonEmptyString())
            |> Codec.optField("idempotencyKey", r -> Some(r#idempotencyKey), Codec.string())
            |> Codec.finish

    pub def tokenRequestCodec(): Codec[TokenRequest] =
        Codec.obj("TokenRequest", email -> pw -> { email = email, password = pw })
            |> Codec.reqField("email", r -> r#email, Codec.email())
            |> Codec.reqField("password", r -> r#password, Codec.nonEmptyString())
            |> Codec.finish

    pub def tokenResponseCodec(): Codec[TokenResponse] =
        Codec.obj("TokenResponse", tok -> typ -> exp -> { token = tok, tokenType = typ, expiresIn = exp })
            |> Codec.reqField("token", r -> r#token, Codec.nonEmptyString())
            |> Codec.reqField("tokenType", r -> r#tokenType, Codec.nonEmptyString())
            |> Codec.reqField("expiresIn", r -> r#expiresIn, Codec.int64())
            |> Codec.finish

    pub def fulfillCodec(): Codec[FulfillInput] =
        Codec.obj("FulfillInput", car -> trk -> { carrier = car, trackingNumber = trk })
            |> Codec.reqField("carrier", r -> r#carrier, Codec.nonEmptyString())
            |> Codec.reqField("trackingNumber", r -> r#trackingNumber, Codec.nonEmptyString())
            |> Codec.finish
}
