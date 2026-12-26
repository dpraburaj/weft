pub mod Features.Checkout {
    use Features.Catalog
    use Features.Catalog.CatalogStore
    use Shared.Domain
    use Shared.Domain.{Order, Product}
    use Shared.Schema
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JBool, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Body
    use weft::Weft.Codec
    use weft::Weft.Crypto
    use weft::Weft.Csrf
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Email
    use weft::Weft.HttpClient
    use weft::Weft.HttpError
    use weft::Weft.JobContract
    use weft::Weft.JobContract.JobContractMeta
    use weft::Weft.JobError
    use weft::Weft.JobQueue
    use weft::Weft.JobWorker
    use weft::Weft.JobWorker.Registry
    use weft::Weft.Mailer
    use weft::Weft.MailError
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.TableCodec
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.Status
    use weft::Weft.View
    use weft::Weft.View.{
        action, article, button, codeText, div, form, h1Text, h2Text, input,
        method, name, pText, section, strongText, text, type_, value
    }

    // =========================================================================
    // 1. Provider-Agnostic PaymentGateway Effect & HMAC Verification
    // =========================================================================

    // ANCHOR: payment_gateway_effect
    pub type alias ChargeReceipt = {
        gatewayRef      = String,
        financialStatus = String
    }

    pub type alias WebhookEvent = {
        eventType  = String,
        gatewayRef = String,
        orderId    = Int64
    }

    pub eff PaymentGateway {
        def charge(amountCents: Int64, token: String, idempotencyKey: String): Result[String, ChargeReceipt]
        def verifyWebhook(rawBody: String, signatureHeader: String): Result[String, WebhookEvent]
    }

    pub def signWebhookPayload(secret: String, rawBody: String): String =
        Crypto.hmacSha256Hex(secret, rawBody)

    pub def runSandboxGateway(webhookSecret: String, f: Unit -> a \ ef): a \ (ef - PaymentGateway) =
        region rc {
            let seqRef = Ref.fresh(rc, 1000i64);
            run {
                f()
            } with handler PaymentGateway {
                def charge(_amountCents, token, _idemKey, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    if (token == "tok_declined")
                        k(Err("Card was declined by issuer"))
                    else if (token == "tok_authorize_only")
                        k(Ok({ gatewayRef = "pay_auth_${n}", financialStatus = "authorized" }))
                    else
                        k(Ok({ gatewayRef = "pay_ok_${n}", financialStatus = "paid" }))
                }
                def verifyWebhook(rawBody, sigHex, k) = {
                    let trimmedSig = String.trim(sigHex);
                    if (String.isEmpty(trimmedSig) or not Crypto.verifyHmacHex(webhookSecret, Body.utf8Bytes(rawBody), trimmedSig))
                        k(Err("Invalid X-Webhook-Signature HMAC"))
                    else match Json.parse(rawBody) {
                        case Err(e) => k(Err("Malformed JSON: ${e}"))
                        case Ok(j) =>
                            let ev = Result.getWithDefault("", FromJson.decodeAtKey("event", j));
                            let gw = Result.getWithDefault("", FromJson.decodeAtKey("gatewayRef", j));
                            let oid = Result.getWithDefault(0i64, FromJson.decodeAtKey("orderId", j));
                            k(Ok({ eventType = ev, gatewayRef = gw, orderId = oid }))
                    }
                }
            }
        }
    // ANCHOR_END: payment_gateway_effect

    // =========================================================================
    // 2. OrderStore Effect (Atomic Checkout + Idempotency + Outbox)
    // =========================================================================

    pub enum PlaceOrderError {
        case ProductNotFound
        case InsufficientStock(Int32)
        case PaymentDeclined(String)
    }

    // ANCHOR: order_store_effect
    pub eff OrderStore {
        def placeOrder(
            customerEmail: String,
            productId: Int64,
            quantity: Int32,
            promoCode: String,
            paymentToken: String,
            idempotencyKey: String
        ): Result[PlaceOrderError, Order]
        def listOrders(): List[Order]
        def findOrder(orderId: Int64): Option[Order]
        def markPaidByWebhook(orderId: Int64, gatewayRef: String): Bool
        def fulfillOrder(orderId: Int64, carrier: String, trackingNumber: String): Result[String, Order]
    }
    // ANCHOR_END: order_store_effect

    pub def runPure(f: Unit -> a \ ef): a \ (ef - OrderStore) + {CatalogStore, PaymentGateway, JobQueue} =
        region rc {
            let seqRef = Ref.fresh(rc, 1i64);
            let ordersRef = Ref.fresh(rc, (Nil: List[Order]));
            run {
                f()
            } with handler OrderStore {
                def placeOrder(email, pid, qty, promo, payTok, idemKey, k) = {
                    let existing = if (String.isEmpty(idemKey)) None
                        else Ref.get(ordersRef) |> List.find(o -> o#idempotencyKey == idemKey);
                    match existing {
                        case Some(prev) => k(Ok(prev))
                        case None =>
                            match CatalogStore.findById(pid) {
                                case None => k(Err(PlaceOrderError.ProductNotFound))
                                case Some(prod) =>
                                    if (prod#stock < qty)
                                        k(Err(PlaceOrderError.InsufficientStock(prod#stock)))
                                    else {
                                        let totals = Domain.computeTotals(prod#priceCents, qty, promo);
                                        match PaymentGateway.charge(totals#totalCents, payTok, idemKey) {
                                            case Err(msg) => k(Err(PlaceOrderError.PaymentDeclined(msg)))
                                            case Ok(receipt) =>
                                                let _ = CatalogStore.deductStock(pid, qty);
                                                let oid = Ref.get(seqRef);
                                                Ref.put(oid + 1i64, seqRef);
                                                let ord: Order = {
                                                    id                = oid,
                                                    orderNumber       = "WD-${1000i64 + oid}",
                                                    customerEmail     = email,
                                                    productId         = pid,
                                                    quantity          = qty,
                                                    subtotalCents     = totals#subtotalCents,
                                                    discountCents     = totals#discountCents,
                                                    totalCents        = totals#totalCents,
                                                    financialStatus   = receipt#financialStatus,
                                                    fulfillmentStatus = "unfulfilled",
                                                    gatewayRef        = receipt#gatewayRef,
                                                    trackingNumber    = "",
                                                    idempotencyKey    = idemKey
                                                };
                                                Ref.put(List.append(Ref.get(ordersRef), ord :: Nil), ordersRef);
                                                let _ = JobQueue.dispatchTypedUnique(
                                                    "order-confirm-${oid}",
                                                    orderConfirmedJob(),
                                                    {
                                                        orderId       = oid,
                                                        orderNumber   = ord#orderNumber,
                                                        customerEmail = email,
                                                        totalCents    = ord#totalCents
                                                    }
                                                );
                                                k(Ok(ord))
                                        }
                                    }
                            }
                    }
                }
                def listOrders(k) = k(Ref.get(ordersRef))
                def findOrder(oid, k) = k(Ref.get(ordersRef) |> List.find(o -> o#id == oid))
                def markPaidByWebhook(oid, gwRef, k) = {
                    let cur = Ref.get(ordersRef);
                    if (List.exists(o -> o#id == oid, cur)) {
                        Ref.put(List.map(o ->
                            if (o#id == oid) { financialStatus = "paid", gatewayRef = gwRef | o } else o
                        , cur), ordersRef);
                        k(true)
                    } else k(false)
                }
                def fulfillOrder(oid, carrier, trk, k) = {
                    let cur = Ref.get(ordersRef);
                    match List.find(o -> o#id == oid, cur) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#fulfillmentStatus == "fulfilled" =>
                            k(Err("Order ${o#orderNumber} is already fulfilled"))
                        case Some(o) =>
                            let next = { fulfillmentStatus = "fulfilled", trackingNumber = "${carrier}:${trk}" | o };
                            Ref.put(List.map(x -> if (x#id == oid) next else x, cur), ordersRef);
                            k(Ok(next))
                    }
                }
            }
        }

    // ANCHOR: atomic_db_checkout
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - OrderStore) + {CatalogStore, PaymentGateway, JobQueue, Db, DbError, HttpError} =
        run {
            f()
        } with handler OrderStore {
            def placeOrder(email, pid, qty, promo, payTok, idemKey, k) = {
                let tc = Schema.ordersTable();
                let res = Db.transactionHttp(() -> {
                    let existing = if (String.isEmpty(idemKey)) None
                        else TableCodec.read(tc) |> Query.whereEq("idempotency_key", SqlValue.text(idemKey)) |> TableCodec.fetchOne(tc);
                    match existing {
                        case Some(prev) => Ok(prev)
                        case None =>
                            match CatalogStore.findById(pid) {
                                case None => Err(PlaceOrderError.ProductNotFound)
                                case Some(prod) =>
                                    if (not CatalogStore.deductStock(pid, qty))
                                        Err(PlaceOrderError.InsufficientStock(prod#stock))
                                    else {
                                        let totals = Domain.computeTotals(prod#priceCents, qty, promo);
                                        match PaymentGateway.charge(totals#totalCents, payTok, idemKey) {
                                            case Err(msg) =>
                                                // Abort transaction so deducted stock rolls back atomically!
                                                HttpError.unprocessable(msg)
                                            case Ok(receipt) =>
                                                let draft: Order = {
                                                    id                = 0i64,
                                                    orderNumber       = "WD-PENDING",
                                                    customerEmail     = email,
                                                    productId         = pid,
                                                    quantity          = qty,
                                                    subtotalCents     = totals#subtotalCents,
                                                    discountCents     = totals#discountCents,
                                                    totalCents        = totals#totalCents,
                                                    financialStatus   = receipt#financialStatus,
                                                    fulfillmentStatus = "unfulfilled",
                                                    gatewayRef        = receipt#gatewayRef,
                                                    trackingNumber    = "",
                                                    idempotencyKey    = idemKey
                                                };
                                                let oid = TableCodec.insertRow(tc, draft) |> Insert.insertAndGetId;
                                                let ordNum = "WD-${1000i64 + oid}";
                                                let _ = Table.update(TableCodec.toTable(tc))
                                                    |> Col.setUpdate(Col.text("order_number"), ordNum)
                                                    |> Update.whereEq("id", SqlValue.int64(oid))
                                                    |> Update.execute;
                                                let saved = { id = oid, orderNumber = ordNum | draft };
                                                // Transactional Outbox: commits or rolls back WITH the order row!
                                                let _ = JobQueue.dispatchTypedUnique(
                                                    "order-confirm-${oid}",
                                                    orderConfirmedJob(),
                                                    {
                                                        orderId       = oid,
                                                        orderNumber   = ordNum,
                                                        customerEmail = email,
                                                        totalCents    = saved#totalCents
                                                    }
                                                );
                                                Ok(saved)
                                        }
                                    }
                            }
                    }
                });
                k(res)
            }
            def listOrders(k) = {
                let tc = Schema.ordersTable();
                k(TableCodec.read(tc) |> Query.orderByDesc("id") |> TableCodec.fetchAll(tc))
            }
            def findOrder(oid, k) = {
                let tc = Schema.ordersTable();
                k(TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(oid)) |> TableCodec.fetchOne(tc))
            }
            def markPaidByWebhook(oid, gwRef, k) = {
                let tc = Schema.ordersTable();
                let n = Table.update(TableCodec.toTable(tc))
                    |> Col.setUpdate(Col.text("financial_status"), "paid")
                    |> Col.setUpdate(Col.text("gateway_ref"), gwRef)
                    |> Update.whereEq("id", SqlValue.int64(oid))
                    |> Update.execute;
                k(n > 0)
            }
            def fulfillOrder(oid, carrier, trk, k) = {
                let tc = Schema.ordersTable();
                match TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(oid)) |> TableCodec.fetchOne(tc) {
                    case None => k(Err("Order #${oid} not found"))
                    case Some(o) if o#fulfillmentStatus == "fulfilled" =>
                        k(Err("Order ${o#orderNumber} is already fulfilled"))
                    case Some(o) =>
                        let tag = "${carrier}:${trk}";
                        let _ = Table.update(TableCodec.toTable(tc))
                            |> Col.setUpdate(Col.text("fulfillment_status"), "fulfilled")
                            |> Col.setUpdate(Col.text("tracking_number"), tag)
                            |> Update.whereEq("id", SqlValue.int64(oid))
                            |> Update.execute;
                        k(Ok({ fulfillmentStatus = "fulfilled", trackingNumber = tag | o }))
                }
            }
        }
    // ANCHOR_END: atomic_db_checkout

    // =========================================================================
    // 3. Background Outbox Worker Registry (Email + Signed Outgoing Webhook)
    // =========================================================================

    // ANCHOR: outbox_worker_registry
    pub type alias OrderConfirmedPayload = {
        orderId       = Int64,
        orderNumber   = String,
        customerEmail = String,
        totalCents    = Int64
    }

    pub def orderConfirmedCodec(): Codec[OrderConfirmedPayload] =
        Codec.obj("OrderConfirmedPayload", oid -> num -> email -> total -> {
            orderId = oid, orderNumber = num, customerEmail = email, totalCents = total
        })
            |> Codec.reqField("orderId", r -> r#orderId, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("orderNumber", r -> r#orderNumber, Codec.nonEmptyString())
            |> Codec.reqField("customerEmail", r -> r#customerEmail, Codec.email())
            |> Codec.reqField("totalCents", r -> r#totalCents, Codec.int64() |> Codec.minInt64(0i64))
            |> Codec.finish

    pub def orderConfirmedJob(): JobContract[OrderConfirmedPayload] =
        JobContract.make("order.confirmed", orderConfirmedCodec())
            |> JobContract.withSummary("Send confirmation email and signed ERP webhook")

    pub def jobContracts(): List[JobContractMeta] =
        JobContract.meta(orderConfirmedJob()) :: Nil

    pub def registerJobs(
        outgoingWebhookUrl: String,
        outgoingSecret: String,
        reg: Registry[ef]
    ): Registry[ef + {Mailer, HttpClient, Clock, JobError}] =
        reg |> JobWorker.implement(orderConfirmedJob(), payload -> {
            let mail = Email.make("orders@weftdesk.dev", payload#customerEmail, "Order ${payload#orderNumber} confirmed")
                |> Email.withText("Thank you for your Weft Desk order ${payload#orderNumber}.");
            MailError.runToJobError(() -> {
                let _ = Mailer.send(mail);
                ()
            });

            let payloadJson = JobContract.encodePayload(orderConfirmedJob(), payload);
            let rawJson = Json.toCompactString(payloadJson);
            let sig = Crypto.hmacSha256Hex(outgoingSecret, rawJson);
            let req = HttpClient.postJsonReq(outgoingWebhookUrl, payloadJson)
                |> HttpClient.withHeader("X-Weft-Signature", sig)
                |> HttpClient.withHeader("X-Weft-Timestamp", "${Clock.now()}");
            let _ = HttpClient.send(req);
            ()
        })
    // ANCHOR_END: outbox_worker_registry

    // =========================================================================
    // 4. Session Cart, Checkout & Inbound Payment Webhook Routes
    // =========================================================================

    def sessionCartState(): (Option[Product], Int32, String) \ {Session, CatalogStore} = {
        let pid = Int64.fromString(Session.getOrDefault("cart_pid", "0")) |> Option.getWithDefault(0i64);
        let qty = Int32.fromString(Session.getOrDefault("cart_qty", "0")) |> Option.getWithDefault(0);
        let promo = Session.getOrDefault("cart_promo", "");
        let prodOpt = if (pid > 0i64 and qty > 0) CatalogStore.findById(pid) else None;
        (prodOpt, qty, promo)
    }

    def viewCartHandler(): View \ {OptionalAuth, Session, Random, CatalogStore} = {
        let (prodOpt, qty, promo) = sessionCartState();
        Catalog.shell("Shopping Cart", OptionalAuth.userName(), section(Vector#{
            h1Text("Your Shopping Cart"),
            match prodOpt {
                case None => pText("Your cart is empty.")
                case Some(p) =>
                    let totals = Domain.computeTotals(p#priceCents, qty, promo);
                    div(Vector#{
                        pText("${qty} × ${p#title} — Subtotal ${Domain.formatUsd(totals#subtotalCents)}"),
                        if (totals#discountCents > 0i64)
                            pText("Discount applied: -${Domain.formatUsd(totals#discountCents)}")
                        else
                            text(""),
                        pText("Total due: ${Domain.formatUsd(totals#totalCents)}"),
                        form(Vector#{
                            method("post"),
                            action("/cart/promo"),
                            Csrf.hiddenInput(),
                            input(Vector#{ type_("text"), name("code"), value(promo) }),
                            button(Vector#{ type_("submit"), text("Apply Promo") })
                        }),
                        h2Text("Complete Checkout"),
                        form(Vector#{
                            method("post"),
                            action("/checkout"),
                            Csrf.hiddenInput(),
                            input(Vector#{ type_("email"), name("email"), value(Option.getWithDefault("ada@example.com", OptionalAuth.userName())) }),
                            input(Vector#{ type_("hidden"), name("payment_token"), value("tok_visa_ok") }),
                            input(Vector#{ type_("hidden"), name("idempotency_key"), value("") }),
                            button(Vector#{ type_("submit"), text("Pay Now") })
                        })
                    })
            }
        }))
    }

    def addToCartHandler(): Response \ {Req, HttpError, Session, CatalogStore} = {
        let fm = Req.formParams();
        let pid = Int64.fromString(Map.getWithDefault("product_id", "0", fm)) |> Option.getWithDefault(0i64);
        let qty = Int32.fromString(Map.getWithDefault("quantity", "0", fm)) |> Option.getWithDefault(0);
        HttpError.ensure(qty >= 1 and qty <= 20, Status.unprocessableEntity(), "Quantity must be between 1 and 20");
        match CatalogStore.findById(pid) {
            case None => HttpError.notFound("Product not found")
            case Some(p) =>
                HttpError.ensure(p#stock >= qty, Status.conflict(), "Only ${p#stock} units available in stock");
                Session.put("cart_pid", "${pid}");
                Session.put("cart_qty", "${qty}");
                Response.seeOther("/cart")
        }
    }

    def applyPromoHandler(): Response \ {Req, HttpError, Session} = {
        let code = String.toUpperCase(String.trim(Map.getWithDefault("code", "", Req.formParams())));
        Session.put("cart_promo", code);
        Response.seeOther("/cart")
    }

    def placeCheckoutHandler(): Response \ {Req, HttpError, Session, CatalogStore, OrderStore} = {
        let (prodOpt, qty, promo) = sessionCartState();
        match prodOpt {
            case None => HttpError.badRequest("Cart is empty")
            case Some(p) =>
                let fm = Req.formParams();
                let email = String.trim(Map.getWithDefault("email", "guest@example.com", fm));
                let payTok = String.trim(Map.getWithDefault("payment_token", "tok_visa_ok", fm));
                let idemKey = String.trim(Map.getWithDefault("idempotency_key", "", fm));
                match OrderStore.placeOrder(email, p#id, qty, promo, payTok, idemKey) {
                    case Ok(ord) =>
                        Session.remove("cart_pid");
                        Session.remove("cart_qty");
                        Session.remove("cart_promo");
                        Response.seeOther("/orders/${ord#id}")
                    case Err(PlaceOrderError.ProductNotFound) =>
                        HttpError.notFound("Product not found")
                    case Err(PlaceOrderError.InsufficientStock(avail)) =>
                        HttpError.conflict("Insufficient stock (${avail} remaining)")
                    case Err(PlaceOrderError.PaymentDeclined(reason)) =>
                        HttpError.unprocessable(reason)
                }
        }
    }

    def orderReceiptHandler(): View \ {Req, HttpError, OptionalAuth, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        match OrderStore.findOrder(oid) {
            case None => HttpError.notFound("Order #${oid} not found")
            case Some(o) =>
                Catalog.shell("Order ${o#orderNumber}", OptionalAuth.userName(), article(Vector#{
                    h1Text("Order ${o#orderNumber}"),
                    pText("Customer: ${o#customerEmail}"),
                    pText("Total: ${Domain.formatUsd(o#totalCents)} · Payment: ${o#financialStatus} · Fulfillment: ${o#fulfillmentStatus}"),
                    if (not String.isEmpty(o#trackingNumber))
                        pText("Tracking: ")
                    else text(""),
                    if (not String.isEmpty(o#trackingNumber))
                        strongText(o#trackingNumber)
                    else codeText("Awaiting shipment")
                }))
        }
    }

    // ANCHOR: webhook_route
    def paymentWebhookHandler(): Json \ {Req, HttpError, PaymentGateway, OrderStore} = {
        let raw = Req.body();
        let sig = Option.getWithDefault("", Req.header("X-Webhook-Signature"));
        match PaymentGateway.verifyWebhook(raw, sig) {
            case Err(msg) => HttpError.unauthorized(msg)
            case Ok(ev) =>
                let updated = if (ev#eventType == "payment.succeeded")
                    OrderStore.markPaidByWebhook(ev#orderId, ev#gatewayRef)
                else false;
                JObject(Map#{
                    "event"   => JString(ev#eventType),
                    "applied" => JBool(updated)
                })
        }
    }
    // ANCHOR_END: webhook_route

    pub def readRoutes(): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore, OrderStore}] =
        Router.empty()
            |> Router.get("/cart", viewCartHandler)
            |> Router.get("/orders/:id", orderReceiptHandler)

    pub def csrfMutationRoutes(): Router[{Req, HttpError, Session, CatalogStore, OrderStore}] =
        Router.empty()
            |> Router.post("/cart/add", addToCartHandler)
            |> Router.post("/cart/promo", applyPromoHandler)
            |> Router.post("/checkout", placeCheckoutHandler)

    pub def webhookRoutes(): Router[{Req, HttpError, PaymentGateway, OrderStore}] =
        Router.empty()
            |> Router.post("/webhooks/payments", paymentWebhookHandler)
}
