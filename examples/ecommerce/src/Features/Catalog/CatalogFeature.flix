pub mod Features.Catalog.CatalogFeature {
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CatalogViews
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ReviewStore
    use Features.Catalog.StoreSettingsStore
    use Features.Catalog.TransferAndMetaStore
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StorefrontExtrasFeature
    use Features.StoreViews.StoreViewStore
    use Shared.Codecs
    use Shared.Domain
    use Shared.Domain.{CatalogFilter, ProductVariant}
    use Shared.PricingEngine
    use Shared.Seo
    use Time.Clock
    use weft::Weft.Accept
    use weft::Weft.Cache
    use weft::Weft.Codec
    use weft::Weft.FormView
    use weft::Weft.View
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use Util.Json
    use Util.Json.Json.{JArray, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Middleware
    use weft::Weft.OptionalAuth
    use weft::Weft.Page
    use weft::Weft.Auth
    use weft::Weft.Auth.Principal
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.SseEvent
    use weft::Weft.Status
    use weft::Weft.ValidationError
    // --- Slice Route Builders ---

    pub def publicReadRoutes(baseUrl: String): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, CollectionStore, ReviewStore, StoreSettingsStore, CartStore, UserStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.get("/", homePage)
            |> Router.get("/products/grid", productGridPartial)
            |> Router.get("/products/:slug", () -> productDetail(baseUrl))
            |> Router.get("/products/:slug/variant", productVariantPartial)
            |> Router.get("/collections", collectionsIndex)
            |> Router.get("/collections/:handle", collectionDetail)
            |> Router.get("/pages/:handle", cmsPage)
            |> Router.get("/robots.txt", () -> robotsTxt(baseUrl))
            |> Router.get("/sitemap.xml", () -> sitemapXml(baseUrl))

    pub def publicMutationRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, ReviewStore, StoreSettingsStore}] =
        Router.empty()
            |> Router.post("/products/:slug/reviews", createReview)

    pub def mediaRoutes(): Router[{Req, HttpError, CatalogStore}] =
        Router.empty()
            |> Router.get("/media/products/:id", productImage)
            |> Router.get("/media/images/:id", galleryImage)

    pub def apiRoutes(): Router[{Req, CatalogStore, InventoryStore, CollectionStore, Cache, Clock}] =
        Router.empty()
            |> Router.get("/products", apiListProducts)
            |> Router.get("/products/:slug", apiGetProduct)
            |> Router.get("/collections", apiListCollections)
            |> Router.get("/events/catalog", apiCatalogEvents)
            |> Router.withMiddleware(Middleware.routeErrorJson)

    // --- Storefront Handlers ---

    pub def homePage(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, CollectionStore, StoreSettingsStore, CartStore, UserStore, StoreViewStore, ProductExtrasStore, ContentAndAccessStore} = {
        if (not UserStore.hasAnyAdmin()) {
            Response.seeOther("/setup")
        } else {
            let baseSettings = StoreSettingsStore.getStoreSettings();
            let storeViews = StoreViewStore.listStoreViews(true);
            let activeView = StorefrontExtrasFeature.activeStoreView();
            let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
            let categories = CatalogStore.listCategories();
            let rawFilter = parseCatalogFilter(6);
            let activeAttrOpt = parseActiveAttributeFilter();
            // Commerce Search Terms Analytics, Redirects & Synonyms
            let searchRedirectOpt = match rawFilter#search {
                case Some(q) =>
                    match StoreViewStore.recordSearchQuery(q) {
                        case Some(st) if String.startsWith({prefix = "/"}, st#redirectUrl) => Some(st#redirectUrl)
                        case _ => None
                    }
                case None => None
            };
            match searchRedirectOpt {
                case Some(redir) => Response.seeOther(redir)
                case None =>
                    let effFilter = applySearchSynonym(rawFilter);
                    let rawPg = listProductsWithAttrFilter(effFilter, activeAttrOpt);
                    let pg = convertPagePrices(activeView#rateBps, rawPg);
                    let collections = CollectionStore.listCollections();
                    let promoBlock = StoreViewStore.findCmsBlock("home_promo");
                    let facets = ProductExtrasStore.listAllAttributeFacets();
                    let navMenus = ContentAndAccessStore.listNavMenuItems(Some("header"));
                    let cartCount = Shared.CartContext.currentCount();
                    let flashOk = Session.takeFlash("ok");
                    let flashErr = Session.takeFlash("err");
                    IntoResponse.intoResponse(
                        CatalogViews.catalogPage(
                            settings, storeViews, activeView, promoBlock, categories,
                            OptionalAuth.current(), cartCount, effFilter, collections,
                            facets, activeAttrOpt, navMenus, pg, flashOk, flashErr
                        )
                    )
            }
        }
    }

    pub def productGridPartial(): Response \ {Req, HttpError, Session, Random, CatalogStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore} = {
        let baseSettings = StoreSettingsStore.getStoreSettings();
        let activeView = StorefrontExtrasFeature.activeStoreView();
        let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
        let rawFilter = parseCatalogFilter(6);
        let activeAttrOpt = parseActiveAttributeFilter();
        let _ = match rawFilter#search {
            case Some(q) => StoreViewStore.recordSearchQuery(q)
            case None    => None
        };
        let effFilter = applySearchSynonym(rawFilter);
        let pg = convertPagePrices(activeView#rateBps, listProductsWithAttrFilter(effFilter, activeAttrOpt));
        Htmx.fragment(CatalogViews.productGridPartial(settings, effFilter, pg))
    }

    def parseActiveAttributeFilter(): Option[(String, String)] \ Req =
        match (Req.queryParam("attr_code"), Req.queryParam("attr_value")) {
            case (Some(c), Some(v)) if not String.isEmpty(String.trim(c)) and not String.isEmpty(String.trim(v)) =>
                Some((String.trim(c), String.trim(v)))
            case _ => None
        }

    def listProductsWithAttrFilter(filter: CatalogFilter, activeAttrOpt: Option[(String, String)]): Page[Domain.Product] \ {CatalogStore, ProductExtrasStore} =
        match activeAttrOpt {
            case None => CatalogStore.listProducts(filter)
            case Some((code, value)) =>
                let allowedIds = ProductExtrasStore.findProductIdsByAttribute(code, value);
                let wide = CatalogStore.listProducts({ page = 1, perPage = 200 | filter });
                let matched = List.filter(p -> List.memberOf(p#id, allowedIds), Page.items(wide));
                let pgNum = Int32.max(1, filter#page);
                let perPg = Int32.max(1, filter#perPage);
                let offset = (pgNum - 1) * perPg;
                let slice = matched |> List.drop(offset) |> List.take(perPg);
                Page.make(slice, pgNum, perPg, Int32.toInt64(List.length(matched)))
        }

    ///
    /// Product detail with RFC 9110 `Accept` content negotiation (`Weft.Accept`),
    /// multi-image gallery, wishlist state, related products, JSON-LD SEO markup,
    /// and Enterprise Commerce Tier Pricing, EAV Attributes, Downloadable Links, Up-Sells & Recently Viewed.
    ///
    pub def productDetail(baseUrl: String): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, ReviewStore, StoreSettingsStore, CartStore, UserStore, StoreViewStore, ProductExtrasStore, PricingRuleStore, ModifierStore, TransferAndMetaStore, SubscriptionStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let variants = InventoryStore.listVariants(prod#id);
        if (Accept.prefersJson(Req.current())) {
            Response.encodeJson(JObject(Map#{
                "product"  => Domain.productToJson(prod),
                "variants" => JArray(List.toVector(List.map(Domain.variantToJson, variants)))
            }))
        } else {
            let baseSettings = StoreSettingsStore.getStoreSettings();
            let activeView = StorefrontExtrasFeature.activeStoreView();
            let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
            let convProd = convertProductPrice(activeView#rateBps, prod);
            let convVariants = List.map(v -> convertVariantPrice(activeView#rateBps, v), variants);
            let requestedVarId = Req.optionalInt64Query("variant");
            let selectedVariant = pickVariant(convProd, convVariants, requestedVarId);
            let gallery = CatalogStore.listProductImages(prod#id);
            let selectedImgId = Req.optionalInt64Query("img");
            let reviews = ReviewStore.listReviews(prod#id);
            let related = CatalogStore.listRelatedProducts(prod#id, prod#category, 3)
                |> List.map(p -> convertProductPrice(activeView#rateBps, p));
            let meta = ProductExtrasStore.getProductMeta(prod#id);
            let attrs = ProductExtrasStore.listAttributes(prod#id);
            let tiers = PricingRuleStore.listTierPrices(prod#id);
            let dlLinks = ProductExtrasStore.listDownloadableLinks(prod#id);
            let upsells = ProductExtrasStore.listProductLinks(prod#id, "upsell")
                |> List.filterMap(l -> CatalogStore.findById(l#linkedProductId));
            let groupedChildren = if (meta#productType == "grouped")
                ProductExtrasStore.listProductLinks(prod#id, "grouped")
                    |> List.filterMap(l -> CatalogStore.findById(l#linkedProductId))
            else Nil;
            let modifierGroups = ModifierStore.listModifierGroupsForProduct(prod#id);
            let metafields = TransferAndMetaStore.listMetafields("product", prod#id, true);
            let sellingPlans = SubscriptionStore.listSellingPlans(true);
            let recentIds = StorefrontExtrasFeature.recordRecentlyViewed(prod#id);
            let recentlyViewed = List.filterMap(rid -> CatalogStore.findById(rid), recentIds);
            let isWishlisted = match Option.flatMap(Int64.fromString, OptionalAuth.userId()) {
                case Some(uid) => List.memberOf(prod#id, UserStore.listWishlistProductIds(uid))
                case None      => false
            };
            let defaultAuthor = Option.map(Auth.principalName, OptionalAuth.current()) |> Option.getWithDefault("");
            let initMap = Map#{ "author_name" => defaultAuthor, "rating" => "5" };
            let reviewForm = FormView.fromMap(Codecs.reviewFormCodec(), initMap, ValidationError.empty())
                |> FormView.withSessionCsrf
                |> FormView.withIdPrefix("rev-");
            let cartCount = Shared.CartContext.currentCount();
            let flashOk = Session.takeFlash("ok");
            let flashErr = Session.takeFlash("err");
            let jsonLd = Seo.productJsonLd(baseUrl, settings, convProd, selectedVariant);
            IntoResponse.intoResponse(
                CatalogViews.productDetailPage(
                    settings, activeView, OptionalAuth.current(), cartCount, convProd, convVariants, selectedVariant,
                    gallery, selectedImgId, isWishlisted, reviews, related,
                    meta, attrs, tiers, dlLinks, upsells, recentlyViewed,
                    modifierGroups, groupedChildren, metafields, sellingPlans,
                    reviewForm, jsonLd, flashOk, flashErr
                )
            )
        }
    }

    pub def productVariantPartial(): Response \ {Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, StoreViewStore, ProductExtrasStore, ModifierStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let baseSettings = StoreSettingsStore.getStoreSettings();
        let activeView = StorefrontExtrasFeature.activeStoreView();
        let settings = StorefrontExtrasFeature.applyStoreViewSettings(baseSettings, activeView);
        let convProd = convertProductPrice(activeView#rateBps, prod);
        let variants = InventoryStore.listVariants(prod#id)
            |> List.map(v -> convertVariantPrice(activeView#rateBps, v));
        let vidOpt = Req.optionalInt64Query("variant_id");
        let selected = pickVariant(convProd, variants, vidOpt);
        let meta = ProductExtrasStore.getProductMeta(prod#id);
        let groupedChildren = if (meta#productType == "grouped")
            ProductExtrasStore.listProductLinks(prod#id, "grouped")
                |> List.filterMap(l -> CatalogStore.findById(l#linkedProductId))
        else Nil;
        let modifierGroups = ModifierStore.listModifierGroupsForProduct(prod#id);
        Htmx.fragment(CatalogViews.variantBuyPanelPartial(settings, convProd, variants, selected, modifierGroups, groupedChildren))
            |> Htmx.withReplaceUrl("/products/${prod#slug}?variant=${selected#id}")
    }

    pub def createReview(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, ReviewStore, StoreSettingsStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let rawForm = Req.formParams();
        let codec = Codecs.reviewFormCodec();
        match Codec.decodeFormMap(codec, rawForm) {
            case Err(errs) =>
                let fv = FormView.fromMap(codec, rawForm, errs)
                    |> FormView.withSessionCsrf
                    |> FormView.withIdPrefix("rev-");
                if (Htmx.wantsFragment())
                    Htmx.fragmentWithStatus(
                        Status.unprocessableEntity(),
                        CatalogViews.reviewsSectionPartial(prod, ReviewStore.listReviews(prod#id), fv, None)
                    )
                else {
                    Session.putFlash("err", "Please check your review fields: ${ValidationError.summary(errs)}");
                    Response.seeOther("/products/${slug}")
                }
            case Ok(inp) =>
                let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
                let isVerified = Option.nonEmpty(uidOpt);
                let _ = ReviewStore.addReview(prod#id, uidOpt, inp#authorName, inp#rating, inp#title, inp#body, isVerified);
                let freshForm = FormView.fromMap(codec, Map#{ "rating" => "5" }, ValidationError.empty())
                    |> FormView.withSessionCsrf
                    |> FormView.withIdPrefix("rev-");
                let updatedReviews = ReviewStore.listReviews(prod#id);
                if (Htmx.wantsFragment())
                    Htmx.fragment(CatalogViews.reviewsSectionPartial(prod, updatedReviews, freshForm, Some("Thank you! Your review has been published.")))
                        |> Htmx.withTrigger("review:created")
                else {
                    Session.putFlash("ok", "Thank you! Your review has been published.");
                    Response.seeOther("/products/${slug}")
                }
        }
    }

    pub def collectionsIndex(): View \ {OptionalAuth, Session, Random, CollectionStore, StoreSettingsStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let cols = CollectionStore.listCollections();
        CatalogViews.collectionsIndexPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), cols)
    }

    pub def collectionDetail(): View \ {Req, HttpError, OptionalAuth, Session, Random, CollectionStore, StoreSettingsStore, CartStore} = {
        let handle = Req.requireParam("handle");
        let col = CollectionStore.findCollectionByHandle(handle)
            |> HttpError.orNotFound("Collection '${handle}' not found");
        let prods = CollectionStore.listProductsInCollection(col);
        let settings = StoreSettingsStore.getStoreSettings();
        CatalogViews.collectionDetailPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), col, prods)
    }

    pub def cmsPage(): View \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
        let handle = Req.requireParam("handle");
        let page = StoreSettingsStore.findCmsPage(handle)
            |> Option.filter(p -> p#published)
            |> HttpError.orNotFound("Page '${handle}' not found");
        let settings = StoreSettingsStore.getStoreSettings();
        CatalogViews.cmsPageView(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), page)
    }

    pub def robotsTxt(baseUrl: String): Response =
        Response.text(Seo.robotsTxt(baseUrl))
            |> Response.withHeader("Content-Type", "text/plain; charset=utf-8")

    pub def sitemapXml(baseUrl: String): Response \ {CatalogStore, CollectionStore, StoreSettingsStore, ContentAndAccessStore} = {
        let prods = CatalogStore.listAllProducts();
        let cols = CollectionStore.listCollections();
        let pages = StoreSettingsStore.listCmsPages(false);
        let articles = ContentAndAccessStore.listBlogArticles(false);
        let policies = ContentAndAccessStore.listPolicies();
        Response.text(Seo.sitemapXml(baseUrl, prods, cols, pages, articles, policies))
            |> Response.withHeader("Content-Type", "application/xml; charset=utf-8")
    }

    pub def productImage(): Response \ {Req, HttpError, CatalogStore} = {
        let pid = Req.requireInt64Param("id");
        let img = CatalogStore.findImage(pid)
            |> HttpError.orNotFound("Image for product #${pid} not found");
        Response.bytes(img#mime, img#data)
            |> Response.withHeader("Cache-Control", "public, max-age=3600")
    }

    pub def galleryImage(): Response \ {Req, HttpError, CatalogStore} = {
        let imgId = Req.requireInt64Param("id");
        let img = CatalogStore.findProductImageById(imgId)
            |> HttpError.orNotFound("Gallery image #${imgId} not found");
        Response.bytes(img#mime, img#data)
            |> Response.withHeader("Cache-Control", "public, max-age=3600")
    }

    // --- Storefront Cached JSON & SSE API ---

    pub def apiListProducts(): Json \ {Req, HttpError, CatalogStore, Cache, Clock} = {
        let perPage = Req.optionalIntQuery("per_page") |> Option.getWithDefault(12);
        let filter = parseCatalogFilter(perPage);
        let cacheKey = catalogApiCacheKey(filter);
        Cache.rememberJson(cacheKey, 30000i64, () -> {
            let pg = CatalogStore.listProducts(filter);
            Page.toJson(Domain.productToJson, pg)
        })
    }

    pub def apiGetProduct(): Json \ {Req, HttpError, CatalogStore, InventoryStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let variants = InventoryStore.listVariants(prod#id);
        JObject(Map#{
            "id"          => ToJson.toJson(prod#id),
            "sku"         => JString(prod#sku),
            "slug"        => JString(prod#slug),
            "name"        => JString(prod#name),
            "category"    => JString(prod#category),
            "vendor"      => JString(prod#vendor),
            "status"      => JString(prod#status),
            "description" => JString(prod#description),
            "priceCents"  => ToJson.toJson(prod#priceCents),
            "stock"       => ToJson.toJson(prod#stock),
            "variants"    => JArray(List.toVector(List.map(Domain.variantToJson, variants)))
        })
    }

    pub def apiListCollections(): Json \ {CollectionStore} = {
        let cols = CollectionStore.listCollections();
        JObject(Map#{"collections" => JArray(List.toVector(List.map(Domain.collectionToJson, cols)))})
    }

    pub def apiCatalogEvents(): Response \ {CatalogStore} = {
        let prods = CatalogStore.listAllProducts();
        let inStockCount = List.count(p -> p#stock > 0, prods);
        let summaryEv = SseEvent.namedJson(
            "catalog.summary",
            JObject(Map#{
                "totalProducts"   => ToJson.toJson(List.length(prods)),
                "inStockProducts" => ToJson.toJson(inStockCount)
            })
        ) |> SseEvent.withId("summary");
        let productEvs = List.map(p ->
            SseEvent.namedJson("catalog.item", Domain.productToJson(p))
                |> SseEvent.withId("prod-${p#id}")
        , prods);
        Response.sseEvents(summaryEv :: productEvs)
    }

    // --- Helpers ---

    def applySearchSynonym(filter: CatalogFilter): CatalogFilter \ {StoreViewStore} =
        match filter#search {
            case Some(q) =>
                let clean = String.toLowerCase(String.trim(q));
                match List.find(t -> String.toLowerCase(t#queryText) == clean and not String.isEmpty(String.trim(t#synonymFor)), StoreViewStore.listSearchTerms()) {
                    case Some(st) => { search = Some(st#synonymFor) | filter }
                    case None     => filter
                }
            case None => filter
        }

    def convertProductPrice(rateBps: Int64, p: Shared.Domain.Product): Shared.Domain.Product =
        if (rateBps == 10000i64) p
        else {
            priceCents          = PricingEngine.convertCurrencyCents(p#priceCents, rateBps),
            compareAtPriceCents = Option.map(c -> PricingEngine.convertCurrencyCents(c, rateBps), p#compareAtPriceCents)
            | p
        }

    def convertVariantPrice(rateBps: Int64, v: ProductVariant): ProductVariant =
        if (rateBps == 10000i64) v
        else {
            priceCents          = PricingEngine.convertCurrencyCents(v#priceCents, rateBps),
            compareAtPriceCents = Option.map(c -> PricingEngine.convertCurrencyCents(c, rateBps), v#compareAtPriceCents)
            | v
        }

    def convertPagePrices(rateBps: Int64, pg: Page[Shared.Domain.Product]): Page[Shared.Domain.Product] =
        if (rateBps == 10000i64) pg
        else Page.map(p -> convertProductPrice(rateBps, p), pg)

    def pickVariant(prod: Shared.Domain.Product, variants: List[ProductVariant], vidOpt: Option[Int64]): ProductVariant = {
        let fallback: ProductVariant = {
            id = prod#defaultVariantId, productId = prod#id, title = "Default",
            sku = prod#sku, option1 = "Default", option2 = "",
            priceCents = prod#priceCents, compareAtPriceCents = prod#compareAtPriceCents,
            costCents = prod#priceCents / 2i64, stock = prod#stock, committed = 0,
            trackInventory = true, weightGrams = 250, position = 1
        };
        match vidOpt {
            case Some(vid) =>
                match List.find(v -> v#id == vid, variants) {
                    case Some(found) => found
                    case None        => Option.getWithDefault(fallback, List.head(variants))
                }
            case None =>
                Option.getWithDefault(fallback, List.head(variants))
        }
    }

    def catalogApiCacheKey(f: CatalogFilter): String = {
        let q = Option.getWithDefault("", f#search);
        let cat = Option.getWithDefault("", f#category);
        let tag = Option.getWithDefault("", f#tag);
        let mn = Option.map(x -> "${x}", f#minPriceCents) |> Option.getWithDefault("");
        let mx = Option.map(x -> "${x}", f#maxPriceCents) |> Option.getWithDefault("");
        let st = if (f#inStockOnly) "1" else "0";
        "catalog:api:q=${q}:cat=${cat}:tag=${tag}:mn=${mn}:mx=${mx}:st=${st}:sort=${f#sort}:p=${f#page}:pp=${f#perPage}"
    }

    def parseCatalogFilter(defaultPerPage: Int32): CatalogFilter \ {Req, HttpError} = {
        let q = Req.queryParam("q") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let cat = Req.queryParam("category") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let tag = Req.queryParam("tag") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let minDollars = Req.optionalInt64Query("min_price");
        let maxDollars = Req.optionalInt64Query("max_price");
        let inStock = Req.queryParam("in_stock") == Some("1");
        let sort = Req.queryParam("sort") |> Option.getWithDefault("featured");
        let pg = Req.optionalIntQuery("page") |> Option.getWithDefault(1);
        {
            search        = q,
            category      = cat,
            collection    = None,
            tag           = tag,
            minPriceCents = Option.map(d -> d * 100i64, minDollars),
            maxPriceCents = Option.map(d -> d * 100i64, maxDollars),
            inStockOnly   = inStock,
            sort          = sort,
            page          = Page.normalizePage(pg),
            perPage       = Page.clampPerPage(24, defaultPerPage)
        }
    }

}
