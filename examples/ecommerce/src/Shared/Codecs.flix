pub mod Shared.Codecs {
    use Shared.Domain.CheckoutInput
    use Shared.Money
    use weft::Weft.Codec

    // =========================================================================
    // Storefront & Admin FormView Codecs (Unified Form + JSON + OpenAPI)
    // =========================================================================

    pub def checkoutInputCodec(): Codec[CheckoutInput] =
        Codec.obj(
            "CheckoutInput",
            customerEmail -> shippingName -> address -> city -> stateRegion -> postalCode -> country -> shippingMethod -> paymentMethod -> paymentToken -> idempotencyKey -> customerNote -> {
                customerEmail  = Option.getWithDefault("", customerEmail),
                shippingName   = shippingName,
                address        = address,
                city           = city,
                stateRegion    = Option.getWithDefault("", stateRegion),
                postalCode     = postalCode,
                country        = country,
                shippingMethod = Option.getWithDefault("standard", shippingMethod),
                paymentMethod  = Option.getWithDefault("card", paymentMethod),
                paymentToken   = Option.getWithDefault("tok_visa_ok", paymentToken),
                idempotencyKey = idempotencyKey |> Option.filter(s -> not String.isEmpty(String.trim(s))),
                customerNote   = Option.getWithDefault("", customerNote)
            }
        )
            |> Codec.objDescription("Customer contact, shipping address, delivery speed, payment method, and order note")
            |> Codec.optFieldDoc("customer_email", "Contact email (required for guest checkout)", x -> if (String.isEmpty(x#customerEmail)) None else Some(x#customerEmail), Codec.string() |> Codec.maxLength(160))
            |> Codec.reqFieldDoc("shipping_name", "Recipient full name", x -> x#shippingName, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(120))
            |> Codec.reqFieldDoc("address", "Street address", x -> x#address, Codec.nonEmptyString() |> Codec.minLength(4) |> Codec.maxLength(200))
            |> Codec.reqFieldDoc("city", "City", x -> x#city, Codec.nonEmptyString() |> Codec.maxLength(100))
            |> Codec.optFieldDoc("region", "State / Province (used for tax calculation)", x -> if (String.isEmpty(x#stateRegion)) None else Some(x#stateRegion), Codec.string() |> Codec.maxLength(40))
            |> Codec.reqFieldDoc("postal_code", "Postal / ZIP code", x -> x#postalCode, Codec.nonEmptyString() |> Codec.minLength(3) |> Codec.maxLength(24))
            |> Codec.reqFieldDoc("country", "Country", x -> x#country, Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.optFieldDoc("shipping_method", "Shipping method code", x -> Some(x#shippingMethod), Codec.nonEmptyString() |> Codec.maxLength(40))
            |> Codec.optFieldDoc("payment_method", "Payment method (card or manual)", x -> Some(x#paymentMethod), Codec.oneOf("card" :: "manual" :: Nil))
            |> Codec.optFieldDoc("payment_token", "Card payment token (Stripe/sandbox)", x -> if (String.isEmpty(x#paymentToken)) None else Some(x#paymentToken), Codec.string() |> Codec.maxLength(120))
            |> Codec.optFieldDoc("idempotency_key", "Idempotency key preventing duplicate orders", x -> x#idempotencyKey, Codec.string() |> Codec.maxLength(80))
            |> Codec.optFieldDoc("customer_note", "Optional gift message or delivery instructions", x -> if (String.isEmpty(x#customerNote)) None else Some(x#customerNote), Codec.string() |> Codec.maxLength(400))
            |> Codec.finish

    pub type alias ReviewFormInput = {
        authorName = String,
        rating     = Int32,
        title      = String,
        body       = String
    }

    pub def reviewFormCodec(): Codec[ReviewFormInput] =
        Codec.obj(
            "ReviewFormInput",
            authorName -> rating -> title -> body -> {
                authorName = authorName,
                rating     = rating,
                title      = title,
                body       = body
            }
        )
            |> Codec.objDescription("Product review submitted by a shopper")
            |> Codec.reqFieldDoc("author_name", "Display name", r -> r#authorName, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(80))
            |> Codec.reqFieldDoc("rating", "Star rating (1 to 5)", r -> r#rating, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(5))
            |> Codec.reqFieldDoc("title", "Headline", r -> r#title, Codec.nonEmptyString() |> Codec.minLength(3) |> Codec.maxLength(120))
            |> Codec.reqFieldDoc("body", "Review details", r -> r#body, Codec.nonEmptyString() |> Codec.minLength(8) |> Codec.maxLength(1000))
            |> Codec.finish

    pub type alias AddressFormInput = {
        label        = String,
        shippingName = String,
        address      = String,
        city         = String,
        stateRegion  = String,
        postalCode   = String,
        country      = String
    }

    pub def addressFormCodec(): Codec[AddressFormInput] =
        Codec.obj(
            "AddressFormInput",
            label -> shippingName -> address -> city -> stateRegion -> postalCode -> country -> {
                label        = label,
                shippingName = shippingName,
                address      = address,
                city         = city,
                stateRegion  = Option.getWithDefault("", stateRegion),
                postalCode   = postalCode,
                country      = country
            }
        )
            |> Codec.objDescription("Saved customer shipping address")
            |> Codec.reqFieldDoc("label", "Address nickname (e.g. Home, Studio)", a -> a#label, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(40))
            |> Codec.reqFieldDoc("shipping_name", "Recipient full name", a -> a#shippingName, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(120))
            |> Codec.reqFieldDoc("address", "Street address", a -> a#address, Codec.nonEmptyString() |> Codec.minLength(4) |> Codec.maxLength(200))
            |> Codec.reqFieldDoc("city", "City", a -> a#city, Codec.nonEmptyString() |> Codec.maxLength(100))
            |> Codec.optFieldDoc("region", "State / Province", a -> if (String.isEmpty(a#stateRegion)) None else Some(a#stateRegion), Codec.string() |> Codec.maxLength(40))
            |> Codec.reqFieldDoc("postal_code", "Postal code", a -> a#postalCode, Codec.nonEmptyString() |> Codec.minLength(3) |> Codec.maxLength(24))
            |> Codec.reqFieldDoc("country", "Country", a -> a#country, Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.finish

    pub type alias SetupWizardInput = {
        storeName    = String,
        currencyCode = String,
        supportEmail = String,
        adminName    = String,
        adminEmail   = String,
        adminPass    = String
    }

    pub def setupWizardCodec(): Codec[SetupWizardInput] =
        Codec.obj(
            "SetupWizardInput",
            storeName -> currencyCode -> supportEmail -> adminName -> adminEmail -> adminPass -> {
                storeName    = storeName,
                currencyCode = Option.getWithDefault("USD", currencyCode),
                supportEmail = supportEmail,
                adminName    = adminName,
                adminEmail   = adminEmail,
                adminPass    = adminPass
            }
        )
            |> Codec.objDescription("Initial storefront & owner administrator onboarding setup")
            |> Codec.reqFieldDoc("store_name", "Store name", x -> x#storeName, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(80))
            |> Codec.optFieldDoc("currency_code", "Store currency", x -> Some(x#currencyCode), Codec.oneOf("USD" :: "EUR" :: "GBP" :: "CAD" :: "AUD" :: "INR" :: Nil))
            |> Codec.reqFieldDoc("support_email", "Customer support email", x -> x#supportEmail, Codec.email())
            |> Codec.reqFieldDoc("admin_name", "Owner full name", x -> x#adminName, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(80))
            |> Codec.reqFieldDoc("admin_email", "Owner login email", x -> x#adminEmail, Codec.email())
            |> Codec.reqFieldDoc("admin_password", "Owner password (min 8 characters)", x -> x#adminPass, Codec.nonEmptyString() |> Codec.minLength(8) |> Codec.maxLength(128))
            |> Codec.finish

    // =========================================================================
    // Shopify-Style Admin REST API Codecs (Used by Router.implement + Fuzzing)
    // =========================================================================

    pub enum ApiTokenRequest {
        case ApiTokenRequest({
            email    = String,
            password = String
        })
    }

    pub enum ApiTokenResponse {
        case ApiTokenResponse({
            token     = String,
            tokenType = String,
            expiresIn = Int64
        })
    }

    pub def apiTokenRequestCodec(): Codec[ApiTokenRequest] =
        Codec.obj(
            "ApiTokenRequest",
            email -> password -> ApiTokenRequest.ApiTokenRequest({ email = email, password = password })
        )
            |> Codec.objDescription("Merchant credentials for issuing an HS256 Admin API JWT")
            |> Codec.reqField("email", r -> { let ApiTokenRequest.ApiTokenRequest(x) = r; x#email }, Codec.email())
            |> Codec.reqField("password", r -> { let ApiTokenRequest.ApiTokenRequest(x) = r; x#password }, Codec.nonEmptyString() |> Codec.minLength(4))
            |> Codec.finish

    pub def apiTokenResponseCodec(): Codec[ApiTokenResponse] =
        Codec.obj(
            "ApiTokenResponse",
            token -> tokenType -> expiresIn -> ApiTokenResponse.ApiTokenResponse({
                token = token, tokenType = tokenType, expiresIn = expiresIn
            })
        )
            |> Codec.reqField("token", r -> { let ApiTokenResponse.ApiTokenResponse(x) = r; x#token }, Codec.nonEmptyString())
            |> Codec.reqField("tokenType", r -> { let ApiTokenResponse.ApiTokenResponse(x) = r; x#tokenType }, Codec.nonEmptyString())
            |> Codec.reqField("expiresIn", r -> { let ApiTokenResponse.ApiTokenResponse(x) = r; x#expiresIn }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.finish

    pub enum ApiCreateProduct {
        case ApiCreateProduct({
            sku         = String,
            name        = String,
            category    = String,
            vendor      = Option[String],
            description = String,
            priceCents  = Int64,
            stock       = Int32
        })
    }

    pub enum ApiProductView {
        case ApiProductView({
            id         = Int64,
            sku        = String,
            slug       = String,
            name       = String,
            category   = String,
            status     = String,
            priceCents = Int64,
            stock      = Int32
        })
    }

    pub def apiCreateProductCodec(): Codec[ApiCreateProduct] =
        Codec.obj(
            "ApiCreateProduct",
            sku -> name -> category -> vendor -> description -> priceCents -> stock -> ApiCreateProduct.ApiCreateProduct({
                sku = sku, name = name, category = category, vendor = vendor,
                description = description, priceCents = priceCents, stock = stock
            })
        )
            |> Codec.objDescription("Create a new catalog product with default variant via Admin API")
            |> Codec.reqField("sku", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#sku }, Codec.nonEmptyString() |> Codec.minLength(3) |> Codec.maxLength(32))
            |> Codec.reqField("name", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#name }, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(120))
            |> Codec.reqField("category", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#category }, Codec.nonEmptyString() |> Codec.minLength(2) |> Codec.maxLength(64))
            |> Codec.optField("vendor", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#vendor }, Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.reqField("description", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#description }, Codec.nonEmptyString() |> Codec.minLength(4) |> Codec.maxLength(1000))
            |> Codec.reqField("priceCents", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#priceCents }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("stock", p -> { let ApiCreateProduct.ApiCreateProduct(x) = p; x#stock }, Codec.int32() |> Codec.minInt(0) |> Codec.maxInt(10000))
            |> Codec.finish

    pub def apiProductViewCodec(): Codec[ApiProductView] =
        Codec.obj(
            "ApiProductView",
            id -> sku -> slug -> name -> category -> status -> priceCents -> stock -> ApiProductView.ApiProductView({
                id = id, sku = sku, slug = slug, name = name, category = category,
                status = status, priceCents = priceCents, stock = stock
            })
        )
            |> Codec.reqField("id", p -> { let ApiProductView.ApiProductView(x) = p; x#id }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("sku", p -> { let ApiProductView.ApiProductView(x) = p; x#sku }, Codec.nonEmptyString())
            |> Codec.reqField("slug", p -> { let ApiProductView.ApiProductView(x) = p; x#slug }, Codec.nonEmptyString())
            |> Codec.reqField("name", p -> { let ApiProductView.ApiProductView(x) = p; x#name }, Codec.nonEmptyString())
            |> Codec.reqField("category", p -> { let ApiProductView.ApiProductView(x) = p; x#category }, Codec.nonEmptyString())
            |> Codec.reqField("status", p -> { let ApiProductView.ApiProductView(x) = p; x#status }, Codec.oneOf(Money.productStatuses()))
            |> Codec.reqField("priceCents", p -> { let ApiProductView.ApiProductView(x) = p; x#priceCents }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("stock", p -> { let ApiProductView.ApiProductView(x) = p; x#stock }, Codec.int32() |> Codec.minInt(0))
            |> Codec.finish

    pub enum ApiCreateWebhook {
        case ApiCreateWebhook({
            topic     = String,
            targetUrl = String,
            secret    = String
        })
    }

    pub enum ApiWebhookView {
        case ApiWebhookView({
            id        = Int64,
            topic     = String,
            targetUrl = String,
            active    = Bool
        })
    }

    pub def apiCreateWebhookCodec(): Codec[ApiCreateWebhook] =
        Codec.obj(
            "ApiCreateWebhook",
            topic -> targetUrl -> secret -> ApiCreateWebhook.ApiCreateWebhook({
                topic = topic, targetUrl = targetUrl, secret = secret
            })
        )
            |> Codec.objDescription("Subscribe an HTTPS endpoint to commerce webhook topics")
            |> Codec.reqField("topic", w -> { let ApiCreateWebhook.ApiCreateWebhook(x) = w; x#topic }, Codec.oneOf(Money.webhookTopics()))
            |> Codec.reqField("targetUrl", w -> { let ApiCreateWebhook.ApiCreateWebhook(x) = w; x#targetUrl }, Codec.httpUrl())
            |> Codec.reqField("secret", w -> { let ApiCreateWebhook.ApiCreateWebhook(x) = w; x#secret }, Codec.nonEmptyString() |> Codec.minLength(8) |> Codec.maxLength(128))
            |> Codec.finish

    pub def apiWebhookViewCodec(): Codec[ApiWebhookView] =
        Codec.obj(
            "ApiWebhookView",
            id -> topic -> targetUrl -> active -> ApiWebhookView.ApiWebhookView({
                id = id, topic = topic, targetUrl = targetUrl, active = active
            })
        )
            |> Codec.reqField("id", w -> { let ApiWebhookView.ApiWebhookView(x) = w; x#id }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("topic", w -> { let ApiWebhookView.ApiWebhookView(x) = w; x#topic }, Codec.nonEmptyString())
            |> Codec.reqField("targetUrl", w -> { let ApiWebhookView.ApiWebhookView(x) = w; x#targetUrl }, Codec.httpUrl())
            |> Codec.reqField("active", w -> { let ApiWebhookView.ApiWebhookView(x) = w; x#active }, Codec.bool())
            |> Codec.finish

    pub enum ApiAdjustInventory {
        case ApiAdjustInventory({
            delta    = Int32,
            reason   = String,
            location = Option[String],
            note     = Option[String]
        })
    }

    pub def apiAdjustInventoryCodec(): Codec[ApiAdjustInventory] =
        Codec.obj(
            "ApiAdjustInventory",
            delta -> reason -> location -> note -> ApiAdjustInventory.ApiAdjustInventory({
                delta = delta, reason = reason, location = location, note = note
            })
        )
            |> Codec.objDescription("Adjust variant available stock with an auditable ledger reason")
            |> Codec.reqField("delta", a -> { let ApiAdjustInventory.ApiAdjustInventory(x) = a; x#delta }, Codec.int32() |> Codec.minInt(-500) |> Codec.maxInt(5000))
            |> Codec.reqField("reason", a -> { let ApiAdjustInventory.ApiAdjustInventory(x) = a; x#reason }, Codec.oneOf("restock" :: "correction" :: "damaged" :: "return" :: Nil))
            |> Codec.optField("location", a -> { let ApiAdjustInventory.ApiAdjustInventory(x) = a; x#location }, Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.optField("note", a -> { let ApiAdjustInventory.ApiAdjustInventory(x) = a; x#note }, Codec.string() |> Codec.maxLength(200))
            |> Codec.finish

    pub enum ApiFulfillOrder {
        case ApiFulfillOrder({
            carrier        = String,
            trackingNumber = String,
            quantity       = Option[Int32]
        })
    }

    pub def apiFulfillOrderCodec(): Codec[ApiFulfillOrder] =
        Codec.obj(
            "ApiFulfillOrder",
            carrier -> trackingNumber -> quantity -> ApiFulfillOrder.ApiFulfillOrder({
                carrier = carrier, trackingNumber = trackingNumber, quantity = quantity
            })
        )
            |> Codec.objDescription("Create a shipment fulfillment with carrier and tracking number")
            |> Codec.reqField("carrier", f -> { let ApiFulfillOrder.ApiFulfillOrder(x) = f; x#carrier }, Codec.oneOf(Money.carriers()))
            |> Codec.reqField("trackingNumber", f -> { let ApiFulfillOrder.ApiFulfillOrder(x) = f; x#trackingNumber }, Codec.nonEmptyString() |> Codec.minLength(4) |> Codec.maxLength(64))
            |> Codec.optField("quantity", f -> { let ApiFulfillOrder.ApiFulfillOrder(x) = f; x#quantity }, Codec.int32() |> Codec.positiveInt)
            |> Codec.finish

    pub enum ApiRefundOrder {
        case ApiRefundOrder({
            amountCents = Int64,
            restockType = String,
            reason      = String
        })
    }

    pub def apiRefundOrderCodec(): Codec[ApiRefundOrder] =
        Codec.obj(
            "ApiRefundOrder",
            amountCents -> restockType -> reason -> ApiRefundOrder.ApiRefundOrder({
                amountCents = amountCents, restockType = restockType, reason = reason
            })
        )
            |> Codec.objDescription("Issue a full or partial refund with optional inventory restock")
            |> Codec.reqField("amountCents", r -> { let ApiRefundOrder.ApiRefundOrder(x) = r; x#amountCents }, Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("restockType", r -> { let ApiRefundOrder.ApiRefundOrder(x) = r; x#restockType }, Codec.oneOf("no_restock" :: "cancel" :: "return" :: Nil))
            |> Codec.reqField("reason", r -> { let ApiRefundOrder.ApiRefundOrder(x) = r; x#reason }, Codec.nonEmptyString() |> Codec.minLength(3) |> Codec.maxLength(200))
            |> Codec.finish

}
