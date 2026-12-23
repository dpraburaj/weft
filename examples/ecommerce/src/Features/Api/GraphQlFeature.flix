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
    use Util.Json
    use Util.Json.Json.{JArray, JBool, JNull, JObject, JString}
    use Util.Json.ToJson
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
                Response.encodeJson(JObject(Map#{
                    "endpoint"  => JString("/graphql"),
                    "queries"   => JArray(Vector#{
                        JString("storeConfig { storeName currencyCode currencySymbol freeShipThresholdCents }"),
                        JString("storeViews { code name locale currencyCode rateBps }"),
                        JString("products(search: \"audio\", category: \"audio\", pageSize: 10) { id sku slug name priceCents stock productType }"),
                        JString("product(slug: \"pulse-usbc-dac-amp\") { id sku name priceCents attributes tierPrices modifierGroups variants }"),
                        JString("categories { id slug name parentId description }"),
                        JString("collections { id handle title collectionType }"),
                        JString("cmsBlocks(identifier: \"home_promo\") { identifier title content }"),
                        JString("cmsPage(handle: \"our-story\") { handle title body }"),
                        JString("searchTerms { queryText synonymFor hits }"),
                        JString("cart(cartId: \"...\") { cartId itemCount subtotalCents items }"),
                        JString("customer(token: \"...\") { id email name role orders }")
                    }),
                    "mutations" => JArray(Vector#{
                        JString("mutation { createEmptyCart }"),
                        JString("mutation { addSimpleProductsToCart(cartId: \"...\", sku: \"COF-ETH-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }"),
                        JString("mutation { updateCartItems(cartId: \"...\", lineId: 1, quantity: 2) { cartId itemCount subtotalCents items } }"),
                        JString("mutation { removeItemFromCart(cartId: \"...\", lineId: 1) { cartId itemCount subtotalCents items } }"),
                        JString("mutation { applyCouponToCart(cartId: \"...\", couponCode: \"WELCOME10\") { cartId couponCode discountCents totalCents } }"),
                        JString("mutation { placeOrder(cartId: \"...\", email: \"buyer@example.com\", name: \"Buyer\", address: \"10 Main\", city: \"San Francisco\", region: \"CA\", postalCode: \"94104\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }"),
                        JString("mutation { generateCustomerToken(email: \"ada@example.com\", password: \"tech123\") { token userId email name } }"),
                        JString("mutation { subscribeEmailToNewsletter(email: \"user@example.com\") { email status } }")
                    })
                }))
        }

    pub def executeGraphQlPost(jwtSecret: String): Response \ {Req, Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} = {
        let rawBody = Req.body();
        match GraphQl.parseRequest(rawBody) {
            case Err(msg) =>
                Response.encodeJsonWithStatus(Status.badRequest(), JObject(Map#{
                    "errors" => JArray(Vector#{JObject(Map#{"message" => JString(msg)})})
                }))
            case Ok(doc) =>
                executeDoc(jwtSecret, doc)
        }
    }

    def executeQueryStr(jwtSecret: String, q: String): Response \ {Random, Clock, CatalogStore, InventoryStore, CollectionStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        match GraphQl.parseQuery(q) {
            case Err(msg) =>
                Response.encodeJsonWithStatus(Status.badRequest(), JObject(Map#{
                    "errors" => JArray(Vector#{JObject(Map#{"message" => JString(msg)})})
                }))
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
            JObject(Map#{"data" => JObject(List.toMap(pairs))})
        else
            JObject(Map#{
                "data"   => JObject(List.toMap(pairs)),
                "errors" => JArray(List.toVector(List.map(m -> JObject(Map#{"message" => JString(m)}), errs)))
            });
        Response.encodeJson(body)
    }

    def resolveMutationField(jwtSecret: String, f: GqlField): Result[String, (String, Json)] \ {Random, Clock, CatalogStore, InventoryStore, ShippingTaxStore, StoreSettingsStore, StoreViewStore, ModifierStore, CartStore, OrderStore, UserStore} =
        match f#name {
            case "createEmptyCart"            => Ok(("createEmptyCart", JString("gql-${Random.tokenHex(8)}")))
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
                let obj = JObject(Map#{
                    "cartId"        => JString(cartId),
                    "couponCode"    => JString(promo#code),
                    "subtotalCents" => ToJson.toJson(sum#subtotalCents),
                    "discountCents" => ToJson.toJson(sum#discountCents),
                    "totalCents"    => ToJson.toJson(sum#totalCents)
                });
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
                    let obj = JObject(Map#{
                        "orderId"     => ToJson.toJson(ord#id),
                        "orderNumber" => JString(ord#orderNumber),
                        "status"      => JString(ord#status),
                        "totalCents"  => ToJson.toJson(ord#totalCents),
                        "accessToken" => JString(ord#accessToken)
                    });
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
                let obj = JObject(Map#{
                    "token"  => JString(tok),
                    "userId" => ToJson.toJson(u#id),
                    "email"  => JString(u#email),
                    "name"   => JString(u#name)
                });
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
            let obj = JObject(Map#{
                "email"  => JString(sub#email),
                "status" => JString(sub#status)
            });
            Ok(("subscribeEmailToNewsletter", GraphQl.projectObject(f#selections, obj)))
        }
    }

    def buildCartJson(cartId: String, lines: List[CartLine]): Json = {
        let itemCount = List.foldLeft((a, l) -> a + l#quantity, 0, lines);
        let subtotal  = List.foldLeft((a, l) -> a + l#lineTotalCents, 0i64, lines);
        JObject(Map#{
            "cartId"        => JString(cartId),
            "itemCount"     => ToJson.toJson(itemCount),
            "subtotalCents" => ToJson.toJson(subtotal),
            "items"         => JArray(List.toVector(List.map(l -> JObject(Map#{
                "lineId"             => ToJson.toJson(l#lineId),
                "sku"                => JString(l#sku),
                "name"               => JString(l#name),
                "quantity"           => ToJson.toJson(l#quantity),
                "unitCents"          => ToJson.toJson(l#unitCents),
                "modifiersSummary"   => JString(l#modifiersSummary),
                "modifierDeltaCents" => ToJson.toJson(l#modifierDeltaCents),
                "lineTotalCents"     => ToJson.toJson(l#lineTotalCents)
            }), lines)))
        })
    }

    def resolveQueryField(jwtSecret: String, f: GqlField): Result[String, (String, Json)] \ {Clock, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore, OrderStore, UserStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore} =
        match f#name {
            case "storeConfig" =>
                let s = StoreSettingsStore.getStoreSettings();
                let obj = JObject(Map#{
                    "storeName"              => JString(s#storeName),
                    "tagline"                => JString(s#tagline),
                    "currencyCode"           => JString(s#currencyCode),
                    "currencySymbol"         => JString(s#currencySymbol),
                    "freeShipThresholdCents" => ToJson.toJson(s#freeShipThresholdCents),
                    "guestCheckoutEnabled"   => JBool(s#guestCheckoutEnabled),
                    "supportEmail"           => JString(s#supportEmail)
                });
                Ok(("storeConfig", GraphQl.projectObject(f#selections, obj)))

            case "storeViews" =>
                let views = StoreViewStore.listStoreViews(true);
                let arr = List.map(v -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"             => ToJson.toJson(v#id),
                    "code"           => JString(v#code),
                    "name"           => JString(v#name),
                    "locale"         => JString(v#locale),
                    "currencyCode"   => JString(v#currencyCode),
                    "currencySymbol" => JString(v#currencySymbol),
                    "rateBps"        => ToJson.toJson(v#rateBps),
                    "isDefault"      => JBool(v#isDefault)
                })), views);
                Ok(("storeViews", JArray(List.toVector(arr))))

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
                Ok(("products", JArray(List.toVector(items))))

            case "product" =>
                let slug = Map.get("slug", f#args) |> Option.getWithDefault("");
                match CatalogStore.findBySlug(slug) {
                    case None => Ok(("product", JNull))
                    case Some(p) =>
                        let meta = ProductExtrasStore.getProductMeta(p#id);
                        let attrs = ProductExtrasStore.listAttributes(p#id);
                        let tiers = PricingRuleStore.listTierPrices(p#id);
                        let dls   = ProductExtrasStore.listDownloadableLinks(p#id);
                        let vars  = InventoryStore.listVariants(p#id);
                        let mods  = ModifierStore.listModifierGroupsForProduct(p#id);
                        let mfs   = TransferAndMetaStore.listMetafields("product", p#id, true);
                        let plans = SubscriptionStore.listSellingPlans(true);
                        let obj = JObject(Map#{
                            "id"          => ToJson.toJson(p#id),
                            "sku"         => JString(p#sku),
                            "slug"        => JString(p#slug),
                            "name"        => JString(p#name),
                            "category"    => JString(p#category),
                            "vendor"      => JString(p#vendor),
                            "description" => JString(p#description),
                            "priceCents"  => ToJson.toJson(p#priceCents),
                            "stock"       => ToJson.toJson(p#stock),
                            "productType" => JString(meta#productType),
                            "taxClass"    => JString(meta#taxClass),
                            "variants"    => JArray(List.toVector(List.map(Domain.variantToJson, vars))),
                            "attributes"  => JArray(List.toVector(List.map(a -> JObject(Map#{
                                "code"  => JString(a#attrCode),
                                "label" => JString(a#attrLabel),
                                "value" => JString(a#attrValue)
                            }), attrs))),
                            "metafields"  => JArray(List.toVector(List.map(m -> JObject(Map#{
                                "namespace" => JString(m#namespace),
                                "key"       => JString(m#fieldKey),
                                "type"      => JString(m#valueType),
                                "value"     => JString(m#fieldValue)
                            }), mfs))),
                            "sellingPlans" => JArray(List.toVector(List.map(sp -> JObject(Map#{
                                "id"            => ToJson.toJson(sp#id),
                                "name"          => JString(sp#name),
                                "intervalUnit"  => JString(sp#intervalUnit),
                                "intervalCount" => ToJson.toJson(sp#intervalCount),
                                "discountPct"   => ToJson.toJson(sp#discountPct)
                            }), plans))),
                            "tierPrices"  => JArray(List.toVector(List.map(t -> JObject(Map#{
                                "minQty"         => ToJson.toJson(t#minQty),
                                "unitPriceCents" => ToJson.toJson(t#unitPriceCents)
                            }), tiers))),
                            "modifierGroups" => JArray(List.toVector(List.map(pair -> {
                                let (grp, opts) = pair;
                                JObject(Map#{
                                    "id"            => ToJson.toJson(grp#id),
                                    "name"          => JString(grp#name),
                                    "selectionType" => JString(grp#selectionType),
                                    "required"      => JBool(grp#required),
                                    "minSelect"     => ToJson.toJson(grp#minSelect),
                                    "maxSelect"     => ToJson.toJson(grp#maxSelect),
                                    "options"       => JArray(List.toVector(List.map(o -> JObject(Map#{
                                        "id"              => ToJson.toJson(o#id),
                                        "name"            => JString(o#name),
                                        "skuSuffix"       => JString(o#skuSuffix),
                                        "priceDeltaCents" => ToJson.toJson(o#priceDeltaCents),
                                        "isDefault"       => JBool(o#isDefault)
                                    }), opts)))
                                })
                            }, mods))),
                            "downloadableLinks" => JArray(List.toVector(List.map(d -> JObject(Map#{
                                "id"           => ToJson.toJson(d#id),
                                "title"        => JString(d#title),
                                "maxDownloads" => ToJson.toJson(d#maxDownloads)
                            }), dls)))
                        });
                        Ok(("product", GraphQl.projectObject(f#selections, obj)))
                }

            case "cart" =>
                let cartId = Map.get("cartId", f#args) |> Option.getWithDefault("");
                let lines = CartStore.getLines("gql:${cartId}");
                Ok(("cart", GraphQl.projectObject(f#selections, buildCartJson(cartId, lines))))

            case "categories" =>
                let cats = CatalogStore.listCategories();
                let arr = List.map(c -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"          => ToJson.toJson(c#id),
                    "slug"        => JString(c#slug),
                    "name"        => JString(c#name),
                    "parentId"    => ToJson.toJson(c#parentId),
                    "description" => JString(c#description)
                })), cats);
                Ok(("categories", JArray(List.toVector(arr))))

            case "collections" =>
                let cols = CollectionStore.listCollections();
                let arr = List.map(c -> GraphQl.projectObject(f#selections, Domain.collectionToJson(c)), cols);
                Ok(("collections", JArray(List.toVector(arr))))

            case "cmsBlocks" =>
                let all = match Map.get("identifier", f#args) {
                    case Some(idStr) if not String.isEmpty(String.trim(idStr)) =>
                        StoreViewStore.findCmsBlock(idStr) |> Option.toList
                    case _ =>
                        StoreViewStore.listCmsBlocks(true)
                };
                let arr = List.map(b -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"         => ToJson.toJson(b#id),
                    "identifier" => JString(b#identifier),
                    "title"      => JString(b#title),
                    "content"    => JString(b#content)
                })), all);
                Ok(("cmsBlocks", JArray(List.toVector(arr))))

            case "cmsPage" =>
                let handle = Map.get("handle", f#args) |> Option.getWithDefault("");
                match StoreSettingsStore.findCmsPage(handle) |> Option.filter(p -> p#published) {
                    case None => Ok(("cmsPage", JNull))
                    case Some(pg) =>
                        let obj = JObject(Map#{
                            "id"        => ToJson.toJson(pg#id),
                            "handle"    => JString(pg#handle),
                            "title"     => JString(pg#title),
                            "body"      => JString(pg#body),
                            "updatedAt" => JString(pg#updatedAt)
                        });
                        Ok(("cmsPage", GraphQl.projectObject(f#selections, obj)))
                }

            case "searchTerms" =>
                let terms = StoreViewStore.listSearchTerms();
                let arr = List.map(t -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "queryText"   => JString(t#queryText),
                    "synonymFor"  => JString(t#synonymFor),
                    "redirectUrl" => JString(t#redirectUrl),
                    "hits"        => ToJson.toJson(t#hits)
                })), terms);
                Ok(("searchTerms", JArray(List.toVector(arr))))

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
                                let obj = JObject(Map#{
                                    "id"     => ToJson.toJson(u#id),
                                    "email"  => JString(u#email),
                                    "name"   => JString(u#name),
                                    "role"   => JString(u#role),
                                    "orders" => JArray(List.toVector(List.map(o -> JObject(Map#{
                                        "id"          => ToJson.toJson(o#id),
                                        "orderNumber" => JString(o#orderNumber),
                                        "status"      => JString(o#status),
                                        "totalCents"  => ToJson.toJson(o#totalCents)
                                    }), orders)))
                                });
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
                let arr = List.map(e -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"         => ToJson.toJson(e#id),
                    "typeCode"   => JString(e#typeCode),
                    "handle"     => JString(e#handle),
                    "fieldsJson" => JString(e#fieldsJson)
                })), entries);
                Ok(("metaobjects", JArray(List.toVector(arr))))

            case "sellingPlans" =>
                let plans = SubscriptionStore.listSellingPlans(true);
                let arr = List.map(sp -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"            => ToJson.toJson(sp#id),
                    "name"          => JString(sp#name),
                    "intervalUnit"  => JString(sp#intervalUnit),
                    "intervalCount" => ToJson.toJson(sp#intervalCount),
                    "discountPct"   => ToJson.toJson(sp#discountPct)
                })), plans);
                Ok(("sellingPlans", JArray(List.toVector(arr))))

            case "blogArticles" =>
                let arts = ContentAndAccessStore.listBlogArticles(false);
                let arr = List.map(a -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"      => ToJson.toJson(a#id),
                    "slug"    => JString(a#slug),
                    "title"   => JString(a#title),
                    "author"  => JString(a#author),
                    "tags"    => JString(a#tags),
                    "excerpt" => JString(a#excerpt)
                })), arts);
                Ok(("blogArticles", JArray(List.toVector(arr))))

            case "menus" =>
                let locOpt = Map.get("location", f#args) |> Option.filter(s -> not String.isEmpty(String.trim(s)));
                let items = ContentAndAccessStore.listNavMenuItems(locOpt);
                let arr = List.map(m -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "id"       => ToJson.toJson(m#id),
                    "location" => JString(m#location),
                    "label"    => JString(m#label),
                    "url"      => JString(m#url),
                    "position" => ToJson.toJson(m#position)
                })), items);
                Ok(("menus", JArray(List.toVector(arr))))

            case "policies" =>
                let pols = ContentAndAccessStore.listPolicies();
                let arr = List.map(p -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "kind"  => JString(p#kind),
                    "title" => JString(p#title),
                    "body"  => JString(p#body)
                })), pols);
                Ok(("policies", JArray(List.toVector(arr))))

            case "markets" =>
                let mkts = ContentAndAccessStore.listMarkets();
                let arr = List.map(m -> GraphQl.projectObject(f#selections, JObject(Map#{
                    "storeViewCode" => JString(m#storeViewCode),
                    "countriesCsv"  => JString(m#countriesCsv),
                    "taxInclusive"  => JBool(m#taxInclusive),
                    "dutyRateBps"   => ToJson.toJson(m#dutyRateBps)
                })), mkts);
                Ok(("markets", JArray(List.toVector(arr))))

            case unknown =>
                Err("Unknown GraphQL field '${unknown}'")
        }

    def productGqlObj(p: Product, productType: String, taxClass: String): Json =
        JObject(Map#{
            "id"          => ToJson.toJson(p#id),
            "sku"         => JString(p#sku),
            "slug"        => JString(p#slug),
            "name"        => JString(p#name),
            "category"    => JString(p#category),
            "vendor"      => JString(p#vendor),
            "status"      => JString(p#status),
            "description" => JString(p#description),
            "priceCents"  => ToJson.toJson(p#priceCents),
            "stock"       => ToJson.toJson(p#stock),
            "productType" => JString(productType),
            "taxClass"    => JString(taxClass)
        })
}
