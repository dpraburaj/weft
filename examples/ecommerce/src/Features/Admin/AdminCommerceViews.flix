mod Features.Admin.AdminCommerceViews {
    use Features.Admin.AdminViews.{countLowStock, countPendingOrders, kpiCard}
    use Shared.Domain.{
        AdminAuditEntry, CmsPage, CustomerAddress, CustomerInsight, GiftCard,
        Order, Product, PromoCode, ShippingRate, StoreAnalytics, StoreSettings,
        TaxRule, User, WebhookDelivery, WebhookSubscription
    }
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, codeText, div, each, for_, form, frag,
        h1Text, h2Text, h3Text, href, id, input, label, link, method, name,
        option, p, placeholder, select_, selected, span, spanText, strongText,
        table, tbody, td, tdText, text, textarea, thText, thead, tr, type_,
        value, when, whenSome
    }

    // =========================================================================
    // 1. Customers CRM & Customer Detail (+ Staff Role Toggle)
    // =========================================================================

    pub def customersPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        insights: List[CustomerInsight],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ h1Text("Customers CRM & Staff"), p(Vector#{ cls("muted"), text("Ranked by SQL CTE + Window lifetime spend, with segmentation tags and staff role controls.") }) }),
                div(Vector#{
                    cls("admin-head-actions"),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/customers/export.csv"), text("Export CSV") })
                })
            }),
            div(Vector#{
                cls("admin-card"),
                table(Vector#{
                    thead(Vector#{ tr(Vector#{ thText("Rank"), thText("Customer"), thText("Role / Tier"), thText("Orders"), thText("Lifetime Spend"), thText("Actions") }) }),
                    tbody(Vector#{
                        each(insights, c ->
                            tr(Vector#{
                                tdText("#${c#spendRank}"),
                                td(Vector#{ strongText(c#name), div(Vector#{ cls("mono-meta"), text(c#email) }) }),
                                td(Vector#{ span(Vector#{ cls("chip"), text("${c#role} · ${c#tier}") }) }),
                                tdText("${c#orderCount}"),
                                td(Vector#{ cls("tabular"), strongText(Money.formatCentsIn(sym, c#lifetimeSpendCents)) }),
                                td(Vector#{ a(Vector#{ cls("btn btn-secondary btn-sm"), href("/admin/customers/${c#userId}"), text("Profile") }) })
                            })
                        )
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Customers", "customers", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def customerDetailPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        allOrders: List[Order],
        cust: User,
        addresses: List[CustomerAddress],
        custOrders: List[Order],
        creditBalanceCents: Int64,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ div(Vector#{ cls("mono-meta"), link("/admin/customers", "← Customers") }), h1Text(cust#name), p(Vector#{ cls("muted"), text("${cust#email} · Role: ${cust#role}") }) })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Order History (${List.length(custOrders)})"),
                    if (List.isEmpty(custOrders)) {
                        p(Vector#{ cls("muted"), text("No orders yet.") })
                    } else {
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Order"), thText("Total"), thText("Payment"), thText("Fulfillment") }) }),
                            tbody(Vector#{
                                each(custOrders, o ->
                                    tr(Vector#{
                                        td(Vector#{ link("/admin/orders/${o#id}", o#orderNumber) }),
                                        td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, o#totalCents)) }),
                                        td(Vector#{ Shared.Layout.statusChip(o#financialStatus) }),
                                        td(Vector#{ Shared.Layout.statusChip(o#fulfillmentStatus) })
                                    })
                                )
                            })
                        })
                    },
                    h3Text("Saved Addresses"),
                    each(addresses, a ->
                        div(Vector#{ cls("shipment-row"), strongText(a#label), span(Vector#{ cls("muted"), text("${a#address}, ${a#city} ${a#stateRegion} ${a#postalCode}, ${a#country}") }) })
                    )
                }),
                div(Vector#{
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("CRM Tags & Notes"),
                        form(Vector#{
                            method("post"), action("/admin/customers/${cust#id}"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("crm-t"), text("Tags") }), input(Vector#{ id("crm-t"), type_("text"), name("tags"), value(cust#tags) }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("crm-n"), text("Merchant Notes") }), textarea(Vector#{ id("crm-n"), name("notes"), attr("rows", "3"), text(cust#notes) }) }),
                            button(Vector#{ cls("btn-sm"), type_("submit"), text("Save CRM Profile") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Store Credit · ${Money.formatCentsIn(sym, creditBalanceCents)}"),
                        form(Vector#{
                            method("post"), action("/admin/customers/${cust#id}/store-credit"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Delta (cents, e.g. 2500 for +$25.00)") }), input(Vector#{ type_("number"), name("delta_cents"), value("2500") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Note") }), input(Vector#{ type_("text"), name("note"), value("Loyalty store credit") }) }),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Apply Store Credit") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Staff Access / Role"),
                        form(Vector#{
                            cls("inline-form"),
                            method("post"), action("/admin/customers/${cust#id}/role"),
                            Shared.Layout.csrfInput(csrfTok),
                            select_(Vector#{
                                name("role"),
                                option(Vector#{ value("customer"), when(cust#role != "admin", selected()), text("Customer") }),
                                option(Vector#{ value("admin"), when(cust#role == "admin", selected()), text("Admin / Staff") })
                            }),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Update Role") })
                        })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, cust#name, "customers", csrfTok, userOpt, List.length(products), countPendingOrders(allOrders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 2. Discounts & Gift Cards
    // =========================================================================

    pub def discountsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        discounts: List[PromoCode],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Discounts & Promotions"), p(Vector#{ cls("muted"), text("Manage promo codes, automatic discounts, minimum spend thresholds, and usage limits.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Active & Draft Discounts"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Code"), thText("Offer"), thText("Usage"), thText("Status"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(discounts, d -> {
                                let limStr = match d#usageLimit {
                                    case Some(l) => "${d#usageCount}/${l}"
                                    case None    => "${d#usageCount}/∞"
                                };
                                tr(Vector#{
                                    td(Vector#{ strongText(d#code), when(d#automatic, span(Vector#{ cls("verified-badge"), text("Auto") })) }),
                                    td(Vector#{ text(d#description), when(d#minSubtotalCents > 0i64, div(Vector#{ cls("mono-meta"), text("Min ${Money.formatCentsIn(sym, d#minSubtotalCents)}") })) }),
                                    tdText(limStr),
                                    td(Vector#{ Shared.Layout.statusChip(if (d#active) "active" else "draft") }),
                                    td(Vector#{
                                        div(Vector#{
                                            cls("inline-form"),
                                            form(Vector#{
                                                method("post"), action("/admin/discounts/${d#code}/toggle"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (d#active) "Pause" else "Enable") })
                                            }),
                                            form(Vector#{
                                                method("post"), action("/admin/discounts/${d#code}/delete"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                            })
                                        })
                                    })
                                })
                            })
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Create Discount"),
                    form(Vector#{
                        method("post"), action("/admin/discounts"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-code"), text("Code") }), input(Vector#{ id("dc-code"), type_("text"), name("code"), placeholder("SUMMER20"), attr("required", "required") }) }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("dc-kind"), text("Type") }),
                                select_(Vector#{ id("dc-kind"), name("kind"), each(Money.discountKinds(), match (k, l) -> option(Vector#{ value(k), text(l) })) })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-pct"), text("Percent Off") }), input(Vector#{ id("dc-pct"), type_("number"), name("percent_off"), value("15") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-val"), text("Fixed Value (cents)") }), input(Vector#{ id("dc-val"), type_("number"), name("value_cents"), value("0") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-min"), text("Min Subtotal (cents)") }), input(Vector#{ id("dc-min"), type_("number"), name("min_subtotal_cents"), value("0") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-lim"), text("Usage Limit (blank = ∞)") }), input(Vector#{ id("dc-lim"), type_("number"), name("usage_limit") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-exp"), text("Expires At (YYYY-MM-DD)") }), input(Vector#{ id("dc-exp"), type_("text"), name("expires_at"), placeholder("2027-12-31") }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dc-desc"), text("Description") }), input(Vector#{ id("dc-desc"), type_("text"), name("description"), value("Promotional offer") }) }),
                        div(Vector#{
                            cls("form-group checkbox-group"),
                            label(Vector#{ input(Vector#{ type_("checkbox"), name("automatic"), value("1") }), spanText(" Automatic discount (applies without code)") })
                        }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Discount") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Discounts", "discounts", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def giftCardsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        cards: List[GiftCard],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Gift Cards"), p(Vector#{ cls("muted"), text("Issue digital gift cards with atomic balance tracking and automatic recipient email delivery.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Issued Gift Cards"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Code"), thText("Balance"), thText("Recipient"), thText("Status"), thText("") }) }),
                        tbody(Vector#{
                            each(cards, gc ->
                                tr(Vector#{
                                    td(Vector#{ codeText(gc#code) }),
                                    td(Vector#{ cls("tabular"), strongText("${Money.formatCentsIn(sym, gc#balanceCents)} / ${Money.formatCentsIn(sym, gc#initialCents)}") }),
                                    tdText(gc#recipientEmail),
                                    td(Vector#{ Shared.Layout.statusChip(if (gc#active) "active" else "draft") }),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/gift-cards/${gc#id}/toggle"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (gc#active) "Disable" else "Enable") })
                                        })
                                    })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Issue Gift Card"),
                    form(Vector#{
                        method("post"), action("/admin/gift-cards"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("gc-c"), text("Custom Code (auto-generated if blank)") }), input(Vector#{ id("gc-c"), type_("text"), name("code"), placeholder("GIFT-VIP-100") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("gc-a"), text("Initial Value (cents)") }), input(Vector#{ id("gc-a"), type_("number"), name("initial_cents"), value("5000"), attr("min", "100") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("gc-e"), text("Recipient Email") }), input(Vector#{ id("gc-e"), type_("email"), name("recipient_email"), placeholder("friend@example.com") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("gc-n"), text("Gift Message") }), input(Vector#{ id("gc-n"), type_("text"), name("note") }) }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Issue Gift Card") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Gift Cards", "gift-cards", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 3. Store Analytics & Online Store CMS Pages
    // =========================================================================

    pub def analyticsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        a: StoreAnalytics,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Store Analytics"), p(Vector#{ cls("muted"), text("Powered by SQL CTEs and Window RANK() / running SUM() aggregations.") }) }) }),
            div(Vector#{
                cls("admin-kpi-grid"),
                kpiCard("Net Sales", Money.formatCentsIn(sym, a#netSalesCents), "Gross ${Money.formatCentsIn(sym, a#grossSalesCents)}", false),
                kpiCard("Average Order Value", Money.formatCentsIn(sym, a#aovCents), "${a#orderCount} orders", false),
                kpiCard("Refunds & Discounts", Money.formatCentsIn(sym, a#refundsCents + a#discountsCents), "Tax collected: ${Money.formatCentsIn(sym, a#taxCollectedCents)}", false),
                kpiCard("Customers", "${a#customerCount}", "${a#returningCustomers} repeat buyers", false)
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Top Products by Revenue (Window Rank + Cumulative)"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("#"), thText("Product"), thText("Units"), thText("Revenue"), thText("Cumulative") }) }),
                        tbody(Vector#{
                            each(a#topProducts, p ->
                                tr(Vector#{
                                    tdText("#${p#rank}"),
                                    tdText(p#productName),
                                    tdText("${p#unitsSold}"),
                                    td(Vector#{ cls("tabular"), strongText(Money.formatCentsIn(sym, p#revenueCents)) }),
                                    td(Vector#{ cls("tabular muted"), text(Money.formatCentsIn(sym, p#runningTotal)) })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Revenue by Category"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Category"), thText("Orders"), thText("Units"), thText("Revenue") }) }),
                        tbody(Vector#{
                            each(a#byCategory, c ->
                                tr(Vector#{
                                    tdText(c#category),
                                    tdText("${c#orderCount}"),
                                    tdText("${c#unitsSold}"),
                                    td(Vector#{ cls("tabular"), strongText(Money.formatCentsIn(sym, c#revenueCents)) })
                                })
                            )
                        })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Analytics", "analytics", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def pagesAdminView(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        pages: List[CmsPage],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Online Store CMS Pages"), p(Vector#{ cls("muted"), text("Publish about pages, FAQs, shipping policies, and buying guides.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Published & Draft Pages"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Title"), thText("URL"), thText("Status") }) }),
                        tbody(Vector#{
                            each(pages, pg ->
                                tr(Vector#{
                                    td(Vector#{ strongText(pg#title) }),
                                    td(Vector#{ link("/pages/${pg#handle}", "/pages/${pg#handle}") }),
                                    td(Vector#{ Shared.Layout.statusChip(if (pg#published) "published" else "draft") })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Create / Update Page"),
                    form(Vector#{
                        method("post"), action("/admin/pages"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("pg-h"), text("URL Handle") }), input(Vector#{ id("pg-h"), type_("text"), name("handle"), placeholder("about-us"), attr("required", "required") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("pg-t"), text("Page Title") }), input(Vector#{ id("pg-t"), type_("text"), name("title"), attr("required", "required") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("pg-b"), text("Page Content") }), textarea(Vector#{ id("pg-b"), name("body"), attr("rows", "5"), attr("required", "required") }) }),
                        div(Vector#{
                            cls("form-group checkbox-group"),
                            label(Vector#{ input(Vector#{ type_("checkbox"), name("published"), value("1"), attr("checked", "checked") }), spanText(" Published on storefront") })
                        }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Save Page") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "CMS Pages", "pages", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 4. Dynamic Shipping Rates & Tax Rules Configuration
    // =========================================================================

    pub def shippingAndTaxView(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        rates: List[ShippingRate],
        rules: List[TaxRule],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Shipping Rates & Regional Tax Rules"), p(Vector#{ cls("muted"), text("Configure live checkout shipping methods, free-shipping thresholds, and regional sales tax / VAT.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Shipping Methods"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Method"), thText("Rate"), thText("Free Over"), thText("") }) }),
                        tbody(Vector#{
                            each(rates, r ->
                                tr(Vector#{
                                    td(Vector#{ strongText(r#name), div(Vector#{ cls("mono-meta"), text("${r#code} · ${r#description}") }) }),
                                    td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, r#priceCents)) }),
                                    tdText(Option.map(c -> Money.formatCentsIn(sym, c), r#freeOverCents) |> Option.getWithDefault("—")),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/shipping/rates/${r#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            )
                        })
                    }),
                    h3Text("Add / Update Shipping Method"),
                    form(Vector#{
                        method("post"), action("/admin/shipping/rates"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("sr-code"), text("Code") }), input(Vector#{ id("sr-code"), type_("text"), name("code"), placeholder("overnight"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("sr-name"), text("Display Name") }), input(Vector#{ id("sr-name"), type_("text"), name("name"), placeholder("Overnight Courier"), attr("required", "required") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("sr-price"), text("Price (cents)") }), input(Vector#{ id("sr-price"), type_("number"), name("price_cents"), value("1200") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("sr-free"), text("Free Over (cents, optional)") }), input(Vector#{ id("sr-free"), type_("number"), name("free_over_cents") }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("sr-desc"), text("Delivery ETA Description") }), input(Vector#{ id("sr-desc"), type_("text"), name("description"), placeholder("Next business day") }) }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Save Shipping Rate") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Regional Sales Tax & VAT Rules"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Jurisdiction"), thText("Tax Name"), thText("Rate"), thText("") }) }),
                        tbody(Vector#{
                            each(rules, t ->
                                tr(Vector#{
                                    td(Vector#{ strongText(t#country), when(not String.isEmpty(t#stateRegion), span(Vector#{ cls("mono-meta"), text(" / ${t#stateRegion}") })) }),
                                    tdText(t#name),
                                    td(Vector#{ cls("tabular"), strongText(Money.formatBps(t#rateBps)) }),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/shipping/taxes/${t#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            )
                        })
                    }),
                    h3Text("Add / Update Tax Rule"),
                    form(Vector#{
                        method("post"), action("/admin/shipping/taxes"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("tx-c"), text("Country") }), input(Vector#{ id("tx-c"), type_("text"), name("country"), placeholder("United States"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("tx-r"), text("State / Region (blank = country-wide)") }), input(Vector#{ id("tx-r"), type_("text"), name("region"), placeholder("FL") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("tx-n"), text("Rule Name") }), input(Vector#{ id("tx-n"), type_("text"), name("name"), placeholder("Florida Sales Tax"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("tx-bps"), text("Rate (basis points: 700 = 7.00%)") }), input(Vector#{ id("tx-bps"), type_("number"), name("rate_bps"), value("700"), attr("min", "0") }) })
                        }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Save Tax Rule") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Shipping & Tax", "shipping", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 5. White-Label Store Settings, Theme, Currency, Payment Mode, JWT & Audit Log
    // =========================================================================

    pub def settingsAdminView(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        auditLog: List[AdminAuditEntry],
        generatedJwtOpt: Option[String],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Store Settings & Branding"), p(Vector#{ cls("muted"), text("Customize your brand, currency, theme accent color, hero copy, payment mode, and API access.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("General, Theme & Checkout Settings"),
                    form(Vector#{
                        method("post"), action("/admin/settings"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("st-n"), text("Store Name") }), input(Vector#{ id("st-n"), type_("text"), name("store_name"), value(settings#storeName) }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("st-cur"), text("Currency") }),
                                select_(Vector#{
                                    id("st-cur"), name("currency_code"),
                                    each(Money.currencies(), match (code, _, lbl) ->
                                        option(Vector#{ value(code), when(settings#currencyCode == code, selected()), text(lbl) })
                                    )
                                })
                            })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("st-tag"), text("Tagline") }), input(Vector#{ id("st-tag"), type_("text"), name("tagline"), value(settings#tagline) }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("st-ann"), text("Announcement Banner") }), input(Vector#{ id("st-ann"), type_("text"), name("announcement_text"), value(settings#announcementText) }) }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("st-em"), text("Support Email") }), input(Vector#{ id("st-em"), type_("email"), name("support_email"), value(settings#supportEmail) }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("st-addr"), text("Business / Invoice Address") }), input(Vector#{ id("st-addr"), type_("text"), name("store_address"), value(settings#storeAddress) }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("st-thr"), text("Free Shipping Threshold (cents)") }), input(Vector#{ id("st-thr"), type_("number"), name("free_ship_threshold_cents"), value("${settings#freeShipThresholdCents}") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("st-col"), text("Brand Accent Hex Color") }), input(Vector#{ id("st-col"), type_("text"), name("accent_color"), value(settings#accentColor) }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("st-pay"), text("Payment Mode") }),
                                select_(Vector#{
                                    id("st-pay"), name("payment_mode"),
                                    each(Money.paymentModes(), match (code, lbl) ->
                                        option(Vector#{ value(code), when(settings#paymentMode == code, selected()), text(lbl) })
                                    )
                                })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("st-gst"), text("Guest Checkout") }),
                                select_(Vector#{
                                    id("st-gst"), name("guest_checkout_enabled"),
                                    option(Vector#{ value("1"), when(settings#guestCheckoutEnabled, selected()), text("Enabled (Recommended)") }),
                                    option(Vector#{ value("0"), when(not settings#guestCheckoutEnabled, selected()), text("Require Customer Account") })
                                })
                            })
                        }),
                        h3Text("Homepage Hero Copy"),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("st-hk"), text("Hero Kicker") }), input(Vector#{ id("st-hk"), type_("text"), name("hero_kicker"), value(settings#heroKicker) }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("st-ht"), text("Hero Headline") }), input(Vector#{ id("st-ht"), type_("text"), name("hero_title"), value(settings#heroTitle) }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("st-hs"), text("Hero Subtitle") }), textarea(Vector#{ id("st-hs"), name("hero_subtitle"), attr("rows", "2"), text(settings#heroSubtitle) }) }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Settings") })
                    })
                }),
                div(Vector#{
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Admin REST API (HS256 JWT)"),
                        p(Vector#{ cls("muted"), text("Generate a 24-hour Bearer token for /api/admin/v1/* endpoints or explore Swagger UI at /_specs/swagger.") }),
                        form(Vector#{
                            method("post"), action("/admin/settings/token"),
                            Shared.Layout.csrfInput(csrfTok),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Generate 24h Admin JWT") })
                        }),
                        whenSome(generatedJwtOpt, tok ->
                            div(Vector#{
                                attr("style", "margin-top:0.85rem;padding:0.75rem;background:var(--surface-alt);border:1px solid var(--border);word-break:break-all;font-size:0.78rem"),
                                strongText("Bearer Token (copy once): "),
                                codeText(tok)
                            })
                        )
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Merchant Audit Log"),
                        if (List.isEmpty(auditLog)) {
                            p(Vector#{ cls("muted"), text("No audit events recorded yet.") })
                        } else {
                            each(auditLog, ev ->
                                div(Vector#{
                                    cls("timeline-row"),
                                    span(Vector#{ cls("mono-meta"), text("${ev#createdAt} · ${ev#actor} · ${ev#action}") }),
                                    spanText(ev#detail)
                                })
                            )
                        }
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Settings", "settings", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 6. Outgoing Webhooks & Delivery Logs
    // =========================================================================

    pub def webhooksAdminView(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        hooks: List[WebhookSubscription],
        deliveries: List[WebhookDelivery],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Webhooks & Integrations"), p(Vector#{ cls("muted"), text("HMAC-SHA256 signed outbound commerce events plus gateway-agnostic inbound payment webhooks at /webhooks/payments/:provider (e.g. generic, stripe, razorpay, custom).") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Subscriptions"),
                    if (List.isEmpty(hooks)) {
                        p(Vector#{ cls("muted"), text("No webhook endpoints subscribed yet.") })
                    } else {
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Topic"), thText("Target URL"), thText("Status"), thText("Actions") }) }),
                            tbody(Vector#{
                                each(hooks, w ->
                                    tr(Vector#{
                                        td(Vector#{ codeText(w#topic) }),
                                        td(Vector#{ cls("mono-meta"), text(w#targetUrl) }),
                                        td(Vector#{ Shared.Layout.statusChip(if (w#active) "active" else "draft") }),
                                        td(Vector#{
                                            div(Vector#{
                                                cls("inline-form"),
                                                form(Vector#{ method("post"), action("/admin/webhooks/${w#id}/toggle"), Shared.Layout.csrfInput(csrfTok), button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (w#active) "Pause" else "Enable") }) }),
                                                form(Vector#{ method("post"), action("/admin/webhooks/${w#id}/delete"), Shared.Layout.csrfInput(csrfTok), button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") }) })
                                            })
                                        })
                                    })
                                )
                            })
                        })
                    },
                    h3Text("Recent Deliveries"),
                    each(deliveries, d ->
                        div(Vector#{ cls("timeline-row"), span(Vector#{ cls("mono-meta"), text("${d#topic} -> HTTP ${d#statusCode} (${d#durationMs}ms)") }), spanText(d#targetUrl) })
                    )
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Add Webhook Endpoint"),
                    form(Vector#{
                        method("post"), action("/admin/webhooks"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("wh-t"), text("Topic") }),
                            select_(Vector#{ id("wh-t"), name("topic"), each(Money.webhookTopics(), t -> option(Vector#{ value(t), text(t) })) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("wh-u"), text("Target HTTPS URL") }), input(Vector#{ id("wh-u"), type_("url"), name("target_url"), placeholder("https://erp.example.com/webhooks"), attr("required", "required") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("wh-s"), text("Signing Secret (X-Weft-Hmac-Sha256)") }), input(Vector#{ id("wh-s"), type_("text"), name("secret"), placeholder("whsec_live_12345678"), attr("required", "required") }) }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Subscription") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Webhooks", "webhooks", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

}
