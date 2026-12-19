pub mod Shared.CoreSchemaTableCodecs {
    use weft::Weft.Sql.Schema
    use weft::Weft.Sql.Schema.{ColumnDef, TableDef}

    // Declarative Schema.TableDef definitions for the 15 core SQLite tables
    // verified alongside typed TableCodecs via `DbTest.assertSchemaStrict`.

    def id(name: String): ColumnDef       = Schema.idCol(name)
    def text(name: String): ColumnDef     = Schema.textCol(name) |> Schema.notNull
    def textOpt(name: String): ColumnDef  = Schema.textCol(name)
    def int(name: String): ColumnDef      = Schema.intCol(name) |> Schema.notNull
    def int64(name: String): ColumnDef    = Schema.bigIntCol(name) |> Schema.notNull
    def int64Opt(name: String): ColumnDef = Schema.bigIntCol(name)

    pub def allTableDefs(): List[TableDef] =
        List.flatten(
            catalogAndInventoryTableDefs() ::
            cartAndOrderTableDefs() ::
            draftAndOpsTableDefs() ::
            Nil
        )

    def catalogAndInventoryTableDefs(): List[TableDef] = {
        let productsTable =
            Schema.createTable("products")
                |> Schema.column(id("id"))
                |> Schema.column(text("sku"))
                |> Schema.column(text("slug"))
                |> Schema.column(text("name"))
                |> Schema.column(text("category"))
                |> Schema.column(text("vendor"))
                |> Schema.column(text("status"))
                |> Schema.column(text("tags"))
                |> Schema.column(text("description"))
                |> Schema.column(text("meta_title"))
                |> Schema.column(text("meta_description"))
                |> Schema.column(int64("price_cents"))
                |> Schema.column(int64Opt("compare_at_price_cents"))
                |> Schema.column(int("stock"))
                |> Schema.column(textOpt("image_mime"))
                |> Schema.column(textOpt("image_key"))
                |> Schema.column(text("product_type"))
                |> Schema.column(text("tax_class"))
                |> Schema.column(int("allow_backorders"))
                |> Schema.column(int("min_sale_qty"))
                |> Schema.column(int("max_sale_qty"))
                |> Schema.column(text("created_at"))
                |> Schema.column(text("updated_at"));

        let collProductsTable =
            Schema.createTable("collection_products")
                |> Schema.column(int64("collection_id"))
                |> Schema.column(int64("product_id"));

        let reviewsTable =
            Schema.createTable("product_reviews")
                |> Schema.column(id("id"))
                |> Schema.column(int64("product_id"))
                |> Schema.column(int64Opt("user_id"))
                |> Schema.column(text("author_name"))
                |> Schema.column(int("rating"))
                |> Schema.column(text("title"))
                |> Schema.column(text("body"))
                |> Schema.column(int("verified_buyer"))
                |> Schema.column(text("status"))
                |> Schema.column(text("created_at"));

        let wishlistTable =
            Schema.createTable("wishlist_items")
                |> Schema.column(int64("user_id"))
                |> Schema.column(int64("product_id"))
                |> Schema.column(text("created_at"));

        let invLocTable =
            Schema.createTable("inventory_locations")
                |> Schema.column(id("id"))
                |> Schema.column(text("name"))
                |> Schema.column(text("city"))
                |> Schema.column(text("country"))
                |> Schema.column(int("is_default"));

        let invAdjTable =
            Schema.createTable("inventory_adjustments")
                |> Schema.column(id("id"))
                |> Schema.column(int64("variant_id"))
                |> Schema.column(text("location_name"))
                |> Schema.column(int("delta"))
                |> Schema.column(int("new_qty"))
                |> Schema.column(text("reason"))
                |> Schema.column(text("note"))
                |> Schema.column(text("created_at"));

        productsTable ::
        collProductsTable ::
        reviewsTable ::
        wishlistTable ::
        invLocTable ::
        invAdjTable ::
        Nil
    }

    def cartAndOrderTableDefs(): List[TableDef] = {
        let addressesTable =
            Schema.createTable("customer_addresses")
                |> Schema.column(id("id"))
                |> Schema.column(int64("user_id"))
                |> Schema.column(text("label"))
                |> Schema.column(text("shipping_name"))
                |> Schema.column(text("address"))
                |> Schema.column(text("city"))
                |> Schema.column(text("region"))
                |> Schema.column(text("postal_code"))
                |> Schema.column(text("country"))
                |> Schema.column(int("is_default"));

        let cartItemsTable =
            Schema.createTable("cart_items")
                |> Schema.column(text("owner_key"))
                |> Schema.column(int64("variant_id"))
                |> Schema.column(int64("product_id"))
                |> Schema.column(int("quantity"))
                |> Schema.column(text("updated_at"));

        let ordersTable =
            Schema.createTable("orders")
                |> Schema.column(id("id"))
                |> Schema.column(text("order_number"))
                |> Schema.column(int64Opt("user_id"))
                |> Schema.column(text("customer_email"))
                |> Schema.column(text("access_token"))
                |> Schema.column(textOpt("idempotency_key"))
                |> Schema.column(text("payment_method"))
                |> Schema.column(text("currency_code"))
                |> Schema.column(int64("exchange_rate_bps"))
                |> Schema.column(text("shipping_name"))
                |> Schema.column(text("address"))
                |> Schema.column(text("city"))
                |> Schema.column(text("region"))
                |> Schema.column(text("postal_code"))
                |> Schema.column(text("country"))
                |> Schema.column(text("billing_name"))
                |> Schema.column(text("billing_address"))
                |> Schema.column(text("billing_city"))
                |> Schema.column(text("billing_region"))
                |> Schema.column(text("billing_postal_code"))
                |> Schema.column(text("billing_country"))
                |> Schema.column(text("shipping_method"))
                |> Schema.column(textOpt("promo_code"))
                |> Schema.column(textOpt("gift_card_code"))
                |> Schema.column(int64("subtotal_cents"))
                |> Schema.column(int64("discount_cents"))
                |> Schema.column(int64("shipping_cents"))
                |> Schema.column(int64("tax_cents"))
                |> Schema.column(int64("gift_card_cents"))
                |> Schema.column(int64("total_cents"))
                |> Schema.column(int64("refunded_cents"))
                |> Schema.column(text("status"))
                |> Schema.column(text("financial_status"))
                |> Schema.column(text("fulfillment_status"))
                |> Schema.column(text("customer_note"))
                |> Schema.column(text("internal_note"))
                |> Schema.column(text("created_at"));

        let orderItemsTable =
            Schema.createTable("order_items")
                |> Schema.column(id("id"))
                |> Schema.column(int64("order_id"))
                |> Schema.column(int64("product_id"))
                |> Schema.column(int64("variant_id"))
                |> Schema.column(text("variant_title"))
                |> Schema.column(text("sku"))
                |> Schema.column(text("product_name"))
                |> Schema.column(int64("unit_cents"))
                |> Schema.column(int("quantity"))
                |> Schema.column(int("fulfilled_quantity"))
                |> Schema.column(int("refunded_quantity"))
                |> Schema.column(int64("line_total_cents"))
                |> Schema.column(text("modifiers_summary"))
                |> Schema.column(int64("modifier_delta_cents"));

        let orderEventsTable =
            Schema.createTable("order_events")
                |> Schema.column(id("id"))
                |> Schema.column(int64("order_id"))
                |> Schema.column(text("event_type"))
                |> Schema.column(text("message"))
                |> Schema.column(text("actor"))
                |> Schema.column(int("visible_to_customer"))
                |> Schema.column(text("created_at"));

        addressesTable ::
        cartItemsTable ::
        ordersTable ::
        orderItemsTable ::
        orderEventsTable ::
        Nil
    }

    def draftAndOpsTableDefs(): List[TableDef] = {
        let draftOrdersTable =
            Schema.createTable("draft_orders")
                |> Schema.column(id("id"))
                |> Schema.column(text("draft_number"))
                |> Schema.column(text("customer_email"))
                |> Schema.column(text("customer_name"))
                |> Schema.column(text("status"))
                |> Schema.column(text("note"))
                |> Schema.column(int64("subtotal_cents"))
                |> Schema.column(int64("shipping_cents"))
                |> Schema.column(int64("total_cents"))
                |> Schema.column(int64Opt("converted_order_id"))
                |> Schema.column(text("created_at"));

        let draftOrderItemsTable =
            Schema.createTable("draft_order_items")
                |> Schema.column(id("id"))
                |> Schema.column(int64("draft_order_id"))
                |> Schema.column(int64("product_id"))
                |> Schema.column(int64("variant_id"))
                |> Schema.column(text("sku"))
                |> Schema.column(text("title"))
                |> Schema.column(int64("unit_cents"))
                |> Schema.column(int("quantity"))
                |> Schema.column(int64("line_total_cents"));

        let settingsTable =
            Schema.createTable("store_settings")
                |> Schema.column(id("id"))
                |> Schema.column(text("store_name"))
                |> Schema.column(text("tagline"))
                |> Schema.column(text("announcement_text"))
                |> Schema.column(int64("free_ship_threshold_cents"))
                |> Schema.column(text("support_email"))
                |> Schema.column(text("store_address"))
                |> Schema.column(text("currency_code"))
                |> Schema.column(text("currency_symbol"))
                |> Schema.column(text("hero_kicker"))
                |> Schema.column(text("hero_title"))
                |> Schema.column(text("hero_subtitle"))
                |> Schema.column(text("accent_color"))
                |> Schema.column(text("payment_mode"))
                |> Schema.column(int("guest_checkout_enabled"));

        let whDeliveriesTable =
            Schema.createTable("webhook_deliveries")
                |> Schema.column(id("id"))
                |> Schema.column(int64("subscription_id"))
                |> Schema.column(text("topic"))
                |> Schema.column(text("target_url"))
                |> Schema.column(int("status_code"))
                |> Schema.column(int("success"))
                |> Schema.column(int64("duration_ms"))
                |> Schema.column(text("payload_preview"))
                |> Schema.column(text("created_at"));

        draftOrdersTable ::
        draftOrderItemsTable ::
        settingsTable ::
        whDeliveriesTable ::
        Nil
    }
}
