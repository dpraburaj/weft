pub mod Shared.Schema {
    use Shared.Domain.{Order, Product, User}
    use weft::Weft.Migration
    use weft::Weft.Sql.Dialect
    use weft::Weft.Sql.Schema
    use weft::Weft.Sql.Schema.TableDef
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

    pub def allTableDefs(): List[TableDef] =
        (TableCodec.toTableDef(productsTable()) |> Schema.uniqueCols(None, "slug" :: Nil)) ::
        (TableCodec.toTableDef(usersTable()) |> Schema.uniqueCols(None, "email" :: Nil)) ::
        (TableCodec.toTableDef(ordersTable()) |> Schema.uniqueCols(None, "order_number" :: Nil)) ::
        Nil

    pub def migrations(dialect: Dialect): List[Migration] = {
        let ordIdx = Schema.createIndex("idx_orders_idem", "orders", "idempotency_key" :: Nil)
            |> Schema.indexIfNotExists;
        Schema.toMigration(1, "init_shop_schema", dialect, allTableDefs(), ordIdx :: Nil) :: Nil
    }
    // ANCHOR_END: table_codecs
}
