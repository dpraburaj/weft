pub mod Specs.StorefrontContracts {
    use weft::Weft.Codec
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.OpenApi
    use weft::Weft.Status

    pub def apiEndpoints(): List[EndpointMeta] = {
        let listProductsEp = Endpoint.get("/api/products")
            |> Endpoint.summary("List catalog products as cached JSON")
            |> Endpoint.tag("Storefront API")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("ProductList"))
            |> Endpoint.invariant("Catalog API responses are cached via Weft.Cache and invalidated on admin edits");
        let getProductEp = Endpoint.get("/api/products/:slug")
            |> Endpoint.summary("Fetch a single product with variants by URL slug")
            |> Endpoint.tag("Storefront API")
            |> Endpoint.pathParam("slug", OpenApi.stringSchema(), "Product slug")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("ProductDetail"))
            |> Endpoint.errorResponse(Status.notFound(), "Product not found");
        let collectionsEp = Endpoint.get("/api/collections")
            |> Endpoint.summary("List manual and automated collections")
            |> Endpoint.tag("Storefront API")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("CollectionList"));
        let sseEp = Endpoint.get("/api/events/catalog")
            |> Endpoint.summary("Stream live catalog summary events via SSE")
            |> Endpoint.tag("Storefront API")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("Emits text/event-stream frames with event: catalog.summary");
        let graphqlEp = Endpoint.post("/graphql")
            |> Endpoint.summary("Execute Magento-compatible Storefront GraphQL queries (products, product, categories, storeConfig, storeViews, cmsBlocks)")
            |> Endpoint.tag("Storefront GraphQL")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("GraphQlResponse"))
            |> Endpoint.errorResponse(Status.badRequest(), "Malformed GraphQL query");
        Endpoint.meta(listProductsEp) ::
        Endpoint.meta(getProductEp) ::
        Endpoint.meta(collectionsEp) ::
        Endpoint.meta(sseEp) ::
        Endpoint.meta(graphqlEp) ::
        Nil
    }

    pub def webEndpoints(): List[EndpointMeta] = {
        let homeEp = Endpoint.get("/")
            |> Endpoint.summary("Browse white-label storefront homepage")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let gridEp = Endpoint.get("/products/grid")
            |> Endpoint.summary("Filter, facet, sort, and paginate catalog products via HTMX")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let detailEp = Endpoint.get("/products/:slug")
            |> Endpoint.summary("View product detail (HTML with JSON-LD SEO or JSON via Accept negotiation)")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let variantEp = Endpoint.get("/products/:slug/variant")
            |> Endpoint.summary("Switch product variant live via HTMX (zero JS)")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let collectionsPageEp = Endpoint.get("/collections")
            |> Endpoint.summary("Browse automated and curated collections")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let collectionDetailEp = Endpoint.get("/collections/:handle")
            |> Endpoint.summary("View products matching a manual or smart collection")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let cmsPageEp = Endpoint.get("/pages/:handle")
            |> Endpoint.summary("View Online Store CMS page")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let robotsEp = Endpoint.get("/robots.txt")
            |> Endpoint.summary("Serve crawler directives and sitemap pointer")
            |> Endpoint.tag("SEO")
            |> Endpoint.textResponse(Status.ok());
        let sitemapEp = Endpoint.get("/sitemap.xml")
            |> Endpoint.summary("Serve dynamic XML sitemap of products, collections & CMS pages")
            |> Endpoint.tag("SEO")
            |> Endpoint.textResponse(Status.ok());
        let cartViewEp = Endpoint.get("/cart")
            |> Endpoint.summary("Inspect variant-aware shopping cart and pricing totals")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let cartAddEp = Endpoint.post("/cart/items")
            |> Endpoint.summary("Add product variant to shopping cart")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Missing or invalid CSRF token")
            |> Endpoint.errorResponse(Status.conflict(), "Requested quantity exceeds available stock")
            |> Endpoint.invariant("All cart mutations require a valid CSRF token (403 on forged requests)")
            |> Endpoint.invariant("Cart quantities cannot exceed available tracked variant inventory");
        let cartQtyEp = Endpoint.post("/cart/items/:id/qty")
            |> Endpoint.summary("Update cart item quantity")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let cartDelEp = Endpoint.delete("/cart/items/:id")
            |> Endpoint.summary("Remove an item from the cart")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let promoEp = Endpoint.post("/cart/promo")
            |> Endpoint.summary("Apply promotional discount code (WELCOME10, SAVE15, FREESHIP)")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let giftCardEp = Endpoint.post("/cart/gift-card")
            |> Endpoint.summary("Apply gift card balance to cart")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let registerEp = Endpoint.post("/register")
            |> Endpoint.summary("Register a new customer account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid or duplicate account registration");
        let loginEp = Endpoint.post("/login")
            |> Endpoint.summary("Sign in to a customer or admin account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid email or password");

        let compareEp = Endpoint.get("/compare")
            |> Endpoint.summary("Side-by-side Magento product comparison with EAV attributes and volume tiers")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let storeSwitchEp = Endpoint.post("/store/switch")
            |> Endpoint.summary("Switch active multi-store view & currency conversion rate")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.seeOther());
        let newsletterEp = Endpoint.post("/newsletter/subscribe")
            |> Endpoint.summary("Subscribe customer email to storefront newsletter")
            |> Endpoint.tag("Marketing")
            |> Endpoint.textResponse(Status.seeOther());
        let downloadsEp = Endpoint.get("/account/downloads")
            |> Endpoint.summary("View customer digital download entitlements")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.ok());

        Endpoint.meta(homeEp) :: Endpoint.meta(gridEp) :: Endpoint.meta(detailEp) ::
        Endpoint.meta(variantEp) :: Endpoint.meta(collectionsPageEp) :: Endpoint.meta(collectionDetailEp) ::
        Endpoint.meta(cmsPageEp) :: Endpoint.meta(robotsEp) :: Endpoint.meta(sitemapEp) ::
        Endpoint.meta(cartViewEp) :: Endpoint.meta(cartAddEp) :: Endpoint.meta(cartQtyEp) ::
        Endpoint.meta(cartDelEp) :: Endpoint.meta(promoEp) :: Endpoint.meta(giftCardEp) ::
        Endpoint.meta(registerEp) :: Endpoint.meta(loginEp) :: Endpoint.meta(compareEp) ::
        Endpoint.meta(storeSwitchEp) :: Endpoint.meta(newsletterEp) :: Endpoint.meta(downloadsEp) :: Nil
    }

}
