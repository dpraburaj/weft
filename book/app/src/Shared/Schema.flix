pub mod Shared.Schema {
    use Shared.Domain.{Order, Product, User}
    use weft::Weft.Migration
    use weft::Weft.Sql.Dialect
    use weft::Weft.Sql.Schema
    use weft::Weft.Sql.Schema.{IndexDef, TableDef}
    use weft::Weft.Sql.TableCodec

    // ANCHOR: table_codecs
    pub def productsTable(): TableCodec[Product] =
        TableCodec.make("products", id -> slug -> title -> price -> stock -> active -> {
            id = id, slug = slug, title = title, priceCents = price, stock = stock, active = active
        })
            |> TableCodec.id64("id", p -> p#id)
            |> TableCodec.textField("slug", p -> p#slug)
            |> TableCodec.textField("title", p -> p#title)
            |> TableCodec.int64Field("price_cents", p -> p#priceCents)
            |> TableCodec.intField("stock", p -> p#stock)
            |> TableCodec.boolField("active", p -> p#active)
            |> TableCodec.finish
            |> TableCodec.withUnique(None, "slug" :: Nil)

    pub def usersTable(): TableCodec[User] =
        TableCodec.make("users", id -> email -> name -> pwHash -> role -> {
            id = id, email = email, name = name, passwordHash = pwHash, role = role
        })
            |> TableCodec.id64("id", u -> u#id)
            |> TableCodec.textField("email", u -> u#email)
            |> TableCodec.textField("name", u -> u#name)
            |> TableCodec.textField("password_hash", u -> u#passwordHash)
            |> TableCodec.textField("role", u -> u#role)
            |> TableCodec.finish
            |> TableCodec.withUnique(None, "email" :: Nil)

    pub def ordersTable(): TableCodec[Order] =
        TableCodec.make("orders", id -> num -> email -> pid -> qty -> sub -> disc -> tot -> fin -> ful -> gw -> trk -> idem -> {
            id                = id,
            orderNumber       = num,
            customerEmail     = email,
            productId         = pid,
            quantity          = qty,
            subtotalCents     = sub,
            discountCents     = disc,
            totalCents        = tot,
            financialStatus   = fin,
            fulfillmentStatus = ful,
            gatewayRef        = gw,
            trackingNumber    = trk,
            idempotencyKey    = idem
        })
            |> TableCodec.id64("id", o -> o#id)
            |> TableCodec.textField("order_number", o -> o#orderNumber)
            |> TableCodec.textField("customer_email", o -> o#customerEmail)
            |> TableCodec.int64Field("product_id", o -> o#productId)
            |> TableCodec.intField("quantity", o -> o#quantity)
            |> TableCodec.int64Field("subtotal_cents", o -> o#subtotalCents)
            |> TableCodec.int64Field("discount_cents", o -> o#discountCents)
            |> TableCodec.int64Field("total_cents", o -> o#totalCents)
            |> TableCodec.textField("financial_status", o -> o#financialStatus)
            |> TableCodec.textField("fulfillment_status", o -> o#fulfillmentStatus)
            |> TableCodec.textField("gateway_ref", o -> o#gatewayRef)
            |> TableCodec.textField("tracking_number", o -> o#trackingNumber)
            |> TableCodec.textField("idempotency_key", o -> o#idempotencyKey)
            |> TableCodec.finish
            |> TableCodec.withUnique(None, "order_number" :: Nil)
            |> TableCodec.withIndex("idx_orders_idem", "idempotency_key" :: Nil)

    pub def allTableSpecs(): List[(TableDef, List[IndexDef])] =
        TableCodec.toTableSpec(productsTable()) ::
        TableCodec.toTableSpec(usersTable()) ::
        TableCodec.toTableSpec(ordersTable()) ::
        Nil

    pub def allTableDefs(): List[TableDef] =
        List.map(fst, allTableSpecs())

    pub def migrations(dialect: Dialect): List[Migration] = {
        let specs = allTableSpecs();
        Schema.toMigration(1, "init_shop_schema", dialect, List.map(fst, specs), List.flatMap(snd, specs)) :: Nil
    }
    // ANCHOR_END: table_codecs
}
