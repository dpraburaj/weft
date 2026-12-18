pub mod Features.StoreViews.ContentAndAccessViews {
    use Shared.Domain.{BlogArticle, BlogComment, Metafield, Product, SellingPlan, StorefrontAccess, StorePolicy, StoreSettings, SubscriptionContract}
    use Shared.Layout
    use Shared.Money
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.View
    use weft::Weft.View.{a, action, attr, button, cls, div, form, h1, h2, h3, href, input, label, li, method, name, option, p, placeholder, select_, span, strong, table, tbody, td, text, textarea, th, thead, tr, type_, ul, value, when}

    ///
    /// Storefront Journal / Blog index (`/blog`).
    ///
    pub def blogIndexPage(
        settings: StoreSettings,
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        articles: List[BlogArticle],
        flashOk: Option[String]
    ): HtmlDoc = {
        let body = div(Vector#{
            cls("container page-section"),
            div(Vector#{
                cls("section-head"),
                h1(Vector#{ text("Engineering Journal & Dispatches") }),
                p(Vector#{ cls("muted"), text("Hardware engineering notes, acoustics benchmarks, and firmware releases.") })
            }),
            when(List.isEmpty(articles), p(Vector#{ cls("muted"), text("No articles published yet.") })),
            div(Vector#{
                cls("grid-2"),
                View.each(articles, art ->
                    div(Vector#{
                        cls("card"),
                        div(Vector#{ cls("meta-row"), span(Vector#{ cls("badge"), text(art#author) }), span(Vector#{ cls("muted"), text(art#tags) }) }),
                        h2(Vector#{ a(Vector#{ href("/blog/${art#slug}"), text(art#title) }) }),
                        p(Vector#{ cls("muted"), text(art#excerpt) }),
                        a(Vector#{ cls("btn btn-ghost"), href("/blog/${art#slug}"), text("Read article →") })
                    })
                )
            })
        });
        Layout.renderShellWithSettings(settings, "Journal", csrfTok, userOpt, cartCount, flashOk, None, body)
    }

    ///
    /// Single blog article detail page with reader comments (`/blog/:slug`).
    ///
    pub def blogDetailPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        csrfTok: String,
        art: BlogArticle,
        comments: List[BlogComment],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc = {
        let body = div(Vector#{
            cls("container page-section"),
            p(Vector#{ a(Vector#{ href("/blog"), text("← Back to Journal") }) }),
            div(Vector#{
                cls("card"),
                div(Vector#{ cls("meta-row"), span(Vector#{ cls("badge"), text(art#author) }), span(Vector#{ cls("muted"), text(art#tags) }) }),
                h1(Vector#{ text(art#title) }),
                p(Vector#{ text(art#body) })
            }),
            div(Vector#{
                cls("card"),
                h2(Vector#{ text("Reader Comments (${List.length(comments)})") }),
                when(List.isEmpty(comments), p(Vector#{ cls("muted"), text("No comments yet. Start the discussion below.") })),
                ul(Vector#{
                    cls("comment-list"),
                    View.each(comments, c ->
                        li(Vector#{
                            strong(Vector#{ text(c#authorName) }),
                            span(Vector#{ cls("muted"), text(" · ${c#createdAt}") }),
                            p(Vector#{ text(c#body) })
                        })
                    )
                }),
                h3(Vector#{ text("Leave a Comment") }),
                form(Vector#{
                    method("POST"), action("/blog/${art#slug}/comments"),
                    input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Your Name") }), input(Vector#{ type_("text"), name("author_name"), placeholder("Ada Lovelace") }) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Email") }), input(Vector#{ type_("email"), name("author_email"), placeholder("ada@example.com") }) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Comment") }), textarea(Vector#{ name("body"), placeholder("Share your thoughts...") }) }),
                    button(Vector#{ cls("btn btn-primary"), type_("submit"), text("Post Comment") })
                })
            })
        });
        Layout.renderShellWithSettings(settings, art#title, csrfTok, userOpt, cartCount, flashOk, flashErr, body)
    }

    ///
    /// Store legal policy page (`/policies/:kind`).
    ///
    pub def policyPage(
        settings: StoreSettings,
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        policy: StorePolicy,
        allPolicies: List[StorePolicy]
    ): HtmlDoc = {
        let body = div(Vector#{
            cls("container page-section"),
            div(Vector#{
                cls("meta-row"),
                View.each(allPolicies, pItem ->
                    a(Vector#{ cls("btn btn-ghost"), href("/policies/${pItem#kind}"), text(pItem#title) })
                )
            }),
            div(Vector#{
                cls("card"),
                h1(Vector#{ text(policy#title) }),
                p(Vector#{ text(policy#body) })
            })
        });
        Layout.renderShellWithSettings(settings, policy#title, csrfTok, userOpt, cartCount, None, None, body)
    }

    ///
    /// Storefront Password Gate ("Coming Soon" / Preview Mode) page (`/password`).
    ///
    pub def passwordGatePage(
        settings: StoreSettings,
        access: StorefrontAccess,
        csrfTok: String,
        errOpt: Option[String]
    ): HtmlDoc = {
        let body = div(Vector#{
            cls("container page-section"),
            div(Vector#{
                cls("card"),
                h1(Vector#{ text("${settings#storeName} — Preview Access") }),
                p(Vector#{ cls("muted"), text(access#gateMessage) }),
                View.whenSome(errOpt, e -> div(Vector#{ cls("alert alert-err"), text(e) })),
                form(Vector#{
                    method("POST"), action("/password"),
                    input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                    div(Vector#{
                        cls("field"),
                        label(Vector#{ text("Storefront Passphrase") }),
                        input(Vector#{ type_("password"), name("passphrase"), placeholder("Enter passphrase"), attr("required", "required") })
                    }),
                    button(Vector#{ cls("btn btn-primary"), type_("submit"), text("Enter Store") })
                })
            })
        });
        Layout.renderShellWithSettings(settings, "Storefront Access", csrfTok, None, 0, None, errOpt, body)
    }

    ///
    /// Customer Subscriptions management portal (`/account/subscriptions`).
    ///
    pub def subscriptionsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        csrfTok: String,
        subs: List[SubscriptionContract],
        plans: List[SellingPlan],
        creditBalanceCents: Int64,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc = {
        let planName = (spid: Int64) ->
            plans |> List.find(pl -> pl#id == spid) |> Option.map(pl -> pl#name) |> Option.getWithDefault("Plan #${spid}");
        let body = div(Vector#{
            cls("container page-section"),
            div(Vector#{
                cls("section-head"),
                h1(Vector#{ text("My Subscriptions & Store Credit") }),
                p(Vector#{ cls("muted"), text("Available Store Credit: ${Money.formatCentsIn(settings#currencySymbol, creditBalanceCents)}") })
            }),
            when(List.isEmpty(subs), div(Vector#{
                cls("card"),
                p(Vector#{ cls("muted"), text("You have no active subscriptions yet. Choose a Subscribe & Save plan on any product page.") })
            })),
            View.each(subs, sub ->
                div(Vector#{
                    cls("card"),
                    div(Vector#{
                        cls("meta-row"),
                        strong(Vector#{ text("Subscription #${sub#id} · ${planName(sub#sellingPlanId)}") }),
                        span(Vector#{ cls("badge"), text(sub#status) })
                    }),
                    p(Vector#{ cls("muted"), text("Qty ${sub#quantity} · ${Money.formatCentsIn(settings#currencySymbol, sub#unitCents)}/unit · Next billing: ${sub#nextBillingAt} · Skipped cycles: ${sub#skippedCycles}") }),
                    div(Vector#{
                        cls("meta-row"),
                        when(sub#status == "active", form(Vector#{
                            method("POST"), action("/account/subscriptions/${sub#id}/pause"),
                            input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                            button(Vector#{ cls("btn btn-ghost"), type_("submit"), text("Pause") })
                        })),
                        when(sub#status == "paused", form(Vector#{
                            method("POST"), action("/account/subscriptions/${sub#id}/resume"),
                            input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                            button(Vector#{ cls("btn btn-primary"), type_("submit"), text("Resume") })
                        })),
                        when(sub#status == "active", form(Vector#{
                            method("POST"), action("/account/subscriptions/${sub#id}/skip"),
                            input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                            button(Vector#{ cls("btn btn-ghost"), type_("submit"), text("Skip Next Cycle") })
                        })),
                        when(sub#status != "cancelled", form(Vector#{
                            method("POST"), action("/account/subscriptions/${sub#id}/cancel"),
                            input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                            button(Vector#{ cls("btn btn-ghost"), type_("submit"), text("Cancel") })
                        }))
                    })
                })
            )
        });
        Layout.renderShellWithSettings(settings, "My Subscriptions", csrfTok, userOpt, cartCount, flashOk, flashErr, body)
    }

    ///
    /// Product detail section showing Subscribe & Save selling plans and storefront-visible metafields.
    ///
    pub def pdpMetafieldsAndSellingPlans(
        settings: StoreSettings,
        csrfTok: String,
        prod: Product,
        metafields: List[Metafield],
        sellingPlans: List[SellingPlan]
    ): View = {
        let _ = settings;
        div(Vector#{
            cls("pdp-extras-stack"),
            when(not List.isEmpty(sellingPlans),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h3(Vector#{ text("Subscribe & Save") }),
                    p(Vector#{ cls("muted"), text("Choose a recurring delivery schedule and save automatically on every order.") }),
                    form(Vector#{
                        method("POST"), action("/cart/selling-plan"),
                        attr("style", "display:flex;gap:0.5rem;align-items:center;flex-wrap:wrap"),
                        input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                        input(Vector#{ type_("hidden"), name("return_to"), value("/products/${prod#slug}") }),
                        select_(Vector#{
                            name("selling_plan_id"),
                            option(Vector#{ value(""), text("One-time purchase (no subscription)") }),
                            View.each(sellingPlans, sp ->
                                option(Vector#{ value("${sp#id}"), text("${sp#name} — Save ${sp#discountPct}% (every ${sp#intervalCount} ${sp#intervalUnit})") })
                            )
                        }),
                        button(Vector#{ cls("btn btn-secondary btn-sm"), type_("submit"), text("Apply Plan") })
                    })
                })
            ),
            when(not List.isEmpty(metafields),
                div(Vector#{
                    cls("panel"),
                    attr("style", "margin-top:1.25rem"),
                    h3(Vector#{ text("Structured Specifications (Metafields)") }),
                    table(Vector#{
                        cls("admin-table"),
                        thead(Vector#{ tr(Vector#{ th(Vector#{ text("Namespace.Key") }), th(Vector#{ text("Value") }) }) }),
                        tbody(Vector#{
                            View.each(metafields, mf ->
                                tr(Vector#{
                                    td(Vector#{ strong(Vector#{ text("${mf#namespace}.${mf#fieldKey}") }) }),
                                    td(Vector#{ text(mf#fieldValue) })
                                })
                            )
                        })
                    })
                })
            )
        })
    }

    ///
    /// Storefront Contact Us / Support Inquiry page (`/contact`).
    ///
    pub def contactPage(
        settings: StoreSettings,
        csrfTok: String,
        userOpt: Option[Principal],
        cartCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc = {
        let body = div(Vector#{
            cls("container page-section"),
            div(Vector#{
                cls("card"),
                h1(Vector#{ text("Contact Us") }),
                p(Vector#{ cls("muted"), text("Questions about specs, bulk quotes, or warranty support? Send us a message directly.") }),
                form(Vector#{
                    method("POST"), action("/contact"),
                    input(Vector#{ type_("hidden"), name("_csrf"), value(csrfTok) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Your Name") }), input(Vector#{ type_("text"), name("name"), placeholder("Ada Lovelace"), attr("required", "required") }) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Email") }), input(Vector#{ type_("email"), name("email"), placeholder("ada@example.com"), attr("required", "required") }) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Subject") }), input(Vector#{ type_("text"), name("subject"), placeholder("Bulk studio order inquiry"), attr("required", "required") }) }),
                    div(Vector#{ cls("field"), label(Vector#{ text("Message") }), textarea(Vector#{ name("message"), placeholder("How can we help?"), attr("required", "required") }) }),
                    button(Vector#{ cls("btn btn-primary"), type_("submit"), text("Send Message") })
                })
            })
        });
        Layout.renderShellWithSettings(settings, "Contact Us", csrfTok, userOpt, cartCount, flashOk, flashErr, body)
    }
}
