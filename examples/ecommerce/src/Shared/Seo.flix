pub mod Shared.Seo {
    use Shared.Domain.{BlogArticle, CmsPage, Collection, Product, ProductVariant, StorePolicy, StoreSettings}
    use weft::Weft.Json

    ///
    /// Generates `/robots.txt` pointing crawlers to the live sitemap and excluding private paths.
    ///
    pub def robotsTxt(baseUrl: String): String = {
        let base = stripTrailingSlash(baseUrl);
        "User-agent: *\n" +
        "Allow: /\n" +
        "Disallow: /admin\n" +
        "Disallow: /account\n" +
        "Disallow: /cart\n" +
        "Disallow: /checkout\n" +
        "Disallow: /api\n" +
        "Disallow: /setup\n" +
        "Sitemap: ${base}/sitemap.xml\n"
    }

    ///
    /// Generates a standards-compliant `/sitemap.xml` covering storefront home, collections,
    /// active products, and published CMS pages.
    ///
    pub def sitemapXml(
        baseUrl: String,
        products: List[Product],
        collections: List[Collection],
        pages: List[CmsPage],
        articles: List[BlogArticle],
        policies: List[StorePolicy]
    ): String = {
        let base = stripTrailingSlash(baseUrl);
        let staticUrls =
            urlEntry("${base}/", "daily", "1.0") ::
            urlEntry("${base}/collections", "weekly", "0.8") ::
            urlEntry("${base}/blog", "weekly", "0.7") ::
            urlEntry("${base}/contact", "monthly", "0.5") ::
            urlEntry("${base}/track", "monthly", "0.4") ::
            Nil;
        let colUrls = List.map(c ->
            urlEntry("${base}/collections/${escapeXml(c#handle)}", "weekly", "0.8"),
            collections
        );
        let prodUrls = List.filter(p -> p#status == "active", products)
            |> List.map(p -> urlEntry("${base}/products/${escapeXml(p#slug)}", "daily", "0.9"));
        let pageUrls = List.filter(pg -> pg#published, pages)
            |> List.map(pg -> urlEntry("${base}/pages/${escapeXml(pg#handle)}", "monthly", "0.6"));
        let blogUrls = List.filter(a -> a#published, articles)
            |> List.map(a -> urlEntry("${base}/blog/${escapeXml(a#slug)}", "weekly", "0.7"));
        let polUrls = List.map(pol -> urlEntry("${base}/policies/${escapeXml(pol#kind)}", "monthly", "0.4"), policies);
        let allEntries = List.flatten(staticUrls :: colUrls :: prodUrls :: pageUrls :: blogUrls :: polUrls :: Nil);
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
        "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n" +
        String.intercalate("\n", allEntries) +
        "\n</urlset>\n"
    }

    ///
    /// Generates Schema.org `Product` + `Offer` JSON-LD markup for rich search engine snippets.
    ///
    pub def productJsonLd(
        baseUrl: String,
        settings: StoreSettings,
        prod: Product,
        selected: ProductVariant
    ): String = {
        let base = stripTrailingSlash(baseUrl);
        let avail =
            if (selected#stock > 0 or not selected#trackInventory) "https://schema.org/InStock"
            else "https://schema.org/OutOfStock";
        let dollars = selected#priceCents / 100i64;
        let rem = Int64.modulo(selected#priceCents, 100i64);
        let padRem = if (rem < 10i64) "0${rem}" else "${rem}";
        let priceDecimal = "${dollars}.${padRem}";
        let j = Json.obj(
            ("@context",    Json.str("https://schema.org")) ::
            ("@type",       Json.str("Product")) ::
            ("name",        Json.str(prod#name)) ::
            ("sku",         Json.str(selected#sku)) ::
            ("description", Json.str(if (String.isEmpty(prod#metaDescription)) prod#description else prod#metaDescription)) ::
            ("brand",       Json.obj(("@type", Json.str("Brand")) :: ("name", Json.str(prod#vendor)) :: Nil)) ::
            ("offers",      Json.obj(
                ("@type",         Json.str("Offer")) ::
                ("url",           Json.str("${base}/products/${prod#slug}?variant=${selected#id}")) ::
                ("priceCurrency", Json.str(settings#currencyCode)) ::
                ("price",         Json.str(priceDecimal)) ::
                ("availability",  Json.str(avail)) ::
                Nil
            )) ::
            Nil
        );
        // Prevent </script> injection inside raw script tag
        String.replace({src = "</"}, {dst = "<\\/"}, Json.encode(j))
    }

    def urlEntry(loc: String, changefreq: String, priority: String): String =
        "  <url><loc>${loc}</loc><changefreq>${changefreq}</changefreq><priority>${priority}</priority></url>"

    def escapeXml(s: String): String =
        s
            |> String.replace({src = "&"}, {dst = "&amp;"})
            |> String.replace({src = "<"}, {dst = "&lt;"})
            |> String.replace({src = ">"}, {dst = "&gt;"})
            |> String.replace({src = "\""}, {dst = "&quot;"})
            |> String.replace({src = "'"}, {dst = "&apos;"})

    def stripTrailingSlash(s: String): String =
        match String.stripSuffix({substr = "/"}, String.trim(s)) {
            case Some(t) => t
            case None    => String.trim(s)
        }

}
