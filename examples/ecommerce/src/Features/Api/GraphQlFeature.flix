pub mod Features.Api.GraphQlFeature {
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.StoreSettingsStore
    use Features.Pricing.PricingRuleStore
    use Features.StoreViews.StoreViewStore
    use Shared.Domain
    use Shared.Domain.{CartLine, CatalogFilter, Product}
    use Shared.GraphQl
    use Shared.GraphQl.GqlField
    use Shared.ModifierEngine
    use weft::Weft.Json
    use weft::Weft.Page
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Status

    ///
    /// Magento CE-compatible Storefront GraphQL endpoint (`POST /graphql` and `GET /graphql`)
    /// supporting both read queries and cart/newsletter mutations.
    ///
    pub def routes(): Router[{Req, Random, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore}] =
        Router.empty()
            |> Router.post("/graphql", executeGraphQlPost)
            |> Router.get("/graphql", executeGraphQlGet)

    pub def executeGraphQlGet(): Response \ {Req, Random, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore} =
        match Req.queryParam("query") {
            case Some(q) if not String.isEmpty(String.trim(q)) =>
                executeQueryStr(q)
            case _ =>
                Json.toResponse(Json.obj(
                    ("endpoint", Json.str("/graphql")) ::
                    ("queries", Json.arr(
                        Json.str("storeConfig { storeName currencyCode currencySymbol freeShipThresholdCents }") ::
                        Json.str("storeViews { code name locale currencyCode rateBps }") ::
                        Json.str("products(search: \"coffee\", category: \"coffee\", pageSize: 10) { id sku slug name priceCents stock productType }") ::
                        Json.str("product(slug: \"ethiopia-yirgacheffe\") { id sku name priceCents attributes tierPrices modifierGroups variants }") ::
                        Json.str("categories { id slug name parentId description }") ::
                        Json.str("collections { id handle title collectionType }") ::
                        Json.str("cmsBlocks(identifier: \"home_promo\") { identifier title content }") ::
                        Json.str("cmsPage(handle: \"our-story\") { handle title body }") ::
                        Json.str("searchTerms { queryText synonymFor hits }") ::
                        Json.str("cart(cartId: \"...\") { cartId itemCount subtotalCents items }") ::
                        Nil
                    )) ::
                    ("mutations", Json.arr(
                        Json.str("mutation { createEmptyCart }") ::
                        Json.str("mutation { addSimpleProductsToCart(cartId: \"...\", sku: \"COF-ETH-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }") ::
                        Json.str("mutation { applyCouponToCart(cartId: \"...\", couponCode: \"WELCOME10\") { cartId couponCode discountCents totalCents } }") ::
                        Json.str("mutation { subscribeEmailToNewsletter(email: \"user@example.com\") { email status } }") ::
                        Nil
                    )) ::
                    Nil
                ))
        }

    pub def executeGraphQlPost(): Response \ {Req, Random, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore} = {
        let rawBody = Req.body();
        match GraphQl.parseRequest(rawBody) {
            case Err(msg) =>
                Json.toResponse(Json.obj(
                    ("errors", Json.arr(Json.obj(("message", Json.str(msg)) :: Nil) :: Nil)) ::
                    Nil
                )) |> Response.withStatus(Status.badRequest())
            case Ok(doc) =>
                executeDoc(doc)
        }
    }

    def executeQueryStr(q: String): Response \ {Random, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore} =
        match GraphQl.parseQuery(q) {
            case Err(msg) =>
                Json.toResponse(Json.obj(
                    ("errors", Json.arr(Json.obj(("message", Json.str(msg)) :: Nil) :: Nil)) ::
                    Nil
                )) |> Response.withStatus(Status.badRequest())
            case Ok(doc) =>
                executeDoc(doc)
        }

    def executeDoc(doc: GraphQl.GqlDocument): Response \ {Random, CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore} = {
        let resolver = if (doc#operation == "mutation") resolveMutationField else resolveQueryField;
        let resolved = List.map(resolver, doc#fields);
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

    def resolveMutationField(f: GqlField): Result[String, (String, Json)] \ {Random, CatalogStore, InventoryStore, StoreSettingsStore, StoreViewStore, ModifierStore, CartStore} =
        match f#name {
            case "createEmptyCart" =>
                let cartId = "gql-${Random.tokenHex(8)}";
                Ok(("createEmptyCart", Json.str(cartId)))

            case "addSimpleProductsToCart" =>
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

            case "applyCouponToCart" =>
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

            case "subscribeEmailToNewsletter" =>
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

            case unknown =>
                Err("Unknown GraphQL mutation '${unknown}'")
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

    def resolveQueryField(f: GqlField): Result[String, (String, Json)] \ {CatalogStore, InventoryStore, CollectionStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, CartStore} =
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
