mod Features.Admin.AdminViews {
    use Shared.Domain.{
        DraftOrder, Fulfillment, Order, OrderEvent, OrderItem,
        PaymentTransaction, Product, ProductVariant, Refund, ReturnRequest,
        StoreSettings
    }
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.Auth.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, clsIf, div, each, for_, form, frag,
        h1Text, h2Text, h3Text, href, hxPost, hxSwap, hxTarget, id, input,
        label, link, method, name, option, p, placeholder, select_, selected,
        span, spanText, strongText, table, tbody, td, tdText, text, textarea,
        thText, thead, tr, type_, value, when, whenSome
    }

    pub def countPendingOrders(orders: List[Order]): Int32 =
        List.count(o -> o#fulfillmentStatus == "unfulfilled" or o#fulfillmentStatus == "partially_fulfilled", orders)

    pub def countLowStock(products: List[Product]): Int32 =
        List.count(p -> p#stock <= 5, products)

    // =========================================================================
    // 1. Overview Dashboard
    // =========================================================================

    pub def overviewPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        drafts: List[DraftOrder],
        flashOk: Option[String],
        flashErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let revenue = List.foldLeft((acc, o) -> acc + (if (o#financialStatus != "voided") o#totalCents - o#refundedCents else 0i64), 0i64, orders);
        let pendingCount = countPendingOrders(orders);
        let lowStockCount = countLowStock(products);
        let openDrafts = List.count(d -> d#status != "completed", drafts);
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{
                    h1Text("Store Overview"),
                    p(Vector#{ cls("muted"), text("${settings#storeName} (${settings#currencyCode} · Payment mode: ${settings#paymentMode})") })
                }),
                div(Vector#{
                    cls("admin-head-actions"),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/console"), text("Admin Console") }),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/analytics"), text("Analytics") }),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/shipping"), text("Shipping & Tax") }),
                    a(Vector#{ cls("admin-btn-primary"), href("/admin/products/new"), text("Add product") })
                })
            }),
            div(Vector#{
                cls("admin-kpi-grid"),
                kpiCard("Net revenue", Money.formatCentsIn(sym, revenue), "${List.length(orders)} total orders", false),
                kpiCard("Open fulfillments", "${pendingCount}", "Orders awaiting shipment", pendingCount > 0),
                kpiCard("Open draft orders", "${openDrafts}", "Custom quotes / B2B", false),
                kpiCard("Low stock SKUs", "${lowStockCount}", "5 or fewer units", lowStockCount > 0)
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    div(Vector#{
                        cls("admin-card-head"),
                        h2Text("Recent Orders"),
                        link("/admin/orders", "View all →")
                    }),
                    if (List.isEmpty(orders)) {
                        p(Vector#{ cls("muted"), text("No orders placed yet.") })
                    } else {
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Order"), thText("Customer"), thText("Total"), thText("Payment"), thText("Fulfillment") }) }),
                            tbody(Vector#{
                                each(List.take(8, orders), o ->
                                    tr(Vector#{
                                        td(Vector#{ link("/admin/orders/${o#id}", o#orderNumber) }),
                                        tdText(o#customerEmail),
                                        td(Vector#{ cls("tabular"), text(Money.formatCentsIn(Money.currencySymbolFor(o#currencyCode), o#totalCents)) }),
                                        td(Vector#{ Shared.Layout.statusChip(o#financialStatus) }),
                                        td(Vector#{ Shared.Layout.statusChip(o#fulfillmentStatus) })
                                    })
                                )
                            })
                        })
                    }
                }),
                div(Vector#{
                    cls("admin-card"),
                    div(Vector#{
                        cls("admin-card-head"),
                        h2Text("Low Stock Alerts"),
                        link("/admin/inventory", "Inventory →")
                    }),
                    if (lowStockCount == 0) {
                        p(Vector#{ cls("muted"), text("All catalog products have healthy inventory levels.") })
                    } else {
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Product"), thText("SKU"), thText("Stock") }) }),
                            tbody(Vector#{
                                each(List.filter(p -> p#stock <= 5, products), p ->
                                    tr(Vector#{
                                        td(Vector#{ link("/admin/products/${p#id}/edit", p#name) }),
                                        td(Vector#{ cls("mono-meta"), text(p#sku) }),
                                        td(Vector#{ strongText("${p#stock}") })
                                    })
                                )
                            })
                        })
                    }
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Home", "overview", csrfTok, userOpt, List.length(products), pendingCount, lowStockCount, flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 2. Orders List & Order Row HTMX Partial
    // =========================================================================

    pub def ordersPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        allOrders: List[Order],
        statusFilter: Option[String],
        flashOk: Option[String],
        flashErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let pendingCount = countPendingOrders(allOrders);
        let lowStockCount = countLowStock(products);
        let shown = match statusFilter {
            case Some(st) => List.filter(o -> o#fulfillmentStatus == st or o#status == st or o#financialStatus == st, allOrders)
            case None     => allOrders
        };
        let curF = Option.getWithDefault("", statusFilter);
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ h1Text("Orders"), p(Vector#{ cls("muted"), text("Manage payments, split fulfillments, refunds, cancellations, and CSV accounting exports.") }) }),
                div(Vector#{
                    cls("admin-head-actions"),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/orders/export.csv"), text("Export CSV") }),
                    a(Vector#{ cls("admin-btn-primary"), href("/admin/draft-orders"), text("Create draft order") })
                })
            }),
            div(Vector#{
                cls("admin-filter-pills"),
                orderFilterPill("", "All (${List.length(allOrders)})", curF),
                orderFilterPill("unfulfilled", "Unfulfilled", curF),
                orderFilterPill("fulfilled", "Fulfilled", curF),
                orderFilterPill("pending", "Pending Payment", curF),
                orderFilterPill("partially_refunded", "Partially Refunded", curF),
                orderFilterPill("cancelled", "Cancelled", curF)
            }),
            div(Vector#{
                cls("admin-card"),
                if (List.isEmpty(shown)) {
                    p(Vector#{ cls("muted"), text("No orders match this filter.") })
                } else {
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{
                            thText("Order"), thText("Customer"), thText("Total"),
                            thText("Payment"), thText("Fulfillment"), thText("Stage"), thText("Action")
                        }) }),
                        tbody(Vector#{ each(shown, o -> renderOrderRow(csrfTok, o)) })
                    })
                }
            }),
            div(Vector#{
                cls("admin-card"),
                attr("style", "margin-top:1rem"),
                h2Text("Bulk Order Operations"),
                form(Vector#{
                    cls("inline-form"),
                    method("post"),
                    action("/admin/orders/bulk"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("text"), name("order_ids"), placeholder("Order IDs (e.g. 1,2,3)"), attr("style", "width:170px") }),
                    select_(Vector#{
                        name("bulk_action"),
                        option(Vector#{ value("tag"), text("Add Tag") }),
                        option(Vector#{ value("hold"), text("Put On Hold") }),
                        option(Vector#{ value("mark_paid"), text("Mark Paid") }),
                        option(Vector#{ value("cancel"), text("Cancel & Restock") })
                    }),
                    input(Vector#{ type_("text"), name("tag_value"), placeholder("Tag (for Add Tag)"), value("priority"), attr("style", "width:150px") }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Apply Bulk Action") })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Orders", "orders", csrfTok, userOpt, List.length(products), pendingCount, lowStockCount, flashOk, flashErr, bodyView)
    }

    pub def orderRowPartial(order: Order): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        renderOrderRow(csrfTok, order)
    }

    def renderOrderRow(csrfTok: String, order: Order): View = {
        let sym = Money.currencySymbolFor(order#currencyCode);
        tr(Vector#{
            id("order-row-${order#id}"),
            td(Vector#{ strongText(order#orderNumber), div(Vector#{ cls("mono-meta"), text(order#createdAt) }) }),
            td(Vector#{ text(order#shippingName), div(Vector#{ cls("mono-meta"), text(order#customerEmail) }) }),
            td(Vector#{ cls("tabular"), strongText(Money.formatCentsIn(sym, order#totalCents)) }),
            td(Vector#{ Shared.Layout.statusChip(order#financialStatus) }),
            td(Vector#{ Shared.Layout.statusChip(order#fulfillmentStatus) }),
            td(Vector#{
                form(Vector#{
                    cls("inline-form"),
                    method("post"),
                    action("/admin/orders/${order#id}/status"),
                    hxPost("/admin/orders/${order#id}/status"),
                    hxTarget("#order-row-${order#id}"),
                    hxSwap("outerHTML"),
                    Shared.Layout.csrfInput(csrfTok),
                    select_(Vector#{
                        name("status"),
                        each(Money.orderStatuses(), st ->
                            option(Vector#{ value(st), when(order#status == st, selected()), text(st) })
                        )
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Save") })
                })
            }),
            td(Vector#{ a(Vector#{ cls("btn btn-secondary btn-sm"), href("/admin/orders/${order#id}"), text("Manage") }) })
        })
    }

    def orderFilterPill(code: String, lbl: String, cur: String): View =
        a(Vector#{
            cls("filter-pill"),
            clsIf(cur == code, "active"),
            href(if (String.isEmpty(code)) "/admin/orders" else "/admin/orders?status=${code}"),
            text(lbl)
        })

    // =========================================================================
    // 3. Order Detail (Payment Transactions, Capture, Split Fulfill, Refund, Cancel, Timeline)
    // =========================================================================

    pub def orderDetailPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        allOrders: List[Order],
        order: Order,
        items: List[OrderItem],
        txs: List[PaymentTransaction],
        fulfillments: List[Fulfillment],
        refunds: List[Refund],
        events: List[OrderEvent],
        flashOk: Option[String],
        flashErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = Money.currencySymbolFor(order#currencyCode);
        let remainingRefundable = Int64.max(0i64, order#totalCents - order#refundedCents);
        let pendingCount = countPendingOrders(allOrders);
        let lowStockCount = countLowStock(products);
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{
                    div(Vector#{ cls("mono-meta"), link("/admin/orders", "← Orders") }),
                    h1Text("Order ${order#orderNumber}"),
                    div(Vector#{
                        cls("status-chip-group"),
                        Shared.Layout.statusChip(order#financialStatus),
                        Shared.Layout.statusChip(order#fulfillmentStatus),
                        Shared.Layout.statusChip(order#status)
                    })
                }),
                div(Vector#{
                    cls("admin-head-actions"),
                    when(order#financialStatus == "authorized" or order#financialStatus == "pending",
                        form(Vector#{
                            method("post"),
                            action("/admin/orders/${order#id}/capture"),
                            Shared.Layout.csrfInput(csrfTok),
                            button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Capture Payment (${Money.formatCentsIn(sym, order#totalCents)})") })
                        })
                    ),
                    form(Vector#{
                        method("post"),
                        action("/admin/orders/${order#id}/invoice"),
                        Shared.Layout.csrfInput(csrfTok),
                        button(Vector#{ cls("admin-btn-ghost"), type_("submit"), text("Issue Formal Invoice") })
                    }),
                    form(Vector#{
                        method("post"),
                        action("/admin/orders/${order#id}/credit-memo"),
                        Shared.Layout.csrfInput(csrfTok),
                        button(Vector#{ cls("admin-btn-ghost"), type_("submit"), text("Issue Credit Memo") })
                    }),
                    when(order#fulfillmentStatus != "fulfilled" and order#fulfillmentStatus != "cancelled",
                        a(Vector#{ cls("admin-btn-ghost"), href("/admin/orders/${order#id}/edit"), text("Edit Order") })
                    ),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/orders/${order#id}/packing-slip"), text("Packing Slip") }),
                    a(Vector#{ cls("admin-btn-ghost"), href("/orders/t/${order#accessToken}/invoice"), text("Printable Invoice") })
                })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Line Items"),
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Product"), thText("SKU"), thText("Qty"), thText("Fulfilled"), thText("Total") }) }),
                            tbody(Vector#{
                                each(items, it ->
                                    tr(Vector#{
                                        tdText("${it#productName} (${it#variantTitle})"),
                                        td(Vector#{ cls("mono-meta"), text(it#sku) }),
                                        tdText("${it#quantity}"),
                                        tdText("${it#fulfilledQuantity}/${it#quantity}"),
                                        td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, it#lineTotalCents)) })
                                    })
                                )
                            })
                        }),
                        div(Vector#{
                            attr("style", "margin-top:0.85rem;border-top:1px solid var(--border);padding-top:0.65rem"),
                            div(Vector#{ cls("summary-line"), spanText("Subtotal"), spanText(Money.formatCentsIn(sym, order#subtotalCents)) }),
                            when(order#discountCents > 0i64, div(Vector#{ cls("summary-line"), spanText("Discount"), spanText("-${Money.formatCentsIn(sym, order#discountCents)}") })),
                            div(Vector#{ cls("summary-line"), spanText("Shipping (${order#shippingMethod})"), spanText(Money.formatCentsIn(sym, order#shippingCents)) }),
                            when(order#taxCents > 0i64, div(Vector#{ cls("summary-line"), spanText("Tax"), spanText(Money.formatCentsIn(sym, order#taxCents)) })),
                            when(order#giftCardCents > 0i64, div(Vector#{ cls("summary-line"), spanText("Gift Card"), spanText("-${Money.formatCentsIn(sym, order#giftCardCents)}") })),
                            div(Vector#{ cls("summary-line summary-total"), spanText("Total"), spanText(Money.formatCentsIn(sym, order#totalCents)) }),
                            when(order#refundedCents > 0i64, div(Vector#{ cls("summary-line"), spanText("Refunded"), spanText("-${Money.formatCentsIn(sym, order#refundedCents)}") }))
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Payment Transactions Ledger"),
                        if (List.isEmpty(txs)) {
                            p(Vector#{ cls("muted"), text("No gateway transactions recorded.") })
                        } else {
                            table(Vector#{
                                thead(Vector#{ tr(Vector#{ thText("Kind"), thText("Gateway"), thText("Reference"), thText("Amount"), thText("Status") }) }),
                                tbody(Vector#{
                                    each(txs, t ->
                                        tr(Vector#{
                                            tdText(t#kind),
                                            tdText(t#gateway),
                                            td(Vector#{ cls("mono-meta"), text(t#gatewayRef) }),
                                            td(Vector#{ cls("tabular"), text(Money.formatCentsIn(Money.currencySymbolFor(t#currencyCode), t#amountCents)) }),
                                            td(Vector#{ Shared.Layout.statusChip(t#status) })
                                        })
                                    )
                                })
                            })
                        }
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Fulfillments & Tracking"),
                        when(not List.isEmpty(fulfillments),
                            table(Vector#{
                                thead(Vector#{ tr(Vector#{ thText("Carrier"), thText("Tracking"), thText("Units"), thText("Date") }) }),
                                tbody(Vector#{
                                    each(fulfillments, f ->
                                        tr(Vector#{
                                            tdText(f#carrier),
                                            td(Vector#{ cls("mono-meta"), text(f#trackingNumber) }),
                                            tdText("${f#itemCount}"),
                                            tdText(f#createdAt)
                                        })
                                    )
                                })
                            })
                        ),
                        when(order#fulfillmentStatus != "fulfilled" and order#fulfillmentStatus != "cancelled",
                            form(Vector#{
                                method("post"),
                                action("/admin/orders/${order#id}/fulfill"),
                                attr("style", "margin-top:0.85rem"),
                                Shared.Layout.csrfInput(csrfTok),
                                div(Vector#{
                                    cls("form-row"),
                                    div(Vector#{
                                        cls("form-group"),
                                        label(Vector#{ for_("ful-car"), text("Carrier") }),
                                        select_(Vector#{ id("ful-car"), name("carrier"), each(Money.carriers(), c -> option(Vector#{ value(c), text(c) })) })
                                    }),
                                    div(Vector#{
                                        cls("form-group"),
                                        label(Vector#{ for_("ful-trk"), text("Tracking Number") }),
                                        input(Vector#{ id("ful-trk"), type_("text"), name("tracking_number"), placeholder("1Z999AA101"), attr("required", "required") })
                                    }),
                                    div(Vector#{
                                        cls("form-group"),
                                        label(Vector#{ for_("ful-qty"), text("Qty (blank = all)") }),
                                        input(Vector#{ id("ful-qty"), type_("number"), name("quantity"), attr("min", "1") })
                                    })
                                }),
                                button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Fulfillment & Notify Buyer") })
                            })
                        )
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Activity Timeline & Customer Updates"),
                        form(Vector#{
                            method("post"),
                            action("/admin/orders/${order#id}/note"),
                            attr("style", "display:flex;gap:0.5rem;margin-bottom:0.85rem;flex-wrap:wrap;align-items:center"),
                            Shared.Layout.csrfInput(csrfTok),
                            input(Vector#{ type_("text"), name("note"), placeholder("Add internal note or customer-visible update…"), attr("style", "flex:1;min-width:200px") }),
                            label(Vector#{
                                attr("style", "display:flex;align-items:center;gap:0.3rem;font-size:0.8rem"),
                                input(Vector#{ type_("checkbox"), name("visible_to_customer"), value("1") }),
                                spanText("Visible to Customer")
                            }),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Post Note") })
                        }),
                        div(Vector#{
                            attr("style", "display:flex;gap:0.5rem;margin-bottom:0.85rem"),
                            if (order#status == "on_hold")
                                form(Vector#{
                                    method("post"), action("/admin/orders/${order#id}/unhold"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-sm"), type_("submit"), text("Release Hold") })
                                })
                            else
                                form(Vector#{
                                    method("post"), action("/admin/orders/${order#id}/hold"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Put Order On Hold") })
                                })
                        }),
                        each(events, ev ->
                            div(Vector#{
                                cls("timeline-row"),
                                span(Vector#{ cls("mono-meta"), text("${ev#createdAt} · ${ev#actor}") }),
                                spanText(ev#message)
                            })
                        )
                    })
                }),
                div(Vector#{
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Customer & Shipping"),
                        p(Vector#{ strongText(order#shippingName) }),
                        p(Vector#{ cls("muted"), text(order#customerEmail) }),
                        p(Vector#{ text("${order#address}, ${order#city} ${order#stateRegion} ${order#postalCode}, ${order#country}") }),
                        when(not String.isEmpty(order#customerNote),
                            p(Vector#{ cls("note-callout"), strongText("Customer Note: "), spanText(order#customerNote) })
                        )
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Issue Refund"),
                        when(not List.isEmpty(refunds),
                            div(Vector#{
                                attr("style", "margin-bottom:0.75rem"),
                                each(refunds, r ->
                                    div(Vector#{ cls("mono-meta"), text("Refunded ${Money.formatCentsIn(sym, r#amountCents)} (${r#restockType}) — ${r#reason}") })
                                )
                            })
                        ),
                        if (remainingRefundable <= 0i64) {
                            p(Vector#{ cls("muted"), text("This order has been fully refunded.") })
                        } else {
                            form(Vector#{
                                method("post"),
                                action("/admin/orders/${order#id}/refund"),
                                Shared.Layout.csrfInput(csrfTok),
                                div(Vector#{
                                    cls("form-group"),
                                    label(Vector#{ for_("ref-amt"), text("Refund Amount (cents, max ${remainingRefundable})") }),
                                    input(Vector#{ id("ref-amt"), type_("number"), name("amount_cents"), value("${remainingRefundable}"), attr("min", "1"), attr("max", "${remainingRefundable}") })
                                }),
                                div(Vector#{
                                    cls("form-group"),
                                    label(Vector#{ for_("ref-rst"), text("Inventory Restock Policy") }),
                                    select_(Vector#{
                                        id("ref-rst"), name("restock_type"),
                                        each(Money.restockTypes(), match (code, lbl) -> option(Vector#{ value(code), text(lbl) }))
                                    })
                                }),
                                div(Vector#{
                                    cls("form-group"),
                                    label(Vector#{ for_("ref-rsn"), text("Reason") }),
                                    input(Vector#{ id("ref-rsn"), type_("text"), name("reason"), value("Customer request") })
                                }),
                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Process Refund") })
                            })
                        }
                    }),
                    when(order#fulfillmentStatus != "fulfilled" and order#fulfillmentStatus != "cancelled",
                        div(Vector#{
                            cls("admin-card"),
                            attr("style", "margin-top:1rem"),
                            h2Text("Cancel Order"),
                            form(Vector#{
                                method("post"),
                                action("/admin/orders/${order#id}/cancel"),
                                Shared.Layout.csrfInput(csrfTok),
                                div(Vector#{
                                    cls("form-group"),
                                    label(Vector#{ for_("can-rsn"), text("Cancellation Reason") }),
                                    input(Vector#{ id("can-rsn"), type_("text"), name("reason"), value("Cancelled by customer") })
                                }),
                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Cancel Order & Restock Items") })
                            })
                        })
                    )
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Order ${order#orderNumber}", "orders", csrfTok, userOpt, List.length(products), pendingCount, lowStockCount, flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 4. Returns / RMA Queue
    // =========================================================================

    pub def returnsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        returns: List[ReturnRequest],
        flashOk: Option[String],
        flashErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ h1Text("Returns & RMA Queue"), p(Vector#{ cls("muted"), text("Review customer return requests, approve with optional inventory restock & refund, or reject.") }) })
            }),
            div(Vector#{
                cls("admin-card"),
                if (List.isEmpty(returns)) {
                    p(Vector#{ cls("muted"), text("No return requests submitted yet.") })
                } else {
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("RMA"), thText("Order"), thText("Customer"), thText("Reason"), thText("Status"), thText("Resolve") }) }),
                        tbody(Vector#{
                            each(returns, rr ->
                                tr(Vector#{
                                    tdText("#${rr#id}"),
                                    td(Vector#{ link("/admin/orders/${rr#orderId}", rr#orderNumber) }),
                                    tdText(rr#customerEmail),
                                    tdText(rr#reason),
                                    td(Vector#{ Shared.Layout.statusChip(rr#status), when(rr#refundCents > 0i64, div(Vector#{ cls("mono-meta"), text("Refunded ${Money.formatCentsIn(sym, rr#refundCents)}") })) }),
                                    td(Vector#{
                                        if (rr#status == "requested") {
                                            div(Vector#{
                                                form(Vector#{
                                                    cls("inline-form"),
                                                    method("post"),
                                                    action("/admin/returns/${rr#id}/resolve"),
                                                    Shared.Layout.csrfInput(csrfTok),
                                                    select_(Vector#{
                                                        name("decision"),
                                                        option(Vector#{ value("approve"), text("Approve") }),
                                                        option(Vector#{ value("reject"), text("Reject") })
                                                    }),
                                                    input(Vector#{ type_("number"), name("refund_cents"), placeholder("Refund cents"), value("0"), attr("style", "width:100px") }),
                                                    label(Vector#{
                                                        attr("style", "display:flex;align-items:center;gap:0.25rem;font-size:0.78rem"),
                                                        input(Vector#{ type_("checkbox"), name("refund_to_store_credit"), value("1") }),
                                                        spanText("To Store Credit")
                                                    }),
                                                    input(Vector#{ type_("text"), name("resolution_note"), placeholder("Note"), value("Return processed"), attr("style", "width:130px") }),
                                                    button(Vector#{ cls("btn-sm"), type_("submit"), text("Submit") })
                                                }),
                                                form(Vector#{
                                                    cls("inline-form"),
                                                    attr("style", "margin-top:0.4rem"),
                                                    method("post"),
                                                    action("/admin/returns/${rr#id}/exchange"),
                                                    Shared.Layout.csrfInput(csrfTok),
                                                    input(Vector#{ type_("number"), name("returned_variant_id"), placeholder("Return Var ID"), attr("style", "width:105px") }),
                                                    input(Vector#{ type_("number"), name("exchange_variant_id"), placeholder("Exch Var ID"), attr("style", "width:105px") }),
                                                    input(Vector#{ type_("number"), name("quantity"), value("1"), attr("style", "width:55px") }),
                                                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Exchange Variant") })
                                                })
                                            })
                                        } else {
                                            span(Vector#{ cls("muted"), text(rr#resolutionNote) })
                                        }
                                    })
                                })
                            )
                        })
                    })
                }
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Returns / RMA", "returns", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 5. Draft Orders
    // =========================================================================

    pub def draftOrdersPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        drafts: List[DraftOrder],
        variants: List[(Product, ProductVariant)],
        flashOk: Option[String],
        flashErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ h1Text("Draft Orders"), p(Vector#{ cls("muted"), text("Create custom B2B or wholesale invoices and convert them atomically into paid orders.") }) })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("All Drafts"),
                    if (List.isEmpty(drafts)) {
                        p(Vector#{ cls("muted"), text("No draft orders yet.") })
                    } else {
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Draft"), thText("Customer"), thText("Total"), thText("Status"), thText("Actions") }) }),
                            tbody(Vector#{
                                each(drafts, d ->
                                    tr(Vector#{
                                        td(Vector#{ strongText(d#draftNumber) }),
                                        td(Vector#{ text(d#customerName), div(Vector#{ cls("mono-meta"), text(d#customerEmail) }) }),
                                        td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, d#totalCents)) }),
                                        td(Vector#{ Shared.Layout.statusChip(d#status) }),
                                        td(Vector#{
                                            if (d#status == "completed") {
                                                match d#convertedOrderId {
                                                    case Some(oid) => link("/admin/orders/${oid}", "Order #${oid} →")
                                                    case None      => spanText("Completed")
                                                }
                                            } else {
                                                div(Vector#{
                                                    cls("inline-form"),
                                                    form(Vector#{
                                                        method("post"), action("/admin/draft-orders/${d#id}/invoice"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Email Invoice") })
                                                    }),
                                                    form(Vector#{
                                                        method("post"), action("/admin/draft-orders/${d#id}/complete"),
                                                        Shared.Layout.csrfInput(csrfTok),
                                                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Mark Paid") })
                                                    })
                                                })
                                            }
                                        })
                                    })
                                )
                            })
                        })
                    }
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Create Draft Order"),
                    form(Vector#{
                        method("post"),
                        action("/admin/draft-orders"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dr-name"), text("Customer Name") }), input(Vector#{ id("dr-name"), type_("text"), name("customer_name"), attr("required", "required") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dr-email"), text("Customer Email") }), input(Vector#{ id("dr-email"), type_("email"), name("customer_email"), attr("required", "required") }) }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("dr-var"), text("Product Variant") }),
                            select_(Vector#{
                                id("dr-var"), name("variant_id"),
                                each(variants, match (p, v) ->
                                    option(Vector#{ value("${v#id}"), text("${p#name} — ${v#title} (${Money.formatCentsIn(sym, v#priceCents)})") })
                                )
                            })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dr-qty"), text("Quantity") }), input(Vector#{ id("dr-qty"), type_("number"), name("quantity"), value("1"), attr("min", "1") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("dr-note"), text("Invoice Note") }), textarea(Vector#{ id("dr-note"), name("note"), attr("rows", "2") }) }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Draft") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Draft Orders", "draft-orders", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def kpiCard(title: String, valStr: String, subStr: String, alert: Bool): View =
        div(Vector#{
            cls("admin-kpi"),
            clsIf(alert, "alert"),
            div(Vector#{ cls("admin-kpi-label"), text(title) }),
            div(Vector#{ cls("admin-kpi-val tabular"), text(valStr) }),
            div(Vector#{ cls("admin-kpi-sub"), text(subStr) })
        })

}
