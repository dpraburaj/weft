mod Features.Cart.CartViews {
    use Shared.Artwork
    use Shared.Domain.{CartLine, CartSummary, Product, ShippingRate, StoreSettings}
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, div, each, form, frag, h1Text, h2Text,
        h3, href, hxDelete, hxPost, hxSwap, hxTarget, id, input, link, method,
        name, option, p, placeholder, select_, selected, span, spanText,
        strongText, table, tbody, td, tdText, text, textarea, thText, thead,
        tr, type_, value, when, whenSome
    }

    pub def cartPage(
        settings: StoreSettings,
        shippingRates: List[ShippingRate],
        userOpt: Option[Principal],
        summary: CartSummary,
        crossSells: List[Product],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let bodyView = frag(Vector#{
            h1Text("Your Shopping Bag"),
            div(Vector#{
                id("cart-panel"),
                renderCartPanel(settings, shippingRates, csrfTok, summary, None, None, false)
            }),
            when(not List.isEmpty(crossSells),
                div(Vector#{
                    cls("related-section"),
                    h2Text("Complete Your Setup (Cross-Sell)"),
                    div(Vector#{
                        cls("product-grid"),
                        each(crossSells, p ->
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
                                    h3(Vector#{ text(p#name) }),
                                    span(Vector#{ cls("price tabular"), text(Money.formatCentsIn(sym, p#priceCents)) })
                                })
                            })
                        )
                    })
                })
            )
        });
        Shared.Layout.renderShellWithSettings(settings, "Your Cart", csrfTok, userOpt, summary#itemCount, flashOk, flashErr, bodyView)
    }

    pub def cartPanelPartial(
        settings: StoreSettings,
        shippingRates: List[ShippingRate],
        summary: CartSummary,
        noticeOk: Option[String],
        noticeErr: Option[String]
    ): View \ {Session, Random} = {
        let csrfTok = Csrf.token();
        renderCartPanel(settings, shippingRates, csrfTok, summary, noticeOk, noticeErr, true)
    }

    // --- Pure View Sections ---

    def renderCartPanel(
        settings: StoreSettings,
        shippingRates: List[ShippingRate],
        csrfTok: String,
        summary: CartSummary,
        noticeOk: Option[String],
        noticeErr: Option[String],
        includeOobBadge: Bool
    ): View =
        frag(Vector#{
            when(includeOobBadge, Shared.Layout.cartBadgeSpan(summary#itemCount, true)),
            whenSome(noticeOk, msg -> div(Vector#{ cls("flash flash-ok"), text(msg) })),
            whenSome(noticeErr, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            if (List.isEmpty(summary#lines)) {
                div(Vector#{
                    cls("panel"),
                    h3(Vector#{ text("Your cart is empty") }),
                    p(Vector#{ cls("muted"), text("Explore our catalog and add items to your bag.") }),
                    a(Vector#{ cls("btn"), href("/"), text("Browse Catalog") })
                })
            } else {
                div(Vector#{
                    cls("two-col"),
                    div(Vector#{
                        renderCartLinesPanel(settings#currencySymbol, csrfTok, summary#lines),
                        renderCartNotePanel(csrfTok, summary#note)
                    }),
                    renderCartSummaryPanel(settings, shippingRates, csrfTok, summary)
                })
            }
        })

    def renderCartLinesPanel(sym: String, csrfTok: String, lines: List[CartLine]): View =
        div(Vector#{
            cls("panel"),
            table(Vector#{
                thead(Vector#{ tr(Vector#{
                    thText("Item"), thText("Unit Price"), thText("Quantity"), thText("Subtotal"), thText("")
                }) }),
                tbody(Vector#{ each(lines, line -> renderCartRow(sym, csrfTok, line)) })
            })
        })

    def renderCartRow(sym: String, csrfTok: String, line: CartLine): View = {
        let itemKey = if (line#lineId > 0i64) line#lineId else line#variantId;
        tr(Vector#{
            td(Vector#{
                link("/products/${line#slug}", line#name),
                div(Vector#{ cls("muted"), attr("style", "font-size:0.8rem"), text("${line#variantTitle} · SKU: ${line#sku}") }),
                when(not String.isEmpty(line#modifiersSummary),
                    div(Vector#{ cls("cart-modifiers-line"), text(line#modifiersSummary) })
                )
            }),
            tdText(Money.formatCentsIn(sym, line#unitCents)),
            td(Vector#{
                div(Vector#{
                    cls("qty-box"),
                    form(Vector#{
                        method("post"),
                        action("/cart/items/${itemKey}/qty"),
                        hxPost("/cart/items/${itemKey}/qty"),
                        hxTarget("#cart-panel"),
                        hxSwap("innerHTML"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("hidden"), name("quantity"), value("${line#quantity - 1}") }),
                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("−") })
                    }),
                    strongText("${line#quantity}"),
                    form(Vector#{
                        method("post"),
                        action("/cart/items/${itemKey}/qty"),
                        hxPost("/cart/items/${itemKey}/qty"),
                        hxTarget("#cart-panel"),
                        hxSwap("innerHTML"),
                        Shared.Layout.csrfInput(csrfTok),
                        input(Vector#{ type_("hidden"), name("quantity"), value("${line#quantity + 1}") }),
                        button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("+") })
                    })
                })
            }),
            td(Vector#{ strongText(Money.formatCentsIn(sym, line#lineTotalCents)) }),
            td(Vector#{
                form(Vector#{
                    method("post"),
                    action("/cart/items/${itemKey}/remove"),
                    hxDelete("/cart/items/${itemKey}"),
                    hxTarget("#cart-panel"),
                    hxSwap("innerHTML"),
                    Shared.Layout.csrfInput(csrfTok),
                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                })
            })
        })
    }

    def renderCartNotePanel(csrfTok: String, curNote: String): View =
        div(Vector#{
            cls("panel"),
            attr("style", "margin-top:1rem"),
            h3(Vector#{ text("Order Note / Gift Message") }),
            form(Vector#{
                method("post"),
                action("/cart/note"),
                hxPost("/cart/note"),
                hxTarget("#cart-panel"),
                hxSwap("innerHTML"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    textarea(Vector#{
                        name("note"),
                        attr("rows", "2"),
                        placeholder("Add delivery instructions or a gift message…"),
                        text(curNote)
                    })
                }),
                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Save Note") })
            })
        })

    def renderCartSummaryPanel(
        settings: StoreSettings,
        shippingRates: List[ShippingRate],
        csrfTok: String,
        summary: CartSummary
    ): View = {
        let sym = settings#currencySymbol;
        let rates = if (List.isEmpty(shippingRates)) Shared.Domain.defaultShippingRates(settings#freeShipThresholdCents) else shippingRates;
        div(Vector#{
            cls("panel"),
            h2Text("Order Summary"),
            div(Vector#{
                cls("summary-line"),
                spanText("Subtotal (${summary#itemCount} items)"),
                spanText(Money.formatCentsIn(sym, summary#subtotalCents))
            }),
            when(summary#discountCents > 0i64,
                div(Vector#{
                    cls("summary-line"),
                    spanText(match summary#autoDiscountLabel {
                        case Some(lbl) => "Auto Discount (${lbl})"
                        case None      => "Promo Discount"
                    }),
                    spanText("-" + Money.formatCentsIn(sym, summary#discountCents))
                })
            ),
            div(Vector#{
                cls("summary-line"),
                spanText("Shipping (${summary#shippingMethod})"),
                spanText(if (summary#shippingCents == 0i64) "FREE" else Money.formatCentsIn(sym, summary#shippingCents))
            }),
            when(summary#giftCardCents > 0i64,
                div(Vector#{
                    cls("summary-line"),
                    spanText("Gift Card (${Option.getWithDefault("", summary#giftCardCode)})"),
                    spanText("-" + Money.formatCentsIn(sym, summary#giftCardCents))
                })
            ),
            div(Vector#{
                cls("summary-line summary-total"),
                spanText("Estimated Total"),
                spanText(Money.formatCentsIn(sym, summary#totalCents))
            }),
            p(Vector#{ cls("muted"), attr("style", "font-size:0.78rem;margin:0.3rem 0 0.85rem"), text("Regional tax calculated at checkout.") }),
            form(Vector#{
                method("post"),
                action("/cart/shipping"),
                hxPost("/cart/shipping"),
                hxTarget("#cart-panel"),
                hxSwap("innerHTML"),
                attr("style", "margin-bottom:0.85rem;display:flex;gap:0.5rem"),
                Shared.Layout.csrfInput(csrfTok),
                select_(Vector#{
                    name("shipping_method"),
                    attr("style", "flex:1"),
                    each(rates, r ->
                        option(Vector#{
                            value(r#code),
                            when(summary#shippingMethod == r#code, selected()),
                            text("${r#name} (${if (r#priceCents == 0i64) "FREE" else Money.formatCentsIn(sym, r#priceCents)})")
                        })
                    )
                }),
                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Update") })
            }),
            form(Vector#{
                method("post"),
                action("/cart/promo"),
                hxPost("/cart/promo"),
                hxTarget("#cart-panel"),
                hxSwap("innerHTML"),
                attr("style", "margin:0.75rem 0;display:flex;gap:0.5rem"),
                Shared.Layout.csrfInput(csrfTok),
                input(Vector#{
                    type_("text"),
                    name("code"),
                    placeholder("Discount code (WELCOME10, SAVE15)"),
                    value(match summary#promo { case Some(pr) => pr#code case None => "" }),
                    attr("style", "flex:1")
                }),
                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Apply") })
            }),
            whenSome(summary#promo, pr ->
                p(Vector#{ cls("muted"), attr("style", "font-size:0.82rem;margin:0 0 0.65rem"), text("Applied: ${pr#code} — ${pr#description}") })
            ),
            form(Vector#{
                method("post"),
                action("/cart/gift-card"),
                hxPost("/cart/gift-card"),
                hxTarget("#cart-panel"),
                hxSwap("innerHTML"),
                attr("style", "margin:0.75rem 0;display:flex;gap:0.5rem"),
                Shared.Layout.csrfInput(csrfTok),
                input(Vector#{
                    type_("text"),
                    name("gift_card_code"),
                    placeholder("Gift card (GIFT-WE-5000)"),
                    value(Option.getWithDefault("", summary#giftCardCode)),
                    attr("style", "flex:1")
                }),
                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Redeem") })
            }),
            a(Vector#{
                cls("btn"),
                href("/checkout"),
                attr("style", "width:100%;margin-top:0.75rem"),
                text("Proceed to Checkout")
            })
        })
    }

}
