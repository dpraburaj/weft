pub mod Features.Catalog.CatalogFeature {
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CatalogViews
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ReviewStore
    use Features.Catalog.StoreSettingsStore
    use Shared.Codecs
    use Shared.Domain
    use Shared.Domain.{CatalogFilter, ProductVariant}
    use Shared.Seo
    use Time.Clock
    use weft::Weft.Accept
    use weft::Weft.Cache
    use weft::Weft.Codec
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.IntoResponse
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.OptionalAuth
    use weft::Weft.Page
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.SseEvent
    use weft::Weft.Status
    use weft::Weft.ValidationErrors

    // --- Slice Route Builders ---

    pub def publicReadRoutes(baseUrl: String): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, CollectionStore, ReviewStore, StoreSettingsStore, CartStore, UserStore}] =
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

    pub def homePage(): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, CollectionStore, StoreSettingsStore, CartStore, UserStore} = {
        if (not UserStore.hasAnyAdmin()) {
            Response.seeOther("/setup")
        } else {
            let settings = StoreSettingsStore.getStoreSettings();
            let categories = CatalogStore.listCategories();
            let filter = parseCatalogFilter(6);
            let pg = CatalogStore.listProducts(filter);
            let collections = CollectionStore.listCollections();
            let cartCount = Shared.CartContext.currentCount();
            let flashOk = Session.takeFlash("ok");
            let flashErr = Session.takeFlash("err");
            IntoResponse.intoResponse(
                CatalogViews.catalogPage(settings, categories, OptionalAuth.current(), cartCount, filter, collections, pg, flashOk, flashErr)
            )
        }
    }

    pub def productGridPartial(): Response \ {Req, HttpError, Session, Random, CatalogStore, StoreSettingsStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let filter = parseCatalogFilter(6);
        let pg = CatalogStore.listProducts(filter);
        Htmx.fragment(CatalogViews.productGridPartial(settings, filter, pg))
    }

    ///
    /// Product detail with RFC 9110 `Accept` content negotiation (`Weft.Accept`),
    /// multi-image gallery, wishlist state, related products, and JSON-LD `Product` SEO markup.
    ///
    pub def productDetail(baseUrl: String): Response \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore, InventoryStore, ReviewStore, StoreSettingsStore, CartStore, UserStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let variants = InventoryStore.listVariants(prod#id);
        if (Accept.prefersJson(Req.current())) {
            Json.toResponse(Json.obj(
                ("product",  Domain.productToJson(prod)) ::
                ("variants", Json.arr(List.map(Domain.variantToJson, variants))) ::
                Nil
            ))
        } else {
            let settings = StoreSettingsStore.getStoreSettings();
            let requestedVarId = Req.optionalInt64Query("variant");
            let selectedVariant = pickVariant(prod, variants, requestedVarId);
            let gallery = CatalogStore.listProductImages(prod#id);
            let selectedImgId = Req.optionalInt64Query("img");
            let reviews = ReviewStore.listReviews(prod#id);
            let related = CatalogStore.listRelatedProducts(prod#id, prod#category, 3);
            let isWishlisted = match Option.flatMap(Int64.fromString, OptionalAuth.userId()) {
                case Some(uid) => List.memberOf(prod#id, UserStore.listWishlistProductIds(uid))
                case None      => false
            };
            let defaultAuthor = Option.map(Principal.name, OptionalAuth.current()) |> Option.getWithDefault("");
            let initMap = Map#{ "author_name" => defaultAuthor, "rating" => "5" };
            let reviewForm = FormView.fromMap(Codecs.reviewFormCodec(), initMap, ValidationErrors.empty())
                |> FormView.withSessionCsrf
                |> FormView.withIdPrefix("rev-");
            let cartCount = Shared.CartContext.currentCount();
            let flashOk = Session.takeFlash("ok");
            let flashErr = Session.takeFlash("err");
            let jsonLd = Seo.productJsonLd(baseUrl, settings, prod, selectedVariant);
            IntoResponse.intoResponse(
                CatalogViews.productDetailPage(
                    settings, OptionalAuth.current(), cartCount, prod, variants, selectedVariant,
                    gallery, selectedImgId, isWishlisted, reviews, related, reviewForm, jsonLd, flashOk, flashErr
                )
            )
        }
    }

    pub def productVariantPartial(): Response \ {Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore} = {
        let slug = Req.requireParam("slug");
        let prod = CatalogStore.findBySlug(slug)
            |> HttpError.orNotFound("Product '${slug}' not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let variants = InventoryStore.listVariants(prod#id);
        let vidOpt = Req.optionalInt64Query("variant_id");
        let selected = pickVariant(prod, variants, vidOpt);
        Htmx.fragment(CatalogViews.variantBuyPanelPartial(settings, prod, variants, selected))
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
                    Session.putFlash("err", "Please check your review fields: ${ValidationErrors.summary(errs)}");
                    Response.seeOther("/products/${slug}")
                }
            case Ok(inp) =>
                let uidOpt = Option.flatMap(Int64.fromString, OptionalAuth.userId());
                let isVerified = Option.nonEmpty(uidOpt);
                let _ = ReviewStore.addReview(prod#id, uidOpt, inp#authorName, inp#rating, inp#title, inp#body, isVerified);
                let freshForm = FormView.fromMap(codec, Map#{ "rating" => "5" }, ValidationErrors.empty())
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

    pub def collectionsIndex(): HtmlDoc \ {OptionalAuth, Session, Random, CollectionStore, StoreSettingsStore, CartStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let cols = CollectionStore.listCollections();
        CatalogViews.collectionsIndexPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), cols)
    }

    pub def collectionDetail(): HtmlDoc \ {Req, HttpError, OptionalAuth, Session, Random, CollectionStore, StoreSettingsStore, CartStore} = {
        let handle = Req.requireParam("handle");
        let col = CollectionStore.findCollectionByHandle(handle)
            |> HttpError.orNotFound("Collection '${handle}' not found");
        let prods = CollectionStore.listProductsInCollection(col);
        let settings = StoreSettingsStore.getStoreSettings();
        CatalogViews.collectionDetailPage(settings, OptionalAuth.current(), Shared.CartContext.currentCount(), col, prods)
    }

    pub def cmsPage(): HtmlDoc \ {Req, HttpError, OptionalAuth, Session, Random, StoreSettingsStore, CartStore} = {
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

    pub def sitemapXml(baseUrl: String): Response \ {CatalogStore, CollectionStore, StoreSettingsStore} = {
        let prods = CatalogStore.listAllProducts();
        let cols = CollectionStore.listCollections();
        let pages = StoreSettingsStore.listCmsPages(false);
        Response.text(Seo.sitemapXml(baseUrl, prods, cols, pages))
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
        Json.obj(
            ("id",          Json.int64(prod#id)) ::
            ("sku",         Json.str(prod#sku)) ::
            ("slug",        Json.str(prod#slug)) ::
            ("name",        Json.str(prod#name)) ::
            ("category",    Json.str(prod#category)) ::
            ("vendor",      Json.str(prod#vendor)) ::
            ("status",      Json.str(prod#status)) ::
            ("description", Json.str(prod#description)) ::
            ("priceCents",  Json.int64(prod#priceCents)) ::
            ("stock",       Json.int(prod#stock)) ::
            ("variants",    Json.arr(List.map(Domain.variantToJson, variants))) ::
            Nil
        )
    }

    pub def apiListCollections(): Json \ {CollectionStore} = {
        let cols = CollectionStore.listCollections();
        Json.obj(("collections", Json.arr(List.map(Domain.collectionToJson, cols))) :: Nil)
    }

    pub def apiCatalogEvents(): Response \ {CatalogStore} = {
        let prods = CatalogStore.listAllProducts();
        let inStockCount = List.count(p -> p#stock > 0, prods);
        let summaryEv = SseEvent.namedJson(
            "catalog.summary",
            Json.obj(
                ("totalProducts", Json.int(List.length(prods))) ::
                ("inStockProducts", Json.int(inStockCount)) ::
                Nil
            )
        ) |> SseEvent.withId("summary");
        let productEvs = List.map(p ->
            SseEvent.namedJson("catalog.item", Domain.productToJson(p))
                |> SseEvent.withId("prod-${p#id}")
        , prods);
        Response.sseEvents(summaryEv :: productEvs)
    }

    // --- Helpers ---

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
