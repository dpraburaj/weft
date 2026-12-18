pub mod Shared.CoreSchemaTableCodecs {
    use weft::Weft.Sql.TableCodec
    use weft::Weft.Sql.TableCodec.TableMeta

    // Remaining 15 core SQLite TableCodecs so ALL 58 live SQLite tables are strictly verified.

    pub def allMetas(): List[TableMeta] =
        List.flatten(
            catalogAndInventoryMetas() ::
            cartAndOrderMetas() ::
            draftAndOpsMetas() ::
            Nil
        )

    def catalogAndInventoryMetas(): List[TableMeta] = {
        let productsCodec: TableCodec[Unit] =
            TableCodec.make("products", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.textField("sku", _ -> "")
                |> TableCodec.textField("slug", _ -> "")
                |> TableCodec.textField("name", _ -> "")
                |> TableCodec.textField("category", _ -> "")
                |> TableCodec.textField("vendor", _ -> "")
                |> TableCodec.textField("status", _ -> "")
                |> TableCodec.textField("tags", _ -> "")
                |> TableCodec.textField("description", _ -> "")
                |> TableCodec.textField("meta_title", _ -> "")
                |> TableCodec.textField("meta_description", _ -> "")
                |> TableCodec.int64Field("price_cents", _ -> 0i64)
                |> TableCodec.nullableInt64Field("compare_at_price_cents", _ -> None)
                |> TableCodec.intField("stock", _ -> 0)
                |> TableCodec.nullableTextField("image_mime", _ -> None)
                |> TableCodec.nullableTextField("image_key", _ -> None)
                |> TableCodec.textField("product_type", _ -> "")
                |> TableCodec.textField("tax_class", _ -> "")
                |> TableCodec.intField("allow_backorders", _ -> 0)
                |> TableCodec.intField("min_sale_qty", _ -> 1)
                |> TableCodec.intField("max_sale_qty", _ -> 99)
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.textField("updated_at", _ -> "")
                |> TableCodec.finish;

        let collProductsCodec: TableCodec[Unit] =
            TableCodec.make("collection_products", _ -> _ -> ())
                |> TableCodec.int64Field("collection_id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.finish;

        let reviewsCodec: TableCodec[Unit] =
            TableCodec.make("product_reviews", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.nullableInt64Field("user_id", _ -> None)
                |> TableCodec.textField("author_name", _ -> "")
                |> TableCodec.intField("rating", _ -> 5)
                |> TableCodec.textField("title", _ -> "")
                |> TableCodec.textField("body", _ -> "")
                |> TableCodec.intField("verified_buyer", _ -> 0)
                |> TableCodec.textField("status", _ -> "")
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        let wishlistCodec: TableCodec[Unit] =
            TableCodec.make("wishlist_items", _ -> _ -> _ -> ())
                |> TableCodec.int64Field("user_id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        let invLocCodec: TableCodec[Unit] =
            TableCodec.make("inventory_locations", _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.textField("name", _ -> "")
                |> TableCodec.textField("city", _ -> "")
                |> TableCodec.textField("country", _ -> "")
                |> TableCodec.intField("is_default", _ -> 0)
                |> TableCodec.finish;

        let invAdjCodec: TableCodec[Unit] =
            TableCodec.make("inventory_adjustments", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("variant_id", _ -> 0i64)
                |> TableCodec.textField("location_name", _ -> "")
                |> TableCodec.intField("delta", _ -> 0)
                |> TableCodec.intField("new_qty", _ -> 0)
                |> TableCodec.textField("reason", _ -> "")
                |> TableCodec.textField("note", _ -> "")
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        TableCodec.meta(productsCodec) ::
        TableCodec.meta(collProductsCodec) ::
        TableCodec.meta(reviewsCodec) ::
        TableCodec.meta(wishlistCodec) ::
        TableCodec.meta(invLocCodec) ::
        TableCodec.meta(invAdjCodec) ::
        Nil
    }

    def cartAndOrderMetas(): List[TableMeta] = {
        let addressesCodec: TableCodec[Unit] =
            TableCodec.make("customer_addresses", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("user_id", _ -> 0i64)
                |> TableCodec.textField("label", _ -> "")
                |> TableCodec.textField("shipping_name", _ -> "")
                |> TableCodec.textField("address", _ -> "")
                |> TableCodec.textField("city", _ -> "")
                |> TableCodec.textField("region", _ -> "")
                |> TableCodec.textField("postal_code", _ -> "")
                |> TableCodec.textField("country", _ -> "")
                |> TableCodec.intField("is_default", _ -> 0)
                |> TableCodec.finish;

        let cartItemsCodec: TableCodec[Unit] =
            TableCodec.make("cart_items", _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.textField("owner_key", _ -> "")
                |> TableCodec.int64Field("variant_id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.intField("quantity", _ -> 1)
                |> TableCodec.textField("updated_at", _ -> "")
                |> TableCodec.finish;

        let ordersCodec: TableCodec[Unit] =
            TableCodec.make("orders", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.textField("order_number", _ -> "")
                |> TableCodec.nullableInt64Field("user_id", _ -> None)
                |> TableCodec.textField("customer_email", _ -> "")
                |> TableCodec.textField("access_token", _ -> "")
                |> TableCodec.nullableTextField("idempotency_key", _ -> None)
                |> TableCodec.textField("payment_method", _ -> "")
                |> TableCodec.textField("currency_code", _ -> "")
                |> TableCodec.int64Field("exchange_rate_bps", _ -> 10000i64)
                |> TableCodec.textField("shipping_name", _ -> "")
                |> TableCodec.textField("address", _ -> "")
                |> TableCodec.textField("city", _ -> "")
                |> TableCodec.textField("region", _ -> "")
                |> TableCodec.textField("postal_code", _ -> "")
                |> TableCodec.textField("country", _ -> "")
                |> TableCodec.textField("billing_name", _ -> "")
                |> TableCodec.textField("billing_address", _ -> "")
                |> TableCodec.textField("billing_city", _ -> "")
                |> TableCodec.textField("billing_region", _ -> "")
                |> TableCodec.textField("billing_postal_code", _ -> "")
                |> TableCodec.textField("billing_country", _ -> "")
                |> TableCodec.textField("shipping_method", _ -> "")
                |> TableCodec.nullableTextField("promo_code", _ -> None)
                |> TableCodec.nullableTextField("gift_card_code", _ -> None)
                |> TableCodec.int64Field("subtotal_cents", _ -> 0i64)
                |> TableCodec.int64Field("discount_cents", _ -> 0i64)
                |> TableCodec.int64Field("shipping_cents", _ -> 0i64)
                |> TableCodec.int64Field("tax_cents", _ -> 0i64)
                |> TableCodec.int64Field("gift_card_cents", _ -> 0i64)
                |> TableCodec.int64Field("total_cents", _ -> 0i64)
                |> TableCodec.int64Field("refunded_cents", _ -> 0i64)
                |> TableCodec.textField("status", _ -> "")
                |> TableCodec.textField("financial_status", _ -> "")
                |> TableCodec.textField("fulfillment_status", _ -> "")
                |> TableCodec.textField("customer_note", _ -> "")
                |> TableCodec.textField("internal_note", _ -> "")
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        let orderItemsCodec: TableCodec[Unit] =
            TableCodec.make("order_items", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("order_id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.int64Field("variant_id", _ -> 0i64)
                |> TableCodec.textField("variant_title", _ -> "")
                |> TableCodec.textField("sku", _ -> "")
                |> TableCodec.textField("product_name", _ -> "")
                |> TableCodec.int64Field("unit_cents", _ -> 0i64)
                |> TableCodec.intField("quantity", _ -> 1)
                |> TableCodec.intField("fulfilled_quantity", _ -> 0)
                |> TableCodec.intField("refunded_quantity", _ -> 0)
                |> TableCodec.int64Field("line_total_cents", _ -> 0i64)
                |> TableCodec.textField("modifiers_summary", _ -> "")
                |> TableCodec.int64Field("modifier_delta_cents", _ -> 0i64)
                |> TableCodec.finish;

        let orderEventsCodec: TableCodec[Unit] =
            TableCodec.make("order_events", _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("order_id", _ -> 0i64)
                |> TableCodec.textField("event_type", _ -> "")
                |> TableCodec.textField("message", _ -> "")
                |> TableCodec.textField("actor", _ -> "")
                |> TableCodec.intField("visible_to_customer", _ -> 0)
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        TableCodec.meta(addressesCodec) ::
        TableCodec.meta(cartItemsCodec) ::
        TableCodec.meta(ordersCodec) ::
        TableCodec.meta(orderItemsCodec) ::
        TableCodec.meta(orderEventsCodec) ::
        Nil
    }

    def draftAndOpsMetas(): List[TableMeta] = {
        let draftOrdersCodec: TableCodec[Unit] =
            TableCodec.make("draft_orders", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.textField("draft_number", _ -> "")
                |> TableCodec.textField("customer_email", _ -> "")
                |> TableCodec.textField("customer_name", _ -> "")
                |> TableCodec.textField("status", _ -> "")
                |> TableCodec.textField("note", _ -> "")
                |> TableCodec.int64Field("subtotal_cents", _ -> 0i64)
                |> TableCodec.int64Field("shipping_cents", _ -> 0i64)
                |> TableCodec.int64Field("total_cents", _ -> 0i64)
                |> TableCodec.nullableInt64Field("converted_order_id", _ -> None)
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        let draftOrderItemsCodec: TableCodec[Unit] =
            TableCodec.make("draft_order_items", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("draft_order_id", _ -> 0i64)
                |> TableCodec.int64Field("product_id", _ -> 0i64)
                |> TableCodec.int64Field("variant_id", _ -> 0i64)
                |> TableCodec.textField("sku", _ -> "")
                |> TableCodec.textField("title", _ -> "")
                |> TableCodec.int64Field("unit_cents", _ -> 0i64)
                |> TableCodec.intField("quantity", _ -> 1)
                |> TableCodec.int64Field("line_total_cents", _ -> 0i64)
                |> TableCodec.finish;

        let settingsCodec: TableCodec[Unit] =
            TableCodec.make("store_settings", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 1i64)
                |> TableCodec.textField("store_name", _ -> "")
                |> TableCodec.textField("tagline", _ -> "")
                |> TableCodec.textField("announcement_text", _ -> "")
                |> TableCodec.int64Field("free_ship_threshold_cents", _ -> 0i64)
                |> TableCodec.textField("support_email", _ -> "")
                |> TableCodec.textField("store_address", _ -> "")
                |> TableCodec.textField("currency_code", _ -> "")
                |> TableCodec.textField("currency_symbol", _ -> "")
                |> TableCodec.textField("hero_kicker", _ -> "")
                |> TableCodec.textField("hero_title", _ -> "")
                |> TableCodec.textField("hero_subtitle", _ -> "")
                |> TableCodec.textField("accent_color", _ -> "")
                |> TableCodec.textField("payment_mode", _ -> "")
                |> TableCodec.intField("guest_checkout_enabled", _ -> 1)
                |> TableCodec.finish;

        let whDeliveriesCodec: TableCodec[Unit] =
            TableCodec.make("webhook_deliveries", _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> _ -> ())
                |> TableCodec.id64("id", _ -> 0i64)
                |> TableCodec.int64Field("subscription_id", _ -> 0i64)
                |> TableCodec.textField("topic", _ -> "")
                |> TableCodec.textField("target_url", _ -> "")
                |> TableCodec.intField("status_code", _ -> 0)
                |> TableCodec.intField("success", _ -> 0)
                |> TableCodec.int64Field("duration_ms", _ -> 0i64)
                |> TableCodec.textField("payload_preview", _ -> "")
                |> TableCodec.textField("created_at", _ -> "")
                |> TableCodec.finish;

        TableCodec.meta(draftOrdersCodec) ::
        TableCodec.meta(draftOrderItemsCodec) ::
        TableCodec.meta(settingsCodec) ::
        TableCodec.meta(whDeliveriesCodec) ::
        Nil
    }
}
