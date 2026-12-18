pub mod Features.Api.GraphQlFeature {
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Catalog.TransferAndMetaStore
    use Features.Checkout.OrderStore
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StoreViewStore
    use Shared.Domain
    use Shared.Domain.{CartLine, CatalogFilter, CheckoutInput, PlaceOrderError, Product}
    use Shared.GraphQl
    use Shared.GraphQl.GqlField
    use Shared.ModifierEngine
    use Time.Clock
    use weft::Weft.Crypto
    use weft::Weft.Json
    use weft::Weft.Jwt
    use weft::Weft.Page
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Status

    ///
    /// Enterprise Storefront GraphQL endpoint (`POST /graphql` and `GET /graphql`)
    /// supporting read queries, cart/checkout/newsletter mutations, and customer JWT tokens.
    ///
    pub def routes(jwtSecret: String): Router[{Req, Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.post("/graphql", () -> executeGraphQlPost(jwtSecret))
            |> Router.get("/graphql", () -> executeGraphQlGet(jwtSecret))

    pub def executeGraphQlGet(jwtSecret: String): Response \ {Req, Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        match Req.queryParam("query") {
            case Some(q) if not String.isEmpty(String.trim(q)) =>
                executeQueryStr(jwtSecret, q)
            case _ =>
                Json.toResponse(Json.obj(
                    ("endpoint", Json.str("/graphql")) ::
                    ("queries", Json.arr(
                        Json.str("storeConfig { storeName currencyCode currencySymbol freeShipThresholdCents }") ::
                        Json.str("storeViews { code name locale currencyCode rateBps }") ::
                        Json.str("products(search: \"audio\", category: \"audio\", pageSize: 10) { id sku slug name priceCents stock productType }") ::
                        Json.str("product(slug: \"pulse-usbc-dac-amp\") { id sku name priceCents attributes tierPrices modifierGroups variants }") ::
                        Json.str("categories { id slug name parentId description }") ::
                        Json.str("collections { id handle title collectionType }") ::
                        Json.str("cmsBlocks(identifier: \"home_promo\") { identifier title content }") ::
                        Json.str("cmsPage(handle: \"our-story\") { handle title body }") ::
                        Json.str("searchTerms { queryText synonymFor hits }") ::
                        Json.str("cart(cartId: \"...\") { cartId itemCount subtotalCents items }") ::
                        Json.str("customer(token: \"...\") { id email name role orders }") ::
                        Nil
                    )) ::
                    ("mutations", Json.arr(
                        Json.str("mutation { createEmptyCart }") ::
                        Json.str("mutation { addSimpleProductsToCart(cartId: \"...\", sku: \"COF-ETH-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }") ::
                        Json.str("mutation { updateCartItems(cartId: \"...\", lineId: 1, quantity: 2) { cartId itemCount subtotalCents items } }") ::
                        Json.str("mutation { removeItemFromCart(cartId: \"...\", lineId: 1) { cartId itemCount subtotalCents items } }") ::
                        Json.str("mutation { applyCouponToCart(cartId: \"...\", couponCode: \"WELCOME10\") { cartId couponCode discountCents totalCents } }") ::
                        Json.str("mutation { placeOrder(cartId: \"...\", email: \"buyer@example.com\", name: \"Buyer\", address: \"10 Main\", city: \"San Francisco\", region: \"CA\", postalCode: \"94104\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }") ::
                        Json.str("mutation { generateCustomerToken(email: \"ada@example.com\", password: \"tech123\") { token userId email name } }") ::
                        Json.str("mutation { subscribeEmailToNewsletter(email: \"user@example.com\") { email status } }") ::
                        Nil
                    )) ::
                    Nil
                ))
        }

    pub def executeGraphQlPost(jwtSecret: String): Response \ {Req, Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} = {
        let rawBody = Req.body();
        match GraphQl.parseRequest(rawBody) {
            case Err(msg) =>
                Json.toResponse(Json.obj(
                    ("errors", Json.arr(Json.obj(("message", Json.str(msg)) :: Nil) :: Nil)) ::
                    Nil
                )) |> Response.withStatus(Status.badRequest())
            case Ok(doc) =>
                executeDoc(jwtSecret, doc)
        }
    }

    def executeQueryStr(jwtSecret: String, q: String): Response \ {Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        match GraphQl.parseQuery(q) {
            case Err(msg) =>
                Json.toResponse(Json.obj(
                    ("errors", Json.arr(Json.obj(("message", Json.str(msg)) :: Nil) :: Nil)) ::
                    Nil
                )) |> Response.withStatus(Status.badRequest())
            case Ok(doc) =>
                executeDoc(jwtSecret, doc)
        }

    def executeDoc(jwtSecret: String, doc: GraphQl.GqlDocument): Response \ {Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} = {
        let resolved =
            if (doc#operation == "mutation") List.map(f -> resolveMutationField(jwtSecret, f), doc#fields)
            else List.map(f -> resolveQueryField(jwtSecret, f), doc#fields);
        let errs = List.filterMap(r -> match r { case Err(m) => Some(m) case Ok(_) => None }, resolved);
        let pairs = List.filterMap(r -> match r { case Ok(p) => Some(p) case Err(_) => None }, resolved);
        let body = if (List.isEmpty(errs))
            Json.obj(("data", Json.obj(pairs)) :: Nil)
        else
            Json.obj(
                ("data", Json.obj(pairs)) ::
                ("errors", Json.arr(List.map(m -> Json.obj(("message", Json.str(m)) :: Nil), errs))) ::
                Nil
            );
        Json.toResponse(body)
    }

    def resolveMutationField(jwtSecret: String, f: GqlField): Result[String, (String, Json)] \ {Random, Clock, CatalogStore, InventoryStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ModifierStore, CartStore, OrderStore, UserStore} =
        match f#name {
            case "createEmptyCart"            => Ok(("createEmptyCart", Json.str("gql-${Random.tokenHex(8)}")))
            case "addSimpleProductsToCart"    => mutAddSimpleProducts(f)
            case "applyCouponToCart"          => mutApplyCoupon(f)
            case "updateCartItems"            => mutUpdateCartItems(f)
            case "removeItemFromCart"         => mutRemoveItemFromCart(f)
            case "placeOrder"                 => mutPlaceOrder(f)
            case "generateCustomerToken"      => mutGenerateCustomerToken(jwtSecret, f)
            case "subscribeEmailToNewsletter" => mutSubscribeNewsletter(f)
            case unknown                      => Err("Unknown GraphQL mutation '${unknown}'")
        }

    def mutAddSimpleProducts(f: GqlField): Result[String, (String, Json)] \ {CatalogStore, InventoryStore, StoreSettingsStore, ModifierStore, CartStore} = {
        let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
        let sku    = Map.get("sku", f#args) |> Option.getWithDefault("") |> String.trim;
        let qty    = Map.get("quantity", f#args) |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1) |> Int32.max(1);
        let optCsv = Map.get("optionIds", f#args) |> Option.getWithDefault("");
        let optIds = String.splitOn({substr = ","}, optCsv) |> List.filterMap(s -> Int64.fromString(String.trim(s)));
        if (String.isEmpty(cartId) or String.isEmpty(sku))
            Err("addSimpleProductsToCart requires 'cartId' and 'sku'")
        else {
            let allProds = CatalogStore.listAllProducts();
            match List.find(p -> String.toUpperCase(p#sku) == String.toUpperCase(sku) or p#slug == sku, allProds) {
                case None => Err("Product with sku/slug '${sku}' not found")
                case Some(prod) =>
                    match InventoryStore.findDefaultVariant(prod#id) {
                        case None => Err("No variant found for '${sku}'")
                        case Some(v) if v#trackInventory and v#stock < qty =>
                            Err("Insufficient stock for '${sku}' (available: ${v#stock})")
                        case Some(v) =>
                            let settings = StoreSettingsStore.getStoreSettings();
                            let modGroups = ModifierStore.listModifierGroupsForProduct(prod#id);
                            match ModifierEngine.validateAndPriceModifiers(modGroups, optIds, settings#currencySymbol) {
                                case Err(modErr) => Err(modErr)
                                case Ok((sig, sum, delta)) =>
                                    let owner = "gql:${cartId}";
                                    CartStore.addVariantItemWithModifiers(owner, v#id, prod#id, qty, sig, sum, delta);
                                    let cartJson = buildCartJson(cartId, CartStore.getLines(owner));
                                    Ok(("addSimpleProductsToCart", GraphQl.projectObject(f#selections, cartJson)))
                            }
                    }
            }
        }
    }

    def mutApplyCoupon(f: GqlField): Result[String, (String, Json)] \ {CartStore} = {
        let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
        let code   = Map.get("couponCode", f#args) |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(cartId) or String.isEmpty(code))
            Err("applyCouponToCart requires 'cartId' and 'couponCode'")
        else match CartStore.findPromo(code) {
            case None => Err("Unknown or inactive coupon '${code}'")
            case Some(promo) =>
                let lines = CartStore.getLines("gql:${cartId}");
                let sum = Domain.summarizeCheckout(lines, Some(promo), Nil, "pickup", "", "", None, 7500i64, "");
                let obj = Json.obj(
                    ("cartId",        Json.str(cartId)) ::
                    ("couponCode",    Json.str(promo#code)) ::
                    ("subtotalCents", Json.int64(sum#subtotalCents)) ::
                    ("discountCents", Json.int64(sum#discountCents)) ::
                    ("totalCents",    Json.int64(sum#totalCents)) ::
                    Nil
                );
                Ok(("applyCouponToCart", GraphQl.projectObject(f#selections, obj)))
        }
    }

    def mutUpdateCartItems(f: GqlField): Result[String, (String, Json)] \ {CartStore} = {
        let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
        let lineId = Map.get("lineId", f#args) |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
        let qty    = Map.get("quantity", f#args) |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1);
        if (String.isEmpty(cartId) or lineId <= 0i64)
            Err("updateCartItems requires 'cartId' and 'lineId'")
        else {
            let owner = "gql:${cartId}";
            if (qty <= 0) CartStore.removeItem(owner, lineId)
            else CartStore.setQuantity(owner, lineId, qty);
            let cartJson = buildCartJson(cartId, CartStore.getLines(owner));
            Ok(("updateCartItems", GraphQl.projectObject(f#selections, cartJson)))
        }
    }

    def mutRemoveItemFromCart(f: GqlField): Result[String, (String, Json)] \ {CartStore} = {
        let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
        let lineId = Map.get("lineId", f#args) |> Option.flatMap(Int64.fromString) |> Option.getWithDefault(0i64);
        if (String.isEmpty(cartId) or lineId <= 0i64)
            Err("removeItemFromCart requires 'cartId' and 'lineId'")
        else {
            let owner = "gql:${cartId}";
            CartStore.removeItem(owner, lineId);
            let cartJson = buildCartJson(cartId, CartStore.getLines(owner));
            Ok(("removeItemFromCart", GraphQl.projectObject(f#selections, cartJson)))
        }
    }

    def mutPlaceOrder(f: GqlField): Result[String, (String, Json)] \ {ShippingTaxStore, StoreSettingsStore, CartStore, OrderStore, UserStore} = {
        let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
        let email  = Map.get("email", f#args) |> Option.getWithDefault("") |> String.trim;
        let name   = Map.get("name", f#args) |> Option.getWithDefault("GraphQL Customer") |> String.trim;
        let addr   = Map.get("address", f#args) |> Option.getWithDefault("100 Headless Way") |> String.trim;
        let city   = Map.get("city", f#args) |> Option.getWithDefault("San Francisco") |> String.trim;
        let reg    = Map.get("region", f#args) |> Option.getWithDefault("OR") |> String.trim;
        let postal = Map.get("postalCode", f#args) |> Option.getWithDefault("97209") |> String.trim;
        let ctry   = Map.get("country", f#args) |> Option.getWithDefault("United States") |> String.trim;
        let shipM  = Map.get("shippingMethod", f#args) |> Option.getWithDefault("pickup") |> String.trim;
        let payTok = Map.get("paymentToken", f#args) |> Option.getWithDefault("tok_visa_ok") |> String.trim;
        let coupOpt = Map.get("couponCode", f#args) |> Option.flatMap(c -> CartStore.findPromo(c));
        if (String.isEmpty(cartId) or String.isEmpty(email))
            Err("placeOrder requires 'cartId' and 'email'")
        else {
            let owner = "gql:${cartId}";
            let lines = CartStore.getLines(owner);
            let settings = StoreSettingsStore.getStoreSettings();
            let rates = ShippingTaxStore.listShippingRates(true);
            let taxes = ShippingTaxStore.listTaxRules(true);
            let userOpt = UserStore.findByEmail(email);
            let inp: CheckoutInput = {
                customerEmail  = email,
                shippingName   = name,
                address        = addr,
                city           = city,
                stateRegion    = reg,
                postalCode     = postal,
                country        = ctry,
                shippingMethod = shipM,
                paymentMethod  = "card",
                paymentToken   = payTok,
                idempotencyKey = Some("gql-${cartId}"),
                customerNote   = "Placed via GraphQL"
            };
            match OrderStore.placeOrderAtomic(userOpt, owner, inp, coupOpt, None, settings, rates, taxes, lines) {
                case Err(PlaceOrderError.EmptyCart) => Err("Cannot place order with an empty cart")
                case Err(PlaceOrderError.InsufficientStock(nm, q)) => Err("Insufficient stock for '${nm}' (requested ${q})")
                case Err(PlaceOrderError.PaymentDeclined(rsn)) => Err("Payment declined: ${rsn}")
                case Err(_) => Err("Order placement failed")
                case Ok(ord) =>
                    CartStore.clear(owner);
                    let obj = Json.obj(
                        ("orderId",     Json.int64(ord#id)) ::
                        ("orderNumber", Json.str(ord#orderNumber)) ::
                        ("status",      Json.str(ord#status)) ::
                        ("totalCents",  Json.int64(ord#totalCents)) ::
                        ("accessToken", Json.str(ord#accessToken)) ::
                        Nil
                    );
                    Ok(("placeOrder", GraphQl.projectObject(f#selections, obj)))
            }
        }
    }

    def mutGenerateCustomerToken(jwtSecret: String, f: GqlField): Result[String, (String, Json)] \ {Clock, UserStore} = {
        let email = Map.get("email", f#args) |> Option.getWithDefault("") |> String.trim;
        let pass  = Map.get("password", f#args) |> Option.getWithDefault("");
        match UserStore.findByEmail(email) {
            case Some(u) if Crypto.verifyPassword(pass, u#passwordHash) =>
                let nowSec = Clock.now() / 1000i64;
                let claims = Jwt.claims()
                    |> Jwt.withSubject("${u#id}")
                    |> Jwt.withIssuer("weft-electronics-customer")
                    |> Jwt.withIssuedAt(nowSec)
                    |> Jwt.withExpiresAt(nowSec + 86400i64);
                let tok = Jwt.signHs256(jwtSecret, claims);
                let obj = Json.obj(
                    ("token",  Json.str(tok)) ::
                    ("userId", Json.int64(u#id)) ::
                    ("email",  Json.str(u#email)) ::
                    ("name",   Json.str(u#name)) ::
                    Nil
                );
                Ok(("generateCustomerToken", GraphQl.projectObject(f#selections, obj)))
            case _ =>
                Err("Invalid customer email or password")
        }
    }

    def mutSubscribeNewsletter(f: GqlField): Result[String, (String, Json)] \ {Random, StoreViewStore} = {
        let email = Map.get("email", f#args) |> Option.getWithDefault("") |> String.trim;
        let name  = Map.get("name", f#args) |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(email) or not String.contains({substr = "@"}, email))
            Err("Valid 'email' is required")
        else {
            let sub = StoreViewStore.subscribeNewsletter(email, name, Random.tokenHex(16));
            let obj = Json.obj(
                ("email",  Json.str(sub#email)) ::
                ("status", Json.str(sub#status)) ::
                Nil
            );
            Ok(("subscribeEmailToNewsletter", GraphQl.projectObject(f#selections, obj)))
        }
    }

    def buildCartJson(cartId: String, lines: List[CartLine]): Json = {
        let itemCount = List.foldLeft((a, l) -> a + l#quantity, 0, lines);
        let subtotal  = List.foldLeft((a, l) -> a + l#lineTotalCents, 0i64, lines);
        Json.obj(
            ("cartId",        Json.str(cartId)) ::
            ("itemCount",     Json.int(itemCount)) ::
            ("subtotalCents", Json.int64(subtotal)) ::
            ("items",         Json.arr(List.map(l -> Json.obj(
                ("lineId",             Json.int64(l#lineId)) ::
                ("sku",                Json.str(l#sku)) ::
                ("name",               Json.str(l#name)) ::
                ("quantity",           Json.int(l#quantity)) ::
                ("unitCents",          Json.int64(l#unitCents)) ::
                ("modifiersSummary",   Json.str(l#modifiersSummary)) ::
                ("modifierDeltaCents", Json.int64(l#modifierDeltaCents)) ::
                ("lineTotalCents",     Json.int64(l#lineTotalCents)) ::
                Nil
            ), lines))) ::
            Nil
        )
    }

    def resolveQueryField(jwtSecret: String, f: GqlField): Result[String, (String, Json)] \ {Clock, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        match f#name {
            case "storeConfig" =>
                let s = StoreSettingsStore.getStoreSettings();
                let obj = Json.obj(
                    ("storeName",              Json.str(s#storeName)) ::
                    ("tagline",                Json.str(s#tagline)) ::
                    ("currencyCode",           Json.str(s#currencyCode)) ::
                    ("currencySymbol",         Json.str(s#currencySymbol)) ::
                    ("freeShipThresholdCents", Json.int64(s#freeShipThresholdCents)) ::
                    ("guestCheckoutEnabled",   Json.bool(s#guestCheckoutEnabled)) ::
                    ("supportEmail",           Json.str(s#supportEmail)) ::
                    Nil
                );
                Ok(("storeConfig", GraphQl.projectObject(f#selections, obj)))

            case "storeViews" =>
                let views = StoreViewStore.listStoreViews(true);
                let arr = List.map(v -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",             Json.int64(v#id)) ::
                    ("code",           Json.str(v#code)) ::
                    ("name",           Json.str(v#name)) ::
                    ("locale",         Json.str(v#locale)) ::
                    ("currencyCode",   Json.str(v#currencyCode)) ::
                    ("currencySymbol", Json.str(v#currencySymbol)) ::
                    ("rateBps",        Json.int64(v#rateBps)) ::
                    ("isDefault",      Json.bool(v#isDefault)) ::
                    Nil
                )), views);
                Ok(("storeViews", Json.arr(arr)))

            case "products" =>
                let searchOpt = Map.get("search", f#args) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                let catOpt    = Map.get("category", f#args) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                let perPage   = Map.get("pageSize", f#args) |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(20);
                let pageNum   = Map.get("currentPage", f#args) |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(1);
                let filter: CatalogFilter = {
                    search = searchOpt, category = catOpt, collection = None, tag = None,
                    sort = "featured", minPriceCents = None, maxPriceCents = None, inStockOnly = false,
                    page = Int32.max(1, pageNum), perPage = Int32.min(50, Int32.max(1, perPage))
                };
                let pg = CatalogStore.listProducts(filter);
                let items = List.map(p -> {
                    let meta = ProductExtrasStore.getProductMeta(p#id);
                    let obj = productGqlObj(p, meta#productType, meta#taxClass);
                    GraphQl.projectObject(f#selections, obj)
                }, Page.items(pg));
                Ok(("products", Json.arr(items)))

            case "product" =>
                let slug = Map.get("slug", f#args) |> Option.getWithDefault("");
                match CatalogStore.findBySlug(slug) {
                    case None => Ok(("product", Json.JNull))
                    case Some(p) =>
                        let meta = ProductExtrasStore.getProductMeta(p#id);
                        let attrs = ProductExtrasStore.listAttributes(p#id);
                        let tiers = PricingRuleStore.listTierPrices(p#id);
                        let dls   = ProductExtrasStore.listDownloadableLinks(p#id);
                        let vars  = InventoryStore.listVariants(p#id);
                        let mods  = ModifierStore.listModifierGroupsForProduct(p#id);
                        let mfs   = TransferAndMetaStore.listMetafields("product", p#id, true);
                        let plans = SubscriptionStore.listSellingPlans(true);
                        let obj = Json.obj(
                            ("id",          Json.int64(p#id)) ::
                            ("sku",         Json.str(p#sku)) ::
                            ("slug",        Json.str(p#slug)) ::
                            ("name",        Json.str(p#name)) ::
                            ("category",    Json.str(p#category)) ::
                            ("vendor",      Json.str(p#vendor)) ::
                            ("description", Json.str(p#description)) ::
                            ("priceCents",  Json.int64(p#priceCents)) ::
                            ("stock",       Json.int(p#stock)) ::
                            ("productType", Json.str(meta#productType)) ::
                            ("taxClass",    Json.str(meta#taxClass)) ::
                            ("variants",    Json.arr(List.map(Domain.variantToJson, vars))) ::
                            ("attributes",  Json.arr(List.map(a -> Json.obj(
                                ("code",  Json.str(a#attrCode)) ::
                                ("label", Json.str(a#attrLabel)) ::
                                ("value", Json.str(a#attrValue)) :: Nil
                            ), attrs))) ::
                            ("metafields",  Json.arr(List.map(m -> Json.obj(
                                ("namespace", Json.str(m#namespace)) ::
                                ("key",       Json.str(m#fieldKey)) ::
                                ("type",      Json.str(m#valueType)) ::
                                ("value",     Json.str(m#fieldValue)) :: Nil
                            ), mfs))) ::
                            ("sellingPlans", Json.arr(List.map(sp -> Json.obj(
                                ("id",            Json.int64(sp#id)) ::
                                ("name",          Json.str(sp#name)) ::
                                ("intervalUnit",  Json.str(sp#intervalUnit)) ::
                                ("intervalCount", Json.int(sp#intervalCount)) ::
                                ("discountPct",   Json.int(sp#discountPct)) :: Nil
                            ), plans))) ::
                            ("tierPrices",  Json.arr(List.map(t -> Json.obj(
                                ("minQty",         Json.int(t#minQty)) ::
                                ("unitPriceCents", Json.int64(t#unitPriceCents)) :: Nil
                            ), tiers))) ::
                            ("modifierGroups", Json.arr(List.map(pair -> {
                                let (grp, opts) = pair;
                                Json.obj(
                                    ("id",            Json.int64(grp#id)) ::
                                    ("name",          Json.str(grp#name)) ::
                                    ("selectionType", Json.str(grp#selectionType)) ::
                                    ("required",      Json.bool(grp#required)) ::
                                    ("minSelect",     Json.int(grp#minSelect)) ::
                                    ("maxSelect",     Json.int(grp#maxSelect)) ::
                                    ("options",       Json.arr(List.map(o -> Json.obj(
                                        ("id",              Json.int64(o#id)) ::
                                        ("name",            Json.str(o#name)) ::
                                        ("skuSuffix",       Json.str(o#skuSuffix)) ::
                                        ("priceDeltaCents", Json.int64(o#priceDeltaCents)) ::
                                        ("isDefault",       Json.bool(o#isDefault)) :: Nil
                                    ), opts))) :: Nil
                                )
                            }, mods))) ::
                            ("downloadableLinks", Json.arr(List.map(d -> Json.obj(
                                ("id",           Json.int64(d#id)) ::
                                ("title",        Json.str(d#title)) ::
                                ("maxDownloads", Json.int(d#maxDownloads)) :: Nil
                            ), dls))) ::
                            Nil
                        );
                        Ok(("product", GraphQl.projectObject(f#selections, obj)))
                }

            case "cart" =>
                let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
                let lines = CartStore.getLines("gql:${cartId}");
                Ok(("cart", GraphQl.projectObject(f#selections, buildCartJson(cartId, lines))))

            case "categories" =>
                let cats = CatalogStore.listCategories();
                let arr = List.map(c -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",          Json.int64(c#id)) ::
                    ("slug",        Json.str(c#slug)) ::
                    ("name",        Json.str(c#name)) ::
                    ("parentId",    match c#parentId { case Some(pid) => Json.int64(pid) case None => Json.JNull }) ::
                    ("description", Json.str(c#description)) ::
                    Nil
                )), cats);
                Ok(("categories", Json.arr(arr)))

            case "collections" =>
                let cols = CollectionStore.listCollections();
                let arr = List.map(c -> GraphQl.projectObject(f#selections, Domain.collectionToJson(c)), cols);
                Ok(("collections", Json.arr(arr)))

            case "cmsBlocks" =>
                let all = match Map.get("identifier", f#args) {
                    case Some(idStr) if not String.isEmpty(String.trim(idStr)) =>
                        StoreViewStore.findCmsBlock(idStr) |> Option.toList
                    case _ =>
                        StoreViewStore.listCmsBlocks(true)
                };
                let arr = List.map(b -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",         Json.int64(b#id)) ::
                    ("identifier", Json.str(b#identifier)) ::
                    ("title",      Json.str(b#title)) ::
                    ("content",    Json.str(b#content)) ::
                    Nil
                )), all);
                Ok(("cmsBlocks", Json.arr(arr)))

            case "cmsPage" =>
                let handle = Map.get("handle", f#args) |> Option.getWithDefault("");
                match StoreSettingsStore.findCmsPage(handle) |> Option.filter(p -> p#published) {
                    case None => Ok(("cmsPage", Json.JNull))
                    case Some(pg) =>
                        let obj = Json.obj(
                            ("id",        Json.int64(pg#id)) ::
                            ("handle",    Json.str(pg#handle)) ::
                            ("title",     Json.str(pg#title)) ::
                            ("body",      Json.str(pg#body)) ::
                            ("updatedAt", Json.str(pg#updatedAt)) ::
                            Nil
                        );
                        Ok(("cmsPage", GraphQl.projectObject(f#selections, obj)))
                }

            case "searchTerms" =>
                let terms = StoreViewStore.listSearchTerms();
                let arr = List.map(t -> GraphQl.projectObject(f#selections, Json.obj(
                    ("queryText",   Json.str(t#queryText)) ::
                    ("synonymFor",  Json.str(t#synonymFor)) ::
                    ("redirectUrl", Json.str(t#redirectUrl)) ::
                    ("hits",        Json.int(t#hits)) ::
                    Nil
                )), terms);
                Ok(("searchTerms", Json.arr(arr)))

            case "customer" =>
                let tok = Map.get("token", f#args) |> Option.getWithDefault("");
                let validation = Jwt.defaultValidation() |> Jwt.withExpectedIssuer("weft-electronics-customer");
                match Jwt.verifyHs256(jwtSecret, validation, tok) {
                    case Err(e) => Err("Unauthorized customer token: ${e}")
                    case Ok(claims) =>
                        match Jwt.subject(claims) |> Option.flatMap(Int64.fromString) |> Option.flatMap(UserStore.findById) {
                            case None => Err("Customer not found")
                            case Some(u) =>
                                let orders = OrderStore.listOrdersForUser(u#id);
                                let obj = Json.obj(
                                    ("id",     Json.int64(u#id)) ::
                                    ("email",  Json.str(u#email)) ::
                                    ("name",   Json.str(u#name)) ::
                                    ("role",   Json.str(u#role)) ::
                                    ("orders", Json.arr(List.map(o -> Json.obj(
                                        ("id",          Json.int64(o#id)) ::
                                        ("orderNumber", Json.str(o#orderNumber)) ::
                                        ("status",      Json.str(o#status)) ::
                                        ("totalCents",  Json.int64(o#totalCents)) ::
                                        Nil
                                    ), orders))) ::
                                    Nil
                                );
                                Ok(("customer", GraphQl.projectObject(f#selections, obj)))
                        }
                }

            case _ =>
                resolveExtendedQueryField(f)
        }

    def resolveExtendedQueryField(f: GqlField): Result[String, (String, Json)] \ {TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        if (String.length(f#name) < 0) resolveExtendedQueryField(f)
        else match f#name {
            case "metaobjects" =>
                let tcOpt = Map.get("type", f#args) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                let entries = TransferAndMetaStore.listMetaobjectEntries(tcOpt, true);
                let arr = List.map(e -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",         Json.int64(e#id)) ::
                    ("typeCode",   Json.str(e#typeCode)) ::
                    ("handle",     Json.str(e#handle)) ::
                    ("fieldsJson", Json.str(e#fieldsJson)) :: Nil
                )), entries);
                Ok(("metaobjects", Json.arr(arr)))

            case "sellingPlans" =>
                let plans = SubscriptionStore.listSellingPlans(true);
                let arr = List.map(sp -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",            Json.int64(sp#id)) ::
                    ("name",          Json.str(sp#name)) ::
                    ("intervalUnit",  Json.str(sp#intervalUnit)) ::
                    ("intervalCount", Json.int(sp#intervalCount)) ::
                    ("discountPct",   Json.int(sp#discountPct)) :: Nil
                )), plans);
                Ok(("sellingPlans", Json.arr(arr)))

            case "blogArticles" =>
                let arts = ContentAndAccessStore.listBlogArticles(false);
                let arr = List.map(a -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",      Json.int64(a#id)) ::
                    ("slug",    Json.str(a#slug)) ::
                    ("title",   Json.str(a#title)) ::
                    ("author",  Json.str(a#author)) ::
                    ("tags",    Json.str(a#tags)) ::
                    ("excerpt", Json.str(a#excerpt)) :: Nil
                )), arts);
                Ok(("blogArticles", Json.arr(arr)))

            case "menus" =>
                let locOpt = Map.get("location", f#args) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                let items = ContentAndAccessStore.listNavMenuItems(locOpt);
                let arr = List.map(m -> GraphQl.projectObject(f#selections, Json.obj(
                    ("id",       Json.int64(m#id)) ::
                    ("location", Json.str(m#location)) ::
                    ("label",    Json.str(m#label)) ::
                    ("url",      Json.str(m#url)) ::
                    ("position", Json.int(m#position)) :: Nil
                )), items);
                Ok(("menus", Json.arr(arr)))

            case "policies" =>
                let pols = ContentAndAccessStore.listPolicies();
                let arr = List.map(p -> GraphQl.projectObject(f#selections, Json.obj(
                    ("kind",  Json.str(p#kind)) ::
                    ("title", Json.str(p#title)) ::
                    ("body",  Json.str(p#body)) :: Nil
                )), pols);
                Ok(("policies", Json.arr(arr)))

            case "markets" =>
                let mkts = ContentAndAccessStore.listMarkets();
                let arr = List.map(m -> GraphQl.projectObject(f#selections, Json.obj(
                    ("storeViewCode", Json.str(m#storeViewCode)) ::
                    ("countriesCsv",  Json.str(m#countriesCsv)) ::
                    ("taxInclusive",  Json.bool(m#taxInclusive)) ::
                    ("dutyRateBps",   Json.int64(m#dutyRateBps)) :: Nil
                )), mkts);
                Ok(("markets", Json.arr(arr)))

            case unknown =>
                Err("Unknown GraphQL field '${unknown}'")
        }

    def productGqlObj(p: Product, productType: String, taxClass: String): Json =
        Json.obj(
            ("id",          Json.int64(p#id)) ::
            ("sku",         Json.str(p#sku)) ::
            ("slug",        Json.str(p#slug)) ::
            ("name",        Json.str(p#name)) ::
            ("category",    Json.str(p#category)) ::
            ("vendor",      Json.str(p#vendor)) ::
            ("status",      Json.str(p#status)) ::
            ("description", Json.str(p#description)) ::
            ("priceCents",  Json.int64(p#priceCents)) ::
            ("stock",       Json.int(p#stock)) ::
            ("productType", Json.str(productType)) ::
            ("taxClass",    Json.str(taxClass)) ::
            Nil
        )
}
