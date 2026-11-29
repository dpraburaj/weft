pub mod Features.Checkout.OrderStore {
    use Features.Checkout.OrderStore
    use Shared.Domain
    use Shared.Domain.{CartLine, CheckoutInput, Order, OrderItem, PlaceOrderError, PromoCode, User}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobQueue
    use weft::Weft.Json
    use weft::Weft.Random
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.ToSql

    ///
    /// High-level persistence & transactional outbox store for orders.
    /// Encapsulates ACID inventory reservation, order creation, cart clearing,
    /// and outbox job dispatch so handlers never touch SQL or `Db` directly.
    ///
    pub eff OrderStore {
        def placeOrderAtomic(
            user: User,
            ownerKey: String,
            input: CheckoutInput,
            promoOpt: Option[PromoCode]
        ): Result[PlaceOrderError, Order]
        def findOrderById(orderId: Int64): Option[Order]
        def listOrderItems(orderId: Int64): List[OrderItem]
        def listOrdersForUser(userId: Int64): List[Order]
        def listAllOrders(): List[Order]
        def updateOrderStatus(orderId: Int64, newStatus: String): Option[Order]
    }

    ///
    /// SQLite/SQL implementation of `OrderStore` backed by `Db` + transactional `JobQueue`.
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - OrderStore) + {Db, DbError, JobQueue, Random} =
        run {
            f()
        } with handler OrderStore {
            def placeOrderAtomic(user, owner, input, promo, k) =
                k(dbPlaceOrderAtomic(user, owner, input, promo))
            def findOrderById(orderId, k) =
                k(dbFindOrderById(orderId))
            def listOrderItems(orderId, k) =
                k(dbListOrderItems(orderId))
            def listOrdersForUser(userId, k) =
                k(dbListOrdersForUser(userId))
            def listAllOrders(k) =
                k(dbListAllOrders())
            def updateOrderStatus(orderId, newStatus, k) =
                k(dbUpdateOrderStatus(orderId, newStatus))
        }

    // --- SQLite Repository Queries & Transactions (Private to OrderStore) ---

    def orderBaseQuery(): Query =
        Query.tableAs("orders", "o")
            |> Query.columns(
                "o.id" :: "o.order_number" :: "o.user_id" :: "u.email AS customer_email" ::
                "o.shipping_name" :: "o.address" :: "o.city" :: "o.postal_code" :: "o.country" ::
                "o.promo_code" :: "o.subtotal_cents" :: "o.discount_cents" :: "o.shipping_cents" ::
                "o.total_cents" :: "o.status" :: "o.created_at" :: Nil
            )
            |> Query.innerJoin("users u", "u.id = o.user_id")

    def decodeOrder(r: Row): Order \ DbError = {
        id            = Row.requireInt64("id", r),
        orderNumber   = Row.requireString("order_number", r),
        userId        = Row.requireInt64("user_id", r),
        customerEmail = Row.requireString("customer_email", r),
        shippingName  = Row.requireString("shipping_name", r),
        address       = Row.requireString("address", r),
        city          = Row.requireString("city", r),
        postalCode    = Row.requireString("postal_code", r),
        country       = Row.requireString("country", r),
        promoCode     = Row.optionalString("promo_code", r),
        subtotalCents = Row.requireInt64("subtotal_cents", r),
        discountCents = Row.requireInt64("discount_cents", r),
        shippingCents = Row.requireInt64("shipping_cents", r),
        totalCents    = Row.requireInt64("total_cents", r),
        status        = Row.requireString("status", r),
        createdAt     = Row.requireString("created_at", r)
    }

    def dbLoadCartLines(ownerKey: String): List[CartLine] \ {Db, DbError} =
        Query.tableAs("cart_items", "c")
            |> Query.columns(
                "c.product_id" :: "p.sku" :: "p.slug" :: "p.name" :: "p.price_cents" :: "c.quantity" :: "p.stock" :: Nil
            )
            |> Query.innerJoin("products p", "p.id = c.product_id")
            |> Query.whereEq("c.owner_key", ownerKey)
            |> Query.orderByAsc("c.updated_at")
            |> Query.orderByAsc("c.product_id")
            |> Query.fetchAllWith(r -> {
                let unit = Row.requireInt64("price_cents", r);
                let qty = Row.requireInt("quantity", r);
                {
                    productId      = Row.requireInt64("product_id", r),
                    sku            = Row.requireString("sku", r),
                    slug           = Row.requireString("slug", r),
                    name           = Row.requireString("name", r),
                    unitCents      = unit,
                    quantity       = qty,
                    stock          = Row.requireInt("stock", r),
                    lineTotalCents = unit * Int32.toInt64(qty)
                }
            })

    def dbReserveAllStock(lines: List[CartLine]): Option[PlaceOrderError] \ {Db, DbError} =
        match lines {
            case Nil => None
            case line :: rest =>
                let affected = Update.table("products")
                    |> Update.setExpr1("stock", "stock - ?", line#quantity)
                    |> Update.whereEq("id", line#productId)
                    |> Update.whereGte("stock", line#quantity)
                    |> Update.execute;
                if (affected == 0)
                    Some(PlaceOrderError.InsufficientStock(line#name, line#quantity))
                else
                    dbReserveAllStock(rest)
        }

    def dbPlaceOrderAtomic(
        user: User,
        ownerKey: String,
        input: CheckoutInput,
        promoOpt: Option[PromoCode]
    ): Result[PlaceOrderError, Order] \ {Db, DbError, JobQueue, Random} =
        Db.transactionResult(() -> dbPlaceOrderBody(user, ownerKey, input, promoOpt))

    def dbPlaceOrderBody(
        user: User,
        ownerKey: String,
        input: CheckoutInput,
        promoOpt: Option[PromoCode]
    ): Result[PlaceOrderError, Order] \ {Db, DbError, JobQueue, Random} = {
        let lines = dbLoadCartLines(ownerKey);
        if (List.isEmpty(lines))
            Err(PlaceOrderError.EmptyCart)
        else {
            match dbReserveAllStock(lines) {
                case Some(stockErr) => Err(stockErr)
                case None =>
                    let summary = Domain.summarizeCart(lines, promoOpt);
                    let orderNum = "WR-" + String.toUpperCase(Random.tokenHex(4));
                    let promoCodeOpt = Option.map(p -> p#code, promoOpt);

                    let orderId = Insert.table("orders")
                        |> Insert.set("order_number", orderNum)
                        |> Insert.set("user_id", user#id)
                        |> Insert.set("shipping_name", input#shippingName)
                        |> Insert.set("address", input#address)
                        |> Insert.set("city", input#city)
                        |> Insert.set("postal_code", input#postalCode)
                        |> Insert.set("country", input#country)
                        |> Insert.set("promo_code", promoCodeOpt)
                        |> Insert.set("subtotal_cents", summary#subtotalCents)
                        |> Insert.set("discount_cents", summary#discountCents)
                        |> Insert.set("shipping_cents", summary#shippingCents)
                        |> Insert.set("total_cents", summary#totalCents)
                        |> Insert.set("status", "paid")
                        |> Insert.insertAndGetId;

                    let itemsBatch = List.foldLeft((acc, line) ->
                        Insert.addRow(
                            ToSql.toSql(orderId) ::
                            ToSql.toSql(line#productId) ::
                            ToSql.toSql(line#sku) ::
                            ToSql.toSql(line#name) ::
                            ToSql.toSql(line#unitCents) ::
                            ToSql.toSql(line#quantity) ::
                            ToSql.toSql(line#lineTotalCents) ::
                            Nil,
                            acc
                        ),
                        Insert.batch(
                            "order_items",
                            "order_id" :: "product_id" :: "sku" :: "product_name" ::
                            "unit_cents" :: "quantity" :: "line_total_cents" :: Nil
                        ),
                        lines
                    );
                    let _ = Insert.execute(itemsBatch);

                    let _ = Delete.table("cart_items")
                        |> Delete.whereEq("owner_key", ownerKey)
                        |> Delete.execute;

                    let payload = Json.obj(
                        ("orderId",      Json.int64(orderId)) ::
                        ("orderNumber",  Json.str(orderNum)) ::
                        ("email",        Json.str(user#email)) ::
                        ("customerName", Json.str(input#shippingName)) ::
                        ("totalDisplay", Json.str(Shared.Money.formatCents(summary#totalCents))) ::
                        Nil
                    );
                    let _ = JobQueue.dispatchUnique("order:${orderId}:confirm", "order.confirmation_email", payload);

                    match dbFindOrderById(orderId) {
                        case Some(order) => Ok(order)
                        case None        => Err(PlaceOrderError.OrderReloadFailed(orderId))
                    }
            }
        }
    }

    def dbFindOrderById(orderId: Int64): Option[Order] \ {Db, DbError} =
        orderBaseQuery()
            |> Query.whereEq("o.id", orderId)
            |> Query.fetchOneWith(decodeOrder)

    def dbListOrderItems(orderId: Int64): List[OrderItem] \ {Db, DbError} =
        Query.table("order_items")
            |> Query.columns(
                "id" :: "order_id" :: "product_id" :: "sku" :: "product_name" ::
                "unit_cents" :: "quantity" :: "line_total_cents" :: Nil
            )
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id             = Row.requireInt64("id", r),
                orderId        = Row.requireInt64("order_id", r),
                productId      = Row.requireInt64("product_id", r),
                sku            = Row.requireString("sku", r),
                productName    = Row.requireString("product_name", r),
                unitCents      = Row.requireInt64("unit_cents", r),
                quantity       = Row.requireInt("quantity", r),
                lineTotalCents = Row.requireInt64("line_total_cents", r)
            })

    def dbListOrdersForUser(userId: Int64): List[Order] \ {Db, DbError} =
        orderBaseQuery()
            |> Query.whereEq("o.user_id", userId)
            |> Query.orderByDesc("o.id")
            |> Query.fetchAllWith(decodeOrder)

    def dbListAllOrders(): List[Order] \ {Db, DbError} =
        orderBaseQuery()
            |> Query.orderByDesc("o.id")
            |> Query.fetchAllWith(decodeOrder)

    def dbUpdateOrderStatus(orderId: Int64, newStatus: String): Option[Order] \ {Db, DbError, JobQueue} =
        Db.transaction(() -> {
            match dbFindOrderById(orderId) {
                case None => None
                case Some(order) =>
                    let _ = Update.table("orders")
                        |> Update.set("status", newStatus)
                        |> Update.whereEq("id", orderId)
                        |> Update.execute;
                    let payload = Json.obj(
                        ("orderId",      Json.int64(orderId)) ::
                        ("orderNumber",  Json.str(order#orderNumber)) ::
                        ("email",        Json.str(order#customerEmail)) ::
                        ("customerName", Json.str(order#shippingName)) ::
                        ("status",       Json.str(newStatus)) ::
                        Nil
                    );
                    let _ = JobQueue.dispatch("order.status_email", payload);
                    Some({ status = newStatus | order })
            }
        })

}
