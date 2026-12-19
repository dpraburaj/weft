pub mod Shared.StorefrontTableCodecs {
    use weft::Weft.Sql.Schema.TableDef
    use weft::Weft.Sql.TableCodec

    // Extended Commerce SQLite TableCodecs (14 tables, split into 3 lean groups).

    type alias AbandonedRow = {
        id = Int64, recoveryToken = String, userId = Option[Int64], customerEmail = String,
        itemsJson = String, subtotalCents = Int64, currencyCode = String, status = String,
        recoverySentAt = String, createdAt = String, updatedAt = String
    }

    type alias CreditRow = {
        id = Int64, userId = Int64, deltaCents = Int64, balanceAfterCents = Int64,
        kind = String, note = String, actor = String, createdAt = String
    }

    type alias SegmentRow = {
        id = Int64, name = String, code = String, ruleKind = String,
        ruleValue = String, description = String, createdAt = String
    }

    type alias TransferRow = {
        id = Int64, reference = String, sourceLocation = String, destinationLocation = String,
        supplierName = String, variantId = Int64, qtyOrdered = Int32, qtyReceived = Int32,
        status = String, note = String, createdAt = String
    }

    type alias SellingPlanRow = {
        id = Int64, name = String, intervalUnit = String, intervalCount = Int32,
        discountPct = Int32, active = Int32, createdAt = String
    }

    type alias SubRow = {
        id = Int64, userId = Option[Int64], customerEmail = String, productId = Int64,
        variantId = Int64, sellingPlanId = Int64, quantity = Int32, unitCents = Int64,
        status = String, skippedCycles = Int32, nextBillingAt = String, createdAt = String
    }

    type alias BlogArtRow = {
        id = Int64, slug = String, title = String, author = String, tags = String,
        excerpt = String, body = String, published = Int32, createdAt = String
    }

    type alias BlogComRow = {
        id = Int64, articleId = Int64, authorName = String, authorEmail = String,
        body = String, status = String, createdAt = String
    }

    type alias MenuRow = {
        id = Int64, location = String, label = String, url = String, position = Int32, createdAt = String
    }

    type alias PolicyRow = {
        kind = String, title = String, body = String, updatedAt = String
    }

    type alias MetaDefRow = {
        id = Int64, typeCode = String, name = String, fieldsSpec = String, createdAt = String
    }

    type alias MetaEntryRow = {
        id = Int64, typeCode = String, handle = String, fieldsJson = String,
        storefrontVisible = Int32, createdAt = String
    }

    type alias MetafieldRow = {
        id = Int64, ownerType = String, ownerId = Int64, namespace = String, fieldKey = String,
        valueType = String, fieldValue = String, storefrontVisible = Int32, createdAt = String
    }

    type alias AccessRow = {
        id = Int32, passwordEnabled = Int32, passwordHash = String, gateMessage = String, updatedAt = String
    }

    type alias ExchangeRow = {
        id = Int64, returnId = Int64, orderId = Int64, returnedVariantId = Int64,
        exchangeVariantId = Int64, quantity = Int32, priceDiffCents = Int64, status = String, createdAt = String
    }

    pub def allTableDefs(): List[TableDef] =
        List.flatten(checkoutAndCustomerTableDefs() :: inventoryAndSubTableDefs() :: contentAndMetaTableDefs() :: Nil)

    def checkoutAndCustomerTableDefs(): List[TableDef] = {
        let abCodec: TableCodec[AbandonedRow] =
            TableCodec.make("abandoned_checkouts", id -> tok -> uid -> em -> items -> sub -> cur -> st -> sent -> ca -> ua -> {
                id = id, recoveryToken = tok, userId = uid, customerEmail = em, itemsJson = items,
                subtotalCents = sub, currencyCode = cur, status = st, recoverySentAt = sent, createdAt = ca, updatedAt = ua
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("recovery_token", x -> x#recoveryToken)
                |> TableCodec.nullableInt64Field("user_id", x -> x#userId)
                |> TableCodec.textField("customer_email", x -> x#customerEmail)
                |> TableCodec.textField("items_json", x -> x#itemsJson)
                |> TableCodec.int64Field("subtotal_cents", x -> x#subtotalCents)
                |> TableCodec.textField("currency_code", x -> x#currencyCode)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.textField("recovery_sent_at", x -> x#recoverySentAt)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.textField("updated_at", x -> x#updatedAt)
                |> TableCodec.finish;

        let crCodec: TableCodec[CreditRow] =
            TableCodec.make("store_credit_ledger", id -> uid -> dc -> bal -> kind -> note -> act -> ca -> {
                id = id, userId = uid, deltaCents = dc, balanceAfterCents = bal,
                kind = kind, note = note, actor = act, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.int64Field("user_id", x -> x#userId)
                |> TableCodec.int64Field("delta_cents", x -> x#deltaCents)
                |> TableCodec.int64Field("balance_after_cents", x -> x#balanceAfterCents)
                |> TableCodec.textField("kind", x -> x#kind)
                |> TableCodec.textField("note", x -> x#note)
                |> TableCodec.textField("actor", x -> x#actor)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let segCodec: TableCodec[SegmentRow] =
            TableCodec.make("customer_segments", id -> nm -> cd -> rk -> rv -> desc -> ca -> {
                id = id, name = nm, code = cd, ruleKind = rk, ruleValue = rv, description = desc, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("name", x -> x#name)
                |> TableCodec.textField("code", x -> x#code)
                |> TableCodec.textField("rule_kind", x -> x#ruleKind)
                |> TableCodec.textField("rule_value", x -> x#ruleValue)
                |> TableCodec.textField("description", x -> x#description)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let exCodec: TableCodec[ExchangeRow] =
            TableCodec.make("order_exchanges", id -> rid -> oid -> rv -> ev -> qty -> diff -> st -> ca -> {
                id = id, returnId = rid, orderId = oid, returnedVariantId = rv, exchangeVariantId = ev,
                quantity = qty, priceDiffCents = diff, status = st, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.int64Field("return_id", x -> x#returnId)
                |> TableCodec.int64Field("order_id", x -> x#orderId)
                |> TableCodec.int64Field("returned_variant_id", x -> x#returnedVariantId)
                |> TableCodec.int64Field("exchange_variant_id", x -> x#exchangeVariantId)
                |> TableCodec.intField("quantity", x -> x#quantity)
                |> TableCodec.int64Field("price_diff_cents", x -> x#priceDiffCents)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(abCodec) :: TableCodec.toTableDef(crCodec) :: TableCodec.toTableDef(segCodec) :: TableCodec.toTableDef(exCodec) :: Nil
    }

    def inventoryAndSubTableDefs(): List[TableDef] = {
        let trCodec: TableCodec[TransferRow] =
            TableCodec.make("inventory_transfers", id -> rf -> src -> dst -> sup -> vid -> qo -> qr -> st -> nt -> ca -> {
                id = id, reference = rf, sourceLocation = src, destinationLocation = dst, supplierName = sup,
                variantId = vid, qtyOrdered = qo, qtyReceived = qr, status = st, note = nt, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("reference", x -> x#reference)
                |> TableCodec.textField("source_location", x -> x#sourceLocation)
                |> TableCodec.textField("destination_location", x -> x#destinationLocation)
                |> TableCodec.textField("supplier_name", x -> x#supplierName)
                |> TableCodec.int64Field("variant_id", x -> x#variantId)
                |> TableCodec.intField("qty_ordered", x -> x#qtyOrdered)
                |> TableCodec.intField("qty_received", x -> x#qtyReceived)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.textField("note", x -> x#note)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let spCodec: TableCodec[SellingPlanRow] =
            TableCodec.make("selling_plans", id -> nm -> iu -> ic -> dp -> ac -> ca -> {
                id = id, name = nm, intervalUnit = iu, intervalCount = ic, discountPct = dp, active = ac, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("name", x -> x#name)
                |> TableCodec.textField("interval_unit", x -> x#intervalUnit)
                |> TableCodec.intField("interval_count", x -> x#intervalCount)
                |> TableCodec.intField("discount_pct", x -> x#discountPct)
                |> TableCodec.intField("active", x -> x#active)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let subCodec: TableCodec[SubRow] =
            TableCodec.make("subscription_contracts", id -> uid -> em -> pid -> vid -> spid -> qty -> uc -> st -> sk -> nb -> ca -> {
                id = id, userId = uid, customerEmail = em, productId = pid, variantId = vid, sellingPlanId = spid,
                quantity = qty, unitCents = uc, status = st, skippedCycles = sk, nextBillingAt = nb, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.nullableInt64Field("user_id", x -> x#userId)
                |> TableCodec.textField("customer_email", x -> x#customerEmail)
                |> TableCodec.int64Field("product_id", x -> x#productId)
                |> TableCodec.int64Field("variant_id", x -> x#variantId)
                |> TableCodec.int64Field("selling_plan_id", x -> x#sellingPlanId)
                |> TableCodec.intField("quantity", x -> x#quantity)
                |> TableCodec.int64Field("unit_cents", x -> x#unitCents)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.intField("skipped_cycles", x -> x#skippedCycles)
                |> TableCodec.textField("next_billing_at", x -> x#nextBillingAt)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(trCodec) :: TableCodec.toTableDef(spCodec) :: TableCodec.toTableDef(subCodec) :: Nil
    }

    def contentAndMetaTableDefs(): List[TableDef] = {
        let artCodec: TableCodec[BlogArtRow] =
            TableCodec.make("blog_articles", id -> sl -> ti -> au -> tg -> ex -> bd -> pub_ -> ca -> {
                id = id, slug = sl, title = ti, author = au, tags = tg, excerpt = ex, body = bd, published = pub_, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("slug", x -> x#slug)
                |> TableCodec.textField("title", x -> x#title)
                |> TableCodec.textField("author", x -> x#author)
                |> TableCodec.textField("tags", x -> x#tags)
                |> TableCodec.textField("excerpt", x -> x#excerpt)
                |> TableCodec.textField("body", x -> x#body)
                |> TableCodec.intField("published", x -> x#published)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let comCodec: TableCodec[BlogComRow] =
            TableCodec.make("blog_comments", id -> aid -> an -> ae -> bd -> st -> ca -> {
                id = id, articleId = aid, authorName = an, authorEmail = ae, body = bd, status = st, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.int64Field("article_id", x -> x#articleId)
                |> TableCodec.textField("author_name", x -> x#authorName)
                |> TableCodec.textField("author_email", x -> x#authorEmail)
                |> TableCodec.textField("body", x -> x#body)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let menuCodec: TableCodec[MenuRow] =
            TableCodec.make("navigation_menus", id -> loc -> lbl -> u -> pos -> ca -> {
                id = id, location = loc, label = lbl, url = u, position = pos, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("location", x -> x#location)
                |> TableCodec.textField("label", x -> x#label)
                |> TableCodec.textField("url", x -> x#url)
                |> TableCodec.intField("position", x -> x#position)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let polCodec: TableCodec[PolicyRow] =
            TableCodec.make("store_policies", k -> ti -> bd -> ua -> {
                kind = k, title = ti, body = bd, updatedAt = ua
            })
                |> TableCodec.textField("kind", x -> x#kind)
                |> TableCodec.textField("title", x -> x#title)
                |> TableCodec.textField("body", x -> x#body)
                |> TableCodec.textField("updated_at", x -> x#updatedAt)
                |> TableCodec.finish;

        let mdCodec: TableCodec[MetaDefRow] =
            TableCodec.make("metaobject_definitions", id -> tc -> nm -> fs -> ca -> {
                id = id, typeCode = tc, name = nm, fieldsSpec = fs, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("type_code", x -> x#typeCode)
                |> TableCodec.textField("name", x -> x#name)
                |> TableCodec.textField("fields_spec", x -> x#fieldsSpec)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let meCodec: TableCodec[MetaEntryRow] =
            TableCodec.make("metaobject_entries", id -> tc -> h -> fj -> sv -> ca -> {
                id = id, typeCode = tc, handle = h, fieldsJson = fj, storefrontVisible = sv, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("type_code", x -> x#typeCode)
                |> TableCodec.textField("handle", x -> x#handle)
                |> TableCodec.textField("fields_json", x -> x#fieldsJson)
                |> TableCodec.intField("storefront_visible", x -> x#storefrontVisible)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let mfCodec: TableCodec[MetafieldRow] =
            TableCodec.make("metafields", id -> ot -> oid -> ns -> fk -> vt -> fv -> sv -> ca -> {
                id = id, ownerType = ot, ownerId = oid, namespace = ns, fieldKey = fk,
                valueType = vt, fieldValue = fv, storefrontVisible = sv, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("owner_type", x -> x#ownerType)
                |> TableCodec.int64Field("owner_id", x -> x#ownerId)
                |> TableCodec.textField("namespace", x -> x#namespace)
                |> TableCodec.textField("field_key", x -> x#fieldKey)
                |> TableCodec.textField("value_type", x -> x#valueType)
                |> TableCodec.textField("field_value", x -> x#fieldValue)
                |> TableCodec.intField("storefront_visible", x -> x#storefrontVisible)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let accCodec: TableCodec[AccessRow] =
            TableCodec.make("storefront_access", id -> pe -> ph -> gm -> ua -> {
                id = id, passwordEnabled = pe, passwordHash = ph, gateMessage = gm, updatedAt = ua
            })
                |> TableCodec.intField("id", x -> x#id)
                |> TableCodec.intField("password_enabled", x -> x#passwordEnabled)
                |> TableCodec.textField("password_hash", x -> x#passwordHash)
                |> TableCodec.textField("gate_message", x -> x#gateMessage)
                |> TableCodec.textField("updated_at", x -> x#updatedAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(artCodec) :: TableCodec.toTableDef(comCodec) :: TableCodec.toTableDef(menuCodec) ::
        TableCodec.toTableDef(polCodec) :: TableCodec.toTableDef(mdCodec) :: TableCodec.toTableDef(meCodec) ::
        TableCodec.toTableDef(mfCodec) :: TableCodec.toTableDef(accCodec) ::
        List.append(opsAndMarketingTableDefs(), Nil)
    }

    type alias InvLevelRow = {
        id = Int64, variantId = Int64, locationId = Int64, locationName = String,
        available = Int32, committed = Int32, updatedAt = String
    }

    type alias AttributionRow = {
        id = Int64, orderId = Int64, utmSource = String, utmMedium = String,
        utmCampaign = String, landingPath = String, tipCents = Int64, orderTags = String, createdAt = String
    }

    type alias InquiryRow = {
        id = Int64, name = String, email = String, subject = String,
        message = String, status = String, replyNote = String, createdAt = String
    }

    type alias MarketRow = {
        id = Int64, storeViewCode = String, countriesCsv = String,
        taxInclusive = Int32, dutyRateBps = Int64, createdAt = String
    }

    def opsAndMarketingTableDefs(): List[TableDef] = {
        let lvlCodec: TableCodec[InvLevelRow] =
            TableCodec.make("inventory_levels", id -> vid -> lid -> lnm -> av -> cm -> ua -> {
                id = id, variantId = vid, locationId = lid, locationName = lnm, available = av, committed = cm, updatedAt = ua
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.int64Field("variant_id", x -> x#variantId)
                |> TableCodec.int64Field("location_id", x -> x#locationId)
                |> TableCodec.textField("location_name", x -> x#locationName)
                |> TableCodec.intField("available", x -> x#available)
                |> TableCodec.intField("committed", x -> x#committed)
                |> TableCodec.textField("updated_at", x -> x#updatedAt)
                |> TableCodec.finish;

        let attrCodec: TableCodec[AttributionRow] =
            TableCodec.make("order_attributions", id -> oid -> us -> um -> uc -> lp -> tc -> ot -> ca -> {
                id = id, orderId = oid, utmSource = us, utmMedium = um, utmCampaign = uc,
                landingPath = lp, tipCents = tc, orderTags = ot, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.int64Field("order_id", x -> x#orderId)
                |> TableCodec.textField("utm_source", x -> x#utmSource)
                |> TableCodec.textField("utm_medium", x -> x#utmMedium)
                |> TableCodec.textField("utm_campaign", x -> x#utmCampaign)
                |> TableCodec.textField("landing_path", x -> x#landingPath)
                |> TableCodec.int64Field("tip_cents", x -> x#tipCents)
                |> TableCodec.textField("order_tags", x -> x#orderTags)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let inqCodec: TableCodec[InquiryRow] =
            TableCodec.make("contact_inquiries", id -> nm -> em -> sb -> ms -> st -> rn -> ca -> {
                id = id, name = nm, email = em, subject = sb, message = ms, status = st, replyNote = rn, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("name", x -> x#name)
                |> TableCodec.textField("email", x -> x#email)
                |> TableCodec.textField("subject", x -> x#subject)
                |> TableCodec.textField("message", x -> x#message)
                |> TableCodec.textField("status", x -> x#status)
                |> TableCodec.textField("reply_note", x -> x#replyNote)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        let mktCodec: TableCodec[MarketRow] =
            TableCodec.make("market_configs", id -> svc -> cc -> ti -> dr -> ca -> {
                id = id, storeViewCode = svc, countriesCsv = cc, taxInclusive = ti, dutyRateBps = dr, createdAt = ca
            })
                |> TableCodec.id64("id", x -> x#id)
                |> TableCodec.textField("store_view_code", x -> x#storeViewCode)
                |> TableCodec.textField("countries_csv", x -> x#countriesCsv)
                |> TableCodec.intField("tax_inclusive", x -> x#taxInclusive)
                |> TableCodec.int64Field("duty_rate_bps", x -> x#dutyRateBps)
                |> TableCodec.textField("created_at", x -> x#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(lvlCodec) :: TableCodec.toTableDef(attrCodec) :: TableCodec.toTableDef(inqCodec) :: TableCodec.toTableDef(mktCodec) :: Nil
    }
}
