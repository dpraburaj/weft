pub mod Features.StoreViews.StorefrontExtrasViews {
    use Shared.Artwork
    use Shared.Domain.{
        CmsBlock, DownloadableLink, Product, ProductAttribute, ProductMetaInfo, StoreSettings
    }
    use Shared.Money
    use Shared.PricingEngine
    use Shared.PricingEngine.{StoreView, TierPrice}
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, div, each, form, frag, h1Text, h2Text, h3Text,
        href, input, label, link, method, name, option, p, pText, placeholder, section,
        select_, selected, span, spanText, strongText, table, tbody, td, text, th,
        thead, tr, type_, value, when, whenSome
    }

    pub type alias CompareProductBundle = {
        product    = Product,
        meta       = ProductMetaInfo,
        attributes = List[ProductAttribute],
        tiers      = List[TierPrice]
    }

    ///
    /// Storefront multi-store view & currency switcher bar + newsletter strip.
    ///
    pub def storeViewBar(
        views: List[StoreView],
        activeView: StoreView,
        csrfTok: String,
        returnTo: String
    ): View =
        when(List.length(views) > 1,
            div(Vector#{
                cls("store-view-bar"),
                div(Vector#{
                    cls("store-view-meta"),
                    span(Vector#{ cls("mono-meta"), text("STORE VIEW") }),
                    strongText("${activeView#name} · ${activeView#currencyCode} (${activeView#currencySymbol})")
                }),
                form(Vector#{
                    cls("store-view-form"),
                    method("post"),
                    action("/store/switch"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("hidden"), name("return_to"), value(returnTo) }),
                    select_(Vector#{
                        name("store_view"),
                        each(views, v ->
                            option(Vector#{
                                value(v#code),
                                when(v#code == activeView#code, selected()),
                                text("${v#name} (${v#currencyCode})")
                            })
                        )
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Switch") })
                })
            })
        )

    ///
    /// Renders an active Commerce CMS Static Block banner (e.g., `home_promo`).
    ///
    pub def cmsStaticBlockBanner(blockOpt: Option[CmsBlock]): View =
        whenSome(blockOpt, b ->
            div(Vector#{
                cls("cms-block-banner"),
                div(Vector#{
                    span(Vector#{ cls("cms-block-tag"), text("CMS BLOCK · ${b#identifier}") }),
                    strongText(b#title)
                }),
                p(Vector#{ cls("muted"), attr("style", "margin:0.35rem 0 0"), text(b#content) })
            })
        )

    ///
    /// Storefront newsletter subscription strip.
    ///
    pub def newsletterStrip(csrfTok: String): View =
        section(Vector#{
            cls("newsletter-strip"),
            div(Vector#{
                h3Text("Join the Hardware Dispatch"),
                p(Vector#{ cls("muted"), attr("style", "margin:0.25rem 0 0"), text("Early access to new hardware drops, firmware releases, and subscriber-only promotions.") })
            }),
            form(Vector#{
                cls("newsletter-form"),
                method("post"),
                action("/newsletter/subscribe"),
                Shared.Layout.csrfInput(csrfTok),
                input(Vector#{ type_("hidden"), name("return_to"), value("/") }),
                input(Vector#{ type_("text"), name("name"), placeholder("Your name (optional)") }),
                input(Vector#{ type_("email"), name("email"), placeholder("you@example.com"), attr("required", "required") }),
                button(Vector#{ cls("btn-sm"), type_("submit"), text("Subscribe") })
            })
        })

    ///
    /// PDP Enterprise Commerce Extras: Product Type badge, Tier Pricing table, EAV Attributes,
    /// Downloadable Files preview, Compare button, Stock/Price Alert form, Up-Sell & Recently Viewed.
    ///
    pub def pdpProductExtras(
        _settings: StoreSettings,
        activeView: StoreView,
        csrfTok: String,
        prod: Product,
        meta: ProductMetaInfo,
        attrs: List[ProductAttribute],
        tiers: List[TierPrice],
        dlLinks: List[DownloadableLink],
        upsells: List[Product],
        recentlyViewed: List[Product]
    ): View = {
        let sym = activeView#currencySymbol;
        let conv = c -> PricingEngine.convertCurrencyCents(c, activeView#rateBps);
        frag(Vector#{
            // Product Type & Tax Class badges + Compare action
            div(Vector#{
                cls("pdp-extras-bar"),
                div(Vector#{
                    cls("pdp-badges"),
                    span(Vector#{ cls("chip chip-processing"), text("Type: ${meta#productType}") }),
                    span(Vector#{ cls("chip"), text("Tax: ${meta#taxClass}") }),
                    when(not List.isEmpty(dlLinks),
                        span(Vector#{ cls("chip chip-delivered"), text("Instant Digital Download") })
                    )
                }),
                form(Vector#{
                    method("post"),
                    action("/compare/add"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("hidden"), name("product_id"), value("${prod#id}") }),
                    input(Vector#{ type_("hidden"), name("return_to"), value("/products/${prod#slug}") }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("+ Compare") })
                })
            }),
            // Volume Tier Pricing table
            when(not List.isEmpty(tiers),
                div(Vector#{
                    cls("panel pdp-tier-panel"),
                    h3Text("Volume Tier Pricing"),
                    p(Vector#{ cls("muted"), attr("style", "font-size:0.85rem;margin-top:0"), text("Automatically applied in your bag when quantity thresholds are met.") }),
                    table(Vector#{
                        cls("data-table"),
                        thead(Vector#{
                            tr(Vector#{ th(Vector#{ text("Minimum Qty") }), th(Vector#{ text("Unit Price") }), th(Vector#{ text("Group") }) })
                        }),
                        tbody(Vector#{
                            each(tiers, t ->
                                tr(Vector#{
                                    td(Vector#{ strongText("${t#minQty}+ units") }),
                                    td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, conv(t#unitPriceCents))) }),
                                    td(Vector#{ cls("muted"), text(match t#customerGroupId { case Some(gid) => "Group #${gid}" case None => "All Customers" }) })
                                })
                            )
                        })
                    })
                })
            ),
            // Downloadable Digital Deliverables preview
            when(not List.isEmpty(dlLinks),
                div(Vector#{
                    cls("panel pdp-dl-panel"),
                    h3Text("Included Digital Downloads"),
                    p(Vector#{ cls("muted"), attr("style", "font-size:0.85rem;margin-top:0"), text("Unlocked immediately in Account → My Downloads after checkout.") }),
                    each(dlLinks, dl ->
                        div(Vector#{
                            cls("spec-row"),
                            strongText(dl#title),
                            span(Vector#{ cls("mono-meta"), text("Up to ${dl#maxDownloads} downloads") })
                        })
                    )
                })
            ),
            // EAV Technical Attributes
            when(not List.isEmpty(attrs),
                div(Vector#{
                    cls("panel pdp-attrs-panel"),
                    h3Text("Specifications & Attributes"),
                    each(attrs, a ->
                        div(Vector#{
                            cls("spec-row"),
                            spanText(a#attrLabel),
                            strongText(a#attrValue)
                        })
                    )
                })
            ),
            // Back-in-Stock & Price-Drop Alert subscription
            div(Vector#{
                cls("panel pdp-alert-panel"),
                h3Text("Stock & Price-Drop Alerts"),
                p(Vector#{ cls("muted"), attr("style", "font-size:0.85rem;margin-top:0"), text("Get notified by email if this product restocks or drops in price.") }),
                form(Vector#{
                    cls("inline-alert-form"),
                    method("post"),
                    action("/products/${prod#id}/alerts"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("email"), name("email"), placeholder("your@email.com"), attr("required", "required") }),
                    select_(Vector#{
                        name("alert_type"),
                        option(Vector#{ value("stock"), text("Back in Stock") }),
                        option(Vector#{ value("price"), text("Price Drop") })
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Notify Me") })
                })
            }),
            // Up-Sell Products
            when(not List.isEmpty(upsells),
                section(Vector#{
                    cls("related-section"),
                    h2Text("Recommended Upgrades (Up-Sell)"),
                    div(Vector#{
                        cls("product-grid"),
                        each(upsells, up -> miniProductCard(sym, conv, up))
                    })
                })
            ),
            // Recently Viewed Shelf
            when(not List.isEmpty(recentlyViewed),
                section(Vector#{
                    cls("related-section"),
                    h2Text("Recently Viewed"),
                    div(Vector#{
                        cls("product-grid"),
                        each(recentlyViewed, rv -> miniProductCard(sym, conv, rv))
                    })
                })
            )
        })
    }

    def miniProductCard(sym: String, conv: Int64 -> Int64, p: Product): View =
        a(Vector#{
            cls("product-card"),
            href("/products/${p#slug}"),
            div(Vector#{
                cls("product-thumb"),
                if (p#hasImage) View.img("/media/products/${p#id}", p#name)
                else Artwork.productIllustration(p)
            }),
            div(Vector#{
                cls("product-body"),
                span(Vector#{ cls("product-cat"), text(p#category) }),
                h3Text(p#name),
                span(Vector#{ cls("price tabular"), text(Money.formatCentsIn(sym, conv(p#priceCents))) })
            })
        })

    ///
    /// Side-by-side Commerce Product Comparison page (`/compare`).
    ///
    pub def comparePage(
        settings: StoreSettings,
        activeView: StoreView,
        userOpt: Option[Principal],
        cartCount: Int32,
        bundles: List[CompareProductBundle],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = activeView#currencySymbol;
        let conv = c -> PricingEngine.convertCurrencyCents(c, activeView#rateBps);
        let allAttrCodes = bundles
            |> List.flatMap(b -> List.map(a -> (a#attrCode, a#attrLabel), b#attributes))
            |> dedupAttrPairs;
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("page-intro"),
                div(Vector#{ cls("masthead-kicker"), text("SIDE-BY-SIDE COMPARISON") }),
                h1Text("Compare Products"),
                p(Vector#{ cls("muted"), text("Compare pricing, specifications, attributes, and volume tiers across up to 4 items.") })
            }),
            if (List.isEmpty(bundles)) {
                div(Vector#{
                    cls("empty-catalog"),
                    h3Text("Your comparison list is empty"),
                    p(Vector#{ cls("muted"), text("Click '+ Compare' on any product page to compare items side by side.") }),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("Browse Catalog") })
                })
            } else {
                div(Vector#{
                    cls("table-wrap"),
                    table(Vector#{
                        cls("data-table compare-table"),
                        thead(Vector#{
                            tr(Vector#{
                                th(Vector#{ text("Attribute") }),
                                each(bundles, b ->
                                    th(Vector#{
                                        a(Vector#{ href("/products/${b#product#slug}"), strongText(b#product#name) }),
                                        form(Vector#{
                                            method("post"),
                                            action("/compare/remove"),
                                            attr("style", "margin-top:0.35rem"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            input(Vector#{ type_("hidden"), name("product_id"), value("${b#product#id}") }),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Remove") })
                                        })
                                    })
                                )
                            })
                        }),
                        tbody(Vector#{
                            tr(Vector#{
                                td(Vector#{ strongText("Price (${activeView#currencyCode})") }),
                                each(bundles, b -> td(Vector#{ cls("tabular"), strongText(Money.formatCentsIn(sym, conv(b#product#priceCents))) }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("SKU") }),
                                each(bundles, b -> td(Vector#{ cls("mono-meta"), text(b#product#sku) }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("Category") }),
                                each(bundles, b -> td(Vector#{ text(b#product#category) }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("Product Type") }),
                                each(bundles, b -> td(Vector#{ text(b#meta#productType) }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("Tax Class") }),
                                each(bundles, b -> td(Vector#{ text(b#meta#taxClass) }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("Availability") }),
                                each(bundles, b -> td(Vector#{ text(if (b#product#stock > 0) "${b#product#stock} in stock" else "Sold out") }))
                            }),
                            tr(Vector#{
                                td(Vector#{ strongText("Tier Pricing") }),
                                each(bundles, b -> td(Vector#{
                                    text(if (List.isEmpty(b#tiers)) "Standard pricing"
                                         else List.map(t -> "${t#minQty}+ @ ${Money.formatCentsIn(sym, conv(t#unitPriceCents))}", b#tiers) |> String.intercalate(", "))
                                }))
                            }),
                            each(allAttrCodes, pair -> {
                                let (code, lbl) = pair;
                                tr(Vector#{
                                    td(Vector#{ strongText(lbl) }),
                                    each(bundles, b -> {
                                        let v = List.find(a -> a#attrCode == code, b#attributes)
                                            |> Option.map(a -> a#attrValue)
                                            |> Option.getWithDefault("—");
                                        td(Vector#{ text(v) })
                                    })
                                })
                            })
                        })
                    })
                })
            }
        });
        Shared.Layout.renderShellWithSettings(settings, "Compare Products", csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)
    }

    def dedupAttrPairs(xs: List[(String, String)]): List[(String, String)] =
        List.foldLeft((acc, pair) -> {
            let (c, _) = pair;
            if (List.exists(p -> fst(p) == c, acc)) acc else List.append(acc, pair :: Nil)
        }, Nil, xs)
}
