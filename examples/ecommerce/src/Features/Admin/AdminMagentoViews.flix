pub mod Features.Admin.AdminMagentoViews {
    use Shared.Domain.{
        AdminRole, AdminTwoFactor, CmsBlock, CreditMemo, CustomerInsight, DownloadableLink,
        NewsletterSubscriber, Order, Product, ProductAttribute, ProductLink,
        ProductMetaInfo, SalesInvoice, SearchTerm, StockAlert, StoreSettings,
        SystemIndexer, UrlRewrite
    }
    use Shared.ModifierEngine.{CartPriceRule, ModifierGroup, ModifierOption}
    use Shared.Money
    use Shared.PricingEngine.{CatalogPriceRule, CustomerGroup, StoreView, TableRateRule, TierPrice}
    use Shared.Totp
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, codeText, div, each, form, frag, h2Text,
        h3Text, href, input, label, method, name, option, p, placeholder,
        select_, selected, span, strongText, table, tbody, td, tdText, text,
        textarea, thText, thead, tr, type_, value, when, whenSome
    }

    def renderPage(
        settings: StoreSettings,
        title: String,
        activeNav: String,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        flashOk: Option[String],
        flashErr: Option[String],
        bodyFn: String -> View
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let prodCount = List.length(prods);
        let pendingCount = List.count(o -> o#fulfillmentStatus == "unfulfilled" and o#status != "cancelled", orders);
        let lowStockCount = List.count(p -> p#stock <= 5, prods);
        Shared.Layout.renderAdminShellWithSettings(
            settings, title, activeNav, csrfTok, userOpt,
            prodCount, pendingCount, lowStockCount, flashOk, flashErr, bodyFn(csrfTok)
        )
    }

    // =========================================================================
    // 1. Customer Groups, Volume Tier Pricing, Catalog Price Rules & Table Rates
    // =========================================================================

    pub def pricingPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        groups: List[CustomerGroup],
        tiers: List[TierPrice],
        rules: List[CatalogPriceRule],
        cartRules: List[CartPriceRule],
        tableRates: List[TableRateRule],
        users: List[CustomerInsight],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Groups, Tier Pricing & Catalog Rules", "pricing", userOpt, prods, orders, flashOk, flashErr, csrfTok -> {
            let sym = settings#currencySymbol;
            frag(Vector#{
                div(Vector#{
                    cls("admin-grid-2"),
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Customer Groups"),
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("ID"), thText("Code"), thText("Name"), thText("Tax Exempt"), thText("Base Disc %") }) }),
                            tbody(Vector#{
                                each(groups, g -> tr(Vector#{
                                    tdText("#${g#id}"), tdText(g#code), tdText(g#name),
                                    tdText(if (g#taxExempt) "Yes" else "No"),
                                    tdText("${g#defaultDiscPct}%")
                                }))
                            })
                        }),
                        form(Vector#{
                            cls("admin-inline-form"),
                            method("post"), action("/admin/pricing/groups"),
                            Shared.Layout.csrfInput(csrfTok),
                            input(Vector#{ type_("text"), name("code"), placeholder("code (e.g. b2b)"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("name"), placeholder("Group Name"), attr("required", "required") }),
                            select_(Vector#{
                                name("tax_exempt"),
                                option(Vector#{ value("0"), text("Taxable") }),
                                option(Vector#{ value("1"), text("Tax Exempt") })
                            }),
                            input(Vector#{ type_("number"), name("default_disc_pct"), value("0"), placeholder("Disc %") }),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Group") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Assign Customer to Group"),
                        form(Vector#{
                            method("post"), action("/admin/pricing/user-group"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Customer") }),
                                select_(Vector#{
                                    name("user_id"),
                                    each(users, u -> option(Vector#{ value("${u#userId}"), text("${u#name} (${u#email})") }))
                                })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Customer Group") }),
                                select_(Vector#{
                                    name("group_id"),
                                    each(groups, g -> option(Vector#{ value("${g#id}"), text("${g#name} (${g#code})") }))
                                })
                            }),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Assign Group") })
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Volume Tier Prices"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Product"), thText("Group"), thText("Min Qty"), thText("Unit Price"), thText("Action") }) }),
                        tbody(Vector#{
                            each(tiers, t -> {
                                let pName = List.find(p -> p#id == t#productId, prods) |> Option.map(p -> p#name) |> Option.getWithDefault("Product #${t#productId}");
                                tr(Vector#{
                                    tdText(pName),
                                    tdText(match t#customerGroupId { case Some(gid) => "Group #${gid}" case None => "All Groups" }),
                                    tdText("${t#minQty}+"),
                                    tdText(Money.formatCentsIn(sym, t#unitPriceCents)),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/pricing/tiers/${t#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            })
                        })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/pricing/tiers"),
                        Shared.Layout.csrfInput(csrfTok),
                        select_(Vector#{
                            name("product_id"),
                            each(prods, p -> option(Vector#{ value("${p#id}"), text("${p#name} (${Money.formatCentsIn(sym, p#priceCents)})") }))
                        }),
                        select_(Vector#{
                            name("customer_group_id"),
                            option(Vector#{ value(""), text("All Customer Groups") }),
                            each(groups, g -> option(Vector#{ value("${g#id}"), text(g#name) }))
                        }),
                        input(Vector#{ type_("number"), name("min_qty"), value("3"), attr("min", "2"), placeholder("Min Qty") }),
                        input(Vector#{ type_("number"), name("unit_price_cents"), placeholder("Unit Price (cents)"), attr("required", "required") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Tier Price") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Catalog Price Rules"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Name"), thText("Category"), thText("Group"), thText("Discount"), thText("Status"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(rules, r -> tr(Vector#{
                                tdText(r#name),
                                tdText(Option.getWithDefault("All", r#category)),
                                tdText(match r#customerGroupId { case Some(gid) => "Group #${gid}" case None => "All" }),
                                tdText(if (r#discountKind == "percent") "${r#discountValue}% off" else "${Money.formatCentsIn(sym, r#discountValue)} off"),
                                td(Vector#{ Shared.Layout.statusChip(if (r#active) "active" else "draft") }),
                                td(Vector#{
                                    div(Vector#{
                                        attr("style", "display:flex;gap:0.35rem"),
                                        form(Vector#{
                                            method("post"), action("/admin/pricing/rules/${r#id}/toggle"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (r#active) "Pause" else "Activate") })
                                        }),
                                        form(Vector#{
                                            method("post"), action("/admin/pricing/rules/${r#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            }))
                        })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/pricing/rules"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("text"), name("name"), placeholder("Rule Name"), attr("required", "required") }),
                        input(Vector#{ type_("text"), name("category"), placeholder("Category (blank = all)") }),
                        select_(Vector#{
                            name("customer_group_id"),
                            option(Vector#{ value(""), text("All Groups") }),
                            each(groups, g -> option(Vector#{ value("${g#id}"), text(g#name) }))
                        }),
                        select_(Vector#{
                            name("discount_kind"),
                            option(Vector#{ value("percent"), text("Percent %") }),
                            option(Vector#{ value("fixed"), text("Fixed Cents") })
                        }),
                        input(Vector#{ type_("number"), name("discount_value"), value("10"), placeholder("Value") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Rule") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Table-Rate Shipping Matrix"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Country"), thText("Region"), thText("Condition"), thText("Min"), thText("Max"), thText("Price"), thText("Action") }) }),
                        tbody(Vector#{
                            each(tableRates, trr -> tr(Vector#{
                                tdText(trr#country), tdText(trr#stateRegion), tdText(trr#conditionType),
                                tdText("${trr#minCondition}"),
                                tdText(Option.map(m -> "${m}", trr#maxCondition) |> Option.getWithDefault("∞")),
                                tdText(Money.formatCentsIn(sym, trr#priceCents)),
                                td(Vector#{
                                    form(Vector#{
                                        method("post"), action("/admin/pricing/table-rates/${trr#id}/delete"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                    })
                                })
                            }))
                        })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/pricing/table-rates"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("text"), name("country"), value("United States"), placeholder("Country (* = any)") }),
                        input(Vector#{ type_("text"), name("region"), value("*"), placeholder("Region (* = any)") }),
                        select_(Vector#{
                            name("condition_type"),
                            option(Vector#{ value("weight"), text("Weight (g)") }),
                            option(Vector#{ value("subtotal"), text("Subtotal (cents)") })
                        }),
                        input(Vector#{ type_("number"), name("min_condition"), value("0"), placeholder("Min") }),
                        input(Vector#{ type_("number"), name("max_condition"), placeholder("Max (optional)") }),
                        input(Vector#{ type_("number"), name("price_cents"), value("950"), placeholder("Rate (cents)") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Table Rate") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("BOGO / Buy-X-Get-Y & Scoped Cart Price Rules"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Name"), thText("Kind"), thText("Scope"), thText("Rule"), thText("Status"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(cartRules, cr -> tr(Vector#{
                                tdText(cr#name),
                                tdText(cr#ruleKind),
                                tdText(match (cr#targetCategory, cr#targetSku) {
                                    case (Some(c), _) => "cat:${c}"
                                    case (_, Some(s)) => "sku:${s}"
                                    case _            => "All Items"
                                }),
                                tdText("Buy ${cr#buyQty} Get ${cr#getQty} @ ${cr#discountPct}% off"),
                                td(Vector#{ Shared.Layout.statusChip(if (cr#active) "active" else "draft") }),
                                td(Vector#{
                                    div(Vector#{
                                        attr("style", "display:flex;gap:0.35rem"),
                                        form(Vector#{
                                            method("post"), action("/admin/pricing/cart-rules/${cr#id}/toggle"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (cr#active) "Pause" else "Activate") })
                                        }),
                                        form(Vector#{
                                            method("post"), action("/admin/pricing/cart-rules/${cr#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            }))
                        })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/pricing/cart-rules"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("text"), name("name"), placeholder("Rule Name"), attr("required", "required") }),
                        select_(Vector#{
                            name("rule_kind"),
                            option(Vector#{ value("bogo"), text("BOGO (Buy 1 Get 1)") }),
                            option(Vector#{ value("buy_x_get_y"), text("Buy X Get Y") }),
                            option(Vector#{ value("category_pct"), text("Category % Off") }),
                            option(Vector#{ value("sku_fixed"), text("SKU Fixed Cents Off") })
                        }),
                        input(Vector#{ type_("text"), name("target_category"), placeholder("Category (optional)") }),
                        input(Vector#{ type_("text"), name("target_sku"), placeholder("SKU (optional)") }),
                        input(Vector#{ type_("number"), name("buy_qty"), value("1"), placeholder("Buy Qty") }),
                        input(Vector#{ type_("number"), name("get_qty"), value("1"), placeholder("Get Qty") }),
                        input(Vector#{ type_("number"), name("discount_pct"), value("100"), placeholder("Disc %") }),
                        input(Vector#{ type_("number"), name("discount_cents"), value("0"), placeholder("Fixed Cents") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Cart Rule") })
                    })
                })
            })
        })

    // =========================================================================
    // 2. Store Views, CMS Blocks, URL Rewrites, Search Synonyms & Newsletter
    // =========================================================================

    pub def storesPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        views: List[StoreView],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Multi-Store Views & Currencies", "stores", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("admin-card"),
                h2Text("Store Views & Exchange Rates"),
                p(Vector#{ cls("muted"), text("Configure multi-storefront views and live currency conversion rates (10000 bps = 1.0000x base USD).") }),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Code"), thText("Name"), thText("Locale"), thText("Currency"), thText("Rate (bps)"), thText("Status") }) }),
                    tbody(Vector#{
                        each(views, v -> tr(Vector#{
                            tdText(v#code), tdText(v#name), tdText(v#locale),
                            tdText("${v#currencyCode} (${v#currencySymbol})"),
                            tdText("${v#rateBps}"),
                            td(Vector#{ Shared.Layout.statusChip(if (v#active) "active" else "draft") })
                        }))
                    })
                }),
                form(Vector#{
                    cls("admin-inline-form"),
                    method("post"), action("/admin/stores"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("text"), name("code"), placeholder("code (e.g. jp)"), attr("required", "required") }),
                    input(Vector#{ type_("text"), name("name"), placeholder("Japan Store (JPY)"), attr("required", "required") }),
                    input(Vector#{ type_("text"), name("locale"), value("en_US"), placeholder("Locale") }),
                    input(Vector#{ type_("text"), name("currency_code"), value("EUR"), placeholder("USD/EUR/GBP/CAD") }),
                    input(Vector#{ type_("number"), name("rate_bps"), value("9200"), placeholder("Rate bps") }),
                    button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Store View") })
                })
            })
        )

    pub def cmsBlocksPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        blocks: List[CmsBlock],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "CMS Static Blocks", "cms-blocks", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("admin-card"),
                h2Text("Reusable CMS Static Blocks"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Identifier"), thText("Title"), thText("Content"), thText("Status"), thText("Action") }) }),
                    tbody(Vector#{
                        each(blocks, b -> tr(Vector#{
                            td(Vector#{ codeText(b#identifier) }),
                            tdText(b#title),
                            tdText(b#content),
                            td(Vector#{ Shared.Layout.statusChip(if (b#active) "active" else "draft") }),
                            td(Vector#{
                                form(Vector#{
                                    method("post"), action("/admin/cms-blocks/${b#id}/delete"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                })
                            })
                        }))
                    })
                }),
                form(Vector#{
                    method("post"), action("/admin/cms-blocks"),
                    Shared.Layout.csrfInput(csrfTok),
                    div(Vector#{
                        cls("form-row"),
                        input(Vector#{ type_("text"), name("identifier"), placeholder("identifier (e.g. home_promo)"), attr("required", "required") }),
                        input(Vector#{ type_("text"), name("title"), placeholder("Block Title"), attr("required", "required") })
                    }),
                    div(Vector#{
                        cls("form-group"),
                        textarea(Vector#{ name("content"), attr("rows", "3"), placeholder("Block content text...") })
                    }),
                    button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save CMS Block") })
                })
            })
        )

    pub def urlRewritesPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        rewrites: List[UrlRewrite],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "SEO URL Rewrites", "url-rewrites", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("admin-card"),
                h2Text("URL Rewrite & Redirect Manager (301 / 302)"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Request Path"), thText("Target Path"), thText("Code"), thText("Description"), thText("Action") }) }),
                    tbody(Vector#{
                        each(rewrites, rw -> tr(Vector#{
                            td(Vector#{ codeText(rw#requestPath) }),
                            td(Vector#{ codeText(rw#targetPath) }),
                            tdText("${rw#redirectCode}"),
                            tdText(rw#description),
                            td(Vector#{
                                form(Vector#{
                                    method("post"), action("/admin/url-rewrites/${rw#id}/delete"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                })
                            })
                        }))
                    })
                }),
                form(Vector#{
                    cls("admin-inline-form"),
                    method("post"), action("/admin/url-rewrites"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("text"), name("request_path"), placeholder("/old-url"), attr("required", "required") }),
                    input(Vector#{ type_("text"), name("target_path"), placeholder("/products/new-slug"), attr("required", "required") }),
                    select_(Vector#{
                        name("redirect_code"),
                        option(Vector#{ value("301"), text("301 Permanent") }),
                        option(Vector#{ value("302"), text("302 Temporary") })
                    }),
                    input(Vector#{ type_("text"), name("description"), placeholder("Reason") }),
                    button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Rewrite") })
                })
            })
        )

    pub def searchTermsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        terms: List[SearchTerm],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Search Terms & Synonyms", "search", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("admin-card"),
                h2Text("Catalog Search Analytics, Synonyms & Redirects"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Search Query"), thText("Synonym For"), thText("Redirect URL"), thText("Hits"), thText("Action") }) }),
                    tbody(Vector#{
                        each(terms, st -> tr(Vector#{
                            td(Vector#{ strongText(st#queryText) }),
                            tdText(if (String.isEmpty(st#synonymFor)) "—" else st#synonymFor),
                            tdText(if (String.isEmpty(st#redirectUrl)) "—" else st#redirectUrl),
                            tdText("${st#hits}"),
                            td(Vector#{
                                form(Vector#{
                                    method("post"), action("/admin/search/${st#id}/delete"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                })
                            })
                        }))
                    })
                }),
                form(Vector#{
                    cls("admin-inline-form"),
                    method("post"), action("/admin/search"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("text"), name("query_text"), placeholder("Customer query (e.g. dripper)"), attr("required", "required") }),
                    input(Vector#{ type_("text"), name("synonym_for"), placeholder("Synonym (e.g. pour-over)") }),
                    input(Vector#{ type_("text"), name("redirect_url"), placeholder("Redirect URL (optional, e.g. /collections/featured)") }),
                    button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Synonym") })
                })
            })
        )

    pub def newsletterPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        subs: List[NewsletterSubscriber],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Newsletter Subscribers", "newsletter", userOpt, prods, orders, flashOk, flashErr, _ ->
            div(Vector#{
                cls("admin-card"),
                h2Text("Newsletter Subscribers (${List.length(subs)})"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Email"), thText("Name"), thText("Status"), thText("Unsubscribe Link"), thText("Subscribed") }) }),
                    tbody(Vector#{
                        each(subs, s -> tr(Vector#{
                            tdText(s#email),
                            tdText(if (String.isEmpty(s#name)) "—" else s#name),
                            td(Vector#{ Shared.Layout.statusChip(if (s#status == "subscribed") "active" else "cancelled") }),
                            td(Vector#{ codeText("/newsletter/unsubscribe/${s#token}") }),
                            tdText(s#createdAt)
                        }))
                    })
                })
            })
        )

    // =========================================================================
    // 3. Formal Sales Documents: Invoices (`INV-*`) & Credit Memos (`CM-*`)
    // =========================================================================

    pub def invoicesPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        invoices: List[SalesInvoice],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Sales Invoices", "invoices", userOpt, prods, orders, flashOk, flashErr, csrfTok -> {
            let sym = settings#currencySymbol;
            div(Vector#{
                cls("admin-card"),
                h2Text("Formal Sales Invoices (${List.length(invoices)})"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Invoice #"), thText("Order ID"), thText("Status"), thText("Subtotal"), thText("Tax"), thText("Shipping"), thText("Total"), thText("Action") }) }),
                    tbody(Vector#{
                        each(invoices, inv -> tr(Vector#{
                            td(Vector#{ strongText(inv#invoiceNumber) }),
                            td(Vector#{ a(Vector#{ href("/admin/orders/${inv#orderId}"), text("Order #${inv#orderId}") }) }),
                            td(Vector#{ Shared.Layout.statusChip(inv#status) }),
                            tdText(Money.formatCentsIn(sym, inv#subtotalCents)),
                            tdText(Money.formatCentsIn(sym, inv#taxCents)),
                            tdText(Money.formatCentsIn(sym, inv#shippingCents)),
                            td(Vector#{ strongText(Money.formatCentsIn(sym, inv#totalCents)) }),
                            td(Vector#{
                                when(inv#status != "voided",
                                    form(Vector#{
                                        method("post"), action("/admin/invoices/${inv#id}/void"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Void") })
                                    })
                                )
                            })
                        }))
                    })
                }),
                when(not List.isEmpty(orders),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/invoices"),
                        Shared.Layout.csrfInput(csrfTok),
                        select_(Vector#{
                            name("order_id"),
                            each(orders, o -> option(Vector#{ value("${o#id}"), text("${o#orderNumber} — ${o#customerEmail} (${Money.formatCentsIn(sym, o#totalCents)})") }))
                        }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Issue Formal Invoice") })
                    })
                )
            })
        })

    pub def creditMemosPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        memos: List[CreditMemo],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Credit Memos", "credit-memos", userOpt, prods, orders, flashOk, flashErr, csrfTok -> {
            let sym = settings#currencySymbol;
            div(Vector#{
                cls("admin-card"),
                h2Text("Sales Credit Memos (${List.length(memos)})"),
                table(Vector#{
                    cls("admin-table"),
                    thead(Vector#{ tr(Vector#{ thText("Memo #"), thText("Order ID"), thText("Subtotal"), thText("+Adj"), thText("-Fee"), thText("Total Credit"), thText("Restock"), thText("Reason") }) }),
                    tbody(Vector#{
                        each(memos, cm -> tr(Vector#{
                            td(Vector#{ strongText(cm#memoNumber) }),
                            td(Vector#{ a(Vector#{ href("/admin/orders/${cm#orderId}"), text("Order #${cm#orderId}") }) }),
                            tdText(Money.formatCentsIn(sym, cm#subtotalCents)),
                            tdText(Money.formatCentsIn(sym, cm#adjustmentPositive)),
                            tdText(Money.formatCentsIn(sym, cm#adjustmentNegative)),
                            td(Vector#{ strongText(Money.formatCentsIn(sym, cm#totalCents)) }),
                            tdText(if (cm#restock) "Yes" else "No"),
                            tdText(cm#reason)
                        }))
                    })
                }),
                when(not List.isEmpty(orders),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/credit-memos"),
                        Shared.Layout.csrfInput(csrfTok),
                        select_(Vector#{
                            name("order_id"),
                            each(orders, o -> option(Vector#{ value("${o#id}"), text("${o#orderNumber} (${Money.formatCentsIn(sym, o#totalCents)})") }))
                        }),
                        input(Vector#{ type_("number"), name("subtotal_cents"), placeholder("Subtotal cents"), attr("required", "required") }),
                        input(Vector#{ type_("number"), name("adjustment_positive"), value("0"), placeholder("+Adjustment") }),
                        input(Vector#{ type_("number"), name("adjustment_negative"), value("0"), placeholder("-Fee") }),
                        input(Vector#{ type_("text"), name("reason"), placeholder("Credit reason") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Issue Credit Memo") })
                    })
                )
            })
        })

    // =========================================================================
    // 4. Granular Admin ACL Roles, RFC 6238 TOTP 2FA & System Cache/Indexers
    // =========================================================================

    pub def securityPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        roles: List[AdminRole],
        users: List[CustomerInsight],
        currentAdminEmail: String,
        currentRoleCode: String,
        twoFaOpt: Option[AdminTwoFactor],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Admin ACL Roles & TOTP 2FA", "security", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("admin-grid-2"),
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Admin ACL Roles"),
                        p(Vector#{ cls("muted"), text("Your current ACL role: "), strongText(currentRoleCode) }),
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("Code"), thText("Name"), thText("Permissions") }) }),
                            tbody(Vector#{
                                each(roles, r -> tr(Vector#{
                                    td(Vector#{ codeText(r#code) }),
                                    tdText(r#name),
                                    tdText(r#permissions)
                                }))
                            })
                        }),
                        form(Vector#{
                            cls("admin-inline-form"),
                            method("post"), action("/admin/security/roles"),
                            Shared.Layout.csrfInput(csrfTok),
                            input(Vector#{ type_("text"), name("code"), placeholder("role_code"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("name"), placeholder("Role Name"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("permissions"), value("catalog,sales"), placeholder("all or catalog,sales,content,system") }),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save ACL Role") })
                        }),
                        form(Vector#{
                            cls("admin-inline-form"),
                            method("post"), action("/admin/security/assign-role"),
                            Shared.Layout.csrfInput(csrfTok),
                            select_(Vector#{
                                name("user_id"),
                                each(users, u -> option(Vector#{ value("${u#userId}"), text("${u#name} (${u#email})") }))
                            }),
                            select_(Vector#{
                                name("role_code"),
                                each(roles, r -> option(Vector#{ value(r#code), text(r#name) }))
                            }),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Assign Role") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Two-Factor Authentication (RFC 6238 TOTP)"),
                        p(Vector#{ cls("muted"), text("Protect admin logins with Google Authenticator / 1Password / Authy using HMAC-SHA1 TOTP.") }),
                        match twoFaOpt {
                            case None =>
                                form(Vector#{
                                    method("post"), action("/admin/2fa/setup"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Generate TOTP Secret") })
                                })
                            case Some(tf) if tf#enabled =>
                                frag(Vector#{
                                    div(Vector#{ cls("flash flash-ok"), text("Two-Factor Authentication is ENABLED on your account.") }),
                                    p(Vector#{ cls("muted"), text("Recovery codes: "), codeText(tf#recoveryCodes) }),
                                    form(Vector#{
                                        method("post"), action("/admin/2fa/disable"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Disable 2FA") })
                                    })
                                })
                            case Some(tf) =>
                                let uri = Totp.otpAuthUri(settings#storeName, currentAdminEmail, tf#secretBase32);
                                frag(Vector#{
                                    div(Vector#{ cls("spec-row"), span(Vector#{ text("Base32 Secret") }), codeText(tf#secretBase32) }),
                                    div(Vector#{ cls("spec-row"), span(Vector#{ text("otpauth:// URI") }), codeText(uri) }),
                                    div(Vector#{ cls("spec-row"), span(Vector#{ text("Recovery Codes") }), codeText(tf#recoveryCodes) }),
                                    form(Vector#{
                                        cls("admin-inline-form"),
                                        method("post"), action("/admin/2fa/enable"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        input(Vector#{ type_("text"), name("totp_code"), placeholder("Enter 6-digit authenticator code"), attr("required", "required") }),
                                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Verify & Enable 2FA") })
                                    })
                                })
                        }
                    })
                })
            })
        )

    pub def systemPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        indexers: List[SystemIndexer],
        alerts: List[StockAlert],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Cache Management, Indexers & Alerts", "system", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("admin-card"),
                    div(Vector#{
                        attr("style", "display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:0.75rem"),
                        h2Text("Cache & Indexer Management"),
                        div(Vector#{
                            attr("style", "display:flex;gap:0.5rem"),
                            form(Vector#{
                                method("post"), action("/admin/system/cache/flush"),
                                Shared.Layout.csrfInput(csrfTok),
                                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Flush Storefront Cache") })
                            }),
                            form(Vector#{
                                method("post"), action("/admin/system/reindex-all"),
                                Shared.Layout.csrfInput(csrfTok),
                                button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Reindex All") })
                            })
                        })
                    }),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Indexer"), thText("Code"), thText("Status"), thText("Records"), thText("Last Run"), thText("Action") }) }),
                        tbody(Vector#{
                            each(indexers, ix -> tr(Vector#{
                                tdText(ix#title),
                                td(Vector#{ codeText(ix#code) }),
                                td(Vector#{ Shared.Layout.statusChip(if (ix#status == "ready") "active" else "requested") }),
                                tdText("${ix#recordCount}"),
                                tdText(ix#lastRunAt),
                                td(Vector#{
                                    form(Vector#{
                                        method("post"), action("/admin/system/reindex/${ix#code}"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Reindex") })
                                    })
                                })
                            }))
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Customer Back-in-Stock & Price Alerts (${List.length(alerts)})"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Product ID"), thText("Email"), thText("Alert Type"), thText("Status"), thText("Action") }) }),
                        tbody(Vector#{
                            each(alerts, al -> tr(Vector#{
                                tdText("#${al#productId}"),
                                tdText(al#email),
                                tdText(al#alertType),
                                td(Vector#{ Shared.Layout.statusChip(if (al#notified) "completed" else "requested") }),
                                td(Vector#{
                                    when(not al#notified,
                                        form(Vector#{
                                            method("post"), action("/admin/system/alerts/${al#productId}/notify"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Send Notifications") })
                                        })
                                    )
                                })
                            }))
                        })
                    })
                })
            })
        )

    // =========================================================================
    // 5. Product Magento Extras (Type, Tax Class, EAV Attributes, Links, Downloads)
    // =========================================================================

    pub def productExtrasPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        prod: Product,
        meta: ProductMetaInfo,
        attrs: List[ProductAttribute],
        upsells: List[ProductLink],
        crosssells: List[ProductLink],
        dlLinks: List[DownloadableLink],
        modifierGroups: List[(ModifierGroup, List[ModifierOption])],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Product Attributes, Links & Downloads — ${prod#name}", "products", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("admin-card"),
                    div(Vector#{
                        attr("style", "display:flex;justify-content:space-between;align-items:center"),
                        h2Text("${prod#name} — Product Type & Tax Class"),
                        a(Vector#{ cls("btn-secondary btn-sm"), href("/admin/products/${prod#id}/edit"), text("← Back to Product Editor") })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/products/${prod#id}/meta"),
                        Shared.Layout.csrfInput(csrfTok),
                        select_(Vector#{
                            name("product_type"),
                            option(Vector#{ value("simple"), when(meta#productType == "simple", selected()), text("Simple Product") }),
                            option(Vector#{ value("configurable"), when(meta#productType == "configurable", selected()), text("Configurable (Variants)") }),
                            option(Vector#{ value("virtual"), when(meta#productType == "virtual", selected()), text("Virtual Product") }),
                            option(Vector#{ value("downloadable"), when(meta#productType == "downloadable", selected()), text("Downloadable Digital") }),
                            option(Vector#{ value("bundle"), when(meta#productType == "bundle", selected()), text("Bundle Product") }),
                            option(Vector#{ value("grouped"), when(meta#productType == "grouped", selected()), text("Grouped Product") })
                        }),
                        select_(Vector#{
                            name("tax_class"),
                            option(Vector#{ value("taxable"), when(meta#taxClass == "taxable", selected()), text("Taxable Goods (100%)") }),
                            option(Vector#{ value("reduced"), when(meta#taxClass == "reduced", selected()), text("Reduced Rate (50%)") }),
                            option(Vector#{ value("exempt"), when(meta#taxClass == "exempt", selected()), text("Tax Exempt (0%)") })
                        }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Update Type & Tax") })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        attr("style", "margin-top:0.75rem"),
                        method("post"), action("/admin/products/${prod#id}/inventory-policy"),
                        Shared.Layout.csrfInput(csrfTok),
                        select_(Vector#{
                            name("allow_backorders"),
                            option(Vector#{ value("0"), when(not meta#allowBackorders, selected()), text("Backorders: Disabled") }),
                            option(Vector#{ value("1"), when(meta#allowBackorders, selected()), text("Backorders: Allowed") })
                        }),
                        input(Vector#{ type_("number"), name("min_sale_qty"), value("${meta#minSaleQty}"), attr("min", "1"), placeholder("Min Qty") }),
                        input(Vector#{ type_("number"), name("max_sale_qty"), value("${meta#maxSaleQty}"), attr("min", "1"), placeholder("Max Qty") }),
                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Save Backorder & Qty Rules") })
                    })
                }),
                div(Vector#{
                    cls("admin-grid-2"),
                    div(Vector#{
                        cls("admin-card"),
                        h3Text("EAV Product Attributes"),
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("Code"), thText("Label"), thText("Value"), thText("Action") }) }),
                            tbody(Vector#{
                                each(attrs, a -> tr(Vector#{
                                    td(Vector#{ codeText(a#attrCode) }), tdText(a#attrLabel), tdText(a#attrValue),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/products/${prod#id}/attributes/${a#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                }))
                            })
                        }),
                        form(Vector#{
                            cls("admin-inline-form"),
                            method("post"), action("/admin/products/${prod#id}/attributes"),
                            Shared.Layout.csrfInput(csrfTok),
                            input(Vector#{ type_("text"), name("attr_code"), placeholder("code (e.g. roast_level)"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("attr_label"), placeholder("Label"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("attr_value"), placeholder("Value"), attr("required", "required") }),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Attribute") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        h3Text("Up-Sell & Cross-Sell Links"),
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("Type"), thText("Linked Product"), thText("Action") }) }),
                            tbody(Vector#{
                                each(List.append(upsells, crosssells), lk -> {
                                    let lpName = List.find(p -> p#id == lk#linkedProductId, prods) |> Option.map(p -> p#name) |> Option.getWithDefault("#${lk#linkedProductId}");
                                    tr(Vector#{
                                        tdText(lk#linkType),
                                        tdText(lpName),
                                        td(Vector#{
                                            form(Vector#{
                                                method("post"), action("/admin/products/${prod#id}/links/${lk#id}/delete"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                            })
                                        })
                                    })
                                })
                            })
                        }),
                        form(Vector#{
                            cls("admin-inline-form"),
                            method("post"), action("/admin/products/${prod#id}/links"),
                            Shared.Layout.csrfInput(csrfTok),
                            select_(Vector#{
                                name("link_type"),
                                option(Vector#{ value("upsell"), text("Up-Sell (PDP)") }),
                                option(Vector#{ value("crosssell"), text("Cross-Sell (Cart)") }),
                                option(Vector#{ value("bundle"), text("Bundle Item") }),
                                option(Vector#{ value("grouped"), text("Grouped Item") })
                            }),
                            select_(Vector#{
                                name("linked_product_id"),
                                each(List.filter(p -> p#id != prod#id, prods), p -> option(Vector#{ value("${p#id}"), text(p#name) }))
                            }),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Link") })
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h3Text("Customizable Options / Modifier Groups"),
                    each(modifierGroups, pair -> {
                        let (grp, opts) = pair;
                        let sym = settings#currencySymbol;
                        div(Vector#{
                            cls("modifier-admin-box"),
                            div(Vector#{
                                attr("style", "display:flex;justify-content:space-between;align-items:center;margin-bottom:0.5rem"),
                                div(Vector#{
                                    strongText(grp#name),
                                    span(Vector#{ cls("mono-meta"), attr("style", "margin-left:0.5rem"), text("${grp#selectionType} · ${if (grp#required) "required" else "optional"} · min ${grp#minSelect} / max ${grp#maxSelect}") })
                                }),
                                form(Vector#{
                                    method("post"), action("/admin/products/${prod#id}/modifiers/groups/${grp#id}/delete"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete Group") })
                                })
                            }),
                            table(Vector#{
                                cls("admin-table"),
                                thead(Vector#{ tr(Vector#{ thText("Option"), thText("SKU Suffix"), thText("Price Delta"), thText("Action") }) }),
                                tbody(Vector#{
                                    each(opts, o -> tr(Vector#{
                                        tdText(o#name),
                                        td(Vector#{ codeText(o#skuSuffix) }),
                                        tdText("+${Money.formatCentsIn(sym, o#priceDeltaCents)}"),
                                        td(Vector#{
                                            form(Vector#{
                                                method("post"), action("/admin/products/${prod#id}/modifiers/options/${o#id}/delete"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                            })
                                        })
                                    }))
                                })
                            }),
                            form(Vector#{
                                cls("admin-inline-form"),
                                method("post"), action("/admin/products/${prod#id}/modifiers/groups/${grp#id}/options"),
                                Shared.Layout.csrfInput(csrfTok),
                                input(Vector#{ type_("text"), name("name"), placeholder("Option name (e.g. Gift Wrap)"), attr("required", "required") }),
                                input(Vector#{ type_("text"), name("sku_suffix"), placeholder("SKU suffix") }),
                                input(Vector#{ type_("number"), name("price_delta_cents"), value("0"), placeholder("Delta cents") }),
                                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("+ Add Option") })
                            })
                        })
                    }),
                    form(Vector#{
                        cls("admin-inline-form"),
                        method("post"), action("/admin/products/${prod#id}/modifiers/groups"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("text"), name("name"), placeholder("New Modifier Group Name"), attr("required", "required") }),
                        select_(Vector#{
                            name("selection_type"),
                            option(Vector#{ value("single"), text("Single-Select (Radio)") }),
                            option(Vector#{ value("multi"), text("Multi-Select (Checkboxes)") })
                        }),
                        select_(Vector#{
                            name("required"),
                            option(Vector#{ value("0"), text("Optional") }),
                            option(Vector#{ value("1"), text("Required") })
                        }),
                        input(Vector#{ type_("number"), name("min_select"), value("0"), placeholder("Min") }),
                        input(Vector#{ type_("number"), name("max_select"), value("1"), placeholder("Max") }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Create Modifier Group") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h3Text("Downloadable Digital Files"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Title"), thText("Filename"), thText("Max Downloads"), thText("Action") }) }),
                        tbody(Vector#{
                            each(dlLinks, dl -> tr(Vector#{
                                tdText(dl#title), td(Vector#{ codeText(dl#fileUrl) }), tdText("${dl#maxDownloads}"),
                                td(Vector#{
                                    form(Vector#{
                                        method("post"), action("/admin/products/${prod#id}/downloadables/${dl#id}/delete"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                    })
                                })
                            }))
                        })
                    }),
                    form(Vector#{
                        method("post"), action("/admin/products/${prod#id}/downloadables"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            input(Vector#{ type_("text"), name("title"), placeholder("Deliverable Title"), attr("required", "required") }),
                            input(Vector#{ type_("text"), name("file_url"), value("guide.txt"), placeholder("Filename") }),
                            input(Vector#{ type_("number"), name("max_downloads"), value("5"), placeholder("Max Downloads") })
                        }),
                        div(Vector#{
                            cls("form-group"),
                            textarea(Vector#{ name("file_content"), attr("rows", "3"), placeholder("Digital deliverable text/markdown payload...") })
                        }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Add Downloadable File") })
                    })
                })
            })
        )
}
