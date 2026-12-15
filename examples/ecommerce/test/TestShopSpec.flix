mod TestShopSpec {
    use Assert.{assertEq, assertTrue}
    use Shared.Schema
    use weft::Weft.App
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.SqliteDb
    use weft::Weft.DbError
    use weft::Weft.Email
    use weft::Weft.HtmlDoc
    use weft::Weft.Random
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.SpecRecord
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    ///
    /// Runs a single isolated E2E journey against a fresh, migrated in-memory SQLite DB.
    /// Returns `Result[String, JourneyReport] \ IO` (capturing `Assert` inside the journey
    /// so Flix emits zero resumable `Assert` frames across the outer test runner).
    ///
    def runE2eJourney(
        feature: String,
        rule: String,
        title: String,
        body: (SqliteDb, App[IO]) -> Unit \ {IO, Assert, SpecRecord}
    ): Result[String, JourneyReport] \ IO =
        Sqlite.withInMemory(db -> {
            let initRes = run {
                Schema.initAndSeed(1000)
            } with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            match initRes {
                case Err((k, msg)) =>
                    Spec.captureJourneyUnder(feature, rule, title, () ->
                        Assert.fail("Database init failed (${k}): ${msg}")
                    )
                case Ok(()) =>
                    let app = ShopApp.build("test-session-secret-0123456789", 1000);
                    let wired = TestHarness.wireTestApp(db, TestHarness.defaultStaticAssets(), app);
                    Spec.captureJourneyUnder(feature, rule, title, () -> body(db, wired))
            }
        })

    def browseJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Storefront & Product Discovery",
            "Shoppers can browse, filter, inspect details, and consume JSON & SSE catalog APIs",
            "Browsing storefront, filtering grid, reading product detail, and querying JSON + SSE APIs",
            (_db, app) -> {
                Spec.tag("smoke");
                Spec.tag("catalog");
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.whenStep("Guest browses storefront, filters grid, and reads product detail", guest, () -> {
                        let rHome = TestSession.get("/", app, guest);
                        TestAssert.ok(rHome);
                        TestAssert.bodyContains("Weft Roasters", rHome);

                        let rGrid = TestSession.hxGet("/products/grid?roast=light", app, guest);
                        TestAssert.ok(rGrid);
                        TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", rGrid);

                        let rDetail = TestSession.get("/products/ethiopia-yirgacheffe", app, guest);
                        TestAssert.ok(rDetail);
                        TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", rDetail)
                    });
                    Spec.whenStep("API client queries /api/products, /api/products/:slug, and SSE stream", guest, () -> {
                        let listRes = TestSession.get("/api/products", app, guest);
                        TestAssert.ok(listRes);
                        TestAssert.bodyContains("ethiopia-yirgacheffe", listRes);

                        let singleRes = TestSession.get("/api/products/ethiopia-yirgacheffe", app, guest);
                        TestAssert.ok(singleRes);
                        TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", singleRes);

                        TestAssert.notFound(TestSession.get("/api/products/does-not-exist", app, guest));

                        let sseRes = TestSession.get("/api/events/catalog", app, guest);
                        TestAssert.ok(sseRes);
                        TestAssert.contentTypeContains("text/event-stream", sseRes);
                        TestAssert.bodyContains("event: catalog.summary", sseRes)
                    })
                }
            }
        )

    def cartAndPromoJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Shopping Cart & Promotional Pricing",
            "Shoppers manage cart quantities within warehouse inventory, apply promo codes, and remove items",
            "Adding bags, updating quantity, enforcing stock cap, applying WELCOME10 & FREESHIP, and removing items",
            (_db, app) -> {
                Spec.tag("smoke");
                Spec.tag("cart");
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.whenStep("Guest adds 2 bags ($44.00 + $8.00 shipping = $52.00) and increases to 3 bags", guest, () -> {
                        TestAssert.ok(TestSession.get("/", app, guest));
                        let rAdd = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, guest);
                        TestAssert.ok(rAdd);
                        TestAssert.bodyContains(">2<", rAdd);

                        let rCart = TestSession.get("/cart", app, guest);
                        TestAssert.ok(rCart);
                        TestAssert.bodyContains("$44.00", rCart);
                        TestAssert.bodyContains("$52.00", rCart);

                        let r3 = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, guest);
                        TestAssert.ok(r3);
                        TestAssert.bodyContains("$66.00", r3);

                        let rCap = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "999") :: Nil, app, guest);
                        TestAssert.ok(rCap);
                        TestAssert.bodyContains("available", rCap)
                    });
                    Spec.whenStep("Guest applies WELCOME10 (-$6.60), switches to FREESHIP, rejects invalid code, and removes item", guest, () -> {
                        let r10 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, guest);
                        TestAssert.ok(r10);
                        TestAssert.bodyContains("-$6.60", r10);
                        TestAssert.bodyContains("$67.40", r10);

                        let rFree = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, guest);
                        TestAssert.ok(rFree);
                        TestAssert.bodyContains("FREE", rFree);

                        let rBad = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "NOPE99") :: Nil, app, guest);
                        TestAssert.ok(rBad);
                        TestAssert.bodyContains("Unknown promo code", rBad);

                        let rDel = TestSession.hxDeleteWithCsrf("/cart/items/1", app, guest);
                        TestAssert.ok(rDel);
                        TestAssert.bodyContains("Your cart is empty", rDel)
                    })
                }
            }
        )

    def csrfJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Shopping Cart & Promotional Pricing",
            "Cart mutations enforce CSRF protection",
            "Forged POST /cart/items without a CSRF token is rejected with 403 Forbidden",
            (_db, app) -> {
                Spec.tag("security");
                region rc {
                    let visitor = TestSession.make(rc);
                    Spec.whenStep("Forged POST /cart/items without CSRF token returns 403 Forbidden", visitor, () -> {
                        TestAssert.ok(TestSession.get("/", app, visitor));
                        TestAssert.forbidden(TestSession.postForm("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, visitor))
                    })
                }
            }
        )

    def registrationMergeJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Customer Accounts & Guest Cart Continuity",
            "Registering merges guest cart items while rejecting invalid or duplicate accounts",
            "Invalid & duplicate registrations return 422; valid registration merges $44.00 guest cart",
            (_db, app) -> {
                Spec.tag("accounts");
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.givenStep("Guest adds 2 bags of Ethiopia Yirgacheffe before opening /register", guest, () -> {
                        TestAssert.ok(TestSession.get("/", app, guest));
                        TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, guest));
                        TestAssert.ok(TestSession.get("/register", app, guest))
                    });
                    Spec.whenStep("Invalid & duplicate registrations return 422; Grace registers and keeps her guest cart", guest, () -> {
                        TestAssert.unprocessable(TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "A") :: ("email", "not-an-email") :: ("password", "123") :: Nil,
                            app,
                            guest
                        ));
                        let rDup = TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "Ada Clone") :: ("email", "ada@example.com") :: ("password", "secret123") :: Nil,
                            app,
                            guest
                        );
                        TestAssert.unprocessable(rDup);
                        TestAssert.bodyContains("already exists", rDup);

                        TestAssert.redirectsTo("/", TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil,
                            app,
                            guest
                        ));
                        let rCart = TestSession.get("/cart", app, guest);
                        TestAssert.ok(rCart);
                        TestAssert.bodyContains("Hi, Grace Hopper", rCart);
                        TestAssert.bodyContains("$44.00", rCart)
                    })
                }
            }
        )

    def loginMergeJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Customer Accounts & Guest Cart Continuity",
            "Returning customers sign in securely and retain guest cart items",
            "Wrong password returns 422; valid sign-in merges guest cart",
            (_db, app) -> {
                Spec.tag("accounts");
                region rc {
                    let browser = TestSession.make(rc);
                    Spec.givenStep("Guest adds 1 bag to cart and opens /login", browser, () -> {
                        TestAssert.ok(TestSession.get("/", app, browser));
                        TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, browser));
                        TestAssert.ok(TestSession.get("/login", app, browser))
                    });
                    Spec.whenStep("Wrong password returns 422; Ada signs in and keeps her guest cart", browser, () -> {
                        let rBad = TestSession.postFormWithCsrf(
                            "/login",
                            ("email", "ada@example.com") :: ("password", "wrong-password") :: Nil,
                            app,
                            browser
                        );
                        TestAssert.unprocessable(rBad);
                        TestAssert.bodyContains("Invalid email or password", rBad);

                        TestAssert.redirectsTo("/", TestSession.postFormWithCsrf(
                            "/login",
                            ("email", "ada@example.com") :: ("password", "coffee123") :: Nil,
                            app,
                            browser
                        ));
                        let rCart = TestSession.get("/cart", app, browser);
                        TestAssert.ok(rCart);
                        TestAssert.bodyContains("Hi, Ada Lovelace", rCart);
                        TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", rCart)
                    })
                }
            }
        )

    def checkoutAndEmailJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Atomic Checkout & Order Confirmation",
            "Checkout requires auth, validates shipping, decrements SQLite inventory atomically, and delivers confirmation email",
            "Unauthenticated redirect, 422 validation, atomic order placement, stock decrement, and confirmation email delivery",
            (db, app) -> {
                Spec.tag("smoke");
                Spec.tag("checkout");
                region rc {
                    let anon = TestSession.make(rc);
                    Spec.whenStep("Unauthenticated visitor visiting /checkout is redirected to /login", anon, () -> {
                        TestAssert.redirectsTo("/login", TestSession.get("/checkout", app, anon))
                    });

                    let stockBefore = TestHarness.productStock(db, 1i64);
                    let ada = TestSession.make(rc);
                    Spec.whenStep("Ada signs in, hits 422 on blank shipping, then places valid order and receives WR- receipt", ada, () -> {
                        TestAssert.redirectsTo("/", TestHarness.loginAs("ada@example.com", "coffee123", app, ada));
                        TestAssert.ok(TestSession.get("/", app, ada));
                        TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, ada));
                        TestAssert.ok(TestSession.get("/checkout", app, ada));

                        TestAssert.unprocessable(TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "") :: ("address", "1") :: ("city", "") :: ("postal_code", "") :: ("country", "") :: Nil,
                            app,
                            ada
                        ));

                        let rPlace = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "Ada Lovelace") ::
                            ("address", "12 Analytical Engine Way") ::
                            ("city", "London") ::
                            ("postal_code", "SW1A 1AA") ::
                            ("country", "United Kingdom") :: Nil,
                            app,
                            ada
                        );
                        let _ = TestAssert.redirectsPrefix("/orders/", rPlace);
                        let receipt = TestSession.follow(rPlace, app, ada);
                        TestAssert.ok(receipt);
                        TestAssert.bodyContains("WR-", receipt);
                        TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", receipt)
                    });
                    Spec.check("SQLite inventory decremented by 2, order persisted, and confirmation email delivered via Mailer", () -> {
                        assertEq(expected = stockBefore - 2, TestHarness.productStock(db, 1i64));
                        assertEq(expected = 1i64, TestHarness.orderCount(db));
                        let emails = TestHarness.drainJobs(db);
                        assertEq(expected = 1, List.length(emails));
                        match emails {
                            case e :: _ =>
                                assertEq(expected = "ada@example.com" :: Nil, Email.to(e));
                                assertTrue(String.contains({substr = "Confirmed"}, Email.subject(e)))
                            case Nil => Assert.fail("Expected order confirmation email")
                        }
                    })
                }
            }
        )

    def adminFulfillmentJourney(): Result[String, JourneyReport] \ IO =
        runE2eJourney(
            "Merchant Administration & Order Fulfillment",
            "Merchant Console enforces admin role, updates SQLite stock, and sends shipment emails",
            "Customer gets 403 on /admin; administrator updates stock to 42 and ships customer order",
            (db, app) -> {
                Spec.tag("admin");
                region rc {
                    let ada = TestSession.make(rc);
                    Spec.givenStep("Ada is denied /admin (403) and places a paid order", ada, () -> {
                        TestAssert.redirectsTo("/", TestHarness.loginAs("ada@example.com", "coffee123", app, ada));
                        TestAssert.forbidden(TestSession.get("/admin", app, ada));
                        TestAssert.ok(TestSession.get("/", app, ada));
                        TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada));
                        TestAssert.ok(TestSession.get("/checkout", app, ada));
                        let rPlace = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "Ada Lovelace") :: ("address", "12 Analytical Engine Way") ::
                            ("city", "London") :: ("postal_code", "SW1A 1AA") :: ("country", "UK") :: Nil,
                            app,
                            ada
                        );
                        let _ = TestAssert.redirectsPrefix("/orders/", rPlace);
                        ()
                    });

                    let _ = TestHarness.drainJobs(db);

                    let admin = TestSession.make(rc);
                    Spec.whenStep("Administrator updates warehouse stock to 42 and marks order shipped", admin, () -> {
                        TestAssert.redirectsTo("/", TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin));
                        TestAssert.ok(TestSession.get("/admin", app, admin));
                        let rStock = TestSession.hxPostFormWithCsrf("/admin/products/1/stock", ("stock", "42") :: Nil, app, admin);
                        TestAssert.ok(rStock);
                        TestAssert.bodyContains("value=\"42\"", rStock);

                        let orderId = TestHarness.latestOrderId(db);
                        let rShip = TestSession.hxPostFormWithCsrf("/admin/orders/${orderId}/status", ("status", "shipped") :: Nil, app, admin);
                        TestAssert.ok(rShip);
                        TestAssert.bodyContains("shipped", rShip)
                    });
                    Spec.check("SQLite stock is 42 and shipment notification email was delivered to Ada", () -> {
                        assertEq(expected = 42, TestHarness.productStock(db, 1i64));
                        let shipEmails = TestHarness.drainJobs(db);
                        assertEq(expected = 1, List.length(shipEmails));
                        match shipEmails {
                            case e :: _ =>
                                assertEq(expected = "ada@example.com" :: Nil, Email.to(e));
                                assertTrue(String.contains({substr = "shipped"}, Email.subject(e)))
                            case Nil => Assert.fail("Expected shipment notification email")
                        }
                    })
                }
            }
        )

    def executeFullSpecSuite(): Result[String, (SpecReport, String)] \ IO = {
        let runners: List[Unit -> Result[String, JourneyReport] \ IO] =
            browseJourney ::
            cartAndPromoJourney ::
            csrfJourney ::
            registrationMergeJourney ::
            loginMergeJourney ::
            checkoutAndEmailJourney ::
            adminFulfillmentJourney ::
            Nil;

        def collect(rem: List[Unit -> Result[String, JourneyReport] \ IO], acc: List[JourneyReport]): Result[String, List[JourneyReport]] \ IO =
            match rem {
                case Nil => Ok(List.reverse(acc))
                case f :: rest =>
                    match f() {
                        case Err(e) => Err(e)
                        case Ok(j)  => collect(rest, j :: acc)
                    }
            };

        match collect(runners, Nil) {
            case Err(e) => Err(e)
            case Ok(allJourneys) =>
                let rep = Spec.report("Weft Roasters — Storefront & Commerce Specification", "1.0.0", allJourneys)
                    |> Spec.withReportDescription("Real E2E tests exercising storefront discovery, cart & promos, guest-to-user merge, atomic SQLite checkout, inventory deduction, and transactional Mailer delivery.")
                    |> Spec.withRouteCoverage(ShopSpec.businessEndpointSpecs());

                let portal = SpecUi.make("Weft Roasters", "1.0.0")
                    |> SpecUi.withDescription("Living E2E Commerce Specification & OpenAPI 3.1")
                    |> SpecUi.withEndpoints(ShopSpec.businessEndpointSpecs())
                    |> SpecUi.withReport(rep);

                match SpecUi.writeHtml("build/spec-report.html", portal) {
                    case Err(e) => Err(e)
                    case Ok(()) => Ok((rep, HtmlDoc.toHtmlString(SpecUi.renderHtml(portal))))
                }
        }
    }

    @Test
    pub def testFullEcommerceE2eJourneysAsLivingSpecification(): Unit \ {IO, Assert} =
        match executeFullSpecSuite() {
            case Err(msg) => Assert.fail(msg)
            case Ok((rep, html)) =>
                Spec.assertAll(rep);
                Spec.assertFullCoverage(rep);
                assertEq(expected = 7, Spec.reportTotalJourneys(rep));
                assertEq(expected = 100, Spec.coveragePercent(rep));
                assertTrue(String.contains({substr = "Weft Roasters"}, html));
                assertTrue(String.contains({substr = "7/7 journeys passing"}, html));
                assertTrue(String.contains({substr = "100% route coverage"}, html));
                assertTrue(String.contains({substr = "Business Guarantees"}, html));
                assertTrue(String.contains({substr = "seq-svg"}, html))
        }

}
