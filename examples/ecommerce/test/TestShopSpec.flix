mod TestShopSpec {
    use Assert.{assertEq, assertTrue}
    use Features.Cart.CartStore
    use Shared.Domain
    use Shared.Domain.{CartLine, PromoCode}
    use Shared.Money
    use Shared.Schema
    use weft::Weft.App
    use weft::Weft.Codec
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.SqliteDb
    use weft::Weft.DbError
    use weft::Weft.Email
    use weft::Weft.HtmlDoc
    use weft::Weft.Random
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.Invariant
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.SpecRecord
    use weft::Weft.Spec.SpecReport
    use weft::Weft.Spec.TransitionOutcome
    use weft::Weft.SpecUi
    use weft::Weft.Sql.TableCodec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestSession

    ///
    /// Live SQLite executable domain invariants verified automatically after EVERY step and clause!
    ///
    def shopInvariants(db: SqliteDb): List[Invariant[{IO, Assert}]] =
        Spec.invariant(
            "Warehouse product stock is never negative in SQLite",
            () -> assertEq(expected = 0i64, TestHarness.negativeStockCount(db))
        ) ::
        Spec.invariant(
            "Every persisted order has positive total cents and >= 1 line item",
            () -> assertEq(expected = 0i64, TestHarness.invalidOrderIntegrityCount(db))
        ) ::
        Nil

    def withIsolatedShop(
        f: (SqliteDb, App[IO]) -> JourneyReport \ IO
    ): Result[String, JourneyReport] \ IO =
        Sqlite.withInMemory(db -> {
            let initRes = run {
                Schema.initAndSeed(1000)
            } with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            match initRes {
                case Err((k, msg)) =>
                    Spec.captureJourney("Setup", "Database seed failure", () ->
                        Assert.fail("Database init failed (${k}): ${msg}")
                    )
                case Ok(()) =>
                    let app = ShopApp.build("test-session-secret-0123456789", 1000);
                    let wired = TestHarness.wireTestApp(db, TestHarness.defaultStaticAssets(), app);
                    f(db, wired)
            }
        })

    def runShopJourney(
        feature: String,
        rule: String,
        title: String,
        body: (SqliteDb, App[IO]) -> Unit \ {IO, Assert, SpecRecord}
    ): Result[String, JourneyReport] \ IO =
        withIsolatedShop((db, wired) ->
            Spec.captureJourneyUnder(feature, rule, title, () ->
                Spec.withInvariants(shopInvariants(db), () -> body(db, wired))
            )
        )

    def cartItemCount(db: SqliteDb, ownerKey: String): Int32 \ IO = {
        let res = run {
            CartStore.countItems(ownerKey)
        } with CartStore.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult;
        Result.getWithDefault(-1, res)
    }

    // =========================================================================
    // § 1. Pricing, Discounts & Free-Shipping Policy (Pure Domain + Stateful)
    // =========================================================================

    def makeSyntheticLine(subtotalCents: Int64): List[CartLine] =
        if (subtotalCents <= 0i64) Nil
        else {
            productId      = 1i64,
            sku            = "WR-ETH-01",
            slug           = "ethiopia-yirgacheffe",
            name           = "Ethiopia Yirgacheffe Washed",
            unitCents      = subtotalCents,
            quantity       = 1,
            stock          = 50,
            lineTotalCents = subtotalCents
        } :: Nil

    def lookupSyntheticPromo(code: String): Option[PromoCode] =
        match code {
            case "WELCOME10" => Some({ code = "WELCOME10", percentOff = 10, freeShip = false, description = "10% off" })
            case "FREESHIP"  => Some({ code = "FREESHIP",  percentOff = 0,  freeShip = true,  description = "Free shipping" })
            case _           => None
        }

    def evalPricingRow(subtotalCents: Int64, promoLabel: String): String = {
        let summary = Domain.summarizeCart(makeSyntheticLine(subtotalCents), lookupSyntheticPromo(promoLabel));
        let discStr = if (summary#discountCents == 0i64) "$0.00" else "-${Money.formatCents(summary#discountCents)}";
        let shipStr = Money.formatCents(summary#shippingCents);
        let totStr = Money.formatCents(summary#totalCents);
        "${discStr} | ${shipStr} | ${totStr}"
    }

    def parseDollarsToCents(s: String): Int64 = match s {
        case "$0.00 (empty)" => 0i64
        case "$44.00"        => 4400i64
        case "$75.00"        => 7500i64
        case "$80.00"        => 8000i64
        case "$88.00"        => 8800i64
        case _               => 0i64
    }

    def pricingPolicyTable(): Result[String, JourneyReport] \ IO =
        Ok(Spec.tableUnder(
            "Pricing & Shipping Policy",
            "WELCOME10 deducts 10% off subtotal; $8.00 flat shipping is waived on empty carts, FREESHIP, or when post-discount subtotal >= $75.00",
            "Promotional Discount & $75 Free-Shipping Threshold",
            "Cart Subtotal" :: "Promo Code" :: Nil,
            "Discount | Shipping | Order Total",
            Spec.row2("$0.00 (empty)", "None",      "$0.00 | $0.00 | $0.00") ::
            Spec.row2("$44.00",        "None",      "$0.00 | $8.00 | $52.00") ::
            Spec.row2("$44.00",        "WELCOME10", "-$4.40 | $8.00 | $47.60") ::
            Spec.row2("$44.00",        "FREESHIP",  "$0.00 | $0.00 | $44.00") ::
            Spec.row2("$75.00",        "None",      "$0.00 | $0.00 | $75.00") ::
            Spec.row2("$80.00",        "WELCOME10", "-$8.00 | $8.00 | $80.00") ::
            Spec.row2("$88.00",        "WELCOME10", "-$8.80 | $0.00 | $79.20") ::
            Nil,
            match (disp, code) -> evalPricingRow(parseDollarsToCents(disp), code)
        ))

    def promoReplacementAndStockCapSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Pricing & Shipping Policy",
            "Promotional codes replace rather than stack, and cart additions exceeding warehouse stock fail with 409 Conflict",
            "Non-Stacking Promo Replacement & Warehouse Stock-Cap Enforcement",
            (db, app) -> {
                Spec.tag("pricing");
                Spec.tag("cart");
                let stockCap = TestHarness.productStock(db, 1i64);
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.whenStep("Adding bags beyond warehouse inventory is rejected with 409 Conflict", guest, () -> {
                        let _ = TestSession.get("/", app, guest);
                        let rOver = TestSession.hxPostFormWithCsrf(
                            "/cart/items",
                            ("product_id", "1") :: ("quantity", "${stockCap + 5}") :: Nil,
                            app,
                            guest
                        );
                        Spec.expectStatus("Over-stock add response", 409, rOver)
                    });
                    Spec.whenStep("Applying FREESHIP replaces WELCOME10 without stacking discounts; remove clears cart", guest, () -> {
                        let rAdd = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, guest);
                        Spec.expectStatus("Add 2× $22.00 bags", 200, rAdd);

                        let r3 = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, guest);
                        Spec.expectContains("3× $22.00 subtotal", "$66.00", Response.body(r3));

                        let r10 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, guest);
                        Spec.expectContains("WELCOME10 net total ($66.00 - $6.60 + $8.00)", "$67.40", Response.body(r10));

                        let rFree = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, guest);
                        Spec.expectContains("FREESHIP replaces WELCOME10 ($66.00 + FREE shipping)", "$66.00", Response.body(rFree));

                        let rUnknown = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "STACK99") :: Nil, app, guest);
                        Spec.expectContains("Unknown promo error message", "Unknown promo code", Response.body(rUnknown));

                        let rDel = TestSession.hxDeleteWithCsrf("/cart/items/1", app, guest);
                        Spec.expectContains("Empty cart state after delete", "Your cart is empty", Response.body(rDel))
                    })
                }
            }
        )

    enum CartModelAction {
        case AddBags(Int32)
        case SetQuantity(Int32)
        case ApplyWelcome10
        case ApplyFreeShip
        case ClearCart
    }

    instance ToString[CartModelAction] {
        pub def toString(a: CartModelAction): String = match a {
            case CartModelAction.AddBags(n)     => "AddBags(${n})"
            case CartModelAction.SetQuantity(n) => "SetQuantity(${n})"
            case CartModelAction.ApplyWelcome10 => "ApplyWelcome10"
            case CartModelAction.ApplyFreeShip  => "ApplyFreeShip"
            case CartModelAction.ClearCart      => "ClearCart"
        }
    }

    def formatDollars(cents: Int32): String =
        Money.formatCents(Int32.toInt64(cents))

    def cartPricingStateMachineJourney(): Result[String, JourneyReport] \ IO =
        Ok(Spec.stateMachine(
            "Pricing & Shipping Policy",
            "Random HTMX add/qty/promo/clear sequences match pure cart pricing & inventory-cap model",
            777i64,
            5,
            6,
            (_runIdx, runSeed) -> {
                match Sqlite.withInMemory(db -> {
                    let _ = run {
                        Schema.initAndSeed(1000)
                    } with Sqlite.runWith(db)
                      with DbError.runToResult
                      with Random.runWithSecureRandom;
                    let maxStock = TestHarness.productStock(db, 1i64);
                    let app = ShopApp.build("test-session-secret-0123456789", 1000);
                    let wired = TestHarness.wireTestApp(db, TestHarness.defaultStaticAssets(), app);

                    region rc {
                        let guest = TestSession.make(rc);
                        let _ = TestSession.get("/", wired, guest);
                        Spec.runModelSteps(
                            runSeed,
                            6,
                            (0, "none"),
                            (stepSeed, model) -> {
                                let (qty, _) = model;
                                let pick = Codec.randIndex(stepSeed, 5);
                                if (qty == 0 or pick == 0)
                                    CartModelAction.AddBags(1 + Codec.randIndex(Codec.mixSeed(stepSeed, 2i64), 3))
                                else if (pick == 1)
                                    CartModelAction.SetQuantity(1 + Codec.randIndex(Codec.mixSeed(stepSeed, 3i64), 6))
                                else if (pick == 2)
                                    CartModelAction.ApplyWelcome10
                                else if (pick == 3)
                                    CartModelAction.ApplyFreeShip
                                else
                                    CartModelAction.ClearCart
                            },
                            (act, model) -> {
                                let (qty, promo) = model;
                                match act {
                                    case CartModelAction.AddBags(n) =>
                                        let nextQty = Int32.min(maxStock, qty + n);
                                        let r = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "${n}") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        let cartRes = TestSession.get("/cart", wired, guest);
                                        TestAssert.ok(cartRes);
                                        TestAssert.bodyContains(formatDollars(nextQty * 2200), cartRes);
                                        (nextQty, promo)
                                    case CartModelAction.SetQuantity(n) =>
                                        let nextQty = Int32.min(maxStock, n);
                                        let r = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "${n}") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        TestAssert.bodyContains(formatDollars(nextQty * 2200), r);
                                        (nextQty, promo)
                                    case CartModelAction.ApplyWelcome10 =>
                                        let r = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        let disc = (qty * 2200) / 10;
                                        if (disc > 0) TestAssert.bodyContains("-${formatDollars(disc)}", r) else ();
                                        (qty, "WELCOME10")
                                    case CartModelAction.ApplyFreeShip =>
                                        let r = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        if (qty > 0) TestAssert.bodyContains("FREE", r) else ();
                                        (qty, "FREESHIP")
                                    case CartModelAction.ClearCart =>
                                        let r = TestSession.hxDeleteWithCsrf("/cart/items/1", wired, guest);
                                        TestAssert.ok(r);
                                        TestAssert.bodyContains("Your cart is empty", r);
                                        (0, promo)
                                }
                            }
                        )
                    }
                }) {
                    case Ok(tr) => tr
                    case Err(e) =>
                        Assert.fail("SQLite failed in cart state machine: ${e}");
                        Nil
                }
            }
        ))

    // =========================================================================
    // § 2. Guest-to-Customer Cart Continuity
    // =========================================================================

    def evalCartMergeRow(guestSku1: Int32, userSku1: Int32, userSku2: Int32): String \ IO =
        match Sqlite.withInMemory(db -> {
            let res = run {
                Schema.initAndSeed(1000);
                if (guestSku1 > 0) CartStore.addItem("guest:g1", 1i64, guestSku1) else ();
                if (userSku1 > 0)  CartStore.addItem("user:1",   1i64, userSku1)  else ();
                if (userSku2 > 0)  CartStore.addItem("user:1",   2i64, userSku2)  else ();
                CartStore.mergeGuestIntoUser("guest:g1", "user:1");
                let userLines = CartStore.getLines("user:1");
                let totalBags = CartStore.countItems("user:1");
                let guestLeft = CartStore.countItems("guest:g1");
                (List.length(userLines), totalBags, guestLeft)
            } with CartStore.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            match res {
                case Ok((lineCnt, bagCnt, guestCnt)) =>
                    "${lineCnt} | ${bagCnt} | ${guestCnt}"
                case Err((_, msg)) => "err:${msg}"
            }
        }) {
            case Ok(s)  => s
            case Err(e) => "sqlite-err:${e}"
        }

    def guestCartMergePolicyTable(): Result[String, JourneyReport] \ IO =
        Ok(Spec.tableUnder(
            "Cart Continuity & Accounts",
            "Signing in or registering atomically sums overlapping SKU quantities into the customer cart, preserves disjoint SKUs, and empties the guest cart",
            "Guest-to-Customer Cart Merge Policy",
            "Guest SKU #1" :: "Customer SKU #1" :: "Customer SKU #2" :: Nil,
            "Merged Lines | Customer Bags | Guest Remaining",
            Spec.row3(0, 1, 0, "1 | 1 | 0") ::
            Spec.row3(2, 0, 0, "1 | 2 | 0") ::
            Spec.row3(2, 3, 0, "1 | 5 | 0") ::
            Spec.row3(2, 1, 1, "2 | 4 | 0") ::
            Nil,
            match (g1, u1, u2) -> evalCartMergeRow(g1, u1, u2)
        ))

    def accountAuthAndMergeSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Cart Continuity & Accounts",
            "Account registration and login reject malformed/duplicate/wrong credentials with 422 while preserving and merging guest carts on 303 success",
            "Registration & Sign-In Validation + Guest Cart Handoff",
            (db, app) -> {
                Spec.tag("accounts");
                Spec.tag("security");
                region rc {
                    let grace = TestSession.make(rc);
                    Spec.whenStep("Registration rejects invalid & duplicate inputs (422), then merges 2 guest bags into new account", grace, () -> {
                        let _ = TestSession.get("/", app, grace);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, grace);
                        let _ = TestSession.get("/register", app, grace);

                        let rInvalid = TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "A") :: ("email", "bad-email") :: ("password", "123") :: Nil,
                            app,
                            grace
                        );
                        Spec.expectStatus("Invalid registration fields", 422, rInvalid);

                        let rDup = TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "Ada Clone") :: ("email", "ada@example.com") :: ("password", "secret123") :: Nil,
                            app,
                            grace
                        );
                        Spec.expectStatus("Duplicate email registration", 422, rDup);

                        let rOk = TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil,
                            app,
                            grace
                        );
                        Spec.expectStatus("Valid registration redirect", 303, rOk);
                        let rCart = TestSession.get("/cart", app, grace);
                        Spec.expectContains("Merged guest subtotal ($44.00) on Grace's cart", "$44.00", Response.body(rCart))
                    });

                    let ada = TestSession.make(rc);
                    Spec.whenStep("Login rejects wrong password (422), then merges 1 guest bag into Ada's account (user:1)", ada, () -> {
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                        let _ = TestSession.get("/login", app, ada);

                        let rWrong = TestSession.postFormWithCsrf(
                            "/login",
                            ("email", "ada@example.com") :: ("password", "wrong-password") :: Nil,
                            app,
                            ada
                        );
                        Spec.expectStatus("Wrong password sign-in", 422, rWrong);

                        let rLogin = TestSession.postFormWithCsrf(
                            "/login",
                            ("email", "ada@example.com") :: ("password", "coffee123") :: Nil,
                            app,
                            ada
                        );
                        Spec.expectStatus("Valid customer sign-in redirect", 303, rLogin);
                        Spec.expectEq("Persisted bags in SQLite for user:1", 1, cartItemCount(db, "user:1"))
                    })
                }
            }
        )

    // =========================================================================
    // § 3. Atomic Checkout & Transactional Outbox
    // =========================================================================

    def atomicCheckoutSettlementSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Atomic Checkout & Transactional Outbox",
            "Valid checkout atomically reserves SQLite stock, records a paid order with promo pricing, clears the cart, and dispatches a confirmation email",
            "Order Settlement, Inventory Deduction & Outbox Email Fact Sheet",
            (db, app) -> {
                Spec.tag("smoke");
                Spec.tag("checkout");
                let stockBefore = TestHarness.productStock(db, 1i64);
                let ordersBefore = TestHarness.orderCount(db);
                region rc {
                    let ada = TestSession.make(rc);
                    Spec.whenStep("Ada validates shipping (422 on blank) and settles a 2-bag WELCOME10 order", ada, () -> {
                        let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, ada);
                        let rForm = TestSession.get("/checkout", app, ada);
                        Spec.expectStatus("Authenticated GET /checkout", 200, rForm);

                        let rInvalid = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "") :: ("address", "1") :: ("city", "") :: ("postal_code", "") :: ("country", "") :: Nil,
                            app,
                            ada
                        );
                        Spec.expectStatus("Blank shipping form validation", 422, rInvalid);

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
                        Spec.expectStatus("Order placement redirect", 303, rPlace);
                        let receipt = TestSession.follow(rPlace, app, ada);
                        Spec.expectContains("Settled receipt total ($44.00 - $4.40 + $8.00)", "$47.60", Response.body(receipt))
                    });

                    Spec.check("SQLite transaction & outbox post-conditions hold", () -> {
                        Spec.expectDelta("Product #1 warehouse stock", stockBefore, TestHarness.productStock(db, 1i64), -2);
                        Spec.expectDelta64("Persisted SQLite orders", ordersBefore, TestHarness.orderCount(db), 1i64);
                        Spec.expectEq("Ada's post-checkout cart item count", 0, cartItemCount(db, "user:1"));
                        let emails = TestHarness.drainJobs(db);
                        Spec.expectEq("Confirmation emails dispatched", 1, List.length(emails));
                        match emails {
                            case e :: _ =>
                                Spec.expectEq("Confirmation email recipient", "ada@example.com", String.intercalate(", ", Email.to(e)));
                                Spec.expectContains("Confirmation email subject", "Confirmed", Email.subject(e))
                            case Nil => Assert.fail("Expected confirmation email")
                        }
                    })
                }
            }
        )

    def insufficientStockRollbackSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Atomic Checkout & Transactional Outbox",
            "If concurrent purchases reduce warehouse stock below cart quantity before settlement, checkout aborts with 409 Conflict and zero partial side effects",
            "Insufficient-Stock Atomic Rollback Fact Sheet",
            (db, app) -> {
                Spec.tag("checkout");
                Spec.tag("atomicity");
                region rc {
                    let ada = TestSession.make(rc);
                    Spec.givenStep("Ada places 3 bags in cart before concurrent depletion reduces stock to 1", ada, () -> {
                        let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "3") :: Nil, app, ada);
                        let _ = TestSession.get("/checkout", app, ada);
                        TestHarness.forceProductStock(db, 1i64, 1)
                    });

                    let ordersBefore = TestHarness.orderCount(db);
                    let stockBefore = TestHarness.productStock(db, 1i64);

                    Spec.whenStep("Ada submits /checkout when cart quantity (3) exceeds remaining stock (1)", ada, () -> {
                        let rConflict = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "Ada Lovelace") ::
                            ("address", "12 Analytical Engine Way") ::
                            ("city", "London") ::
                            ("postal_code", "SW1A 1AA") ::
                            ("country", "United Kingdom") :: Nil,
                            app,
                            ada
                        );
                        Spec.expectStatus("Checkout stock conflict response", 409, rConflict)
                    });

                    Spec.check("Transaction rolled back completely with zero orders, zero stock change, and preserved cart", () -> {
                        Spec.expectDelta64("Persisted SQLite orders", ordersBefore, TestHarness.orderCount(db), 0i64);
                        Spec.expectDelta("Remaining warehouse stock", stockBefore, TestHarness.productStock(db, 1i64), 0);
                        Spec.expectEq("Customer cart preserved for adjustment", 3, cartItemCount(db, "user:1"));
                        Spec.expectEq("Outbound confirmation emails sent", 0, List.length(TestHarness.drainJobs(db)))
                    })
                }
            }
        )

    // =========================================================================
    // § 4. Order Fulfillment Lifecycle & Access Control
    // =========================================================================

    def stepFulfillmentTransition(fromState: String, cmdStatus: String): TransitionOutcome[String] \ IO =
        match Sqlite.withInMemory(db -> {
            let _ = run {
                Schema.initAndSeed(1000)
            } with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            let app = ShopApp.build("test-session-secret-0123456789", 1000);
            let wired = TestHarness.wireTestApp(db, TestHarness.defaultStaticAssets(), app);

            region rc {
                let targetOrderId =
                    if (fromState == "missing-order") 999i64
                    else {
                        let ada = TestSession.make(rc);
                        let _ = TestHarness.loginAs("ada@example.com", "coffee123", wired, ada);
                        let _ = TestSession.get("/", wired, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, wired, ada);
                        let _ = TestSession.get("/checkout", wired, ada);
                        let _ = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "Ada") :: ("address", "12 Engine Way") ::
                            ("city", "London") :: ("postal_code", "SW1A") :: ("country", "UK") :: Nil,
                            wired,
                            ada
                        );
                        let oid = TestHarness.latestOrderId(db);
                        if (fromState != "paid") {
                            let adminSetup = TestSession.make(rc);
                            let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", wired, adminSetup);
                            let _ = TestSession.get("/admin", wired, adminSetup);
                            let _ = TestSession.hxPostFormWithCsrf("/admin/orders/${oid}/status", ("status", fromState) :: Nil, wired, adminSetup);
                            ()
                        } else ();
                        oid
                    };

                let admin = TestSession.make(rc);
                let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", wired, admin);
                let _ = TestSession.get("/admin", wired, admin);
                let res = TestSession.hxPostFormWithCsrf(
                    "/admin/orders/${targetOrderId}/status",
                    ("status", cmdStatus) :: Nil,
                    wired,
                    admin
                );
                let code = Response.statusCode(res);
                if (code == 200) TransitionOutcome.Transitioned(cmdStatus)
                else TransitionOutcome.Rejected("HTTP ${code}")
            }
        }) {
            case Ok(out) => out
            case Err(e)  => TransitionOutcome.Rejected(e)
        }

    def orderFulfillmentLifecycleSpec(): Result[String, JourneyReport] \ IO =
        Ok(Spec.transitionsUnder(
            "Order Fulfillment Lifecycle & Access Control",
            "Merchant orders progress paid -> roasted -> shipped -> delivered; undeclared statuses (400) and unknown order IDs (404) are rejected",
            "Merchant Order Fulfillment State Machine",
            Spec.allowed("paid",            "roasted",   "roasted") ::
            Spec.allowed("roasted",         "shipped",   "shipped") ::
            Spec.allowed("shipped",         "delivered", "delivered") ::
            Spec.forbidden("paid",          "refunded",  "HTTP 400") ::
            Spec.forbidden("shipped",       "cancelled", "HTTP 400") ::
            Spec.forbidden("missing-order", "shipped",   "HTTP 404") ::
            Nil,
            (st, cmd) -> stepFulfillmentTransition(st, cmd)
        ))

    def accessControlAndShipmentNotificationSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Order Fulfillment Lifecycle & Access Control",
            "CSRF tokens guard mutations, /checkout requires session auth, customers cannot view other customers' orders or /admin, and shipping notifies the buyer",
            "CSRF, Cross-Customer Order Isolation, Admin Role Guard & Shipment Notification",
            (db, app) -> {
                Spec.tag("security");
                Spec.tag("admin");
                region rc {
                    let anon = TestSession.make(rc);
                    Spec.whenStep("Anonymous visitor hits CSRF 403 on forged cart POST and 303 -> /login on /checkout & /admin", anon, () -> {
                        let _ = TestSession.get("/", app, anon);
                        let rCsrf = TestSession.postForm("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, anon);
                        Spec.expectStatus("Forged POST /cart/items without CSRF", 403, rCsrf);

                        let rAnonCheckout = TestSession.get("/checkout", app, anon);
                        Spec.expectStatus("Anonymous GET /checkout redirect", 303, rAnonCheckout);

                        let rAnonAdmin = TestSession.get("/admin", app, anon);
                        Spec.expectStatus("Anonymous GET /admin redirect", 303, rAnonAdmin)
                    });

                    let ada = TestSession.make(rc);
                    Spec.givenStep("Ada is denied /admin pages & mutations (403) and places order #1", ada, () -> {
                        let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, ada);
                        let rAdminDenied = TestSession.get("/admin", app, ada);
                        Spec.expectStatus("Customer GET /admin role guard", 403, rAdminDenied);

                        let _ = TestSession.get("/", app, ada);
                        let rStockDenied = TestSession.hxPostFormWithCsrf("/admin/products/1/stock", ("stock", "99") :: Nil, app, ada);
                        Spec.expectStatus("Customer POST /admin/products/1/stock role guard", 403, rStockDenied);

                        let rStatusDenied = TestSession.hxPostFormWithCsrf("/admin/orders/1/status", ("status", "shipped") :: Nil, app, ada);
                        Spec.expectStatus("Customer POST /admin/orders/1/status role guard", 403, rStatusDenied);

                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                        let _ = TestSession.get("/checkout", app, ada);
                        let rOrder = TestSession.postFormWithCsrf(
                            "/checkout",
                            ("shipping_name", "Ada Lovelace") :: ("address", "12 Engine Way") ::
                            ("city", "London") :: ("postal_code", "SW1A") :: ("country", "UK") :: Nil,
                            app,
                            ada
                        );
                        Spec.expectStatus("Ada order creation", 303, rOrder)
                    });

                    let _ = TestHarness.drainJobs(db);
                    let orderId = TestHarness.latestOrderId(db);

                    let grace = TestSession.make(rc);
                    Spec.whenStep("Another customer (Grace) attempting to read Ada's order receipt receives 403 Forbidden", grace, () -> {
                        let _ = TestSession.get("/register", app, grace);
                        let _ = TestSession.postFormWithCsrf(
                            "/register",
                            ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil,
                            app,
                            grace
                        );
                        let rSpy = TestSession.get("/orders/${orderId}", app, grace);
                        Spec.expectStatus("Cross-customer GET /orders/:id isolation", 403, rSpy)
                    });

                    let admin = TestSession.make(rc);
                    Spec.whenStep("Admin rejects invalid status (400) & missing order (404), adjusts stock to 42, and ships order #1", admin, () -> {
                        let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
                        let rDash = TestSession.get("/admin", app, admin);
                        Spec.expectStatus("Admin GET /admin dashboard", 200, rDash);

                        let rBadSt = TestSession.hxPostFormWithCsrf("/admin/orders/${orderId}/status", ("status", "bogus") :: Nil, app, admin);
                        Spec.expectStatus("Undeclared fulfillment status rejected", 400, rBadSt);

                        let rMissing = TestSession.hxPostFormWithCsrf("/admin/orders/999/status", ("status", "shipped") :: Nil, app, admin);
                        Spec.expectStatus("Unknown order ID rejected", 404, rMissing);

                        let rStock = TestSession.hxPostFormWithCsrf("/admin/products/1/stock", ("stock", "42") :: Nil, app, admin);
                        Spec.expectStatus("Admin stock update", 200, rStock);

                        let rShip = TestSession.hxPostFormWithCsrf("/admin/orders/${orderId}/status", ("status", "shipped") :: Nil, app, admin);
                        Spec.expectStatus("Transition order to shipped", 200, rShip)
                    });

                    Spec.check("Warehouse stock equals 42 and shipment notification email was delivered to Ada", () -> {
                        Spec.expectEq("Updated SQLite stock for Product #1", 42, TestHarness.productStock(db, 1i64));
                        let shipEmails = TestHarness.drainJobs(db);
                        Spec.expectEq("Shipment notification emails sent", 1, List.length(shipEmails));
                        match shipEmails {
                            case e :: _ =>
                                Spec.expectEq("Shipment email recipient", "ada@example.com", String.intercalate(", ", Email.to(e)));
                                Spec.expectContains("Shipment email subject", "shipped", Email.subject(e))
                            case Nil => Assert.fail("Expected shipment notification email")
                        }
                    })
                }
            }
        )

    // =========================================================================
    // § 5. Storefront, JSON Catalog & SSE Wire Contracts
    // =========================================================================

    def catalogAndSseContractsSpec(): Result[String, JourneyReport] \ IO =
        runShopJourney(
            "Storefront & Catalog Wire Contracts",
            "SSR storefront, HTMX filter grid, JSON catalog endpoints (200 & 404), and SSE catalog stream honor their contracts",
            "Storefront SSR, JSON Product API (200 / 404) & Live SSE Stream Verification",
            (_db, app) -> {
                Spec.tag("smoke");
                Spec.tag("catalog");
                region rc {
                    let client = TestSession.make(rc);
                    Spec.whenStep("Shopper renders SSR homepage, HTMX product grid, and product detail page", client, () -> {
                        let rHome = TestSession.get("/", app, client);
                        Spec.expectStatus("GET / homepage", 200, rHome);

                        let rGrid = TestSession.hxGet("/products/grid?category=coffee", app, client);
                        Spec.expectStatus("HTMX GET /products/grid", 200, rGrid);

                        let rDetail = TestSession.get("/products/ethiopia-yirgacheffe", app, client);
                        Spec.expectStatus("GET /products/:slug", 200, rDetail);
                        Spec.expectContains("Product title rendered", "Ethiopia Yirgacheffe Washed", Response.body(rDetail))
                    });
                    Spec.whenStep("API consumer queries JSON catalog, unknown slug (404), and SSE catalog stream", client, () -> {
                        let listRes = TestSession.get("/api/products", app, client);
                        Spec.expectStatus("GET /api/products", 200, listRes);
                        Spec.expectContains("Catalog JSON contains seeded slug", "ethiopia-yirgacheffe", Response.body(listRes));

                        let itemRes = TestSession.get("/api/products/ethiopia-yirgacheffe", app, client);
                        Spec.expectStatus("GET /api/products/:slug (found)", 200, itemRes);

                        let missingRes = TestSession.get("/api/products/does-not-exist", app, client);
                        Spec.expectStatus("GET /api/products/:slug (missing)", 404, missingRes);

                        let sseRes = TestSession.get("/api/events/catalog", app, client);
                        Spec.expectStatus("GET /api/events/catalog SSE", 200, sseRes);
                        Spec.expectContains("SSE event frame", "event: catalog.summary", Response.body(sseRes))
                    })
                }
            }
        )

    // =========================================================================
    // Suite Assembly & Static Monograph + Diffable SPEC.md Exports
    // =========================================================================

    def executeFullSpecSuite(): Result[String, (SpecReport, String)] \ IO = {
        let runners: List[Unit -> Result[String, JourneyReport] \ IO] =
            pricingPolicyTable ::
            promoReplacementAndStockCapSpec ::
            cartPricingStateMachineJourney ::
            guestCartMergePolicyTable ::
            accountAuthAndMergeSpec ::
            atomicCheckoutSettlementSpec ::
            insufficientStockRollbackSpec ::
            orderFulfillmentLifecycleSpec ::
            accessControlAndShipmentNotificationSpec ::
            catalogAndSseContractsSpec ::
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
                let rep = Spec.report("Weft Roasters — Commerce Domain & Wire Specification", "1.0.0", allJourneys)
                    |> Spec.withReportDescription("Domain decision tables, order fulfillment state machine, self-describing checkout & rollback fact sheets, runtime SQLite invariants, and 100% route + status-branch verification.")
                    |> Spec.withRouteCoverage(ShopSpec.businessEndpointSpecs());

                let portal = ShopSpec.portalUi()
                    |> SpecUi.withReport(rep);

                match SpecUi.writeArtifacts("build", portal) {
                    case Err(e) => Err(e)
                    case Ok(()) => Ok((rep, HtmlDoc.toHtmlString(SpecUi.renderHtml(portal))))
                }
        }
    }

    @Test
    pub def testFullEcommerceDomainAndWireSpecifications(): Unit \ {IO, Assert} =
        match executeFullSpecSuite() {
            case Err(msg) => Assert.fail(msg)
            case Ok((rep, html)) =>
                Spec.assertAll(rep);
                Spec.assertFullCoverage(rep);
                Spec.assertFullOutcomeCoverage(rep);
                assertEq(expected = 10, Spec.reportTotalJourneys(rep));
                assertEq(expected = 100, Spec.coveragePercent(rep));
                assertEq(expected = 100, Spec.outcomeCoveragePercent(rep));
                assertEq(expected = 2, List.length(Spec.reportInvariants(rep)));
                assertTrue(Spec.reportTotalChecks(rep) >= 40);
                assertTrue(Spec.reportTotalInvariantChecks(rep) >= 20);
                assertTrue(String.contains({substr = "Weft Roasters"}, html));
                assertTrue(String.contains({substr = "Promotional Discount &amp; $75 Free-Shipping Threshold"}, html)
                    or String.contains({substr = "Promotional Discount & $75 Free-Shipping Threshold"}, html));
                assertTrue(String.contains({substr = "state-svg"}, html));
                assertTrue(String.contains({substr = "State Lifecycle"}, html));
                assertTrue(String.contains({substr = "10/10 passing"}, html));
                assertTrue(String.contains({substr = "100% route coverage"}, html));
                assertTrue(String.contains({substr = "seq-svg"}, html));

                // Verify live server `/_specs` routes return 200 OK with the verified monograph & Swagger/OpenAPI!
                TestHarness.withTestEnv((_db, app) -> {
                    let specsRes = TestClient.get("/_specs", app);
                    TestAssert.ok(specsRes);
                    TestAssert.bodyContains("Weft Roasters", specsRes);
                    TestAssert.bodyContains("VERIFIED", specsRes);
                    TestAssert.bodyContains("/_specs/swagger", specsRes);

                    TestAssert.ok(TestClient.get("/_specs/", app));
                    TestAssert.ok(TestClient.get("/_specs/swagger", app));
                    TestAssert.ok(TestClient.get("/_specs/openapi.json", app));
                    TestAssert.ok(TestClient.get("/_specs/spec.md", app));
                    TestAssert.ok(TestClient.get("/_specs/report.json", app))
                })
        }

    type alias PromoRow = {
        code        = String,
        percentOff  = Int32,
        freeShip    = Int32,
        description = String
    }

    type alias UserRow = {
        id           = Int64,
        email        = String,
        name         = String,
        passwordHash = String,
        role         = String,
        createdAt    = String
    }

    @Test
    pub def testLiveSqliteSchemaMatchesTableCodecs(): Unit \ {IO, Assert} = {
        let promoCodec: TableCodec[PromoRow] =
            TableCodec.make("promo_codes", code -> pct -> ship -> desc -> {
                code = code, percentOff = pct, freeShip = ship, description = desc
            })
                |> TableCodec.pkText("code", p -> p#code)
                |> TableCodec.intField("percent_off", p -> p#percentOff)
                |> TableCodec.intField("free_ship", p -> p#freeShip)
                |> TableCodec.textField("description", p -> p#description)
                |> TableCodec.finish;

        let usersCodec: TableCodec[UserRow] =
            TableCodec.make("users", id -> email -> name -> pw -> role -> created -> {
                id = id, email = email, name = name, passwordHash = pw, role = role, createdAt = created
            })
                |> TableCodec.id64("id", u -> u#id)
                |> TableCodec.textField("email", u -> u#email)
                |> TableCodec.textField("name", u -> u#name)
                |> TableCodec.textField("password_hash", u -> u#passwordHash)
                |> TableCodec.textField("role", u -> u#role)
                |> TableCodec.textField("created_at", u -> u#createdAt)
                |> TableCodec.finish;

        TestHarness.withTestEnv((db, _app) -> {
            let checkRes = run {
                TableCodec.assertAllSqlite(
                    TableCodec.meta(promoCodec) ::
                    TableCodec.meta(usersCodec) ::
                    Nil
                )
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match checkRes {
                case Ok(())        => ()
                case Err((_, msg)) => Assert.fail("Schema verification DB error: ${msg}")
            }
        })
    }

}
