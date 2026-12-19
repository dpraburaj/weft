pub mod Shared.Layout {
    use Shared.Artwork
    use Shared.Domain.StoreSettings
    use weft::Weft.Csrf
    use weft::Weft.Htmx
    use weft::Weft.Auth
    use weft::Weft.Auth.Principal
    use weft::Weft.ValidationError
    use weft::Weft.ValidationError.ValidationErrors
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, aside, attr, attrIf, body, button, cls, clsIf, div, footer,
        for_, form, frag, head, header, href, html, id, img, input, label,
        link, main_, metaCharset, metaViewport, method, name, nav, raw,
        scriptSrc, span, spanText, strongText, stylesheet, text, titleText,
        type_, value, when, whenSome
    }

    pub def csrfInput(tok: String): View =
        Csrf.hiddenInputForToken(tok)

    def sanitizeColor(raw: String): String = {
        let s = String.trim(raw);
        if (String.startsWith({prefix = "#"}, s) and (String.length(s) == 4 or String.length(s) == 7))
            s
        else
            "#1d4ed8"
    }

    def renderHtmlDocumentWithMeta(
        fullTitle: String,
        csrfTok: String,
        accentColor: String,
        metaDescOpt: Option[String],
        extraHeadOpt: Option[String],
        bodyContent: View
    ): View = {
        let safeAccent = sanitizeColor(accentColor);
        let accentStyle = "<style>:root{--accent:${safeAccent};}</style>";
        View.document(
            html(Vector#{
                attr("lang", "en"),
                head(Vector#{
                    metaCharset("utf-8"),
                    metaViewport(),
                    titleText(fullTitle),
                    whenSome(metaDescOpt, d -> raw("<meta name=\"description\" content=\"${escapeAttr(d)}\"><meta property=\"og:title\" content=\"${escapeAttr(fullTitle)}\"><meta property=\"og:description\" content=\"${escapeAttr(d)}\"><meta property=\"og:type\" content=\"website\">")),
                    raw("<link rel=\"preconnect\" href=\"https://fonts.googleapis.com\"><link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>"),
                    stylesheet("https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=JetBrains+Mono:wght@400;500;600&family=Newsreader:ital,opsz,wght@0,6..72,400;0,6..72,500;0,6..72,600;1,6..72,400&display=swap"),
                    stylesheet("/static/styles.css"),
                    raw(accentStyle),
                    whenSome(extraHeadOpt, h -> raw(h)),
                    Csrf.metaTagForToken(csrfTok),
                    scriptSrc("https://unpkg.com/htmx.org@2.0.4")
                }),
                body(Vector#{
                    Htmx.csrfHeadersAttr(csrfTok),
                    bodyContent
                })
            })
        )
    }

    def escapeAttr(s: String): String =
        s
            |> String.replace({src = "&"}, {dst = "&amp;"})
            |> String.replace({src = "\""}, {dst = "&quot;"})
            |> String.replace({src = "<"}, {dst = "&lt;"})
            |> String.replace({src = ">"}, {dst = "&gt;"})

    ///
    /// White-label storefront shell driven by `StoreSettings` (currency, brand, accent color, SEO).
    ///
    pub def renderShellWithSeo(
        settings: StoreSettings,
        pageTitle: String,
        metaDescOpt: Option[String],
        extraHeadOpt: Option[String],
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String],
        bodyView: View
    ): View =
        renderHtmlDocumentWithMeta(
            "${pageTitle} — ${settings#storeName}",
            csrfTok,
            settings#accentColor,
            metaDescOpt,
            extraHeadOpt,
            frag(Vector#{
                when(not String.isEmpty(String.trim(settings#announcementText)),
                    div(Vector#{
                        cls("announcement-bar"),
                        div(Vector#{
                            cls("container"),
                            text(settings#announcementText)
                        })
                    })
                ),
                siteHeader(settings#storeName, csrfTok, userOpt, cartCount),
                main_(Vector#{
                    div(Vector#{
                        cls("container"),
                        whenSome(flashOk, msg -> div(Vector#{ cls("flash flash-ok"), text(msg) })),
                        whenSome(flashErr, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
                        bodyView
                    })
                }),
                siteFooter(settings)
            })
        )

    pub def renderShellWithSettings(
        settings: StoreSettings,
        pageTitle: String,
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String],
        bodyView: View
    ): View =
        renderShellWithSeo(settings, pageTitle, Some(settings#tagline), None, csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)

    pub def renderShell(
        pageTitle: String,
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String],
        bodyView: View
    ): View =
        renderShellWithSettings(
            Shared.Domain.defaultStoreSettings(),
            pageTitle,
            csrfTok,
            userOpt,
            cartCount,
            flashOk,
            flashErr,
            bodyView
        )

    ///
    /// Clean setup wizard / standalone centered shell.
    ///
    pub def renderSetupShell(pageTitle: String, csrfTok: String, bodyView: View): View =
        renderHtmlDocumentWithMeta(
            "${pageTitle} — Store Setup",
            csrfTok,
            "#1d4ed8",
            None,
            None,
            main_(Vector#{
                div(Vector#{
                    cls("container"),
                    attr("style", "max-width:640px;padding:3rem 1rem"),
                    bodyView
                })
            })
        )

    ///
    /// High-density merchant backoffice shell.
    ///
    pub def renderAdminShellWithSettings(
        settings: StoreSettings,
        pageTitle: String,
        activeNav: String,
        csrfTok: String,
        userOpt: Option[Principal],
        productCount: Int32,
        pendingOrderCount: Int32,
        lowStockCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String],
        bodyView: View
    ): View =
        renderHtmlDocumentWithMeta(
            "${pageTitle} — ${settings#storeName} Admin",
            csrfTok,
            settings#accentColor,
            None,
            None,
            div(Vector#{
                cls("admin-shell"),
                adminSidebar(settings#storeName, activeNav, csrfTok, userOpt, productCount, pendingOrderCount, lowStockCount),
                div(Vector#{
                    cls("admin-workspace"),
                    adminTopbar(settings#storeName, pageTitle),
                    main_(Vector#{
                        cls("admin-main"),
                        whenSome(flashOk, msg -> div(Vector#{ cls("flash flash-ok"), text(msg) })),
                        whenSome(flashErr, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
                        bodyView
                    })
                })
            })
        )

    pub def renderAdminShell(
        pageTitle: String,
        activeNav: String,
        csrfTok: String,
        userOpt: Option[Principal],
        productCount: Int32,
        pendingOrderCount: Int32,
        lowStockCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String],
        bodyView: View
    ): View =
        renderAdminShellWithSettings(
            Shared.Domain.defaultStoreSettings(),
            pageTitle, activeNav, csrfTok, userOpt,
            productCount, pendingOrderCount, lowStockCount,
            flashOk, flashErr, bodyView
        )

    def adminSidebar(
        storeName: String,
        activeNav: String,
        csrfTok: String,
        userOpt: Option[Principal],
        productCount: Int32,
        pendingOrderCount: Int32,
        lowStockCount: Int32
    ): View =
        aside(Vector#{
            cls("admin-sidebar"),
            div(Vector#{
                cls("admin-brand-wrap"),
                a(Vector#{
                    cls("admin-brand"),
                    href("/admin"),
                    img("/static/brand-mark.svg", storeName),
                    div(Vector#{
                        div(Vector#{ cls("admin-brand-name"), text(storeName) }),
                        div(Vector#{ cls("admin-brand-sub"), text("Merchant Admin") })
                    })
                })
            }),
            nav(Vector#{
                cls("admin-nav"),
                div(Vector#{ cls("admin-nav-section"), text("Commerce") }),
                adminNavItem("overview", activeNav, "/admin", Artwork.iconHome(), "Home", None, false),
                adminNavItem("orders", activeNav, "/admin/orders", Artwork.iconOrders(), "Orders",
                    if (pendingOrderCount > 0) Some("${pendingOrderCount}") else None, false),
                adminNavItem("invoices", activeNav, "/admin/invoices", Artwork.iconPage(), "Invoices", None, false),
                adminNavItem("credit-memos", activeNav, "/admin/credit-memos", Artwork.iconPage(), "Credit Memos", None, false),
                adminNavItem("draft-orders", activeNav, "/admin/draft-orders", Artwork.iconDraft(), "Drafts", None, false),
                adminNavItem("abandoned", activeNav, "/admin/abandoned-checkouts", Artwork.iconOrders(), "Abandoned Checkouts", None, false),
                adminNavItem("returns", activeNav, "/admin/returns", Artwork.iconOrders(), "Returns & Exchanges", None, false),
                adminNavItem("products", activeNav, "/admin/products", Artwork.iconBox(), "Products", Some("${productCount}"), false),
                adminNavItem("categories", activeNav, "/admin/categories", Artwork.iconTag(), "Categories", None, false),
                adminNavItem("collections", activeNav, "/admin/collections", Artwork.iconLayers(), "Collections", None, false),
                adminNavItem("inventory", activeNav, "/admin/inventory", Artwork.iconWarehouse(), "Inventory",
                    if (lowStockCount > 0) Some("${lowStockCount}") else None, lowStockCount > 0),
                adminNavItem("levels", activeNav, "/admin/inventory/levels", Artwork.iconWarehouse(), "Location Stock", None, false),
                adminNavItem("transfers", activeNav, "/admin/transfers", Artwork.iconWarehouse(), "Transfers & POs", None, false),
                adminNavItem("reviews", activeNav, "/admin/reviews", Artwork.iconPage(), "Reviews", None, false),
                adminNavItem("customers", activeNav, "/admin/customers", Artwork.iconUsers(), "Customers & Credit", None, false),
                adminNavItem("segments", activeNav, "/admin/segments", Artwork.iconUsers(), "Segments", None, false),
                adminNavItem("inquiries", activeNav, "/admin/inquiries", Artwork.iconUsers(), "Inquiries Inbox", None, false),
                div(Vector#{ cls("admin-nav-section"), text("Pricing & Marketing") }),
                adminNavItem("pricing", activeNav, "/admin/pricing", Artwork.iconTag(), "Groups & Pricing", None, false),
                adminNavItem("selling-plans", activeNav, "/admin/selling-plans", Artwork.iconTag(), "Subscriptions", None, false),
                adminNavItem("discounts", activeNav, "/admin/discounts", Artwork.iconTag(), "Cart Discounts", None, false),
                adminNavItem("gift-cards", activeNav, "/admin/gift-cards", Artwork.iconGift(), "Gift cards", None, false),
                adminNavItem("search", activeNav, "/admin/search", Artwork.iconActivity(), "Search & Synonyms", None, false),
                adminNavItem("newsletter", activeNav, "/admin/newsletter", Artwork.iconUsers(), "Newsletter", None, false),
                adminNavItem("analytics", activeNav, "/admin/analytics", Artwork.iconChart(), "Analytics", None, false),
                adminNavItem("attribution", activeNav, "/admin/marketing-attribution", Artwork.iconChart(), "UTM Attribution", None, false),
                div(Vector#{ cls("admin-nav-section"), text("Content & Stores") }),
                adminNavItem("stores", activeNav, "/admin/stores", Artwork.iconStore(), "Store Views", None, false),
                adminNavItem("markets", activeNav, "/admin/markets", Artwork.iconStore(), "Markets & Duties", None, false),
                adminNavItem("blog", activeNav, "/admin/blog", Artwork.iconPage(), "Blog & Journal", None, false),
                adminNavItem("menus", activeNav, "/admin/menus", Artwork.iconLayers(), "Menus & Nav", None, false),
                adminNavItem("policies", activeNav, "/admin/policies", Artwork.iconPage(), "Store Policies", None, false),
                adminNavItem("custom-data", activeNav, "/admin/custom-data", Artwork.iconLayers(), "Metafields & Objects", None, false),
                adminNavItem("pages", activeNav, "/admin/pages", Artwork.iconPage(), "CMS Pages", None, false),
                adminNavItem("cms-blocks", activeNav, "/admin/cms-blocks", Artwork.iconLayers(), "CMS Blocks", None, false),
                adminNavItem("url-rewrites", activeNav, "/admin/url-rewrites", Artwork.iconWebhook(), "URL Rewrites", None, false),
                adminNavItem("shipping", activeNav, "/admin/shipping", Artwork.iconWarehouse(), "Shipping & Tax", None, false),
                div(Vector#{ cls("admin-nav-section"), text("System & Security") }),
                adminNavItem("security", activeNav, "/admin/security", Artwork.iconSettings(), "ACL Roles & 2FA", None, false),
                adminNavItem("system", activeNav, "/admin/system", Artwork.iconActivity(), "Cache & Indexers", None, false),
                adminNavItem("settings", activeNav, "/admin/settings", Artwork.iconSettings(), "Settings & Access", None, false),
                adminNavItem("webhooks", activeNav, "/admin/webhooks", Artwork.iconWebhook(), "Webhooks", None, false),
                div(Vector#{ cls("admin-nav-section"), text("Channels & Ops") }),
                adminNavItem("storefront", activeNav, "/", Artwork.iconStore(), "View storefront", None, false),
                adminNavItem("graphql", activeNav, "/graphql", Artwork.iconActivity(), "GraphQL API", None, false),
                adminNavItem("behaviors", activeNav, "/_behaviors", Artwork.iconActivity(), "Living Behaviors", None, false),
                adminNavItem("metrics", activeNav, "/metrics", Artwork.iconChart(), "Prometheus", None, false)
            }),
            div(Vector#{
                cls("admin-sidebar-footer"),
                whenSome(userOpt, p ->
                    div(Vector#{
                        cls("admin-user-row"),
                        div(Vector#{
                            cls("admin-user-meta"),
                            div(Vector#{ cls("admin-user-name"), text(Auth.principalName(p)) }),
                            div(Vector#{ cls("admin-user-role"), text("Store Admin") })
                        }),
                        form(Vector#{
                            method("post"),
                            action("/logout"),
                            csrfInput(csrfTok),
                            button(Vector#{ cls("admin-signout-btn"), type_("submit"), text("Log out") })
                        })
                    })
                )
            })
        })

    def adminNavItem(
        key: String,
        activeNav: String,
        destHref: String,
        iconView: View,
        labelStr: String,
        badgeOpt: Option[String],
        isAlert: Bool
    ): View =
        a(Vector#{
            cls("admin-nav-item"),
            clsIf(activeNav == key, "active"),
            href(destHref),
            div(Vector#{ cls("admin-nav-label"), iconView, spanText(labelStr) }),
            whenSome(badgeOpt, b ->
                span(Vector#{ cls("admin-nav-count"), clsIf(isAlert, "alert"), text(b) })
            )
        })

    def adminTopbar(storeName: String, pageTitle: String): View =
        header(Vector#{
            cls("admin-topbar"),
            div(Vector#{
                cls("admin-topbar-left"),
                a(Vector#{ cls("admin-crumb"), href("/admin"), text(storeName) }),
                span(Vector#{ cls("admin-crumb-sep"), text("/") }),
                strongText(pageTitle)
            }),
            div(Vector#{
                cls("admin-topbar-actions"),
                a(Vector#{ cls("admin-btn-ghost"), href("/admin/orders/export.csv"), text("Export Orders CSV") }),
                a(Vector#{ cls("admin-btn-ghost"), href("/admin/draft-orders"), text("Create draft") }),
                a(Vector#{ cls("admin-btn-ghost"), href("/"), text("View store") }),
                a(Vector#{ cls("admin-btn-primary"), href("/admin/products/new"), text("Add product") })
            })
        })

    def siteHeader(storeName: String, csrfTok: String, userOpt: Option[Principal], cartCount: Int32): View =
        header(Vector#{
            cls("site-header"),
            div(Vector#{
                cls("container header-inner"),
                a(Vector#{
                    cls("brand"),
                    href("/"),
                    img("/static/brand-mark.svg", storeName),
                    span(Vector#{ cls("brand-wordmark"), text(storeName) })
                }),
                nav(Vector#{
                    cls("nav-links"),
                    link("/", "Shop"),
                    link("/collections", "Collections"),
                    link("/blog", "Journal"),
                    link("/compare", "Compare"),
                    link("/track", "Track Order"),
                    match userOpt {
                        case Some(p) =>
                            frag(Vector#{
                                link("/wishlist", "Wishlist"),
                                link("/account/subscriptions", "Subscriptions"),
                                link("/account/downloads", "Downloads"),
                                link("/account", "Account"),
                                link("/orders", "Orders"),
                                when(Auth.principalHasRole("admin", p), link("/admin", "Admin")),
                                span(Vector#{ cls("nav-user"), text("Hi, ${Auth.principalName(p)}") }),
                                form(Vector#{
                                    method("post"),
                                    action("/logout"),
                                    attr("style", "display:inline"),
                                    csrfInput(csrfTok),
                                    button(Vector#{ cls("nav-signout"), type_("submit"), text("Sign Out") })
                                })
                            })
                        case None =>
                            frag(Vector#{
                                link("/login", "Sign In"),
                                link("/register", "Register")
                            })
                    },
                    a(Vector#{
                        cls("cart-link"),
                        href("/cart"),
                        spanText("Bag"),
                        cartBadgeSpan(cartCount, false)
                    })
                })
            })
        })

    def siteFooter(settings: StoreSettings): View =
        footer(Vector#{
            cls("site-footer"),
            div(Vector#{
                cls("container footer-inner"),
                div(Vector#{
                    cls("footer-brand"),
                    strongText(settings#storeName),
                    span(Vector#{ cls("muted"), text(" · ${settings#tagline}") })
                }),
                div(Vector#{
                    cls("footer-links"),
                    link("/collections", "Collections"),
                    link("/blog", "Journal"),
                    link("/compare", "Compare"),
                    link("/track", "Track Order"),
                    link("/policies/refund", "Refund Policy"),
                    link("/policies/privacy", "Privacy"),
                    link("/policies/terms", "Terms"),
                    link("/policies/shipping", "Shipping"),
                    link("/contact", "Contact Us"),
                    link("/sitemap.xml", "Sitemap"),
                    link("/graphql", "GraphQL API"),
                    link("/_behaviors", "Living Behaviors")
                })
            })
        })

    pub def cartBadgeSpan(count: Int32, oob: Bool): View =
        span(Vector#{
            id("cart-badge"),
            cls("cart-badge"),
            attrIf(oob, "hx-swap-oob", "true"),
            text("${count}")
        })

    pub def statusChip(status: String): View = {
        let chipCls = match status {
            case "paid"                => "chip chip-paid"
            case "authorized"          => "chip chip-processing"
            case "pending"             => "chip chip-processing"
            case "fulfilled"           => "chip chip-delivered"
            case "delivered"           => "chip chip-delivered"
            case "shipped"             => "chip chip-shipped"
            case "partially_fulfilled" => "chip chip-shipped"
            case "in_progress"         => "chip chip-processing"
            case "processing"          => "chip chip-processing"
            case "unfulfilled"         => "chip chip-unfulfilled"
            case "partially_refunded"  => "chip chip-warn"
            case "refunded"            => "chip chip-cancelled"
            case "voided"              => "chip chip-cancelled"
            case "cancelled"           => "chip chip-cancelled"
            case "active"              => "chip chip-delivered"
            case "published"           => "chip chip-delivered"
            case "approved"            => "chip chip-delivered"
            case "requested"           => "chip chip-warn"
            case "rejected"            => "chip chip-cancelled"
            case "hidden"              => "chip chip-cancelled"
            case "draft"               => "chip chip-processing"
            case "archived"            => "chip chip-cancelled"
            case "invoice_sent"        => "chip chip-shipped"
            case "completed"           => "chip chip-delivered"
            case _                     => "chip"
        };
        span(Vector#{ cls(chipCls), text(status) })
    }

    pub def fieldGroup(
        fieldName: String,
        labelText: String,
        inputType: String,
        currentVal: String,
        placeholderStr: String,
        errs: ValidationErrors
    ): View = {
        let fieldErr = ValidationError.firstForField(fieldName, errs);
        div(Vector#{
            cls("form-group"),
            label(Vector#{ for_(fieldName), text(labelText) }),
            input(Vector#{
                id(fieldName),
                name(fieldName),
                type_(inputType),
                value(currentVal),
                attrIf(not String.isEmpty(placeholderStr), "placeholder", placeholderStr),
                clsIf(Option.nonEmpty(fieldErr), "input-err")
            }),
            whenSome(fieldErr, e -> span(Vector#{ cls("field-err"), text(e) }))
        })
    }

    pub def starsView(rating: Int32): View = {
        let clamped = Int32.min(5, Int32.max(0, rating));
        let filled = String.repeat(clamped, "★");
        let empty = String.repeat(5 - clamped, "☆");
        span(Vector#{ cls("stars"), text("${filled}${empty}") })
    }

}
