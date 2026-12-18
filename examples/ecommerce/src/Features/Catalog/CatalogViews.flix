pub mod Features.Catalog.CatalogViews {
    use Features.StoreViews.ContentAndAccessViews
    use Features.StoreViews.StorefrontExtrasViews
    use Shared.Artwork
    use Shared.Codecs.ReviewFormInput
    use Shared.Domain.{
        CatalogFilter, Category, CmsBlock, CmsPage, Collection, DownloadableLink, Metafield,
        NavMenuItem, Product, ProductAttribute, ProductImageMeta, ProductMetaInfo, ProductReview,
        ProductVariant, SellingPlan, StoreSettings
    }
    use Shared.ModifierEngine.{ModifierGroup, ModifierOption}
    use Shared.Money
    use Shared.PricingEngine.{StoreView, TierPrice}
    use weft::Weft.Csrf
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.Page
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.Url
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, attrIf, button, cls, clsIf, details, disabled, div, each, empty, form,
        frag, h1, h1Text, h2Text, h3, h3Text, href, hxGet, hxPost, hxSwap,
        hxTarget, hxTrigger, id, img, input, label, link, method, name, option,
        p, pText, placeholder, section, select_, selected, span, spanText,
        strongText, summary, text, type_, value, when, whenSome
    }

    pub def catalogPage(
        settings: StoreSettings,
        storeViews: List[StoreView],
        activeView: StoreView,
        promoBlockOpt: Option[CmsBlock],
        categories: List[Category],
        userOpt: Option[Principal],
        cartCount: Int32,
        filter: CatalogFilter,
        collections: List[Collection],
        facets: List[(String, String, String, Int32)],
        activeAttrOpt: Option[(String, String)],
        headerMenus: List[NavMenuItem],
        pg: Page[Product],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            StorefrontExtrasViews.storeViewBar(storeViews, activeView, csrfTok, "/"),
            when(not List.isEmpty(headerMenus),
                div(Vector#{
                    cls("breadcrumb-bar"),
                    attr("style", "display:flex;gap:1rem;align-items:center;flex-wrap:wrap;margin-bottom:0.5rem"),
                    each(headerMenus, m -> a(Vector#{ href(m#url), text(m#label) }))
                })
            ),
            renderEditorialMasthead(settings),
            StorefrontExtrasViews.cmsStaticBlockBanner(promoBlockOpt),
            renderCatalogToolbar(categories, collections, facets, activeAttrOpt, filter),
            div(Vector#{
                id("product-grid-container"),
                renderProductGridInner(settings, csrfTok, filter, pg)
            }),
            StorefrontExtrasViews.newsletterStrip(csrfTok)
        });
        Shared.Layout.renderShellWithSettings(settings, "Shop", csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)
    }

    def renderCatalogToolbar(
        categories: List[Category],
        collections: List[Collection],
        facets: List[(String, String, String, Int32)],
        activeAttrOpt: Option[(String, String)],
        filter: CatalogFilter
    ): View = {
        let curCat = Option.getWithDefault("", filter#category);
        let curQ = Option.getWithDefault("", filter#search);
        let minVal = Option.map(c -> "${c / 100i64}", filter#minPriceCents) |> Option.getWithDefault("");
        let maxVal = Option.map(c -> "${c / 100i64}", filter#maxPriceCents) |> Option.getWithDefault("");
        let parentCats = List.filter(c -> Option.isEmpty(c#parentId), categories);
        let childCats = List.filter(c -> Option.nonEmpty(c#parentId), categories);
        let activeFilterCount =
            (if (Option.nonEmpty(filter#minPriceCents)) 1 else 0) +
            (if (Option.nonEmpty(filter#maxPriceCents)) 1 else 0) +
            (if (filter#inStockOnly) 1 else 0) +
            (if (Option.nonEmpty(activeAttrOpt)) 1 else 0);
        let drawerOpen = activeFilterCount > 0;
        let filterBtnLabel = if (activeFilterCount > 0) "Filters (${activeFilterCount})" else "Filters";

        form(Vector#{
            cls("catalog-toolbar-wrap"),
            id("catalog-filters"),
            method("get"),
            action("/"),
            input(Vector#{ type_("hidden"), name("category"), id("filter-category"), value(curCat) }),
            div(Vector#{
                cls("catalog-toolbar"),
                div(Vector#{
                    cls("category-tabs"),
                    renderCategoryTab("", "All", curCat, filter),
                    each(parentCats, parentCat ->
                        renderCategoryTab(parentCat#slug, parentCat#name, curCat, filter)
                    )
                }),
                div(Vector#{
                    cls("search-controls"),
                    input(Vector#{
                        cls("search-input"),
                        type_("search"),
                        name("q"),
                        value(curQ),
                        placeholder("Search hardware, SKU…"),
                        hxGet("/products/grid"),
                        hxTrigger("keyup changed delay:250ms, search"),
                        hxTarget("#product-grid-container"),
                        attr("hx-include", "#catalog-filters")
                    }),
                    select_(Vector#{
                        cls("sort-select"),
                        name("sort"),
                        hxGet("/products/grid"),
                        hxTrigger("change"),
                        hxTarget("#product-grid-container"),
                        attr("hx-include", "#catalog-filters"),
                        sortOption("featured", "Featured", filter#sort),
                        sortOption("price_asc", "Price: Low to High", filter#sort),
                        sortOption("price_desc", "Price: High to Low", filter#sort),
                        sortOption("newest", "Newest", filter#sort),
                        sortOption("name", "Alphabetical", filter#sort)
                    })
                })
            }),
            div(Vector#{
                cls("toolbar-subrow"),
                details(Vector#{
                    cls("filter-drawer"),
                    attrIf(drawerOpen, "open", "open"),
                    summary(Vector#{
                        cls("filter-drawer-btn"),
                        text(filterBtnLabel)
                    }),
                    div(Vector#{
                        cls("filter-drawer-body"),
                        div(Vector#{
                            cls("drawer-group"),
                            div(Vector#{ cls("drawer-label"), text("Price & Stock") }),
                            div(Vector#{
                                cls("drawer-row"),
                                input(Vector#{
                                    cls("facet-price-input"),
                                    type_("number"),
                                    name("min_price"),
                                    value(minVal),
                                    placeholder("Min $"),
                                    attr("min", "0"),
                                    hxGet("/products/grid"),
                                    hxTrigger("change"),
                                    hxTarget("#product-grid-container"),
                                    attr("hx-include", "#catalog-filters")
                                }),
                                input(Vector#{
                                    cls("facet-price-input"),
                                    type_("number"),
                                    name("max_price"),
                                    value(maxVal),
                                    placeholder("Max $"),
                                    attr("min", "0"),
                                    hxGet("/products/grid"),
                                    hxTrigger("change"),
                                    hxTarget("#product-grid-container"),
                                    attr("hx-include", "#catalog-filters")
                                }),
                                label(Vector#{
                                    cls("facet-check"),
                                    input(Vector#{
                                        type_("checkbox"),
                                        name("in_stock"),
                                        value("1"),
                                        attrIf(filter#inStockOnly, "checked", "checked"),
                                        hxGet("/products/grid"),
                                        hxTrigger("change"),
                                        hxTarget("#product-grid-container"),
                                        attr("hx-include", "#catalog-filters")
                                    }),
                                    spanText("In stock")
                                }),
                                button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Apply") })
                            })
                        }),
                        when(not List.isEmpty(facets), div(Vector#{
                            cls("drawer-group"),
                            div(Vector#{ cls("drawer-label"), text("Filter by Spec:") }),
                            div(Vector#{
                                cls("drawer-chips"),
                                each(facets, tup -> {
                                    let (code, lbl, valS, cnt) = tup;
                                    let isSel = activeAttrOpt == Some((code, valS));
                                    a(Vector#{
                                        href("/?attr_code=${code}&attr_value=${valS}"),
                                        cls(if (isSel) "drawer-chip active" else "drawer-chip"),
                                        text("${lbl}: ${valS} (${cnt})")
                                    })
                                }),
                                when(Option.nonEmpty(activeAttrOpt),
                                    a(Vector#{ href("/"), cls("drawer-chip drawer-chip-clear"), text("Clear Spec Filter ×") })
                                )
                            })
                        })),
                        when(not List.isEmpty(collections) or not List.isEmpty(childCats), div(Vector#{
                            cls("drawer-group"),
                            div(Vector#{ cls("drawer-label"), text("Collections & Sub-Categories") }),
                            div(Vector#{
                                cls("drawer-chips"),
                                each(collections, c ->
                                    a(Vector#{
                                        cls("drawer-chip"),
                                        href("/collections/${c#handle}"),
                                        spanText(c#title),
                                        span(Vector#{ cls("strip-count"), text("${c#productCount}") })
                                    })
                                ),
                                each(childCats, ch ->
                                    a(Vector#{
                                        cls(if (curCat == ch#slug) "drawer-chip active" else "drawer-chip"),
                                        href("/?category=${ch#slug}"),
                                        text("↳ ${ch#name}")
                                    })
                                )
                            })
                        }))
                    })
                }),
                when(Option.nonEmpty(activeAttrOpt), match activeAttrOpt {
                    case Some((_, v)) =>
                        a(Vector#{ href("/"), cls("active-filter-pill"), text("Spec: ${v} ×") })
                    case None => empty()
                })
            })
        })
    }

    pub def productGridPartial(settings: StoreSettings, filter: CatalogFilter, pg: Page[Product]): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        renderProductGridInner(settings, csrfTok, filter, pg)
    }

    pub def productDetailPage(
        settings: StoreSettings,
        activeView: StoreView,
        userOpt: Option[Principal],
        cartCount: Int32,
        prod: Product,
        variants: List[ProductVariant],
        selectedVariant: ProductVariant,
        gallery: List[ProductImageMeta],
        selectedImgId: Option[Int64],
        isWishlisted: Bool,
        reviews: List[ProductReview],
        relatedProducts: List[Product],
        meta: ProductMetaInfo,
        attrs: List[ProductAttribute],
        tiers: List[TierPrice],
        dlLinks: List[DownloadableLink],
        upsells: List[Product],
        recentlyViewed: List[Product],
        modifierGroups: List[(ModifierGroup, List[ModifierOption])],
        groupedChildren: List[Product],
        metafields: List[Metafield],
        sellingPlans: List[SellingPlan],
        reviewForm: FormView[ReviewFormInput],
        jsonLd: String,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let seoTitle = if (String.isEmpty(prod#metaTitle)) prod#name else prod#metaTitle;
        let seoDesc = if (String.isEmpty(prod#metaDescription)) prod#description else prod#metaDescription;
        let ldScript = "<script type=\"application/ld+json\">${jsonLd}</script>";
        Shared.Layout.renderShellWithSeo(
            settings,
            seoTitle,
            Some(seoDesc),
            Some(ldScript),
            csrfTok,
            userOpt,
            cartCount,
            flashOk,
            flashErr,
            frag(Vector#{
                renderProductDetailBody(settings, csrfTok, userOpt, prod, variants, selectedVariant, gallery, selectedImgId, isWishlisted, reviews, relatedProducts, modifierGroups, groupedChildren, reviewForm),
                ContentAndAccessViews.pdpMetafieldsAndSellingPlans(settings, csrfTok, prod, metafields, sellingPlans),
                StorefrontExtrasViews.pdpProductExtras(settings, activeView, csrfTok, prod, meta, attrs, tiers, dlLinks, upsells, recentlyViewed)
            })
        )
    }

    pub def variantBuyPanelPartial(
        settings: StoreSettings,
        prod: Product,
        variants: List[ProductVariant],
        selectedVariant: ProductVariant,
        modifierGroups: List[(ModifierGroup, List[ModifierOption])],
        groupedChildren: List[Product]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        renderVariantBuyPanel(settings, csrfTok, prod, variants, selectedVariant, modifierGroups, groupedChildren)
    }

    pub def reviewsSectionPartial(
        prod: Product,
        reviews: List[ProductReview],
        reviewForm: FormView[ReviewFormInput],
        noticeOk: Option[String]
    ): View =
        renderReviewsSection(prod, reviews, reviewForm, noticeOk)

    pub def collectionsIndexPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        collections: List[Collection]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("page-intro"),
                div(Vector#{ cls("masthead-kicker"), text("CURATED & AUTOMATED COLLECTIONS") }),
                h1Text("Collections"),
                p(Vector#{ cls("muted"), text("Browse smart collections updated automatically from tags and pricing, plus manual picks curated by our team.") })
            }),
            div(Vector#{
                cls("collections-grid"),
                each(collections, c ->
                    a(Vector#{
                        cls("collection-card"),
                        href("/collections/${c#handle}"),
                        div(Vector#{
                            cls("collection-card-top"),
                            span(Vector#{ cls("collection-badge"), text(if (c#collectionType == "smart") "Automated" else "Curated") }),
                            span(Vector#{ cls("mono-meta"), text("${c#productCount} items") })
                        }),
                        h2Text(c#title),
                        p(Vector#{ cls("muted"), text(c#description) }),
                        span(Vector#{ cls("collection-cta"), text("Explore collection →") })
                    })
                )
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "Collections", csrfTok, userOpt, cartCount, None, None, bodyView)
    }

    pub def collectionDetailPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        col: Collection,
        products: List[Product]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("breadcrumb-bar"),
                link("/", "Shop"),
                span(Vector#{ cls("crumb-sep"), text("/") }),
                link("/collections", "Collections"),
                span(Vector#{ cls("crumb-sep"), text("/") }),
                span(Vector#{ cls("muted"), text(col#title) })
            }),
            div(Vector#{
                cls("page-intro"),
                span(Vector#{ cls("collection-badge"), text(if (col#collectionType == "smart") "Automated Collection" else "Curated Collection") }),
                h1Text(col#title),
                p(Vector#{ cls("muted"), text(col#description) })
            }),
            if (List.isEmpty(products)) {
                div(Vector#{
                    cls("empty-catalog"),
                    h3Text("No products in this collection yet"),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("Browse full catalog") })
                })
            } else {
                div(Vector#{
                    cls("product-grid"),
                    each(products, p -> renderProductCard(settings, csrfTok, p))
                })
            }
        });
        Shared.Layout.renderShellWithSettings(settings, col#title, csrfTok, userOpt, cartCount, None, None, bodyView)
    }

    pub def cmsPageView(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        page: CmsPage
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("cms-article"),
            div(Vector#{
                cls("breadcrumb-bar"),
                link("/", "Shop"),
                span(Vector#{ cls("crumb-sep"), text("/") }),
                span(Vector#{ cls("muted"), text(page#title) })
            }),
            div(Vector#{ cls("masthead-kicker"), text(settings#storeName) }),
            h1Text(page#title),
            div(Vector#{
                cls("cms-body"),
                pText(page#body)
            }),
            div(Vector#{
                cls("cms-footer"),
                span(Vector#{ cls("mono-meta"), text("Last updated: ${page#updatedAt}") }),
                a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("← Back to Shop") })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, page#title, csrfTok, userOpt, cartCount, None, None, bodyView)
    }

    // --- White-Label Editorial Masthead & Collections Strip ---

    def renderEditorialMasthead(settings: StoreSettings): View =
        section(Vector#{
            cls("masthead"),
            div(Vector#{
                cls("masthead-copy"),
                div(Vector#{ cls("masthead-kicker"), text(settings#heroKicker) }),
                h1(Vector#{ text(settings#heroTitle) }),
                p(Vector#{ cls("masthead-lead"), text(settings#heroSubtitle) })
            }),
            div(Vector#{
                cls("harvest-ledger"),
                div(Vector#{ cls("ledger-title"), text("STORE DETAILS") }),
                ledgerRow("Storefront", settings#storeName),
                ledgerRow("Currency", "${settings#currencyCode} (${settings#currencySymbol})"),
                ledgerRow("Free shipping", "Orders ${Money.formatCentsIn(settings#currencySymbol, settings#freeShipThresholdCents)}+"),
                ledgerRow("Checkout", if (settings#guestCheckoutEnabled) "Guest & Account" else "Account Checkout"),
                ledgerRow("Support", settings#supportEmail)
            })
        })

    def ledgerRow(k: String, v: String): View =
        div(Vector#{
            cls("ledger-row"),
            span(Vector#{ cls("ledger-key"), text(k) }),
            span(Vector#{ cls("ledger-val"), text(v) })
        })

    // --- Dynamic Category Tabs, Search & Faceted Price/Stock Controls ---

    def renderCategoryTab(slug: String, title: String, curCat: String, filter: CatalogFilter): View = {
        let qs = buildGridQuery(filter#search, if (String.isEmpty(slug)) None else Some(slug), filter#sort, 1);
        a(Vector#{
            cls("cat-tab"),
            clsIf(curCat == slug, "active"),
            href("/" + qs),
            hxGet("/products/grid" + qs),
            hxTarget("#product-grid-container"),
            text(title)
        })
    }

    def sortOption(valStr: String, labelText: String, activeSort: String): View =
        option(Vector#{ value(valStr), when(activeSort == valStr, selected()), text(labelText) })

    // --- Gallery Product Grid ---

    def renderProductGridInner(settings: StoreSettings, csrfTok: String, filter: CatalogFilter, pg: Page[Product]): View = {
        let items = Page.items(pg);
        frag(Vector#{
            div(Vector#{
                cls("grid-meta"),
                span(Vector#{ cls("mono-meta"), text("Showing ${List.length(items)} of ${Page.totalItems(pg)} products") })
            }),
            if (List.isEmpty(items)) {
                div(Vector#{
                    cls("empty-catalog"),
                    h3(Vector#{ text("No products match those filters") }),
                    p(Vector#{ cls("muted"), text("Clear your search or price filters to browse the catalog.") }),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("Reset catalog") })
                })
            } else {
                frag(Vector#{
                    div(Vector#{
                        cls("product-grid"),
                        each(items, prod -> renderProductCard(settings, csrfTok, prod))
                    }),
                    when(Page.totalPages(pg) > 1, renderPagination(filter, pg))
                })
            }
        })
    }

    pub def renderProductCard(settings: StoreSettings, csrfTok: String, prod: Product): View = {
        let sym = settings#currencySymbol;
        div(Vector#{
            cls("product-card"),
            a(Vector#{
                cls("product-media"),
                href("/products/${prod#slug}"),
                whenSome(prod#compareAtPriceCents, cmp ->
                    when(cmp > prod#priceCents, span(Vector#{ cls("sale-badge"), text("Sale") }))
                ),
                if (prod#hasImage) img("/media/products/${prod#id}", prod#name)
                else Artwork.productIllustration(prod)
            }),
            div(Vector#{
                cls("product-body"),
                div(Vector#{
                    cls("product-meta-row"),
                    span(Vector#{ cls("product-cat"), text("${prod#vendor} · ${prod#category}") }),
                    span(Vector#{ cls("product-sku"), text(if (prod#variantCount > 1) "${prod#variantCount} options" else prod#sku) })
                }),
                h3(Vector#{ cls("product-title"), link("/products/${prod#slug}", prod#name) }),
                p(Vector#{ cls("product-desc"), text(prod#description) }),
                div(Vector#{
                    cls("product-foot"),
                    div(Vector#{
                        div(Vector#{
                            cls("price-stack"),
                            span(Vector#{ cls("price tabular"), text(Money.formatCentsIn(sym, prod#priceCents)) }),
                            whenSome(prod#compareAtPriceCents, cmp ->
                                when(cmp > prod#priceCents,
                                    span(Vector#{ cls("compare-price tabular"), text(Money.formatCentsIn(sym, cmp)) })
                                )
                            )
                        }),
                        renderStockLine(prod#stock)
                    }),
                    form(Vector#{
                        method("post"),
                        action("/cart/items"),
                        hxPost("/cart/items"),
                        hxTarget("#cart-badge"),
                        hxSwap("outerHTML"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("hidden"), name("product_id"), value("${prod#id}") }),
                        input(Vector#{ type_("hidden"), name("variant_id"), value("${prod#defaultVariantId}") }),
                        input(Vector#{ type_("hidden"), name("quantity"), value("1") }),
                        button(Vector#{
                            type_("submit"),
                            cls("btn-sm"),
                            when(prod#stock <= 0, disabled()),
                            text(if (prod#stock > 0) "Add to Bag" else "Sold Out")
                        })
                    })
                })
            })
        })
    }

    def renderStockLine(stock: Int32): View =
        if (stock <= 0) div(Vector#{ cls("stock-line out"), text("Out of stock") })
        else if (stock <= 5) div(Vector#{ cls("stock-line low"), text("Only ${stock} remaining") })
        else div(Vector#{ cls("stock-line ok"), text("In stock") })

    def renderPagination(filter: CatalogFilter, pg: Page[Product]): View = {
        let cur = Page.page(pg);
        let tot = Page.totalPages(pg);
        div(Vector#{
            cls("pagination"),
            when(Page.hasPrev(pg), {
                let prevQs = buildGridQuery(filter#search, filter#category, filter#sort, cur - 1);
                a(Vector#{ cls("btn btn-secondary btn-sm"), href("/" + prevQs), hxGet("/products/grid" + prevQs), hxTarget("#product-grid-container"), text("← Previous") })
            }),
            span(Vector#{ cls("mono-meta"), text("Page ${cur} / ${tot}") }),
            when(Page.hasNext(pg), {
                let nextQs = buildGridQuery(filter#search, filter#category, filter#sort, cur + 1);
                a(Vector#{ cls("btn btn-secondary btn-sm"), href("/" + nextQs), hxGet("/products/grid" + nextQs), hxTarget("#product-grid-container"), text("Next →") })
            })
        })
    }

    // --- Editorial Product Detail Page (Multi-Image Gallery + Variant Picker + Wishlist + Related) ---

    def renderProductDetailBody(
        settings: StoreSettings,
        csrfTok: String,
        userOpt: Option[Principal],
        prod: Product,
        variants: List[ProductVariant],
        selectedVariant: ProductVariant,
        gallery: List[ProductImageMeta],
        selectedImgId: Option[Int64],
        isWishlisted: Bool,
        reviews: List[ProductReview],
        relatedProducts: List[Product],
        modifierGroups: List[(ModifierGroup, List[ModifierOption])],
        groupedChildren: List[Product],
        reviewForm: FormView[ReviewFormInput]
    ): View = {
        let tags = Money.parseTags(prod#tags);
        let mainImgView = match selectedImgId {
            case Some(iid) => img("/media/images/${iid}", prod#name)
            case None =>
                if (prod#hasImage) img("/media/products/${prod#id}", prod#name)
                else Artwork.productIllustration(prod)
        };
        frag(Vector#{
            div(Vector#{
                cls("breadcrumb-bar"),
                link("/", "Shop"),
                span(Vector#{ cls("crumb-sep"), text("/") }),
                link("/?category=${prod#category}", prod#category),
                span(Vector#{ cls("crumb-sep"), text("/") }),
                span(Vector#{ cls("muted"), text(prod#name) })
            }),
            div(Vector#{
                cls("detail-layout"),
                div(Vector#{
                    div(Vector#{ cls("detail-media"), mainImgView }),
                    when(not List.isEmpty(gallery),
                        div(Vector#{
                            cls("gallery-thumbs"),
                            each(gallery, g ->
                                a(Vector#{
                                    cls("gallery-thumb"),
                                    clsIf(selectedImgId == Some(g#id), "active"),
                                    href("/products/${prod#slug}?variant=${selectedVariant#id}&img=${g#id}"),
                                    img("/media/images/${g#id}", if (String.isEmpty(g#altText)) prod#name else g#altText)
                                })
                            )
                        })
                    )
                }),
                div(Vector#{
                    cls("detail-info"),
                    div(Vector#{
                        cls("product-meta-row"),
                        span(Vector#{ cls("product-cat"), text("${prod#vendor} · ${prod#category}") }),
                        span(Vector#{ cls("product-sku"), text(selectedVariant#sku) })
                    }),
                    div(Vector#{
                        attr("style", "display:flex;justify-content:space-between;align-items:flex-start;gap:1rem"),
                        h1(Vector#{ cls("detail-title"), text(prod#name) }),
                        whenSome(userOpt, _ ->
                            form(Vector#{
                                method("post"),
                                action("/wishlist/toggle"),
                                Shared.Layout.csrfInput(csrfTok),
                                input(Vector#{ type_("hidden"), name("product_id"), value("${prod#id}") }),
                                input(Vector#{ type_("hidden"), name("return_to"), value("/products/${prod#slug}") }),
                                button(Vector#{
                                    cls(if (isWishlisted) "btn-sm wishlist-btn active" else "btn-secondary btn-sm wishlist-btn"),
                                    type_("submit"),
                                    text(if (isWishlisted) "♥ Saved" else "♡ Save")
                                })
                            })
                        )
                    }),
                    p(Vector#{ cls("detail-desc"), text(prod#description) }),
                    when(not List.isEmpty(tags),
                        div(Vector#{
                            cls("tag-row"),
                            each(tags, t -> a(Vector#{ cls("tag-pill"), href("/?q=${t}"), text("#${t}") }))
                        })
                    ),
                    renderVariantBuyPanel(settings, csrfTok, prod, variants, selectedVariant, modifierGroups, groupedChildren)
                })
            }),
            renderReviewsSection(prod, reviews, reviewForm, None),
            when(not List.isEmpty(relatedProducts),
                section(Vector#{
                    cls("related-section"),
                    h2Text("You may also like"),
                    div(Vector#{
                        cls("product-grid"),
                        each(relatedProducts, rp -> renderProductCard(settings, csrfTok, rp))
                    })
                })
            )
        })
    }

    def renderVariantBuyPanel(
        settings: StoreSettings,
        csrfTok: String,
        prod: Product,
        variants: List[ProductVariant],
        selectedVariant: ProductVariant,
        modifierGroups: List[(ModifierGroup, List[ModifierOption])],
        groupedChildren: List[Product]
    ): View = {
        let sym = settings#currencySymbol;
        let canBuy = selectedVariant#stock > 0 or not selectedVariant#trackInventory;
        div(Vector#{
            id("variant-buy-panel"),
            div(Vector#{
                cls("detail-price-row"),
                div(Vector#{
                    cls("price-stack"),
                    h2Text(Money.formatCentsIn(sym, selectedVariant#priceCents)),
                    whenSome(selectedVariant#compareAtPriceCents, cmp ->
                        when(cmp > selectedVariant#priceCents,
                            span(Vector#{ cls("compare-price detail-compare tabular"), text(Money.formatCentsIn(sym, cmp)) })
                        )
                    )
                }),
                if (not selectedVariant#trackInventory)
                    div(Vector#{ cls("stock-line ok"), text("Available (made to order)") })
                else
                    renderStockLine(selectedVariant#stock)
            }),
            when(List.length(variants) > 1 and List.isEmpty(groupedChildren),
                div(Vector#{
                    cls("variant-picker"),
                    div(Vector#{ cls("variant-picker-label"), text("Option: ${selectedVariant#title}") }),
                    div(Vector#{
                        cls("variant-pills"),
                        each(variants, v ->
                            a(Vector#{
                                cls("variant-pill"),
                                clsIf(v#id == selectedVariant#id, "active"),
                                clsIf(v#trackInventory and v#stock <= 0, "soldout"),
                                href("/products/${prod#slug}?variant=${v#id}"),
                                hxGet("/products/${prod#slug}/variant?variant_id=${v#id}"),
                                hxTarget("#variant-buy-panel"),
                                hxSwap("outerHTML"),
                                spanText(v#title),
                                span(Vector#{ cls("variant-pill-price tabular"), text(Money.formatCentsIn(sym, v#priceCents)) })
                            })
                        )
                    })
                })
            ),
            if (not List.isEmpty(groupedChildren)) {
                form(Vector#{
                    cls("detail-form grouped-form"),
                    method("post"),
                    action("/cart/grouped"),
                    Shared.Layout.csrfInput(csrfTok),
                    h3Text("Configure Grouped Quantities"),
                    each(groupedChildren, child ->
                        div(Vector#{
                            cls("grouped-child-row"),
                            div(Vector#{
                                strongText(child#name),
                                span(Vector#{ cls("muted"), attr("style", "margin-left:0.5rem"), text(Money.formatCentsIn(sym, child#priceCents)) })
                            }),
                            input(Vector#{ type_("number"), name("qty_${child#id}"), value("0"), attr("min", "0"), attr("max", "${child#stock}"), attr("style", "width:76px") })
                        })
                    ),
                    button(Vector#{ cls("btn-buy"), type_("submit"), attr("style", "margin-top:0.75rem;width:100%"), text("Add Selected Group Items to Bag") })
                })
            } else {
                form(Vector#{
                    cls("detail-form"),
                    method("post"),
                    action("/cart/items"),
                    hxPost("/cart/items"),
                    hxTarget("#cart-badge"),
                    hxSwap("outerHTML"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("hidden"), name("product_id"), value("${prod#id}") }),
                    input(Vector#{ type_("hidden"), name("variant_id"), value("${selectedVariant#id}") }),
                    when(not List.isEmpty(modifierGroups),
                        div(Vector#{
                            cls("modifier-groups-box"),
                            each(modifierGroups, pair -> {
                                let (grp, opts) = pair;
                                let reqLbl = if (grp#required) "Required" else "Optional";
                                let limLbl = if (grp#selectionType == "single") "Choose 1" else "Up to ${grp#maxSelect}";
                                div(Vector#{
                                    cls("modifier-group-card"),
                                    div(Vector#{
                                        cls("modifier-group-head"),
                                        strongText(grp#name),
                                        span(Vector#{ cls("mono-meta"), text("${reqLbl} · ${limLbl}") })
                                    }),
                                    div(Vector#{
                                        cls("modifier-options-list"),
                                        each(opts, o ->
                                            label(Vector#{
                                                cls("modifier-opt-row"),
                                                input(Vector#{
                                                    type_(if (grp#selectionType == "single") "radio" else "checkbox"),
                                                    name("mod_group_${grp#id}"),
                                                    value("${o#id}"),
                                                    attrIf(o#isDefault and grp#required, "checked", "checked")
                                                }),
                                                spanText(o#name),
                                                when(o#priceDeltaCents > 0i64,
                                                    span(Vector#{ cls("mono-meta"), text("+${Money.formatCentsIn(sym, o#priceDeltaCents)}") })
                                                )
                                            })
                                        )
                                    })
                                })
                            })
                        })
                    ),
                    div(Vector#{
                        cls("detail-buy-row"),
                        div(Vector#{
                            cls("form-group"),
                            attr("style", "margin:0;width:96px"),
                            label(Vector#{ attr("for", "qty"), text("Qty") }),
                            input(Vector#{
                                id("qty"), type_("number"), name("quantity"), value("1"), attr("min", "1"),
                                attrIf(selectedVariant#trackInventory and selectedVariant#stock > 0, "max", "${selectedVariant#stock}")
                            })
                        }),
                        button(Vector#{
                            cls("btn-buy"),
                            type_("submit"),
                            when(not canBuy, disabled()),
                            text(if (canBuy) "Add to Bag · ${Money.formatCentsIn(sym, selectedVariant#priceCents)}" else "Sold Out")
                        })
                    })
                })
            },
            div(Vector#{
                cls("detail-specs"),
                div(Vector#{ cls("spec-row"), spanText("SKU"), strongText(selectedVariant#sku) }),
                div(Vector#{ cls("spec-row"), spanText("Variant"), strongText(selectedVariant#title) }),
                div(Vector#{ cls("spec-row"), spanText("Weight"), strongText("${selectedVariant#weightGrams}g") }),
                div(Vector#{ cls("spec-row"), spanText("Availability"), strongText(if (selectedVariant#trackInventory) "${selectedVariant#stock} units ready" else "Unlimited / digital") }),
                div(Vector#{ cls("spec-row"), spanText("Shipping"), strongText("Free Standard over ${Money.formatCentsIn(sym, settings#freeShipThresholdCents)}") })
            })
        })
    }

    def renderReviewsSection(
        prod: Product,
        reviews: List[ProductReview],
        reviewForm: FormView[ReviewFormInput],
        noticeOk: Option[String]
    ): View = {
        let revCount = List.length(reviews);
        let avgText = if (revCount == 0) "No reviews yet"
            else {
                let sum = List.foldLeft((acc, r) -> acc + r#rating, 0, reviews);
                let tenths = (sum * 10) / revCount;
                "${tenths / 10}.${Int32.modulo(tenths, 10)} / 5 (${revCount} reviews)"
            };
        section(Vector#{
            id("reviews-section"),
            cls("reviews-section"),
            div(Vector#{
                cls("reviews-header"),
                div(Vector#{
                    h2Text("Customer Reviews"),
                    span(Vector#{ cls("mono-meta"), text(avgText) })
                })
            }),
            whenSome(noticeOk, msg -> div(Vector#{ cls("flash flash-ok"), text(msg) })),
            div(Vector#{
                cls("reviews-grid"),
                div(Vector#{
                    cls("reviews-list"),
                    if (List.isEmpty(reviews)) {
                        div(Vector#{
                            cls("panel"),
                            p(Vector#{ cls("muted"), text("Be the first to share a review for ${prod#name}.") })
                        })
                    } else {
                        each(reviews, r ->
                            div(Vector#{
                                cls("review-card"),
                                div(Vector#{
                                    cls("review-card-top"),
                                    Shared.Layout.starsView(r#rating),
                                    when(r#verifiedBuyer, span(Vector#{ cls("verified-badge"), text("Verified Buyer") }))
                                }),
                                h3Text(r#title),
                                pText(r#body),
                                div(Vector#{ cls("mono-meta"), text("${r#authorName} · ${r#createdAt}") })
                            })
                        )
                    }
                }),
                div(Vector#{
                    cls("panel review-form-panel"),
                    h3Text("Write a Review"),
                    FormView.errorSummary(reviewForm),
                    form(Vector#{
                        method("post"),
                        action("/products/${prod#slug}/reviews"),
                        hxPost("/products/${prod#slug}/reviews"),
                        hxTarget("#reviews-section"),
                        hxSwap("outerHTML"),
                        FormView.csrfInput(reviewForm),
                        FormView.textField("author_name", "Your Name", reviewForm),
                        FormView.selectField(
                            "rating",
                            "Rating",
                            ("5", "5 — Exceptional") :: ("4", "4 — Great") :: ("3", "3 — Good") :: ("2", "2 — Fair") :: ("1", "1 — Poor") :: Nil,
                            reviewForm
                        ),
                        FormView.textField("title", "Review Headline", reviewForm),
                        FormView.textareaField("body", "Your Review", 3, reviewForm),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Submit Review") })
                    })
                })
            })
        })
    }

    def buildGridQuery(q: Option[String], cat: Option[String], sort: String, pageNum: Int32): String = {
        let p1 = match q {
            case Some(s) if not String.isEmpty(String.trim(s)) => ("q", String.trim(s)) :: Nil
            case _ => Nil
        };
        let p2 = match cat {
            case Some(c) if not String.isEmpty(String.trim(c)) => ("category", String.trim(c)) :: Nil
            case _ => Nil
        };
        let p3 = if (sort != "featured") ("sort", sort) :: Nil else Nil;
        let p4 = if (pageNum > 1) ("page", "${pageNum}") :: Nil else Nil;
        let all = List.flatten(p1 :: p2 :: p3 :: p4 :: Nil);
        if (List.isEmpty(all)) "" else "?" + Url.encodeQuery(all)
    }

}
