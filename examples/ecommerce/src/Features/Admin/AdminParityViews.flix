pub mod Features.Admin.AdminParityViews {
    use Shared.Domain.{
        ContactInquiry, InventoryLevel, InventoryLocation, MarketConfig, Order,
        OrderAttribution, OrderItem, Product, ProductVariant, StoreSettings
    }
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, codeText, div, each, form, frag, h1Text,
        h2Text, h3Text, href, input, label, method, name, option, p, placeholder,
        select_, selected, span, strongText, table, tbody, td, tdText, text,
        thText, thead, tr, type_, value, when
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

    ///
    /// Printer-friendly Fulfillment Packing Slip (intentionally omits pricing).
    ///
    pub def packingSlipPage(
        settings: StoreSettings,
        order: Order,
        items: List[OrderItem]
    ): HtmlDoc =
        View.page(
            "Packing Slip ${order#orderNumber} — ${settings#storeName}",
            div(Vector#{
                cls("invoice-sheet"),
                div(Vector#{
                    cls("invoice-head"),
                    div(Vector#{
                        h1Text(settings#storeName),
                        p(Vector#{ cls("muted"), text("FULFILLMENT PACKING SLIP (NO PRICES)") })
                    }),
                    div(Vector#{
                        cls("invoice-meta"),
                        h2Text("PACKING SLIP"),
                        div(Vector#{ text("Order: ${order#orderNumber}") }),
                        div(Vector#{ text("Date: ${order#createdAt}") }),
                        div(Vector#{ text("Shipping Method: ${order#shippingMethod}") })
                    })
                }),
                div(Vector#{
                    cls("invoice-bill-to"),
                    strongText("Ship To: "),
                    span(Vector#{ text("${order#shippingName}, ${order#address}, ${order#city} ${order#stateRegion} ${order#postalCode}, ${order#country}") })
                }),
                when(not String.isEmpty(order#customerNote),
                    div(Vector#{
                        cls("invoice-bill-to"),
                        strongText("Customer / Gift Note: "),
                        span(Vector#{ text(order#customerNote) })
                    })
                ),
                table(Vector#{
                    cls("invoice-table"),
                    thead(Vector#{ tr(Vector#{ thText("Item"), thText("Variant"), thText("SKU"), thText("Qty to Pack") }) }),
                    tbody(Vector#{
                        each(items, it ->
                            tr(Vector#{
                                tdText(it#productName),
                                tdText(it#variantTitle),
                                td(Vector#{ codeText(it#sku) }),
                                td(Vector#{ strongText("${it#quantity}") })
                            })
                        )
                    })
                })
            })
        )

    ///
    /// Per-Location Inventory Levels Admin Page (`/admin/inventory/levels`).
    ///
    pub def inventoryLevelsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        variants: List[(Product, ProductVariant)],
        locations: List[InventoryLocation],
        levels: List[InventoryLevel],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Multi-Location Inventory Levels", "inventory", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Set Stock Level for a Warehouse Location"),
                    form(Vector#{
                        method("post"), action("/admin/inventory/levels"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Variant") }),
                                select_(Vector#{
                                    name("variant_id"),
                                    each(variants, pv -> {
                                        let (pItem, v) = pv;
                                        option(Vector#{ value("${v#id}"), text("${pItem#name} (${v#title}) · ${v#sku}") })
                                    })
                                })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ text("Warehouse Location") }),
                                select_(Vector#{
                                    name("location_id"),
                                    each(locations, loc -> option(Vector#{ value("${loc#id}"), text("${loc#name} (${loc#city})") }))
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Available Qty") }), input(Vector#{ type_("number"), name("available"), value("10") }) })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Location Level") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Per-Location Stock Breakdown (${List.length(levels)})"),
                    if (List.isEmpty(levels))
                        p(Vector#{ cls("muted"), text("No explicit per-location allocations recorded yet.") })
                    else
                        table(Vector#{
                            cls("admin-table"),
                            thead(Vector#{ tr(Vector#{ thText("Variant ID"), thText("Warehouse Location"), thText("Available"), thText("Committed") }) }),
                            tbody(Vector#{
                                each(levels, lv ->
                                    tr(Vector#{
                                        tdText("Variant #${lv#variantId}"),
                                        td(Vector#{ strongText(lv#locationName) }),
                                        tdText("${lv#available}"),
                                        tdText("${lv#committed}")
                                    })
                                )
                            })
                        })
                })
            })
        )

    ///
    /// Customer Contact Inquiries Inbox (`/admin/inquiries`).
    ///
    pub def inquiriesPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        inquiries: List[ContactInquiry],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Customer Inquiries Inbox", "inquiries", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            div(Vector#{
                cls("panel"),
                h2Text("Customer Inquiries (${List.length(inquiries)})"),
                if (List.isEmpty(inquiries))
                    p(Vector#{ cls("muted"), text("No customer contact inquiries yet.") })
                else
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("From"), thText("Subject & Message"), thText("Status"), thText("Reply / Action") }) }),
                        tbody(Vector#{
                            each(inquiries, inq ->
                                tr(Vector#{
                                    td(Vector#{ strongText(inq#name), p(Vector#{ cls("muted"), text(inq#email) }) }),
                                    td(Vector#{ strongText(inq#subject), p(Vector#{ text(inq#message) }), when(not String.isEmpty(inq#replyNote), p(Vector#{ cls("muted"), text("Note: ${inq#replyNote}") })) }),
                                    td(Vector#{ span(Vector#{ cls("chip"), text(inq#status) }) }),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/inquiries/${inq#id}/resolve"),
                                            attr("style", "display:flex;gap:0.35rem;flex-wrap:wrap"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            select_(Vector#{
                                                name("status"),
                                                option(Vector#{ value("replied"), when(inq#status == "replied", selected()), text("replied") }),
                                                option(Vector#{ value("closed"), when(inq#status == "closed", selected()), text("closed") }),
                                                option(Vector#{ value("open"), when(inq#status == "open", selected()), text("open") })
                                            }),
                                            input(Vector#{ type_("text"), name("reply_note"), placeholder("Resolution note...") }),
                                            button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Update") })
                                        })
                                    })
                                })
                            )
                        })
                    })
            })
        )

    ///
    /// International Markets & Duties Configuration (`/admin/markets`).
    ///
    pub def marketsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        markets: List[MarketConfig],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "International Markets & Duties", "markets", userOpt, prods, orders, flashOk, flashErr, csrfTok ->
            frag(Vector#{
                div(Vector#{
                    cls("panel"),
                    h2Text("Configure Market Region"),
                    form(Vector#{
                        method("post"), action("/admin/markets"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Store View Code") }), input(Vector#{ type_("text"), name("store_view_code"), placeholder("apac"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Countries (CSV)") }), input(Vector#{ type_("text"), name("countries_csv"), placeholder("Japan,Singapore,Australia"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Import Duty Rate (bps)") }), input(Vector#{ type_("number"), name("duty_rate_bps"), value("500") }) }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{
                                    input(Vector#{ type_("checkbox"), name("tax_inclusive"), value("1") }),
                                    text(" Tax-Inclusive Pricing")
                                })
                            })
                        }),
                        button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Save Market") })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Configured Markets (${List.length(markets)})"),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Store View"), thText("Countries"), thText("Pricing"), thText("Duty Rate") }) }),
                        tbody(Vector#{
                            each(markets, mc ->
                                tr(Vector#{
                                    td(Vector#{ codeText(mc#storeViewCode) }),
                                    tdText(mc#countriesCsv),
                                    td(Vector#{ span(Vector#{ cls("chip"), text(if (mc#taxInclusive) "Tax-Inclusive" else "Tax-Exclusive") }) }),
                                    tdText("${mc#dutyRateBps} bps")
                                })
                            )
                        })
                    })
                })
            })
        )

    ///
    /// Marketing UTM Attribution & Order Tips/Tags Analytics (`/admin/marketing-attribution`).
    ///
    pub def attributionPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        prods: List[Product],
        orders: List[Order],
        attributions: List[OrderAttribution],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} =
        renderPage(settings, "Marketing Attribution & Tips", "attribution", userOpt, prods, orders, flashOk, flashErr, _csrfTok ->
            div(Vector#{
                cls("panel"),
                h2Text("Marketing UTM Attribution, Tips & Order Tags (${List.length(attributions)})"),
                if (List.isEmpty(attributions))
                    p(Vector#{ cls("muted"), text("No attributed orders, tips, or order tags recorded yet.") })
                else
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ thText("Order ID"), thText("UTM Source"), thText("UTM Medium"), thText("Campaign"), thText("Landing Path"), thText("Tip"), thText("Tags") }) }),
                        tbody(Vector#{
                            each(attributions, aItem ->
                                tr(Vector#{
                                    td(Vector#{ a(Vector#{ href("/admin/orders/${aItem#orderId}"), text("Order #${aItem#orderId}") }) }),
                                    td(Vector#{ strongText(if (String.isEmpty(aItem#utmSource)) "direct" else aItem#utmSource) }),
                                    tdText(if (String.isEmpty(aItem#utmMedium)) "—" else aItem#utmMedium),
                                    tdText(if (String.isEmpty(aItem#utmCampaign)) "—" else aItem#utmCampaign),
                                    td(Vector#{ codeText(if (String.isEmpty(aItem#landingPath)) "/" else aItem#landingPath) }),
                                    tdText(Money.formatCentsIn(settings#currencySymbol, aItem#tipCents)),
                                    tdText(if (String.isEmpty(aItem#orderTags)) "—" else aItem#orderTags)
                                })
                            )
                        })
                    })
            })
        )
}
