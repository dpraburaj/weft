pub mod Features.Admin.AdminExpansionViews {
    use Shared.Domain.{
        AbandonedCheckout, BlogArticle, BlogComment, CustomerInsight, CustomerSegment,
        InventoryTransfer, Metafield, MetaobjectDef, MetaobjectEntry, NavMenuItem,
        Order, OrderItem, Product, ProductVariant, SellingPlan, StorefrontAccess,
        StorePolicy, StoreSettings, SubscriptionContract
    }
    use Shared.Money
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
        textarea, thText, thead, tr, type_, value, when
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
    // 1. Abandoned Checkouts
    // =========================================================================

    pub def abandonedCheckoutsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        abandoned: List[AbandonedCheckout],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Abandoned Checkouts", "abandoned", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("panel"),
                h2Text("Abandoned Checkouts & Cart Recovery"),
                p(Vector#{ cls("muted"), text("Track incomplete checkouts, send tokenized cart recovery links, and monitor converted recoveries.") }),
                if (List.isEmpty(abandoned))
                    p(Vector#{ cls("muted"), text("No abandoned checkouts recorded yet.") })
                else
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("ID"), thText("Customer"), thText("Subtotal"), thText("Status"), thText("Recovery Link"), thText("Action") }) }),
                        tbody(Vector#{
                            each(abandoned, rec ->
                                tr(Vector#{
                                    tdText("#${rec#id}"),
                                    tdText(rec#customerEmail),
                                    tdText(Money.formatCentsIn(Money.currencySymbolFor(rec#currencyCode), rec#subtotalCents)),
                                    td(Vector#{ span(Vector#{ cls("chip"), text(rec#status) }) }),
                                    td(Vector#{ codeText("/checkout/recover/${rec#recoveryToken}") }),
                                    td(Vector#{
                                        when(rec#status == "open",
                                            form(Vector#{
                                                method("post"), action("/admin/abandoned-checkouts/${rec#id}/recover"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text(if (String.isEmpty(rec#recoverySentAt)) "Send Recovery" else "Resend Recovery") })
                                            })
                                        ),
                                        when(rec#status == "recovered", span(Vector#{ cls("muted"), text("Converted") }))
                                    })
                                })
                            )
                        })
                    })
            })
        )

    // =========================================================================
    // 2. Pre-Fulfillment Order Editor
    // =========================================================================

    pub def orderEditPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        order: Order,
        items: List[OrderItem],
        variants: List[(Product, ProductVariant)],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let sym = Money.currencySymbolFor(order#currencyCode);
        renderPage(settings, "Edit Order ${order#orderNumber}", "orders", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    div(Vector#{
                        attr("style", "display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:0.5rem"),
                        h2Text("Edit Order ${order#orderNumber}"),
                        a(Vector#{ cls("btn btn-secondary btn-sm"), href("/admin/orders/${order#id}"), text("← Back to Order") })
                    }),
                    p(Vector#{ cls("muted"), text("Fulfillment: ${order#fulfillmentStatus} · Subtotal: ${Money.formatCentsIn(sym, order#subtotalCents)} · Total: ${Money.formatCentsIn(sym, order#totalCents)}") }),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Item"), thText("SKU"), thText("Unit"), thText("Qty"), thText("Line Total"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(items, it ->
                                tr(Vector#{
                                    tdText("${it#productName} (${it#variantTitle})"),
                                    tdText(it#sku),
                                    tdText(Money.formatCentsIn(sym, it#unitCents)),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/orders/${order#id}/edit/qty"),
                                            attr("style", "display:flex;gap:0.35rem;align-items:center"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            input(Vector#{ type_("hidden"), name("item_id"), value("${it#id}") }),
                                            input(Vector#{ type_("number"), name("quantity"), value("${it#quantity}"), attr("style", "width:4.5rem") }),
                                            button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Update") })
                                        })
                                    }),
                                    tdText(Money.formatCentsIn(sym, it#lineTotalCents)),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/orders/${order#id}/edit/remove"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            input(Vector#{ type_("hidden"), name("item_id"), value("${it#id}") }),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                        })
                                    })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h3Text("Add Line Item"),
                    form(Vector#{
                        method("post"), action("/admin/orders/${order#id}/edit/add"),
                        attr("style", "display:flex;gap:0.5rem;flex-wrap:wrap;align-items:flex-end"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ text("Product Variant") }),
                            select_(Vector#{
                                name("variant_id"),
                                each(variants, pv -> {
                                    let (pItem, v) = pv;
                                    option(Vector#{ value("${v#id}"), text("${pItem#name} (${v#title}) — ${v#sku} (${Money.formatCentsIn(sym, v#priceCents)})") })
                                })
                            })
                        }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ text("Quantity") }),
                            input(Vector#{ type_("number"), name("quantity"), value("1"), attr("style", "width:5rem") })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Add Item") })
                    })
                })
            })
        )
    }

    // =========================================================================
    // 3. Inventory Transfers & Purchase Orders
    // =========================================================================

    pub def transfersPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        transfers: List[InventoryTransfer],
        variants: List[(Product, ProductVariant)],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Inventory Transfers & POs", "transfers", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Create Inventory Transfer / Purchase Order"),
                    form(Vector#{
                        method("post"), action("/admin/transfers"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Reference Code") }), input(Vector#{ type_("text"), name("reference_code"), placeholder("PO-2026-001"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Supplier / Origin") }), input(Vector#{ type_("text"), name("supplier_name"), placeholder("Shenzhen Acoustics Co.") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Source Location") }), input(Vector#{ type_("text"), name("source_location"), value("Supplier Factory") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Destination Warehouse") }), input(Vector#{ type_("text"), name("dest_location"), value("Main Warehouse") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Variant") }),
                                select_(Vector#{
                                    name("variant_id"),
                                    each(variants, pv -> {
                                        let (pItem, v) = pv;
                                        option(Vector#{ value("${v#id}"), text("${pItem#name} (${v#title}) · ${v#sku} [Stock: ${v#stock}]") })
                                    })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Qty Ordered") }), input(Vector#{ type_("number"), name("qty_ordered"), value("25") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Note") }), input(Vector#{ type_("text"), name("note"), placeholder("Q2 restock shipment") }) })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Create Transfer") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Transfers & Purchase Orders (${List.length(transfers)})"),
                    if (List.isEmpty(transfers))
                        p(Vector#{ cls("muted"), text("No inventory transfers yet.") })
                    else
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("Ref"), thText("Route"), thText("Variant"), thText("Ordered / Rcvd"), thText("Status"), thText("Actions") }) }),
                            tbody(Vector#{
                                each(transfers, trItem ->
                                    tr(Vector#{
                                        td(Vector#{ strongText(trItem#reference) }),
                                        tdText("${trItem#sourceLocation} → ${trItem#destinationLocation}"),
                                        tdText("#${trItem#variantId}"),
                                        tdText("${trItem#qtyOrdered} / ${trItem#qtyReceived}"),
                                        td(Vector#{ span(Vector#{ cls("chip"), text(trItem#status) }) }),
                                        td(Vector#{
                                            div(Vector#{
                                                attr("style", "display:flex;gap:0.35rem;flex-wrap:wrap"),
                                                when(trItem#status == "draft",
                                                    form(Vector#{
                                                        method("post"), action("/admin/transfers/${trItem#id}/in-transit"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Mark In-Transit") })
                                                    })
                                                ),
                                                when(trItem#status == "draft" or trItem#status == "in_transit",
                                                    form(Vector#{
                                                        method("post"), action("/admin/transfers/${trItem#id}/receive"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        input(Vector#{ type_("hidden"), name("qty_received"), value("${trItem#qtyOrdered}") }),
                                                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Receive All") })
                                                    })
                                                ),
                                                when(trItem#status == "draft" or trItem#status == "in_transit",
                                                    form(Vector#{
                                                        method("post"), action("/admin/transfers/${trItem#id}/cancel"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Cancel") })
                                                    })
                                                )
                                            })
                                        })
                                    })
                                )
                            })
                        })
                })
            })
        )

    // =========================================================================
    // 4. Customer Segments
    // =========================================================================

    pub def segmentsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        evaluated: List[(CustomerSegment, List[CustomerInsight])],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Customer Segments", "segments", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Create Dynamic Customer Segment"),
                    form(Vector#{
                        method("post"), action("/admin/segments"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Name") }), input(Vector#{ type_("text"), name("name"), placeholder("Audio VIPs"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Code") }), input(Vector#{ type_("text"), name("code"), placeholder("audio_vips"), attr("required", "required") }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Rule Kind") }),
                                select_(Vector#{
                                    name("rule_kind"),
                                    option(Vector#{ value("min_spent"), text("Minimum Spent (cents)") }),
                                    option(Vector#{ value("min_orders"), text("Minimum Orders") }),
                                    option(Vector#{ value("tag"), text("Customer Tag Contains") }),
                                    option(Vector#{ value("marketing_opt_in"), text("Marketing Opt-In") }),
                                    option(Vector#{ value("zero_orders"), text("Zero Orders (Prospects)") })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Rule Value") }), input(Vector#{ type_("text"), name("rule_value"), placeholder("10000 or vip") }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ text("Description") }), input(Vector#{ type_("text"), name("description"), placeholder("Customers matching segment rule") }) }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Segment") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Live Customer Segments"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Segment"), thText("Rule"), thText("Matched Customers"), thText("Members"), thText("Action") }) }),
                        tbody(Vector#{
                            each(evaluated, pair -> {
                                let (seg, members) = pair;
                                let memberList = members |> List.map(m -> m#email) |> String.intercalate(", ");
                                tr(Vector#{
                                    td(Vector#{ strongText(seg#name), p(Vector#{ cls("muted"), text(seg#description) }) }),
                                    td(Vector#{ codeText("${seg#ruleKind}:${seg#ruleValue}") }),
                                    tdText("${List.length(members)}"),
                                    tdText(if (String.isEmpty(memberList)) "—" else memberList),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/segments/${seg#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            })
                        })
                    })
                })
            })
        )

    // =========================================================================
    // 5. Selling Plans & Subscriptions
    // =========================================================================

    pub def sellingPlansPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        plans: List[SellingPlan],
        subs: List[SubscriptionContract],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Selling Plans & Subscriptions", "subscriptions", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Create Selling Plan (Subscribe & Save)"),
                    form(Vector#{
                        method("post"), action("/admin/selling-plans"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Plan Name") }), input(Vector#{ type_("text"), name("name"), placeholder("Monthly Auto-Replenish (15% Off)"), attr("required", "required") }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Interval Unit") }),
                                select_(Vector#{
                                    name("interval_unit"),
                                    option(Vector#{ value("month"), text("Month") }),
                                    option(Vector#{ value("week"), text("Week") })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Interval Count") }), input(Vector#{ type_("number"), name("interval_count"), value("1") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Discount %") }), input(Vector#{ type_("number"), name("discount_pct"), value("10") }) })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Create Selling Plan") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Selling Plans (${List.length(plans)})"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("ID"), thText("Name"), thText("Cadence"), thText("Discount"), thText("Status"), thText("Action") }) }),
                        tbody(Vector#{
                            each(plans, sp ->
                                tr(Vector#{
                                    tdText("#${sp#id}"),
                                    td(Vector#{ strongText(sp#name) }),
                                    tdText("Every ${sp#intervalCount} ${sp#intervalUnit}"),
                                    tdText("${sp#discountPct}% off"),
                                    td(Vector#{ span(Vector#{ cls("chip"), text(if (sp#active) "active" else "inactive") }) }),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/selling-plans/${sp#id}/toggle"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text(if (sp#active) "Deactivate" else "Activate") })
                                        })
                                    })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    div(Vector#{
                        attr("style", "display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:0.5rem;margin-bottom:0.5rem"),
                        h2Text("Customer Subscription Contracts (${List.length(subs)})"),
                        when(not List.isEmpty(subs),
                            form(Vector#{
                                method("post"), action("/admin/subscriptions/run-renewals"),
                                Shared.Layout.csrfInput(csrfTok),
                                button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Run All Active Renewals") })
                            })
                        )
                    }),
                    if (List.isEmpty(subs))
                        p(Vector#{ cls("muted"), text("No customer subscription contracts yet.") })
                    else
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("ID"), thText("Customer"), thText("Plan"), thText("Qty × Unit"), thText("Status"), thText("Skipped"), thText("Action") }) }),
                            tbody(Vector#{
                                each(subs, sub ->
                                    tr(Vector#{
                                        tdText("#${sub#id}"),
                                        tdText(sub#customerEmail),
                                        tdText("Plan #${sub#sellingPlanId}"),
                                        tdText("${sub#quantity} × ${Money.formatCentsIn(settings#currencySymbol, sub#unitCents)}"),
                                        td(Vector#{ span(Vector#{ cls("chip"), text(sub#status) }) }),
                                        tdText("${sub#skippedCycles}"),
                                        td(Vector#{
                                            div(Vector#{
                                                attr("style", "display:flex;gap:0.35rem;flex-wrap:wrap;align-items:center"),
                                                when(sub#status == "active",
                                                    form(Vector#{
                                                        method("post"), action("/admin/subscriptions/${sub#id}/renew"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Renew Now") })
                                                    })
                                                ),
                                                form(Vector#{
                                                    method("post"), action("/admin/subscriptions/${sub#id}/status"),
                                                    attr("style", "display:flex;gap:0.3rem"),
                                                    Shared.Layout.csrfInput(csrfTok),
                                                    select_(Vector#{
                                                        name("status"),
                                                        option(Vector#{ value("active"), when(sub#status == "active", selected()), text("active") }),
                                                        option(Vector#{ value("paused"), when(sub#status == "paused", selected()), text("paused") }),
                                                        option(Vector#{ value("cancelled"), when(sub#status == "cancelled", selected()), text("cancelled") })
                                                    }),
                                                    button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Set") })
                                                })
                                            })
                                        })
                                    })
                                )
                            })
                        })
                })
            })
        )

    // =========================================================================
    // 6. Blog, Menus, Legal Policies & Password Gate
    // =========================================================================

    pub def blogAdminPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        articles: List[BlogArticle],
        commentsByArticle: List[(BlogArticle, List[BlogComment])],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Blog & Journal", "blog", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Publish or Update Blog Article"),
                    form(Vector#{
                        method("post"), action("/admin/blog"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Slug") }), input(Vector#{ type_("text"), name("slug"), placeholder("balanced-audio-guide"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Title") }), input(Vector#{ type_("text"), name("title"), placeholder("Why Balanced 4.4mm Audio Matters"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Author") }), input(Vector#{ type_("text"), name("author"), value("Hardware Lab") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Tags") }), input(Vector#{ type_("text"), name("tags"), placeholder("audio,engineering") }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ text("Excerpt") }), input(Vector#{ type_("text"), name("excerpt"), placeholder("Short summary for the blog index") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ text("Body") }), textarea(Vector#{ name("body"), attr("rows", "4"), placeholder("Full article content...") }) }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{
                                input(Vector#{ type_("checkbox"), name("published"), value("1"), attr("checked", "checked") }),
                                text(" Published (uncheck to save as draft)")
                            })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Article") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Articles (${List.length(articles)})"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Title"), thText("Slug"), thText("Author"), thText("Status") }) }),
                        tbody(Vector#{
                            each(articles, art ->
                                tr(Vector#{
                                    td(Vector#{ strongText(art#title) }),
                                    td(Vector#{ a(Vector#{ href("/blog/${art#slug}"), text("/blog/${art#slug}") }) }),
                                    tdText(art#author),
                                    td(Vector#{ span(Vector#{ cls("chip"), text(if (art#published) "published" else "draft") }) })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Comment Moderation"),
                    each(commentsByArticle, pair -> {
                        let (art, cmts) = pair;
                        when(not List.isEmpty(cmts),
                            div(Vector#{
                                attr("style", "margin-bottom:1rem"),
                                h3Text(art#title),
                                table(Vector#{
                                    cls("admin-table"),
                                    thead(Vector#{ tr(Vector#{ thText("Author"), thText("Comment"), thText("Status"), thText("Action") }) }),
                                    tbody(Vector#{
                                        each(cmts, c ->
                                            tr(Vector#{
                                                tdText(c#authorName),
                                                tdText(c#body),
                                                td(Vector#{ span(Vector#{ cls("chip"), text(c#status) }) }),
                                                td(Vector#{
                                                    form(Vector#{
                                                        method("post"), action("/admin/blog/comments/${c#id}/status"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        input(Vector#{ type_("hidden"), name("status"), value(if (c#status == "published") "hidden" else "published") }),
                                                        button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text(if (c#status == "published") "Hide" else "Approve") })
                                                    })
                                                })
                                            })
                                        )
                                    })
                                })
                            })
                        )
                    })
                })
            })
        )

    pub def menusAdminPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        items: List[NavMenuItem],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Navigation Menus", "menus", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Add Navigation Link"),
                    form(Vector#{
                        method("post"), action("/admin/menus"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Menu Location") }),
                                select_(Vector#{
                                    name("menu_location"),
                                    option(Vector#{ value("header"), text("Header") }),
                                    option(Vector#{ value("footer"), text("Footer") })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Label") }), input(Vector#{ type_("text"), name("label"), placeholder("Deals"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("URL") }), input(Vector#{ type_("text"), name("url"), placeholder("/collections/seasonal-deals"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Position") }), input(Vector#{ type_("number"), name("position"), value("10") }) })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Add Menu Item") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Configured Menu Items (${List.length(items)})"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Location"), thText("Label"), thText("URL"), thText("Pos"), thText("Action") }) }),
                        tbody(Vector#{
                            each(items, it ->
                                tr(Vector#{
                                    td(Vector#{ span(Vector#{ cls("chip"), text(it#location) }) }),
                                    td(Vector#{ strongText(it#label) }),
                                    td(Vector#{ codeText(it#url) }),
                                    tdText("${it#position}"),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/menus/${it#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                        })
                                    })
                                })
                            )
                        })
                    })
                })
            })
        )

    pub def policiesAdminPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        policies: List[StorePolicy],
        access: StorefrontAccess,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Store Policies & Password Gate", "policies", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Storefront Password Gate (Coming Soon / Preview Mode)"),
                    p(Vector#{ cls("muted"), text("Status: ${if (access#passwordEnabled) "ENABLED (Storefront locked behind /password)" else "DISABLED (Public storefront)"}") }),
                    form(Vector#{
                        method("post"), action("/admin/settings/password-gate"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{
                                    input(Vector#{ type_("checkbox"), name("password_enabled"), value("1"), when(access#passwordEnabled, attr("checked", "checked")) }),
                                    text(" Require passphrase to browse storefront")
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("New Passphrase") }), input(Vector#{ type_("password"), name("passphrase"), placeholder("Leave blank to keep existing") }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ text("Gate Message") }), input(Vector#{ type_("text"), name("gate_message"), value(access#gateMessage) }) }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Update Password Gate") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Legal Store Policies"),
                    each(policies, pol ->
                        form(Vector#{
                            method("post"), action("/admin/policies"),
                            attr("style", "margin-bottom:1.25rem;padding-bottom:1rem;border-bottom:1px solid var(--border)"),
                            Shared.Layout.csrfInput(csrfTok),
                            input(Vector#{ type_("hidden"), name("kind"), value(pol#kind) }),
                            div(Vector#{
                                attr("style", "display:flex;justify-content:space-between;align-items:center"),
                                h3Text("${pol#title} (/policies/${pol#kind})"),
                                a(Vector#{ href("/policies/${pol#kind}"), text("View Public Page →") })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Title") }), input(Vector#{ type_("text"), name("title"), value(pol#title) }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Policy Content") }), textarea(Vector#{ name("body"), attr("rows", "3"), text(pol#body) }) }),
                            button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Save ${pol#kind} Policy") })
                        })
                    )
                })
            })
        )

    // =========================================================================
    // 7. Custom Data: Metafields & Metaobjects
    // =========================================================================

    pub def customDataPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        defs: List[MetaobjectDef],
        entries: List[MetaobjectEntry],
        metafields: List[Metafield],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Custom Data: Metafields & Metaobjects", "custom_data", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("two-col"),
                    div(Vector#{
                        cls("panel"),
                        h2Text("New Metaobject Definition"),
                        form(Vector#{
                            method("post"), action("/admin/custom-data/defs"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Type Code") }), input(Vector#{ type_("text"), name("type_code"), placeholder("designer_profile"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Display Name") }), input(Vector#{ type_("text"), name("name"), placeholder("Hardware Designer"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Fields Spec (CSV)") }), input(Vector#{ type_("text"), name("fields_spec"), placeholder("name,bio,specialty") }) }),
                            button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Create Definition") })
                        })
                    }),
                    div(Vector#{
                        cls("panel"),
                        h2Text("New Metaobject Entry"),
                        form(Vector#{
                            method("post"), action("/admin/custom-data/entries"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Type Code") }), input(Vector#{ type_("text"), name("type_code"), placeholder("designer_profile"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Handle") }), input(Vector#{ type_("text"), name("handle"), placeholder("linus-acoustics"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Fields JSON") }), textarea(Vector#{ name("fields_json"), attr("rows", "2"), placeholder("{\"name\":\"Linus\"}") }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{
                                    input(Vector#{ type_("checkbox"), name("storefront_visible"), value("1"), attr("checked", "checked") }),
                                    text(" Visible on Storefront GraphQL")
                                })
                            }),
                            button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Entry") })
                        })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Attach Product / Resource Metafield"),
                    form(Vector#{
                        method("post"), action("/admin/custom-data/metafields"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Owner Type") }),
                                select_(Vector#{
                                    name("owner_type"),
                                    option(Vector#{ value("product"), text("Product") }),
                                    option(Vector#{ value("customer"), text("Customer") }),
                                    option(Vector#{ value("order"), text("Order") })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Owner ID") }), input(Vector#{ type_("number"), name("owner_id"), value("1") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Namespace") }), input(Vector#{ type_("text"), name("namespace"), value("specs") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Key") }), input(Vector#{ type_("text"), name("field_key"), placeholder("warranty_years"), attr("required", "required") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Value Type") }), input(Vector#{ type_("text"), name("value_type"), value("single_line_text") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Value") }), input(Vector#{ type_("text"), name("field_value"), placeholder("3-Year Limited Warranty"), attr("required", "required") }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{
                                    input(Vector#{ type_("checkbox"), name("storefront_visible"), value("1"), attr("checked", "checked") }),
                                    text(" Storefront Visible")
                                })
                            })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Metafield") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Definitions (${List.length(defs)}), Entries (${List.length(entries)}) & Metafields (${List.length(metafields)})"),
                    h3Text("Metaobject Entries"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Type"), thText("Handle"), thText("Fields JSON"), thText("Storefront") }) }),
                        tbody(Vector#{
                            each(entries, e ->
                                tr(Vector#{
                                    td(Vector#{ codeText(e#typeCode) }),
                                    td(Vector#{ strongText(e#handle) }),
                                    td(Vector#{ codeText(e#fieldsJson) }),
                                    tdText(if (e#storefrontVisible) "Yes" else "Hidden")
                                })
                            )
                        })
                    }),
                    h3Text("Metafields"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Owner"), thText("Namespace.Key"), thText("Value"), thText("Storefront"), thText("Action") }) }),
                        tbody(Vector#{
                            each(metafields, mf ->
                                tr(Vector#{
                                    tdText("${mf#ownerType} #${mf#ownerId}"),
                                    td(Vector#{ codeText("${mf#namespace}.${mf#fieldKey}") }),
                                    tdText(mf#fieldValue),
                                    tdText(if (mf#storefrontVisible) "Yes" else "Hidden"),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/custom-data/metafields/${mf#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            )
                        })
                    })
                })
            })
        )
}
