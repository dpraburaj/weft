pub mod Features.Checkout.DraftOrderStore {
    use Features.Checkout.DraftOrderStore
    use Features.Checkout.OrderStore
    use Shared.Domain
    use Shared.Domain.{
        CartLine, CheckoutInput, DraftOrder, DraftOrderError, DraftOrderItem, Order, PlaceOrderError
    }
    use Shared.Money
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobQueue
    use weft::Weft.Json
    use weft::Weft.Metrics
    use weft::Weft.PubSub
    use weft::Weft.Random
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.ToSql

    ///
    /// Focused domain effect for B2B / custom Draft Orders, invoice emails, and atomic conversion to orders.
    ///
    pub eff DraftOrderStore {
        def listDraftOrders(): List[DraftOrder]
        def findDraftOrder(draftId: Int64): Option[DraftOrder]
        def listDraftItems(draftId: Int64): List[DraftOrderItem]
        def createDraftOrder(customerEmail: String, customerName: String, variantId: Int64, qty: Int32, note: String): Result[String, DraftOrder]
        def sendDraftInvoice(draftId: Int64): Option[DraftOrder]
        def completeDraftOrderAtomic(draftId: Int64, actor: String): Result[DraftOrderError, Order]
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - DraftOrderStore) + OrderStore =
        region rc {
            let draftsRef = Ref.fresh(rc, Nil);
            let draftItemsRef = Ref.fresh(rc, Nil);
            let nextDraftId = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler DraftOrderStore {
                def listDraftOrders(k) = k(Ref.get(draftsRef))
                def findDraftOrder(did, k) = k(List.find(d -> d#id == did, Ref.get(draftsRef)))
                def listDraftItems(did, k) = k(List.filter(i -> i#draftOrderId == did, Ref.get(draftItemsRef)))
                def createDraftOrder(email, name, vid, qty, note, k) = {
                    let did = Ref.get(nextDraftId);
                    Ref.put(did + 1i64, nextDraftId);
                    let unitC = 2200i64;
                    let sub = unitC * Int32.toInt64(Int32.max(1, qty));
                    let ship = if (sub >= 7500i64) 0i64 else 800i64;
                    let d: DraftOrder = {
                        id = did, draftNumber = "D-${did}", customerEmail = email, customerName = name,
                        status = "open", note = note, subtotalCents = sub, shippingCents = ship,
                        totalCents = sub + ship, convertedOrderId = None, createdAt = "2026-01-01"
                    };
                    let it: DraftOrderItem = {
                        id = did, draftOrderId = did, productId = 1i64, variantId = vid,
                        sku = "COF-ETH-01", title = "Catalog Item (Variant #${vid})",
                        unitCents = unitC, quantity = Int32.max(1, qty), lineTotalCents = sub
                    };
                    Ref.transform(xs -> d :: xs, draftsRef);
                    Ref.transform(xs -> it :: xs, draftItemsRef);
                    k(Ok(d))
                }
                def sendDraftInvoice(did, k) = {
                    match List.find(d -> d#id == did, Ref.get(draftsRef)) {
                        case None => k(None)
                        case Some(d) =>
                            let upd = { status = "invoice_sent" | d };
                            Ref.transform(xs -> List.map(x -> if (x#id == did) upd else x, xs), draftsRef);
                            k(Some(upd))
                    }
                }
                def completeDraftOrderAtomic(did, _actor, k) = {
                    match List.find(d -> d#id == did, Ref.get(draftsRef)) {
                        case None => k(Err(DraftOrderError.DraftNotFound(did)))
                        case Some(d) if d#status == "completed" => k(Err(DraftOrderError.AlreadyCompleted))
                        case Some(d) =>
                            let dItems = List.filter(i -> i#draftOrderId == did, Ref.get(draftItemsRef));
                            let lines: List[CartLine] = List.map(di -> {
                                lineId = di#id, variantId = di#variantId, variantTitle = di#title, productId = di#productId,
                                sku = di#sku, slug = "", name = di#title, unitCents = di#unitCents,
                                quantity = di#quantity, stock = 99,
                                modifiersSummary = "", modifierDeltaCents = 0i64,
                                lineTotalCents = di#lineTotalCents
                            }, dItems);
                            let inp: CheckoutInput = {
                                customerEmail = d#customerEmail, shippingName = d#customerName,
                                address = "Custom Invoice", city = "San Francisco", stateRegion = "CA",
                                postalCode = "97209", country = "United States", shippingMethod = "standard",
                                paymentMethod = "card", paymentToken = "tok_visa_ok",
                                idempotencyKey = None, customerNote = d#note
                            };
                            match OrderStore.placeOrderAtomic(
                                None, "draft:${did}", inp, None, None,
                                Domain.defaultStoreSettings(), Domain.defaultShippingRates(7500i64), Nil, lines
                            ) {
                                case Err(PlaceOrderError.InsufficientStock(nm, q)) => k(Err(DraftOrderError.InsufficientStock(nm, q)))
                                case Err(_) => k(Err(DraftOrderError.EmptyDraft))
                                case Ok(ord) =>
                                    Ref.transform(xs -> List.map(x -> if (x#id == did) { status = "completed", convertedOrderId = Some(ord#id) | x } else x, xs), draftsRef);
                                    k(Ok(ord))
                            }
                    }
                }
            }
        }

    pub def runWithDb(
        f: Unit -> a \ ef
    ): a \ (ef - DraftOrderStore) + {Db, DbError, JobQueue, PubSub, Metrics, Random} =
        run {
            f()
        } with handler DraftOrderStore {
            def listDraftOrders(k)                     = k(dbListDraftOrders())
            def findDraftOrder(did, k)                 = k(dbFindDraftOrder(did))
            def listDraftItems(did, k)                 = k(dbListDraftItems(did))
            def createDraftOrder(em, nm, vid, q, n, k) = k(dbCreateDraftOrder(em, nm, vid, q, n))
            def sendDraftInvoice(did, k)               = k(dbSendDraftInvoice(did))
            def completeDraftOrderAtomic(did, act, k)  = k(dbCompleteDraftOrderAtomic(did, act))
        }

    def decodeDraftOrder(r: Row): DraftOrder \ DbError = {
        id = Row.requireInt64("id", r), draftNumber = Row.requireString("draft_number", r),
        customerEmail = Row.requireString("customer_email", r), customerName = Row.requireString("customer_name", r),
        status = Row.requireString("status", r), note = Row.requireString("note", r),
        subtotalCents = Row.requireInt64("subtotal_cents", r), shippingCents = Row.requireInt64("shipping_cents", r),
        totalCents = Row.requireInt64("total_cents", r), convertedOrderId = Row.optionalInt64("converted_order_id", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbListDraftOrders(): List[DraftOrder] \ {Db, DbError} =
        Query.table("draft_orders")
            |> Query.columns("id" :: "draft_number" :: "customer_email" :: "customer_name" :: "status" :: "note" :: "subtotal_cents" :: "shipping_cents" :: "total_cents" :: "converted_order_id" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeDraftOrder)

    def dbFindDraftOrder(draftId: Int64): Option[DraftOrder] \ {Db, DbError} =
        Query.table("draft_orders")
            |> Query.columns("id" :: "draft_number" :: "customer_email" :: "customer_name" :: "status" :: "note" :: "subtotal_cents" :: "shipping_cents" :: "total_cents" :: "converted_order_id" :: "created_at" :: Nil)
            |> Query.whereEq("id", draftId)
            |> Query.fetchOneWith(decodeDraftOrder)

    def dbListDraftItems(draftId: Int64): List[DraftOrderItem] \ {Db, DbError} =
        Query.table("draft_order_items")
            |> Query.columns("id" :: "draft_order_id" :: "product_id" :: "variant_id" :: "sku" :: "title" :: "unit_cents" :: "quantity" :: "line_total_cents" :: Nil)
            |> Query.whereEq("draft_order_id", draftId)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), draftOrderId = Row.requireInt64("draft_order_id", r),
                productId = Row.requireInt64("product_id", r), variantId = Row.requireInt64("variant_id", r),
                sku = Row.requireString("sku", r), title = Row.requireString("title", r),
                unitCents = Row.requireInt64("unit_cents", r), quantity = Row.requireInt("quantity", r),
                lineTotalCents = Row.requireInt64("line_total_cents", r)
            })

    def dbCreateDraftOrder(customerEmail: String, customerName: String, variantId: Int64, qty: Int32, note: String): Result[String, DraftOrder] \ {Db, DbError, Random} =
        Db.transactionResult(() -> {
            let varOpt = Query.tableAs("product_variants", "v")
                |> Query.columns("v.id" :: "v.product_id" :: "v.sku" :: "v.title AS vtitle" :: "p.name AS pname" :: "v.price_cents" :: Nil)
                |> Query.innerJoin("products p", "p.id = v.product_id")
                |> Query.whereEq("v.id", variantId)
                |> Query.fetchOneWith(r -> (
                    Row.requireInt64("id", r), Row.requireInt64("product_id", r),
                    Row.requireString("sku", r), Row.requireString("vtitle", r),
                    Row.requireString("pname", r), Row.requireInt64("price_cents", r)
                ));
            match varOpt {
                case None => Err("Variant #${variantId} not found")
                case Some((vid, pid, sku, vtitle, pname, unitCents)) =>
                    let safeQty = Int32.max(1, qty);
                    let subtotal = unitCents * Int32.toInt64(safeQty);
                    let shipping = if (subtotal >= 7500i64) 0i64 else 800i64;
                    let total = subtotal + shipping;
                    let draftNum = "D-" + String.toUpperCase(Random.tokenHex(3));
                    let did = Insert.table("draft_orders")
                        |> Insert.set("draft_number", draftNum)
                        |> Insert.set("customer_email", String.trim(customerEmail))
                        |> Insert.set("customer_name", String.trim(customerName))
                        |> Insert.set("status", "open")
                        |> Insert.set("note", note)
                        |> Insert.set("subtotal_cents", subtotal)
                        |> Insert.set("shipping_cents", shipping)
                        |> Insert.set("total_cents", total)
                        |> Insert.insertAndGetId;
                    let _ = Insert.table("draft_order_items")
                        |> Insert.set("draft_order_id", did)
                        |> Insert.set("product_id", pid)
                        |> Insert.set("variant_id", vid)
                        |> Insert.set("sku", sku)
                        |> Insert.set("title", "${pname} (${vtitle})")
                        |> Insert.set("unit_cents", unitCents)
                        |> Insert.set("quantity", safeQty)
                        |> Insert.set("line_total_cents", subtotal)
                        |> Insert.execute;
                    match dbFindDraftOrder(did) {
                        case Some(d) => Ok(d)
                        case None    => Err("Failed to load created draft order")
                    }
            }
        })

    def dbSendDraftInvoice(draftId: Int64): Option[DraftOrder] \ {Db, DbError, JobQueue} =
        Db.transaction(() -> {
            match dbFindDraftOrder(draftId) {
                case None => None
                case Some(d) if d#status == "completed" => Some(d)
                case Some(d) =>
                    let _ = Update.table("draft_orders") |> Update.set("status", "invoice_sent") |> Update.whereEq("id", draftId) |> Update.execute;
                    let payload = Json.obj(
                        ("email", Json.str(d#customerEmail)) :: ("customerName", Json.str(d#customerName)) ::
                        ("draftNumber", Json.str(d#draftNumber)) :: ("totalDisplay", Json.str(Money.formatCents(d#totalCents))) :: Nil
                    );
                    let _ = JobQueue.dispatch("draft.invoice_email", payload);
                    Some({ status = "invoice_sent" | d })
            }
        })

    def dbCompleteDraftOrderAtomic(draftId: Int64, actor: String): Result[DraftOrderError, Order] \ {Db, DbError, JobQueue, PubSub, Metrics, Random} = {
        let res = Db.transactionResult(() -> {
            match dbFindDraftOrder(draftId) {
                case None => Err(DraftOrderError.DraftNotFound(draftId))
                case Some(d) if d#status == "completed" => Err(DraftOrderError.AlreadyCompleted)
                case Some(d) =>
                    let items = dbListDraftItems(draftId);
                    if (List.isEmpty(items)) Err(DraftOrderError.EmptyDraft)
                    else {
                        let orderNum = "WE-" + String.toUpperCase(Random.tokenHex(4));
                        let accessToken = Random.tokenHex(16);
                        let cartLines: List[CartLine] = List.map(it -> {
                            lineId = it#id, variantId = it#variantId, variantTitle = it#title, productId = it#productId,
                            sku = it#sku, slug = "", name = it#title, unitCents = it#unitCents,
                            quantity = it#quantity, stock = 0,
                            modifiersSummary = "", modifierDeltaCents = 0i64,
                            lineTotalCents = it#lineTotalCents
                        }, items);
                        match OrderStore.dbReserveAllStock(cartLines, orderNum) {
                            case Some(PlaceOrderError.InsufficientStock(nm, reqQ)) => Err(DraftOrderError.InsufficientStock(nm, reqQ))
                            case Some(_) => Err(DraftOrderError.EmptyDraft)
                            case None =>
                                let userIdOpt = Query.table("users")
                                    |> Query.columns("id" :: Nil)
                                    |> Query.whereRaw("LOWER(email) = LOWER(?)", ToSql.toSql(d#customerEmail) :: Nil)
                                    |> Query.fetchOneWith(Row.requireInt64("id"));
                                let uidSql = match userIdOpt {
                                    case Some(uid) => SqlValue.int64(uid)
                                    case None      => SqlValue.nullVal()
                                };
                                let orderId = Insert.table("orders")
                                    |> Insert.set("order_number", orderNum)
                                    |> Insert.set("user_id", uidSql)
                                    |> Insert.set("customer_email", d#customerEmail)
                                    |> Insert.set("access_token", accessToken)
                                    |> Insert.set("payment_method", "manual")
                                    |> Insert.set("currency_code", "USD")
                                    |> Insert.set("shipping_name", d#customerName)
                                    |> Insert.set("address", "Custom / B2B Draft Order")
                                    |> Insert.set("city", "San Francisco")
                                    |> Insert.set("region", "OR")
                                    |> Insert.set("postal_code", "97209")
                                    |> Insert.set("country", "United States")
                                    |> Insert.set("shipping_method", "standard")
                                    |> Insert.set("subtotal_cents", d#subtotalCents)
                                    |> Insert.set("discount_cents", 0i64)
                                    |> Insert.set("shipping_cents", d#shippingCents)
                                    |> Insert.set("tax_cents", 0i64)
                                    |> Insert.set("gift_card_cents", 0i64)
                                    |> Insert.set("total_cents", d#totalCents)
                                    |> Insert.set("refunded_cents", 0i64)
                                    |> Insert.set("status", "paid")
                                    |> Insert.set("financial_status", "paid")
                                    |> Insert.set("fulfillment_status", "unfulfilled")
                                    |> Insert.set("customer_note", d#note)
                                    |> Insert.set("internal_note", "Converted from ${d#draftNumber}")
                                    |> Insert.insertAndGetId;
                                List.forEach(it -> {
                                    let _ = Insert.table("order_items")
                                        |> Insert.set("order_id", orderId)
                                        |> Insert.set("product_id", it#productId)
                                        |> Insert.set("variant_id", it#variantId)
                                        |> Insert.set("variant_title", it#title)
                                        |> Insert.set("sku", it#sku)
                                        |> Insert.set("product_name", it#title)
                                        |> Insert.set("unit_cents", it#unitCents)
                                        |> Insert.set("quantity", it#quantity)
                                        |> Insert.set("fulfilled_quantity", 0)
                                        |> Insert.set("refunded_quantity", 0)
                                        |> Insert.set("line_total_cents", it#lineTotalCents)
                                        |> Insert.execute;
                                    ()
                                }, items);
                                OrderStore.dbInsertPaymentTx(orderId, "sale", "manual", "draft_${d#draftNumber}", d#totalCents, "USD", "succeeded", "");
                                let _ = Update.table("draft_orders")
                                    |> Update.set("status", "completed")
                                    |> Update.set("converted_order_id", orderId)
                                    |> Update.whereEq("id", draftId)
                                    |> Update.execute;
                                OrderStore.dbLogEvent(orderId, "draft_converted", "Converted from draft order ${d#draftNumber}", actor);
                                let emailPayload = Json.obj(
                                    ("orderId", Json.int64(orderId)) :: ("orderNumber", Json.str(orderNum)) ::
                                    ("email", Json.str(d#customerEmail)) :: ("customerName", Json.str(d#customerName)) ::
                                    ("totalDisplay", Json.str(Money.formatCents(d#totalCents))) :: Nil
                                );
                                let _ = JobQueue.dispatchUnique("order:${orderId}:confirm", "order.confirmation_email", emailPayload);
                                match OrderStore.dbFindOrderById(orderId) {
                                    case Some(o) =>
                                        OrderStore.dbEnqueueWebhooksForTopic("orders/create", Domain.orderToJson(o));
                                        Ok(o)
                                    case None => Err(DraftOrderError.DraftNotFound(draftId))
                                }
                        }
                    }
            }
        });
        match res {
            case Ok(o) =>
                Metrics.inc("shop_orders_placed_total", ("shipping_method", "draft") :: Nil);
                let _ = PubSub.publish("orders.events", "draft.converted:${o#orderNumber}");
                Ok(o)
            case Err(e) => Err(e)
        }
    }

}
