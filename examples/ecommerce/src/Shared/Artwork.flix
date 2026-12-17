pub mod Shared.Artwork {
    use Shared.Domain.Product
    use weft::Weft.View
    use weft::Weft.View.raw

    ///
    /// Resolves the static SVG artwork path for a product when no custom image is uploaded.
    /// Served via Weft's `StaticFiles` middleware (`/static/products/*.svg`) with ETag/304 caching.
    ///
    pub def staticArtworkUrl(prod: Product): String =
        match prod#category {
            case "coffee" =>
                if (String.contains({substr = "ETH"}, prod#sku))
                    "/static/products/coffee-eth.svg"
                else if (String.contains({substr = "COL-02"}, prod#sku))
                    "/static/products/coffee-col.svg"
                else if (String.contains({substr = "ESP"}, prod#sku))
                    "/static/products/coffee-esp.svg"
                else
                    "/static/products/coffee-dec.svg"
            case "grinders" =>
                if (String.contains({substr = "HND"}, prod#sku))
                    "/static/products/grinder-hand.svg"
                else
                    "/static/products/grinder-flat.svg"
            case "brewers" =>
                if (String.contains({substr = "KET"}, prod#sku))
                    "/static/products/brewer-kettle.svg"
                else
                    "/static/products/brewer-dripper.svg"
            case _ =>
                if (String.contains({substr = "SCL"}, prod#sku))
                    "/static/products/accessory-scale.svg"
                else
                    "/static/products/accessory-cups.svg"
        }

    pub def productIllustration(prod: Product): View =
        raw(
            "<img class=\"art-svg\" src=\"" +
            staticArtworkUrl(prod) +
            "\" alt=\"" +
            View.escapeHtml(prod#name) +
            "\" loading=\"lazy\">"
        )

    // =========================================================================
    // Crisp 15px Stroke SVG Icons for Shopify-Style Admin Sidebar
    // =========================================================================

    pub def iconHome(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 6.8L8 2.2l5.5 4.6v6.2a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1V6.8z\"/><path d=\"M6 14V9.5h4V14\"/></svg>")

    pub def iconOrders(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2.5\" y=\"2.5\" width=\"11\" height=\"11\" rx=\"1.5\"/><path d=\"M2.5 9.5h3.2l1.1 1.5h2.4l1.1-1.5h3.2\"/></svg>")

    pub def iconDraft(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M4 2.5h5.5L13 6v7.5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-10a1 1 0 0 1 1-1z\"/><path d=\"M9.5 2.5V6H13M5.5 9h5M5.5 11.5h3.5\"/></svg>")

    pub def iconBox(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 1.8L13.5 4.8v6.4L8 14.2 2.5 11.2V4.8L8 1.8z\"/><path d=\"M2.5 4.8L8 7.8l5.5-3M8 7.8v6.4\"/></svg>")

    pub def iconLayers(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2L14 5.2 8 8.4 2 5.2 8 2z\"/><path d=\"M2 8.2L8 11.4l6-3.2M2 11.2L8 14.4l6-3.2\"/></svg>")

    pub def iconWarehouse(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2 6.5L8 2.5l6 4V14H2V6.5z\"/><path d=\"M5.5 14V9.5h5V14\"/></svg>")

    pub def iconUsers(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"6.2\" cy=\"5.5\" r=\"2.4\"/><path d=\"M2 13.5c.4-2.3 2-3.7 4.2-3.7s3.8 1.4 4.2 3.7\"/><path d=\"M10.8 4.2a2 2 0 0 1 0 3.6M12.2 10.2c1.2.4 2 1.5 2.2 3.3\"/></svg>")

    pub def iconTag(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 8.5V3.5a1 1 0 0 1 1-1h5L14 8l-5.5 5.5-6-5z\"/><circle cx=\"5.8\" cy=\"5.8\" r=\".9\"/></svg>")

    pub def iconGift(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2.5\" y=\"6.5\" width=\"11\" height=\"7.5\" rx=\"1\"/><path d=\"M2 4.5h12v2H2zM8 4.5V14M8 4.5C7.6 2.8 5.2 2 5 3.6c-.1.6.7.9 3 .9zm0 0c.4-1.7 2.8-2.5 3-.9.1.6-.7.9-3 .9z\"/></svg>")

    pub def iconChart(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 13.5h11M4.5 13.5V8.5M8 13.5V4.5M11.5 13.5V6.5\"/></svg>")

    pub def iconPage(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"3\" y=\"2\" width=\"10\" height=\"12\" rx=\"1.2\"/><path d=\"M5.5 5.5h5M5.5 8.2h5M5.5 10.8h3\"/></svg>")

    pub def iconSettings(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"8\" cy=\"8\" r=\"2.2\"/><path d=\"M8 2v1.6M8 12.4V14M2 8h1.6M12.4 8H14M3.8 3.8l1.1 1.1M11.1 11.1l1.1 1.1M12.2 3.8l-1.1 1.1M4.9 11.1l-1.1 1.1\"/></svg>")

    pub def iconWebhook(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"4.5\" cy=\"11.5\" r=\"2\"/><circle cx=\"11.5\" cy=\"11.5\" r=\"2\"/><circle cx=\"8\" cy=\"4.5\" r=\"2\"/><path d=\"M6.8 6.2L5.3 9.7M9.2 6.2l1.5 3.5M6.5 11.5h3\"/></svg>")

    pub def iconPlus(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\" stroke-linecap=\"round\"><path d=\"M8 3.2v9.6M3.2 8h9.6\"/></svg>")

    pub def iconAlert(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M8 2.4L14 13H2L8 2.4z\"/><path d=\"M8 6.5v3M8 11.2h.01\"/></svg>")

    pub def iconStore(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M2.5 6l1-3.2h9l1 3.2v1a2 2 0 0 1-4 0 2 2 0 0 1-3 0 2 2 0 0 1-4 0V6z\"/><path d=\"M3.5 9v4.5h9V9\"/></svg>")

    pub def iconActivity(): View =
        raw("<svg class=\"nav-ico\" viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"M1.8 8.2h2.7l1.8-4.5 3.1 8.6 1.8-4.1h3\"/></svg>")

}
