mod Features.Checkout.CheckoutViews {
    use Shared.Domain.{
        CartSummary, CheckoutInput, Fulfillment, Order, OrderEvent, OrderExtras, OrderItem,
        Refund, ReturnRequest, SellingPlan, ShippingRate, StoreSettings
    }
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, div, each, for_, form, frag, h1Text,
        h2Text, h3, h3Text, href, hxGet, hxInclude, hxPost, hxSwap, hxTarget, hxTrigger, id,
        input, label, link, method, name, option, p, pText, select_, selected,
        span, spanText, strongText, table, tbody, td, tdText, text, textarea,
        thText, thead, tr, type_, value, when, whenSome
    }

    pub def checkoutPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        isGuest: Bool,
        shippingRates: List[ShippingRate],
        summary: CartSummary,
        checkoutForm: FormView[CheckoutInput],
        conflictErr: Option[String],
        creditBalCents: Int64,
        applyStoreCredit: Bool,
        activePlanOpt: Option[SellingPlan],
        flashOk: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            div(Vector#{
                attr("style", "display:flex;justify-content:space-between;align-items:baseline;flex-wrap:wrap;gap:0.5rem"),
                h1Text(if (isGuest) "Express Guest Checkout" else "Checkout"),
                when(isGuest,
                    span(Vector#{ cls("muted"), text("Already have an account? "), link("/login", "Sign in for saved addresses") })
                )
            }),
            whenSome(conflictErr, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            whenSome(activePlanOpt, plan ->
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-bottom:1rem;padding:0.75rem 1rem;border-left:3px solid var(--accent)"),
                    strongText("Subscribe & Save Active: "),
                    spanText("${plan#name} (${plan#discountPct}% off · every ${plan#intervalCount} ${plan#intervalUnit}) ")
                })
            ),
            when(creditBalCents > 0i64,
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-bottom:1rem;padding:0.75rem 1rem;display:flex;justify-content:space-between;align-items:center;gap:0.75rem;flex-wrap:wrap"),
                    div(Vector#{
                        strongText("Store Credit Available: ${Money.formatCentsIn(sym, creditBalCents)} "),
                        span(Vector#{ cls("muted"), text(if (applyStoreCredit) "— Applied to this order" else "— Click to apply at checkout") })
                    }),
                    form(Vector#{
                        method("post"),
                        action("/cart/store-credit"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("hidden"), name("apply"), value(if (applyStoreCredit) "0" else "1") }),
                        input(Vector#{ type_("hidden"), name("return_to"), value("/checkout") }),
                        button(Vector#{ type_("submit"), cls("btn-secondary btn-sm"), text(if (applyStoreCredit) "Remove Store Credit" else "Apply Store Credit") })
                    })
                })
            ),
            div(Vector#{
                cls("two-col"),
                renderCheckoutForm(settings, isGuest, shippingRates, summary#totalCents, checkoutForm),
                div(Vector#{
                    id("checkout-summary-panel"),
                    renderCheckoutSummary(settings, summary)
                })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "Checkout", csrfTok, userOpt, summary#itemCount, flashOk, None, bodyView)
    }

    pub def checkoutSummaryPartial(settings: StoreSettings, summary: CartSummary): View =
        renderCheckoutSummary(settings, summary)

    pub def trackOrderPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        orderNumVal: String,
        emailVal: String,
        errOpt: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("panel"),
            attr("style", "max-width:520px;margin:1.5rem auto"),
            div(Vector#{ cls("masthead-kicker"), text("ORDER TRACKING") }),
            h1Text("Track Your Order"),
            p(Vector#{ cls("muted"), text("Enter the order number and email from your confirmation receipt to check live fulfillment, tracking numbers, or request a return.") }),
            whenSome(errOpt, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            form(Vector#{
                method("post"),
                action("/track"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("trk-num"), text("Order Number") }),
                    input(Vector#{ id("trk-num"), type_("text"), name("order_number"), value(orderNumVal), attr("placeholder", "WE-A1B2C3D4"), attr("required", "required") })
                }),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("trk-email"), text("Email Address") }),
                    input(Vector#{ id("trk-email"), type_("email"), name("email"), value(emailVal), attr("placeholder", "you@example.com"), attr("required", "required") })
                }),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Look Up Order") })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "Track Order", csrfTok, userOpt, cartCount, None, flashErr, bodyView)
    }

    pub def orderReceiptPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        order: Order,
        items: List[OrderItem],
        fulfillments: List[Fulfillment],
        refunds: List[Refund],
        returns: List[ReturnRequest],
        events: List[OrderEvent],
        extras: OrderExtras,
        customerUpdates: List[OrderEvent],
        guestBasePathOpt: Option[String],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        Shared.Layout.renderShellWithSettings(
            settings,
            "Order ${order#orderNumber}",
            csrfTok,
            userOpt,
            cartCount,
            flashOk,
            flashErr,
            renderReceiptBody(settings, csrfTok, order, items, fulfillments, refunds, returns, events, extras, customerUpdates, guestBasePathOpt)
        )
    }

    pub def invoicePage(settings: StoreSettings, order: Order, items: List[OrderItem]): HtmlDoc = {
        let sym = Money.currencySymbolFor(order#currencyCode);
        View.page(
            "Invoice ${order#orderNumber} — ${settings#storeName}",
            div(Vector#{
                cls("invoice-sheet"),
                div(Vector#{
                    cls("invoice-head"),
                    div(Vector#{
                        h1Text(settings#storeName),
                        p(Vector#{ cls("muted"), text(if (String.isEmpty(settings#storeAddress)) settings#supportEmail else "${settings#storeAddress} · ${settings#supportEmail}") })
                    }),
                    div(Vector#{
                        cls("invoice-meta"),
                        h2Text("INVOICE"),
                        div(Vector#{ text("Order: ${order#orderNumber}") }),
                        div(Vector#{ text("Date: ${order#createdAt}") }),
                        div(Vector#{ text("Payment: ${order#financialStatus} (${order#paymentMethod})") })
                    })
                }),
                div(Vector#{
                    cls("invoice-bill-to"),
                    strongText("Ship To: "),
                    spanText("${order#shippingName}, ${order#address}, ${order#city} ${order#stateRegion} ${order#postalCode}, ${order#country}")
                }),
                table(Vector#{
                    cls("invoice-table"),
                    thead(Vector#{ tr(Vector#{ thText("Item"), thText("SKU"), thText("Qty"), thText("Unit"), thText("Total") }) }),
                    tbody(Vector#{
                        each(items, it ->
                            tr(Vector#{
                                tdText("${it#productName} (${it#variantTitle})"),
                                tdText(it#sku),
                                tdText("${it#quantity}"),
                                tdText(Money.formatCentsIn(sym, it#unitCents)),
                                tdText(Money.formatCentsIn(sym, it#lineTotalCents))
                            })
                        )
                    })
                }),
                div(Vector#{
                    cls("invoice-totals"),
                    div(Vector#{ cls("summary-line"), spanText("Subtotal"), spanText(Money.formatCentsIn(sym, order#subtotalCents)) }),
                    when(order#discountCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Discount"), spanText("-${Money.formatCentsIn(sym, order#discountCents)}") })
                    ),
                    div(Vector#{ cls("summary-line"), spanText("Shipping (${order#shippingMethod})"), spanText(Money.formatCentsIn(sym, order#shippingCents)) }),
                    when(order#taxCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Tax"), spanText(Money.formatCentsIn(sym, order#taxCents)) })
                    ),
                    when(order#giftCardCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Gift Card"), spanText("-${Money.formatCentsIn(sym, order#giftCardCents)}") })
                    ),
                    div(Vector#{ cls("summary-line summary-total"), spanText("Total"), spanText(Money.formatCentsIn(sym, order#totalCents)) }),
                    when(order#refundedCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Refunded"), spanText("-${Money.formatCentsIn(sym, order#refundedCents)}") })
                    )
                })
            })
        )
    }

    pub def ordersHistoryPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        orders: List[Order]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        Shared.Layout.renderShellWithSettings(settings, "Your Orders", csrfTok, userOpt, cartCount, None, None, renderOrdersHistoryBody(orders))
    }

    // --- Pure View Sections ---

    def renderCheckoutForm(
        settings: StoreSettings,
        isGuest: Bool,
        shippingRates: List[ShippingRate],
        totalCents: Int64,
        fv: FormView[CheckoutInput]
    ): View = {
        let sym = settings#currencySymbol;
        let rates = if (List.isEmpty(shippingRates)) Shared.Domain.defaultShippingRates(settings#freeShipThresholdCents) else shippingRates;
        let curMethod = FormView.valueOf("shipping_method", fv);
        let curPayMethod = FormView.valueOf("payment_method", fv);
        div(Vector#{
            cls("panel"),
            h2Text("Contact, Shipping & Payment"),
            FormView.errorSummary(fv),
            form(Vector#{
                id("checkout-form"),
                method("post"),
                action("/checkout"),
                FormView.csrfInput(fv),
                input(Vector#{ type_("hidden"), name("idempotency_key"), value(FormView.valueOf("idempotency_key", fv)) }),
                when(isGuest,
                    FormView.inputField(
                        "customer_email",
                        "Contact Email (for receipt & order tracking)",
                        "email",
                        Vector#{
                            attr("required", "required"),
                            attr("placeholder", "you@example.com"),
                            hxPost("/checkout/save-progress"),
                            hxTrigger("change"),
                            hxSwap("none"),
                            hxInclude("#checkout-form")
                        },
                        fv
                    )
                ),
                FormView.textField("shipping_name", "Full Name", fv),
                FormView.textField("address", "Street Address", fv),
                div(Vector#{
                    cls("form-row"),
                    FormView.textField("city", "City", fv),
                    FormView.inputField(
                        "region",
                        "State / Region (Tax)",
                        "text",
                        Vector#{
                            attr("placeholder", "OR, CA, NY…"),
                            hxGet("/checkout/summary"),
                            hxTrigger("change, keyup changed delay:350ms"),
                            hxTarget("#checkout-summary-panel"),
                            hxInclude("#checkout-form")
                        },
                        fv
                    )
                }),
                div(Vector#{
                    cls("form-row"),
                    FormView.textField("postal_code", "Postal Code", fv),
                    FormView.inputField(
                        "country",
                        "Country",
                        "text",
                        Vector#{
                            hxGet("/checkout/summary"),
                            hxTrigger("change, keyup changed delay:350ms"),
                            hxTarget("#checkout-summary-panel"),
                            hxInclude("#checkout-form")
                        },
                        fv
                    )
                }),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("chk-shipping_method"), text("Shipping Method") }),
                    select_(Vector#{
                        id("chk-shipping_method"),
                        name("shipping_method"),
                        hxGet("/checkout/summary"),
                        hxTrigger("change"),
                        hxTarget("#checkout-summary-panel"),
                        hxInclude("#checkout-form"),
                        each(rates, r -> {
                            let priceLbl = if (r#priceCents == 0i64) "FREE" else Money.formatCentsIn(sym, r#priceCents);
                            option(Vector#{
                                value(r#code),
                                when(curMethod == r#code, selected()),
                                text("${r#name} (${priceLbl}) — ${r#description}")
                            })
                        })
                    })
                }),
                div(Vector#{
                    cls("payment-box"),
                    h3Text("Billing Address"),
                    label(Vector#{
                        attr("style", "display:flex;align-items:center;gap:0.45rem;margin-bottom:0.5rem;font-size:0.85rem"),
                        input(Vector#{ type_("checkbox"), name("billing_same_as_shipping"), value("1"), attr("checked", "checked") }),
                        spanText("Billing address is the same as shipping address")
                    }),
                    div(Vector#{
                        attr("style", "margin-top:0.5rem"),
                        p(Vector#{ cls("muted"), attr("style", "font-size:0.8rem;margin:0 0 0.5rem"), text("Optional — leave blank to use your shipping address for billing:") }),
                        div(Vector#{ cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing Name") }), input(Vector#{ type_("text"), name("billing_name"), attr("placeholder", "Jane Doe / Acme LLC") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing Street Address") }), input(Vector#{ type_("text"), name("billing_address"), attr("placeholder", "500 Market St") }) })
                        }),
                        div(Vector#{ cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing City") }), input(Vector#{ type_("text"), name("billing_city"), attr("placeholder", "San Francisco") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing Region") }), input(Vector#{ type_("text"), name("billing_region"), attr("placeholder", "CA") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing Postal") }), input(Vector#{ type_("text"), name("billing_postal_code"), attr("placeholder", "94105") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Billing Country") }), input(Vector#{ type_("text"), name("billing_country"), attr("placeholder", "United States") }) })
                        })
                    })
                }),
                div(Vector#{
                    cls("payment-box"),
                    h3Text("Payment Method"),
                    div(Vector#{
                        cls("form-row"),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("chk-payment_method"), text("Method") }),
                            select_(Vector#{
                                id("chk-payment_method"),
                                name("payment_method"),
                                option(Vector#{ value("card"), when(curPayMethod != "manual", selected()), text("Credit / Debit Card (${settings#paymentMode})") }),
                                option(Vector#{ value("manual"), when(curPayMethod == "manual", selected()), text("Bank Transfer / Pay on Delivery (Manual)") })
                            })
                        }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("chk-payment_token"), text("Payment Token (Gateway / Test Card)") }),
                            input(Vector#{
                                id("chk-payment_token"),
                                type_("text"),
                                name("payment_token"),
                                value(if (String.isEmpty(FormView.valueOf("payment_token", fv))) "tok_visa_ok" else FormView.valueOf("payment_token", fv))
                            })
                        })
                    }),
                    p(Vector#{ cls("muted"), attr("style", "font-size:0.78rem;margin:0"), text("Sandbox test tokens: tok_visa_ok (approve), tok_authorize_only (manual capture), tok_declined (decline).") })
                }),
                div(Vector#{
                    cls("payment-box"),
                    h3Text("Support Our Team (Optional Tip)"),
                    div(Vector#{
                        cls("form-group"),
                        label(Vector#{ for_("chk-tip_cents"), text("Tip Amount (cents, e.g. 300 for $3.00 — leave 0 for none)") }),
                        input(Vector#{
                            id("chk-tip_cents"),
                            type_("number"),
                            name("tip_cents"),
                            value("0"),
                            attr("min", "0"),
                            hxGet("/checkout/summary"),
                            hxTrigger("change, keyup changed delay:350ms"),
                            hxTarget("#checkout-summary-panel"),
                            hxInclude("#checkout-form")
                        })
                    })
                }),
                FormView.textareaField("customer_note", "Order Note / Gift Message (Optional)", 2, fv),
                button(Vector#{
                    type_("submit"),
                    attr("style", "width:100%;margin-top:0.75rem"),
                    text("Place Order · ${Money.formatCentsIn(sym, totalCents)}")
                })
            })
        })
    }

    def renderCheckoutSummary(settings: StoreSettings, summary: CartSummary): View = {
        let sym = settings#currencySymbol;
        div(Vector#{
            cls("panel"),
            h2Text("Order Summary"),
            each(summary#lines, line ->
                div(Vector#{
                    cls("summary-line"),
                    spanText("${line#quantity}× ${line#name} (${line#variantTitle})"),
                    spanText(Money.formatCentsIn(sym, line#lineTotalCents))
                })
            ),
            div(Vector#{
                cls("summary-line"),
                attr("style", "border-top:1px solid var(--border);padding-top:0.65rem;margin-top:0.65rem"),
                spanText("Subtotal"),
                spanText(Money.formatCentsIn(sym, summary#subtotalCents))
            }),
            when(summary#discountCents > 0i64,
                div(Vector#{
                    cls("summary-line"),
                    spanText(match summary#autoDiscountLabel {
                        case Some(lbl) => "Auto Discount (${lbl})"
                        case None      => "Discount"
                    }),
                    spanText("-" + Money.formatCentsIn(sym, summary#discountCents))
                })
            ),
            div(Vector#{
                cls("summary-line"),
                spanText("Shipping (${summary#shippingMethod})"),
                spanText(if (summary#shippingCents == 0i64) "FREE" else Money.formatCentsIn(sym, summary#shippingCents))
            }),
            when(summary#taxCents > 0i64,
                div(Vector#{
                    cls("summary-line"),
                    spanText("Estimated Tax"),
                    spanText(Money.formatCentsIn(sym, summary#taxCents))
                })
            ),
            when(summary#giftCardCents > 0i64,
                div(Vector#{
                    cls("summary-line"),
                    spanText("Gift Card (${Option.getWithDefault("", summary#giftCardCode)})"),
                    spanText("-" + Money.formatCentsIn(sym, summary#giftCardCents))
                })
            ),
            div(Vector#{
                cls("summary-line summary-total"),
                spanText("Total"),
                spanText(Money.formatCentsIn(sym, summary#totalCents))
            })
        })
    }

    def renderReceiptBody(
        settings: StoreSettings,
        csrfTok: String,
        order: Order,
        items: List[OrderItem],
        fulfillments: List[Fulfillment],
        refunds: List[Refund],
        returns: List[ReturnRequest],
        events: List[OrderEvent],
        extras: OrderExtras,
        customerUpdates: List[OrderEvent],
        guestBasePathOpt: Option[String]
    ): View = {
        let sym = Money.currencySymbolFor(order#currencyCode);
        let invoiceUrl = match guestBasePathOpt {
            case Some(bp) => "${bp}/invoice"
            case None     => "/orders/${order#id}/invoice"
        };
        let returnAction = match guestBasePathOpt {
            case Some(bp) => "${bp}/return"
            case None     => "/orders/${order#id}/return"
        };
        let _ = settings;
        frag(Vector#{
            div(Vector#{
                cls("receipt-nav"),
                match guestBasePathOpt {
                    case Some(_) => link("/track", "← Track Another Order")
                    case None    => link("/orders", "← Back to Order History")
                },
                div(Vector#{
                    attr("style", "display:flex;gap:0.5rem;align-items:center"),
                    when(Option.isEmpty(guestBasePathOpt),
                        form(Vector#{
                            method("post"),
                            action("/orders/${order#id}/reorder"),
                            Shared.Layout.csrfInput(csrfTok),
                            button(Vector#{ cls("btn-sm"), type_("submit"), text("Reorder All Items") })
                        })
                    ),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href(invoiceUrl), text("Printable Invoice") })
                })
            }),
            div(Vector#{
                cls("panel"),
                div(Vector#{
                    attr("style", "display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:0.5rem"),
                    h1Text("Order ${order#orderNumber}"),
                    div(Vector#{
                        cls("status-chip-group"),
                        Shared.Layout.statusChip(order#financialStatus),
                        Shared.Layout.statusChip(order#fulfillmentStatus),
                        Shared.Layout.statusChip(order#status)
                    })
                }),
                p(Vector#{
                    cls("muted"),
                    text("Placed on ${order#createdAt} · ${order#customerEmail} · Currency: ${order#currencyCode} · Shipping (${order#shippingMethod}) to ${order#shippingName}, ${order#address}, ${order#city} ${order#stateRegion} ${order#postalCode}, ${order#country}")
                }),
                when(not String.isEmpty(extras#billingAddress),
                    p(Vector#{
                        cls("muted"),
                        strongText("Bill To: "),
                        spanText("${extras#billingName}, ${extras#billingAddress}, ${extras#billingCity} ${extras#billingRegion} ${extras#billingPostalCode}, ${extras#billingCountry}")
                    })
                ),
                when(extras#exchangeRateBps != 10000i64,
                    p(Vector#{ cls("muted"), attr("style", "font-size:0.8rem"), text("Store View Currency: ${extras#currencyCode} (exchange rate ${extras#exchangeRateBps} bps)") })
                ),
                when(not List.isEmpty(customerUpdates),
                    div(Vector#{
                        cls("note-callout"),
                        strongText("Order Updates from Merchant:"),
                        each(customerUpdates, ev ->
                            p(Vector#{ attr("style", "margin:0.35rem 0 0"), text("${ev#createdAt} (${ev#actor}): ${ev#message}") })
                        )
                    })
                ),
                when(not String.isEmpty(order#customerNote),
                    p(Vector#{ cls("note-callout"), strongText("Note: "), spanText(order#customerNote) })
                ),
                table(Vector#{
                    thead(Vector#{ tr(Vector#{
                        thText("Item"),
                        thText("SKU"),
                        thText("Qty"),
                        thText("Fulfilled"),
                        thText("Unit"),
                        thText("Line Total")
                    }) }),
                    tbody(Vector#{
                        each(items, it ->
                            tr(Vector#{
                                tdText("${it#productName} (${it#variantTitle})"),
                                tdText(it#sku),
                                tdText("${it#quantity}"),
                                tdText("${it#fulfilledQuantity} / ${it#quantity}"),
                                tdText(Money.formatCentsIn(sym, it#unitCents)),
                                tdText(Money.formatCentsIn(sym, it#lineTotalCents))
                            })
                        )
                    })
                }),
                div(Vector#{
                    attr("style", "max-width:340px;margin-left:auto;margin-top:1rem"),
                    div(Vector#{ cls("summary-line"), spanText("Subtotal"), spanText(Money.formatCentsIn(sym, order#subtotalCents)) }),
                    when(order#discountCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Discount"), spanText("-${Money.formatCentsIn(sym, order#discountCents)}") })
                    ),
                    div(Vector#{ cls("summary-line"), spanText("Shipping"), spanText(if (order#shippingCents == 0i64) "FREE" else Money.formatCentsIn(sym, order#shippingCents)) }),
                    when(order#taxCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Tax"), spanText(Money.formatCentsIn(sym, order#taxCents)) })
                    ),
                    when(order#giftCardCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Gift Card"), spanText("-${Money.formatCentsIn(sym, order#giftCardCents)}") })
                    ),
                    div(Vector#{ cls("summary-line summary-total"), spanText("Total"), spanText(Money.formatCentsIn(sym, order#totalCents)) }),
                    when(order#refundedCents > 0i64,
                        div(Vector#{ cls("summary-line"), spanText("Refunded"), spanText("-${Money.formatCentsIn(sym, order#refundedCents)}") })
                    )
                })
            }),
            when(not List.isEmpty(fulfillments),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Shipments & Tracking"),
                    each(fulfillments, f ->
                        div(Vector#{
                            cls("shipment-row"),
                            strongText("${f#carrier} · ${f#trackingNumber}"),
                            span(Vector#{ cls("muted"), text("${f#itemCount} item(s) · Dispatched ${f#createdAt}") })
                        })
                    )
                })
            ),
            when(not List.isEmpty(refunds),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Refunds Issued"),
                    each(refunds, r ->
                        div(Vector#{
                            cls("shipment-row"),
                            strongText(Money.formatCentsIn(sym, r#amountCents)),
                            span(Vector#{ cls("muted"), text("${r#reason} (${r#restockType}) · ${r#createdAt}") })
                        })
                    )
                })
            ),
            div(Vector#{
                cls("panel"),
                attr("style", "margin-top:1.25rem"),
                h2Text("Returns & Exchanges (RMA)"),
                when(not List.isEmpty(returns),
                    div(Vector#{
                        attr("style", "margin-bottom:1rem"),
                        each(returns, rr ->
                            div(Vector#{
                                cls("shipment-row"),
                                div(Vector#{
                                    strongText("Return #${rr#id} "),
                                    Shared.Layout.statusChip(rr#status)
                                }),
                                span(Vector#{ cls("muted"), text("${rr#reason}${if (String.isEmpty(rr#resolutionNote)) "" else " · Resolution: ${rr#resolutionNote}"}") })
                            })
                        )
                    })
                ),
                when(order#financialStatus != "refunded" and order#fulfillmentStatus != "cancelled",
                    form(Vector#{
                        method("post"),
                        action(returnAction),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("ret-reason"), text("Request a Return") }),
                            textarea(Vector#{ id("ret-reason"), name("reason"), attr("rows", "2"), attr("placeholder", "Tell us which item(s) you'd like to return and why…"), attr("required", "required") })
                        }),
                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Submit Return Request") })
                    })
                )
            }),
            when(not List.isEmpty(events),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h2Text("Order Activity"),
                    each(events, ev ->
                        div(Vector#{
                            cls("timeline-row"),
                            span(Vector#{ cls("mono-meta"), text(ev#createdAt) }),
                            spanText(ev#message)
                        })
                    )
                })
            )
        })
    }

    def renderOrdersHistoryBody(orders: List[Order]): View =
        frag(Vector#{
            h1Text("Your Order History"),
            if (List.isEmpty(orders)) {
                div(Vector#{
                    cls("panel"),
                    p(Vector#{ cls("muted"), text("You have not placed any orders yet.") }),
                    a(Vector#{ cls("btn"), href("/"), text("Start Shopping") })
                })
            } else {
                div(Vector#{
                    cls("panel"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{
                            thText("Order"),
                            thText("Date"),
                            thText("Payment"),
                            thText("Fulfillment"),
                            thText("Total"),
                            thText("")
                        }) }),
                        tbody(Vector#{
                            each(orders, o -> {
                                let sym = Money.currencySymbolFor(o#currencyCode);
                                tr(Vector#{
                                    td(Vector#{ strongText(o#orderNumber) }),
                                    tdText(o#createdAt),
                                    td(Vector#{ Shared.Layout.statusChip(o#financialStatus) }),
                                    td(Vector#{ Shared.Layout.statusChip(o#fulfillmentStatus) }),
                                    tdText(Money.formatCentsIn(sym, o#totalCents)),
                                    td(Vector#{
                                        a(Vector#{ cls("btn btn-secondary btn-sm"), href("/orders/${o#id}"), text("View") }),
                                        text(" "),
                                        a(Vector#{ cls("btn btn-secondary btn-sm"), href("/orders/${o#id}/invoice"), text("Invoice") })
                                    })
                                })
                            })
                        })
                    })
                })
            }
        })

}
