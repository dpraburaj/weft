pub mod Shared.TableCodecs {
    use weft::Weft.Sql.Schema.TableDef
    use weft::Weft.Sql.TableCodec

    // =========================================================================
    // Single-Definition TableCodecs for Live SQLite Schema Drift Verification
    // =========================================================================

    type alias CategoryRow = {
        id          = Int64,
        slug        = String,
        name        = String,
        description = String,
        position    = Int32,
        parentId    = Option[Int64]
    }

    type alias ShippingRateRow = {
        id            = Int64,
        code          = String,
        name          = String,
        description   = String,
        priceCents    = Int64,
        freeOverCents = Option[Int64],
        active        = Int32,
        position      = Int32
    }

    type alias TaxRuleRow = {
        id          = Int64,
        country     = String,
        stateRegion = String,
        name        = String,
        rateBps     = Int64,
        active      = Int32
    }

    type alias PaymentTxRow = {
        id           = Int64,
        orderId      = Int64,
        kind         = String,
        gateway      = String,
        gatewayRef   = String,
        amountCents  = Int64,
        currencyCode = String,
        status       = String,
        errorMessage = String,
        createdAt    = String
    }

    type alias ReturnReqRow = {
        id             = Int64,
        orderId        = Int64,
        customerEmail  = String,
        reason         = String,
        status         = String,
        refundCents    = Int64,
        restock        = Int32,
        resolutionNote = String,
        createdAt      = String
    }

    type alias PasswordResetRow = {
        id          = Int64,
        userId      = Int64,
        tokenHash   = String,
        expiresAtMs = Int64,
        used        = Int32,
        createdAt   = String
    }

    type alias ProductImageRow = {
        id        = Int64,
        productId = Int64,
        imageKey  = String,
        mime      = String,
        altText   = String,
        position  = Int32
    }

    type alias AuditLogRow = {
        id        = Int64,
        actor     = String,
        action    = String,
        resource  = String,
        detail    = String,
        createdAt = String
    }

    type alias PromoRow = {
        code             = String,
        kind             = String,
        valueCents       = Int64,
        percentOff       = Int32,
        freeShip         = Int32,
        minSubtotalCents = Int64,
        usageLimit       = Option[Int32],
        usageCount       = Int32,
        expiresAt        = Option[String],
        automatic        = Int32,
        active           = Int32,
        description      = String
    }

    type alias UserRow = {
        id              = Int64,
        email           = String,
        name            = String,
        passwordHash    = String,
        role            = String,
        phone           = String,
        tags            = String,
        marketingOptIn  = Int32,
        notes           = String,
        createdAt       = String,
        customerGroupId = Int64,
        adminRoleCode   = String
    }

    type alias VariantRow = {
        id                  = Int64,
        productId           = Int64,
        title               = String,
        sku                 = String,
        option1             = String,
        option2             = String,
        priceCents          = Int64,
        compareAtPriceCents = Option[Int64],
        costCents           = Int64,
        stock               = Int32,
        committed           = Int32,
        trackInventory      = Int32,
        weightGrams         = Int32,
        position            = Int32
    }

    type alias CollectionRow = {
        id             = Int64,
        handle         = String,
        title          = String,
        description    = String,
        collectionType = String,
        ruleField      = Option[String],
        ruleValue      = Option[String]
    }

    type alias GiftCardRow = {
        id             = Int64,
        code           = String,
        initialCents   = Int64,
        balanceCents   = Int64,
        recipientEmail = String,
        note           = String,
        active         = Int32,
        createdAt      = String
    }

    type alias FulfillmentRow = {
        id             = Int64,
        orderId        = Int64,
        carrier        = String,
        trackingNumber = String,
        status         = String,
        itemCount      = Int32,
        createdAt      = String
    }

    type alias RefundRow = {
        id          = Int64,
        orderId     = Int64,
        amountCents = Int64,
        restockType = String,
        reason      = String,
        createdAt   = String
    }

    type alias WebhookRow = {
        id        = Int64,
        topic     = String,
        targetUrl = String,
        secret    = String,
        active    = Int32,
        createdAt = String
    }

    type alias CmsPageRow = {
        id        = Int64,
        handle    = String,
        title     = String,
        body      = String,
        published = Int32,
        updatedAt = String
    }

    pub def allTableDefs(): List[TableDef] =
        List.flatten(
            coreTableDefs() ::
            catalogTableDefs() ::
            commerceTableDefs() ::
            Shared.CoreSchemaTableCodecs.allTableDefs() ::
            Shared.CommerceTableCodecs.allTableDefs() ::
            Shared.StorefrontTableCodecs.allTableDefs() ::
            Nil
        )

    pub def coreTableDefs(): List[TableDef] = {
        let categoriesCodec: TableCodec[CategoryRow] =
            TableCodec.make("categories", id -> slug -> name -> desc -> pos -> pid -> {
                id = id, slug = slug, name = name, description = desc, position = pos, parentId = pid
            })
                |> TableCodec.id64("id", c -> c#id)
                |> TableCodec.textField("slug", c -> c#slug)
                |> TableCodec.textField("name", c -> c#name)
                |> TableCodec.textField("description", c -> c#description)
                |> TableCodec.intField("position", c -> c#position)
                |> TableCodec.nullableInt64Field("parent_id", c -> c#parentId)
                |> TableCodec.finish;

        let shippingCodec: TableCodec[ShippingRateRow] =
            TableCodec.make("shipping_rates", id -> code -> name -> desc -> price -> freeOver -> act -> pos -> {
                id = id, code = code, name = name, description = desc, priceCents = price,
                freeOverCents = freeOver, active = act, position = pos
            })
                |> TableCodec.id64("id", s -> s#id)
                |> TableCodec.textField("code", s -> s#code)
                |> TableCodec.textField("name", s -> s#name)
                |> TableCodec.textField("description", s -> s#description)
                |> TableCodec.int64Field("price_cents", s -> s#priceCents)
                |> TableCodec.nullableInt64Field("free_over_cents", s -> s#freeOverCents)
                |> TableCodec.intField("active", s -> s#active)
                |> TableCodec.intField("position", s -> s#position)
                |> TableCodec.finish;

        let taxCodec: TableCodec[TaxRuleRow] =
            TableCodec.make("tax_rules", id -> c -> r -> n -> bps -> act -> {
                id = id, country = c, stateRegion = r, name = n, rateBps = bps, active = act
            })
                |> TableCodec.id64("id", t -> t#id)
                |> TableCodec.textField("country", t -> t#country)
                |> TableCodec.textField("region", t -> t#stateRegion)
                |> TableCodec.textField("name", t -> t#name)
                |> TableCodec.int64Field("rate_bps", t -> t#rateBps)
                |> TableCodec.intField("active", t -> t#active)
                |> TableCodec.finish;

        let payTxCodec: TableCodec[PaymentTxRow] =
            TableCodec.make("payment_transactions", id -> oid -> kind -> gw -> ref -> amt -> cur -> st -> err -> created -> {
                id = id, orderId = oid, kind = kind, gateway = gw, gatewayRef = ref,
                amountCents = amt, currencyCode = cur, status = st, errorMessage = err, createdAt = created
            })
                |> TableCodec.id64("id", t -> t#id)
                |> TableCodec.int64Field("order_id", t -> t#orderId)
                |> TableCodec.textField("kind", t -> t#kind)
                |> TableCodec.textField("gateway", t -> t#gateway)
                |> TableCodec.textField("gateway_ref", t -> t#gatewayRef)
                |> TableCodec.int64Field("amount_cents", t -> t#amountCents)
                |> TableCodec.textField("currency_code", t -> t#currencyCode)
                |> TableCodec.textField("status", t -> t#status)
                |> TableCodec.textField("error_message", t -> t#errorMessage)
                |> TableCodec.textField("created_at", t -> t#createdAt)
                |> TableCodec.finish;

        let returnsCodec: TableCodec[ReturnReqRow] =
            TableCodec.make("return_requests", id -> oid -> em -> rsn -> st -> refC -> rst -> note -> created -> {
                id = id, orderId = oid, customerEmail = em, reason = rsn, status = st,
                refundCents = refC, restock = rst, resolutionNote = note, createdAt = created
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("order_id", r -> r#orderId)
                |> TableCodec.textField("customer_email", r -> r#customerEmail)
                |> TableCodec.textField("reason", r -> r#reason)
                |> TableCodec.textField("status", r -> r#status)
                |> TableCodec.int64Field("refund_cents", r -> r#refundCents)
                |> TableCodec.intField("restock", r -> r#restock)
                |> TableCodec.textField("resolution_note", r -> r#resolutionNote)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let resetsCodec: TableCodec[PasswordResetRow] =
            TableCodec.make("password_resets", id -> uid -> hash -> exp -> used -> created -> {
                id = id, userId = uid, tokenHash = hash, expiresAtMs = exp, used = used, createdAt = created
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("user_id", r -> r#userId)
                |> TableCodec.textField("token_hash", r -> r#tokenHash)
                |> TableCodec.int64Field("expires_at_ms", r -> r#expiresAtMs)
                |> TableCodec.intField("used", r -> r#used)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(categoriesCodec) ::
        TableCodec.toTableDef(shippingCodec) ::
        TableCodec.toTableDef(taxCodec) ::
        TableCodec.toTableDef(payTxCodec) ::
        TableCodec.toTableDef(returnsCodec) ::
        TableCodec.toTableDef(resetsCodec) ::
        Nil
    }

    pub def catalogTableDefs(): List[TableDef] = {
        let prodImgsCodec: TableCodec[ProductImageRow] =
            TableCodec.make("product_images", id -> pid -> key -> mime -> alt -> pos -> {
                id = id, productId = pid, imageKey = key, mime = mime, altText = alt, position = pos
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.textField("image_key", r -> r#imageKey)
                |> TableCodec.textField("mime", r -> r#mime)
                |> TableCodec.textField("alt_text", r -> r#altText)
                |> TableCodec.intField("position", r -> r#position)
                |> TableCodec.finish;

        let auditCodec: TableCodec[AuditLogRow] =
            TableCodec.make("admin_audit_log", id -> actor -> act -> res -> det -> created -> {
                id = id, actor = actor, action = act, resource = res, detail = det, createdAt = created
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("actor", r -> r#actor)
                |> TableCodec.textField("action", r -> r#action)
                |> TableCodec.textField("resource", r -> r#resource)
                |> TableCodec.textField("detail", r -> r#detail)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let promoCodec: TableCodec[PromoRow] =
            TableCodec.make("promo_codes", code -> kind -> valC -> pct -> ship -> minSub -> uLim -> uCnt -> exp -> auto -> act -> desc -> {
                code = code, kind = kind, valueCents = valC, percentOff = pct, freeShip = ship,
                minSubtotalCents = minSub, usageLimit = uLim, usageCount = uCnt, expiresAt = exp, automatic = auto, active = act, description = desc
            })
                |> TableCodec.pkText("code", p -> p#code)
                |> TableCodec.textField("kind", p -> p#kind)
                |> TableCodec.int64Field("value_cents", p -> p#valueCents)
                |> TableCodec.intField("percent_off", p -> p#percentOff)
                |> TableCodec.intField("free_ship", p -> p#freeShip)
                |> TableCodec.int64Field("min_subtotal_cents", p -> p#minSubtotalCents)
                |> TableCodec.nullableIntField("usage_limit", p -> p#usageLimit)
                |> TableCodec.intField("usage_count", p -> p#usageCount)
                |> TableCodec.nullableTextField("expires_at", p -> p#expiresAt)
                |> TableCodec.intField("automatic", p -> p#automatic)
                |> TableCodec.intField("active", p -> p#active)
                |> TableCodec.textField("description", p -> p#description)
                |> TableCodec.finish;

        let usersCodec: TableCodec[UserRow] =
            TableCodec.make("users", id -> email -> name -> pw -> role -> phone -> tags -> mkt -> notes -> created -> gid -> arole -> {
                id = id, email = email, name = name, passwordHash = pw, role = role,
                phone = phone, tags = tags, marketingOptIn = mkt, notes = notes, createdAt = created,
                customerGroupId = gid, adminRoleCode = arole
            })
                |> TableCodec.id64("id", u -> u#id)
                |> TableCodec.textField("email", u -> u#email)
                |> TableCodec.textField("name", u -> u#name)
                |> TableCodec.textField("password_hash", u -> u#passwordHash)
                |> TableCodec.textField("role", u -> u#role)
                |> TableCodec.textField("phone", u -> u#phone)
                |> TableCodec.textField("tags", u -> u#tags)
                |> TableCodec.intField("marketing_opt_in", u -> u#marketingOptIn)
                |> TableCodec.textField("notes", u -> u#notes)
                |> TableCodec.textField("created_at", u -> u#createdAt)
                |> TableCodec.int64Field("customer_group_id", u -> u#customerGroupId)
                |> TableCodec.textField("admin_role_code", u -> u#adminRoleCode)
                |> TableCodec.finish;

        let variantsCodec: TableCodec[VariantRow] =
            TableCodec.make("product_variants", id -> pid -> title -> sku -> o1 -> o2 -> price -> cmp -> cost -> stock -> comm -> track -> wt -> pos -> {
                id = id, productId = pid, title = title, sku = sku, option1 = o1, option2 = o2,
                priceCents = price, compareAtPriceCents = cmp, costCents = cost, stock = stock,
                committed = comm, trackInventory = track, weightGrams = wt, position = pos
            })
                |> TableCodec.id64("id", v -> v#id)
                |> TableCodec.int64Field("product_id", v -> v#productId)
                |> TableCodec.textField("title", v -> v#title)
                |> TableCodec.textField("sku", v -> v#sku)
                |> TableCodec.textField("option1", v -> v#option1)
                |> TableCodec.textField("option2", v -> v#option2)
                |> TableCodec.int64Field("price_cents", v -> v#priceCents)
                |> TableCodec.nullableInt64Field("compare_at_price_cents", v -> v#compareAtPriceCents)
                |> TableCodec.int64Field("cost_cents", v -> v#costCents)
                |> TableCodec.intField("stock", v -> v#stock)
                |> TableCodec.intField("committed", v -> v#committed)
                |> TableCodec.intField("track_inventory", v -> v#trackInventory)
                |> TableCodec.intField("weight_grams", v -> v#weightGrams)
                |> TableCodec.intField("position", v -> v#position)
                |> TableCodec.finish;

        TableCodec.toTableDef(prodImgsCodec) ::
        TableCodec.toTableDef(auditCodec) ::
        TableCodec.toTableDef(promoCodec) ::
        TableCodec.toTableDef(usersCodec) ::
        TableCodec.toTableDef(variantsCodec) ::
        Nil
    }

    pub def commerceTableDefs(): List[TableDef] = {
        let collectionsCodec: TableCodec[CollectionRow] =
            TableCodec.make("collections", id -> handle -> title -> desc -> ctype -> rf -> rv -> {
                id = id, handle = handle, title = title, description = desc,
                collectionType = ctype, ruleField = rf, ruleValue = rv
            })
                |> TableCodec.id64("id", c -> c#id)
                |> TableCodec.textField("handle", c -> c#handle)
                |> TableCodec.textField("title", c -> c#title)
                |> TableCodec.textField("description", c -> c#description)
                |> TableCodec.textField("collection_type", c -> c#collectionType)
                |> TableCodec.nullableTextField("rule_field", c -> c#ruleField)
                |> TableCodec.nullableTextField("rule_value", c -> c#ruleValue)
                |> TableCodec.finish;

        let giftCardsCodec: TableCodec[GiftCardRow] =
            TableCodec.make("gift_cards", id -> code -> initC -> balC -> email -> note -> act -> created -> {
                id = id, code = code, initialCents = initC, balanceCents = balC,
                recipientEmail = email, note = note, active = act, createdAt = created
            })
                |> TableCodec.id64("id", g -> g#id)
                |> TableCodec.textField("code", g -> g#code)
                |> TableCodec.int64Field("initial_cents", g -> g#initialCents)
                |> TableCodec.int64Field("balance_cents", g -> g#balanceCents)
                |> TableCodec.textField("recipient_email", g -> g#recipientEmail)
                |> TableCodec.textField("note", g -> g#note)
                |> TableCodec.intField("active", g -> g#active)
                |> TableCodec.textField("created_at", g -> g#createdAt)
                |> TableCodec.finish;

        let fulfillmentsCodec: TableCodec[FulfillmentRow] =
            TableCodec.make("fulfillments", id -> oid -> car -> trk -> st -> cnt -> created -> {
                id = id, orderId = oid, carrier = car, trackingNumber = trk,
                status = st, itemCount = cnt, createdAt = created
            })
                |> TableCodec.id64("id", f -> f#id)
                |> TableCodec.int64Field("order_id", f -> f#orderId)
                |> TableCodec.textField("carrier", f -> f#carrier)
                |> TableCodec.textField("tracking_number", f -> f#trackingNumber)
                |> TableCodec.textField("status", f -> f#status)
                |> TableCodec.intField("item_count", f -> f#itemCount)
                |> TableCodec.textField("created_at", f -> f#createdAt)
                |> TableCodec.finish;

        let refundsCodec: TableCodec[RefundRow] =
            TableCodec.make("refunds", id -> oid -> amt -> rst -> rsn -> created -> {
                id = id, orderId = oid, amountCents = amt, restockType = rst,
                reason = rsn, createdAt = created
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("order_id", r -> r#orderId)
                |> TableCodec.int64Field("amount_cents", r -> r#amountCents)
                |> TableCodec.textField("restock_type", r -> r#restockType)
                |> TableCodec.textField("reason", r -> r#reason)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let webhooksCodec: TableCodec[WebhookRow] =
            TableCodec.make("webhooks", id -> topic -> url -> sec -> act -> created -> {
                id = id, topic = topic, targetUrl = url, secret = sec, active = act, createdAt = created
            })
                |> TableCodec.id64("id", w -> w#id)
                |> TableCodec.textField("topic", w -> w#topic)
                |> TableCodec.textField("target_url", w -> w#targetUrl)
                |> TableCodec.textField("secret", w -> w#secret)
                |> TableCodec.intField("active", w -> w#active)
                |> TableCodec.textField("created_at", w -> w#createdAt)
                |> TableCodec.finish;

        let pagesCodec: TableCodec[CmsPageRow] =
            TableCodec.make("cms_pages", id -> handle -> title -> body -> pubFlag -> upd -> {
                id = id, handle = handle, title = title, body = body, published = pubFlag, updatedAt = upd
            })
                |> TableCodec.id64("id", p -> p#id)
                |> TableCodec.textField("handle", p -> p#handle)
                |> TableCodec.textField("title", p -> p#title)
                |> TableCodec.textField("body", p -> p#body)
                |> TableCodec.intField("published", p -> p#published)
                |> TableCodec.textField("updated_at", p -> p#updatedAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(collectionsCodec) ::
        TableCodec.toTableDef(giftCardsCodec) ::
        TableCodec.toTableDef(fulfillmentsCodec) ::
        TableCodec.toTableDef(refundsCodec) ::
        TableCodec.toTableDef(webhooksCodec) ::
        TableCodec.toTableDef(pagesCodec) ::
        Nil
    }

}
