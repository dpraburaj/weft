mod Tests.StoreViews.BlogMenusPoliciesAndPasswordGate {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin publishes a blog article, keeps drafts hidden, and moderates reader comments.
    @Test
    pub def testAdminPublishesBlogArticleAndModeratesReaderComments(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Admin", "03.03 Publish blog articles, moderate reader comments, and hide drafts with 404 (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let reader = TestSession.make(rc);

            Behavior.action("Admin saves a hidden draft article and a published engineering article", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/blog", app, admin);

                let draftRes = TestSession.postFormWithCsrf("/admin/blog",
                    ("slug", "unreleased-amp-notes") :: ("title", "Unreleased Amp Notes") ::
                    ("author", "Lab") :: ("body", "Internal prototype specs") :: Nil,
                    app, admin);
                TestAssert.status(303, draftRes);

                let pubRes = TestSession.postFormWithCsrf("/admin/blog",
                    ("slug", "balanced-dac-architecture") :: ("title", "Balanced 4.4mm DAC Architecture") ::
                    ("author", "Audio Lab") :: ("tags", "audio,dac") ::
                    ("excerpt", "Why differential output halves noise floor.") ::
                    ("body", "Differential amplification cancels common-mode interference across studio monitors.") ::
                    ("published", "1") :: Nil,
                    app, admin);
                TestAssert.status(303, pubRes)
            });

            Behavior.action("Unpublished draft article returns 404 Not Found to public readers", () -> {
                let draftPublic = TestSession.get("/blog/unreleased-amp-notes", app, reader);
                TestAssert.status(404, draftPublic)
            });

            Behavior.action("Public reader views the published article on the blog index and detail page", () -> {
                let indexRes = TestSession.get("/blog", app, reader);
                TestAssert.ok(indexRes);
                TestAssert.bodyContains("Balanced 4.4mm DAC Architecture", indexRes);

                let artRes = TestSession.get("/blog/balanced-dac-architecture", app, reader);
                TestAssert.ok(artRes);
                TestAssert.bodyContains("Differential amplification cancels", artRes)
            });

            Behavior.action("Reader submits a comment and sees it displayed on the article", () -> {
                let cmtRes = TestSession.postFormWithCsrf("/blog/balanced-dac-architecture/comments",
                    ("author_name", "Grace Hopper") :: ("author_email", "grace@example.com") ::
                    ("body", "Brilliant explanation of balanced output stages!") :: Nil,
                    app, reader);
                TestAssert.status(303, cmtRes);

                let artWithCmt = TestSession.get("/blog/balanced-dac-architecture", app, reader);
                TestAssert.ok(artWithCmt);
                TestAssert.bodyContains("Grace Hopper", artWithCmt);
                TestAssert.bodyContains("Brilliant explanation", artWithCmt)
            });

            Behavior.action("Admin hides the comment and confirms it disappears from the public article", () -> {
                let modRes = TestSession.postFormWithCsrf("/admin/blog/comments/1/status",
                    ("status", "hidden") :: Nil,
                    app, admin);
                TestAssert.status(303, modRes);

                let artAfter = TestSession.get("/blog/balanced-dac-architecture", app, reader);
                TestAssert.ok(artAfter);
                TestAssert.bodyNotContains("Brilliant explanation", artAfter)
            })
        })

    /// Admin manages Navigation Menus exposed publicly on the storefront and via Storefront GraphQL.
    @Test
    pub def testAdminManagesNavigationMenusExposedOnStorefrontAndGraphQl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.03 Manage storefront navigation menus exposed on the home page and GraphQL (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let visitor = TestSession.make(rc);

            Behavior.action("Admin adds an Audio Deals link to the header navigation menu", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/menus", app, admin);
                let menuRes = TestSession.postFormWithCsrf("/admin/menus",
                    ("menu_location", "header") :: ("label", "Audio Deals") ::
                    ("url", "/collections/seasonal-deals") :: ("position", "9") :: Nil,
                    app, admin);
                TestAssert.status(303, menuRes)
            });

            Behavior.action("Public visitor sees the dynamic Audio Deals navigation link on the home page", () -> {
                let homePage = TestSession.get("/", app, visitor);
                TestAssert.ok(homePage);
                TestAssert.bodyContains("Audio Deals", homePage)
            });

            Behavior.action("Storefront GraphQL exposes header menus, blog articles, and markets", () -> {
                let resp = E2EHarness.postGraphQl(
                    "{ menus(location: \"header\") { label url } blogArticles { slug title } markets { storeViewCode countriesCsv dutyRateBps } }",
                    app, visitor
                );
                TestAssert.ok(resp);
                TestAssert.bodyContains("Audio Deals", resp);
                TestAssert.bodyContains("United States,Canada", resp)
            })
        })

    /// Admin updates Legal Policies exposed on storefront pages, XML sitemap, and Storefront GraphQL.
    @Test
    pub def testAdminUpdatesLegalPoliciesExposedOnStorefrontSitemapAndGraphQl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.04 Publish legal store policies across storefront, sitemap, and GraphQL (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let visitor = TestSession.make(rc);

            Behavior.action("Admin updates the Refund Policy title and copy", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/policies", app, admin);
                let polRes = TestSession.postFormWithCsrf("/admin/policies",
                    ("kind", "refund") :: ("title", "60-Day Studio Return Guarantee") ::
                    ("body", "Unopened or bench-tested hardware may be returned within 60 days for full refund or store credit.") :: Nil,
                    app, admin);
                TestAssert.status(303, polRes)
            });

            Behavior.action("Public visitor reads the updated Refund Policy and sees policy and blog entries in sitemap.xml", () -> {
                let polPage = TestSession.get("/policies/refund", app, visitor);
                TestAssert.ok(polPage);
                TestAssert.bodyContains("60-Day Studio Return Guarantee", polPage);
                TestAssert.bodyContains("within 60 days", polPage);

                let sitemap = TestSession.get("/sitemap.xml", app, visitor);
                TestAssert.ok(sitemap);
                TestAssert.bodyContains("/blog/usb-c-dac-impedance-matching", sitemap);
                TestAssert.bodyContains("/policies/refund", sitemap)
            });

            Behavior.action("Storefront GraphQL returns the updated Refund Policy", () -> {
                let resp = E2EHarness.postGraphQl("{ policies { kind title } }", app, visitor);
                TestAssert.ok(resp);
                TestAssert.bodyContains("60-Day Studio Return Guarantee", resp)
            })
        })

    /// Admin enables Password-Protected Storefront Mode; anonymous traffic redirects to /password while unlock and /healthz work.
    @Test
    pub def testAdminEnablesPasswordGateProtectingStorefrontWhileAllowingUnlockAndAdmin(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.07 Gate a pre-launch storefront behind a passphrase and reject invalid unlocks (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let guest = TestSession.make(rc);

            Behavior.action("Admin enables the storefront password gate with a custom passphrase", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/policies", app, admin);
                let gateRes = TestSession.postFormWithCsrf("/admin/settings/password-gate",
                    ("password_enabled", "1") :: ("passphrase", "vip-preview-2026") ::
                    ("gate_message", "Private hardware launch preview.") :: Nil,
                    app, admin);
                TestAssert.status(303, gateRes)
            });

            Behavior.action("Anonymous visitor is redirected to /password while /healthz stays open", () -> {
                let blocked = TestSession.get("/", app, guest);
                TestAssert.status(303, blocked);
                TestAssert.redirectsTo("/password", blocked);

                let health = TestSession.get("/healthz", app, guest);
                TestAssert.ok(health)
            });

            Behavior.action("Visitor opens /password and sees the custom launch preview message", () -> {
                let pwPage = TestSession.get("/password", app, guest);
                TestAssert.ok(pwPage);
                TestAssert.bodyContains("Private hardware launch preview", pwPage)
            });

            Behavior.action("Submitting an incorrect passphrase returns 401 Unauthorized", () -> {
                let badTry = TestSession.postFormWithCsrf("/password",
                    ("passphrase", "wrong-secret") :: Nil,
                    app, guest);
                TestAssert.status(401, badTry);
                TestAssert.bodyContains("Incorrect storefront passphrase", badTry)
            });

            Behavior.action("Submitting the valid passphrase unlocks storefront browsing", () -> {
                let okTry = TestSession.postFormWithCsrf("/password",
                    ("passphrase", "vip-preview-2026") :: Nil,
                    app, guest);
                TestAssert.status(303, okTry);

                let homeUnlocked = TestSession.get("/", app, guest);
                TestAssert.ok(homeUnlocked);
                TestAssert.bodyContains("Pulse USB-C DAC", homeUnlocked)
            })
        })

    /// Shareable /discount/CODE links redirect safely and auto-apply the promo code to the cart.
    @Test
    pub def testShareableDiscountLinkAutoAppliesPromoToCart(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Shopper", "07.08 Auto-apply a promo via shareable discount link while blocking open redirects (extends 07.05)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper clicks /discount/WELCOME10 and is redirected to the target product page", () -> {
                let dRes = TestSession.get("/discount/WELCOME10?redirect=/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.status(303, dRes);
                TestAssert.redirectsTo("/products/pulse-usbc-dac-amp", dRes)
            });

            Behavior.action("Open-redirect guard blocks external URLs and falls back to /", () -> {
                let safeRes = TestSession.get("/discount/WELCOME10?redirect=//evil.example.com", app, shopper);
                TestAssert.status(303, safeRes);
                TestAssert.redirectsTo("/", safeRes)
            });

            Behavior.action("Adding an item to cart automatically applies the WELCOME10 discount (-$2.20)", () -> {
                let _ = TestSession.get("/", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
                let cartRes = TestSession.get("/cart", app, shopper);
                TestAssert.ok(cartRes);
                TestAssert.bodyContains("-$2.20", cartRes)
            })
        })

    /// Predictive live search suggestions JSON API returns matching products and blog articles.
    @Test
    pub def testPredictiveLiveSearchSuggestionsJson(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.05 Serve predictive live search suggestions across products and blog articles (builds on 02.03, 03.03)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper queries /search/suggest.json?q=DAC and receives matching product and blog slugs", () -> {
                let sugRes = TestSession.get("/search/suggest.json?q=DAC", app, shopper);
                TestAssert.ok(sugRes);
                TestAssert.bodyContains("pulse-usbc-dac-amp", sugRes);
                TestAssert.bodyContains("usb-c-dac-impedance-matching", sugRes)
            })
        })

    /// Shopper submits the storefront Contact Us form and Admin resolves it in the Inquiries Inbox.
    @Test
    pub def testShopperContactFormAndAdminInquiryInboxResolution(): Unit \ {IO, Assert} =
        E2EHarness.behavior("03 Content, Search & SEO", "Shopper", "03.10 Submit a storefront contact inquiry and resolve it in the admin inbox", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Visitor submits a bulk quote inquiry on the Contact Us form", () -> {
                let _ = TestSession.get("/contact", app, shopper);
                let cRes = TestSession.postFormWithCsrf("/contact",
                    ("name", "Ada Lovelace") :: ("email", "ada@example.com") ::
                    ("subject", "Studio Bulk Quote") :: ("message", "Need 20 DACs for our mastering lab.") :: Nil,
                    app, shopper);
                TestAssert.status(303, cRes)
            });

            Behavior.action("Admin opens the Inquiries Inbox and sees the new inquiry", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let inbox1 = TestSession.get("/admin/inquiries", app, admin);
                TestAssert.ok(inbox1);
                TestAssert.bodyContains("Studio Bulk Quote", inbox1)
            });

            Behavior.action("Admin marks the inquiry as replied with a volume quote note", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/inquiries/1/resolve",
                    ("status", "replied") :: ("reply_note", "Sent 15% volume quote.") :: Nil,
                    app, admin));
                let inbox2 = TestSession.get("/admin/inquiries", app, admin);
                TestAssert.ok(inbox2);
                TestAssert.bodyContains("Sent 15% volume quote.", inbox2)
            })
        })

    /// Admin configures an international market with tax-inclusive pricing and custom duty rate.
    @Test
    pub def testAdminCreatesInternationalMarketWithCustomDutyAndTaxPricing(): Unit \ {IO, Assert} =
        E2EHarness.behavior("01 Store Launch & Setup", "Admin", "01.06 Configure international markets with import duty and tax-inclusive pricing (builds on 01.05)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin signs in and creates an APAC international market with 500 bps duty", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/markets", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/markets",
                    ("store_view_code", "apac") :: ("countries_csv", "Japan,Singapore,Australia") ::
                    ("tax_inclusive", "1") :: ("duty_rate_bps", "500") :: Nil,
                    app, admin))
            });

            Behavior.action("Admin markets page lists the APAC countries and 500 bps duty rate", () -> {
                let mPage = TestSession.get("/admin/markets", app, admin);
                TestAssert.ok(mPage);
                TestAssert.bodyContains("Japan,Singapore,Australia", mPage);
                TestAssert.bodyContains("500 bps", mPage)
            })
        })
}
