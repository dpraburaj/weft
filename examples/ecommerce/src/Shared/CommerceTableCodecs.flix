pub mod Shared.CommerceTableCodecs {
    use weft::Weft.Sql.Schema.TableDef
    use weft::Weft.Sql.TableCodec

    // =========================================================================
    // Enterprise Commerce SQLite TableCodecs (split into 4 focused groups to stay
    // well below JVM 64KB method size while verifying all 19 new SQLite tables!)
    // =========================================================================

    type alias CustomerGroupRow = { id = Int64, code = String, name = String, taxExempt = Int32, defaultDiscPct = Int32 }
    type alias TierPriceRow = { id = Int64, productId = Int64, customerGroupId = Option[Int64], minQty = Int32, unitPriceCents = Int64 }
    type alias CatalogRuleRow = { id = Int64, name = String, category = Option[String], customerGroupId = Option[Int64], discountKind = String, discountValue = Int64, priority = Int32, active = Int32 }
    type alias TableRateRow = { id = Int64, country = String, stateRegion = String, conditionType = String, minCondition = Int64, maxCondition = Option[Int64], priceCents = Int64, active = Int32 }
    type alias StoreViewRow = { id = Int64, code = String, name = String, locale = String, currencyCode = String, currencySymbol = String, rateBps = Int64, isDefault = Int32, active = Int32 }

    type alias CmsBlockRow = { id = Int64, identifier = String, title = String, content = String, active = Int32, updatedAt = String }
    type alias UrlRewriteRow = { id = Int64, requestPath = String, targetPath = String, redirectCode = Int32, description = String }
    type alias SearchTermRow = { id = Int64, queryText = String, synonymFor = String, redirectUrl = String, hits = Int32, updatedAt = String }
    type alias NewsletterRow = { id = Int64, email = String, name = String, status = String, token = String, createdAt = String }

    type alias ProdAttrRow = { id = Int64, productId = Int64, attrCode = String, attrLabel = String, attrValue = String }
    type alias ProdLinkRow = { id = Int64, productId = Int64, linkedProductId = Int64, linkType = String, position = Int32 }
    type alias DlLinkRow = { id = Int64, productId = Int64, title = String, fileUrl = String, fileContent = String, mimeType = String, maxDownloads = Int32 }
    type alias CustDlRow = { id = Int64, userId = Option[Int64], orderId = Int64, linkId = Int64, productName = String, linkTitle = String, downloadsUsed = Int32, maxDownloads = Int32, accessToken = String, createdAt = String }
    type alias StockAlertRow = { id = Int64, productId = Int64, email = String, alertType = String, notified = Int32, createdAt = String }

    type alias SalesInvoiceRow = { id = Int64, invoiceNumber = String, orderId = Int64, status = String, subtotalCents = Int64, taxCents = Int64, shippingCents = Int64, totalCents = Int64, createdAt = String }
    type alias CreditMemoRow = { id = Int64, memoNumber = String, orderId = Int64, subtotalCents = Int64, adjustmentPositive = Int64, adjustmentNegative = Int64, totalCents = Int64, restock = Int32, reason = String, createdAt = String }
    type alias AdminRoleRow = { id = Int64, code = String, name = String, permissions = String }
    type alias Admin2FaRow = { userId = Int64, secretBase32 = String, enabled = Int32, recoveryCodes = String, updatedAt = String }
    type alias IndexerRow = { code = String, title = String, status = String, lastRunAt = String, recordCount = Int64 }
    type alias ModGroupRow = { id = Int64, productId = Int64, name = String, selectionType = String, required = Int32, minSelect = Int32, maxSelect = Int32, position = Int32 }
    type alias ModOptionRow = { id = Int64, groupId = Int64, name = String, skuSuffix = String, priceDeltaCents = Int64, isDefault = Int32, position = Int32 }
    type alias CartRuleRow = { id = Int64, name = String, ruleKind = String, targetCategory = Option[String], targetSku = Option[String], buyQty = Int32, getQty = Int32, discountPct = Int32, discountCents = Int64, active = Int32, priority = Int32 }

    pub def allTableDefs(): List[TableDef] =
        List.flatten(
            pricingTableDefs() ::
            contentTableDefs() ::
            productTableDefs() ::
            opsTableDefs() ::
            modifierTableDefs() ::
            Nil
        )

    pub def pricingTableDefs(): List[TableDef] = {
        let groupsCodec: TableCodec[CustomerGroupRow] =
            TableCodec.make("customer_groups", id -> code -> name -> te -> dp -> {
                id = id, code = code, name = name, taxExempt = te, defaultDiscPct = dp
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("code", r -> r#code)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.intField("tax_exempt", r -> r#taxExempt)
                |> TableCodec.intField("default_disc_pct", r -> r#defaultDiscPct)
                |> TableCodec.finish;

        let tiersCodec: TableCodec[TierPriceRow] =
            TableCodec.make("tier_prices", id -> pid -> gid -> mq -> up -> {
                id = id, productId = pid, customerGroupId = gid, minQty = mq, unitPriceCents = up
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.nullableInt64Field("customer_group_id", r -> r#customerGroupId)
                |> TableCodec.intField("min_qty", r -> r#minQty)
                |> TableCodec.int64Field("unit_price_cents", r -> r#unitPriceCents)
                |> TableCodec.finish;

        let rulesCodec: TableCodec[CatalogRuleRow] =
            TableCodec.make("catalog_price_rules", id -> name -> cat -> gid -> dk -> dv -> pr -> act -> {
                id = id, name = name, category = cat, customerGroupId = gid, discountKind = dk, discountValue = dv, priority = pr, active = act
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.nullableTextField("category", r -> r#category)
                |> TableCodec.nullableInt64Field("customer_group_id", r -> r#customerGroupId)
                |> TableCodec.textField("discount_kind", r -> r#discountKind)
                |> TableCodec.int64Field("discount_value", r -> r#discountValue)
                |> TableCodec.intField("priority", r -> r#priority)
                |> TableCodec.intField("active", r -> r#active)
                |> TableCodec.finish;

        let tableRatesCodec: TableCodec[TableRateRow] =
            TableCodec.make("table_rate_rules", id -> c -> reg -> ct -> mn -> mx -> pr -> act -> {
                id = id, country = c, stateRegion = reg, conditionType = ct, minCondition = mn, maxCondition = mx, priceCents = pr, active = act
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("country", r -> r#country)
                |> TableCodec.textField("region", r -> r#stateRegion)
                |> TableCodec.textField("condition_type", r -> r#conditionType)
                |> TableCodec.int64Field("min_condition", r -> r#minCondition)
                |> TableCodec.nullableInt64Field("max_condition", r -> r#maxCondition)
                |> TableCodec.int64Field("price_cents", r -> r#priceCents)
                |> TableCodec.intField("active", r -> r#active)
                |> TableCodec.finish;

        let storeViewsCodec: TableCodec[StoreViewRow] =
            TableCodec.make("store_views", id -> code -> name -> loc -> cc -> cs -> bps -> defF -> act -> {
                id = id, code = code, name = name, locale = loc, currencyCode = cc, currencySymbol = cs, rateBps = bps, isDefault = defF, active = act
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("code", r -> r#code)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("locale", r -> r#locale)
                |> TableCodec.textField("currency_code", r -> r#currencyCode)
                |> TableCodec.textField("currency_symbol", r -> r#currencySymbol)
                |> TableCodec.int64Field("rate_bps", r -> r#rateBps)
                |> TableCodec.intField("is_default", r -> r#isDefault)
                |> TableCodec.intField("active", r -> r#active)
                |> TableCodec.finish;

        TableCodec.toTableDef(groupsCodec) ::
        TableCodec.toTableDef(tiersCodec) ::
        TableCodec.toTableDef(rulesCodec) ::
        TableCodec.toTableDef(tableRatesCodec) ::
        TableCodec.toTableDef(storeViewsCodec) ::
        Nil
    }

    pub def contentTableDefs(): List[TableDef] = {
        let blocksCodec: TableCodec[CmsBlockRow] =
            TableCodec.make("cms_blocks", id -> ident -> t -> c -> act -> upd -> {
                id = id, identifier = ident, title = t, content = c, active = act, updatedAt = upd
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("identifier", r -> r#identifier)
                |> TableCodec.textField("title", r -> r#title)
                |> TableCodec.textField("content", r -> r#content)
                |> TableCodec.intField("active", r -> r#active)
                |> TableCodec.textField("updated_at", r -> r#updatedAt)
                |> TableCodec.finish;

        let rewritesCodec: TableCodec[UrlRewriteRow] =
            TableCodec.make("url_rewrites", id -> req -> tgt -> rc -> d -> {
                id = id, requestPath = req, targetPath = tgt, redirectCode = rc, description = d
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("request_path", r -> r#requestPath)
                |> TableCodec.textField("target_path", r -> r#targetPath)
                |> TableCodec.intField("redirect_code", r -> r#redirectCode)
                |> TableCodec.textField("description", r -> r#description)
                |> TableCodec.finish;

        let searchCodec: TableCodec[SearchTermRow] =
            TableCodec.make("search_terms", id -> q -> syn -> red -> h -> upd -> {
                id = id, queryText = q, synonymFor = syn, redirectUrl = red, hits = h, updatedAt = upd
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("query_text", r -> r#queryText)
                |> TableCodec.textField("synonym_for", r -> r#synonymFor)
                |> TableCodec.textField("redirect_url", r -> r#redirectUrl)
                |> TableCodec.intField("hits", r -> r#hits)
                |> TableCodec.textField("updated_at", r -> r#updatedAt)
                |> TableCodec.finish;

        let newsCodec: TableCodec[NewsletterRow] =
            TableCodec.make("newsletter_subscribers", id -> em -> nm -> st -> tok -> cr -> {
                id = id, email = em, name = nm, status = st, token = tok, createdAt = cr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("email", r -> r#email)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("status", r -> r#status)
                |> TableCodec.textField("token", r -> r#token)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(blocksCodec) ::
        TableCodec.toTableDef(rewritesCodec) ::
        TableCodec.toTableDef(searchCodec) ::
        TableCodec.toTableDef(newsCodec) ::
        Nil
    }

    pub def productTableDefs(): List[TableDef] = {
        let attrsCodec: TableCodec[ProdAttrRow] =
            TableCodec.make("product_attributes", id -> pid -> c -> l -> v -> {
                id = id, productId = pid, attrCode = c, attrLabel = l, attrValue = v
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.textField("attr_code", r -> r#attrCode)
                |> TableCodec.textField("attr_label", r -> r#attrLabel)
                |> TableCodec.textField("attr_value", r -> r#attrValue)
                |> TableCodec.finish;

        let linksCodec: TableCodec[ProdLinkRow] =
            TableCodec.make("product_links", id -> pid -> lpid -> lt -> pos -> {
                id = id, productId = pid, linkedProductId = lpid, linkType = lt, position = pos
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.int64Field("linked_product_id", r -> r#linkedProductId)
                |> TableCodec.textField("link_type", r -> r#linkType)
                |> TableCodec.intField("position", r -> r#position)
                |> TableCodec.finish;

        let dlLinksCodec: TableCodec[DlLinkRow] =
            TableCodec.make("downloadable_links", id -> pid -> t -> fu -> fc -> mt -> md -> {
                id = id, productId = pid, title = t, fileUrl = fu, fileContent = fc, mimeType = mt, maxDownloads = md
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.textField("title", r -> r#title)
                |> TableCodec.textField("file_url", r -> r#fileUrl)
                |> TableCodec.textField("file_content", r -> r#fileContent)
                |> TableCodec.textField("mime_type", r -> r#mimeType)
                |> TableCodec.intField("max_downloads", r -> r#maxDownloads)
                |> TableCodec.finish;

        let custDlCodec: TableCodec[CustDlRow] =
            TableCodec.make("customer_downloads", id -> uid -> oid -> lid -> pn -> lt -> du -> md -> tok -> cr -> {
                id = id, userId = uid, orderId = oid, linkId = lid, productName = pn, linkTitle = lt, downloadsUsed = du, maxDownloads = md, accessToken = tok, createdAt = cr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.nullableInt64Field("user_id", r -> r#userId)
                |> TableCodec.int64Field("order_id", r -> r#orderId)
                |> TableCodec.int64Field("link_id", r -> r#linkId)
                |> TableCodec.textField("product_name", r -> r#productName)
                |> TableCodec.textField("link_title", r -> r#linkTitle)
                |> TableCodec.intField("downloads_used", r -> r#downloadsUsed)
                |> TableCodec.intField("max_downloads", r -> r#maxDownloads)
                |> TableCodec.textField("access_token", r -> r#accessToken)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let alertsCodec: TableCodec[StockAlertRow] =
            TableCodec.make("stock_alerts", id -> pid -> em -> at -> nf -> cr -> {
                id = id, productId = pid, email = em, alertType = at, notified = nf, createdAt = cr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.textField("email", r -> r#email)
                |> TableCodec.textField("alert_type", r -> r#alertType)
                |> TableCodec.intField("notified", r -> r#notified)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        TableCodec.toTableDef(attrsCodec) ::
        TableCodec.toTableDef(linksCodec) ::
        TableCodec.toTableDef(dlLinksCodec) ::
        TableCodec.toTableDef(custDlCodec) ::
        TableCodec.toTableDef(alertsCodec) ::
        Nil
    }

    pub def opsTableDefs(): List[TableDef] = {
        let invCodec: TableCodec[SalesInvoiceRow] =
            TableCodec.make("sales_invoices", id -> num -> oid -> st -> sub -> tax -> shp -> tot -> cr -> {
                id = id, invoiceNumber = num, orderId = oid, status = st, subtotalCents = sub, taxCents = tax, shippingCents = shp, totalCents = tot, createdAt = cr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("invoice_number", r -> r#invoiceNumber)
                |> TableCodec.int64Field("order_id", r -> r#orderId)
                |> TableCodec.textField("status", r -> r#status)
                |> TableCodec.int64Field("subtotal_cents", r -> r#subtotalCents)
                |> TableCodec.int64Field("tax_cents", r -> r#taxCents)
                |> TableCodec.int64Field("shipping_cents", r -> r#shippingCents)
                |> TableCodec.int64Field("total_cents", r -> r#totalCents)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let memoCodec: TableCodec[CreditMemoRow] =
            TableCodec.make("credit_memos", id -> num -> oid -> sub -> ap -> an -> tot -> rst -> rsn -> cr -> {
                id = id, memoNumber = num, orderId = oid, subtotalCents = sub, adjustmentPositive = ap, adjustmentNegative = an, totalCents = tot, restock = rst, reason = rsn, createdAt = cr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("memo_number", r -> r#memoNumber)
                |> TableCodec.int64Field("order_id", r -> r#orderId)
                |> TableCodec.int64Field("subtotal_cents", r -> r#subtotalCents)
                |> TableCodec.int64Field("adjustment_positive", r -> r#adjustmentPositive)
                |> TableCodec.int64Field("adjustment_negative", r -> r#adjustmentNegative)
                |> TableCodec.int64Field("total_cents", r -> r#totalCents)
                |> TableCodec.intField("restock", r -> r#restock)
                |> TableCodec.textField("reason", r -> r#reason)
                |> TableCodec.textField("created_at", r -> r#createdAt)
                |> TableCodec.finish;

        let rolesCodec: TableCodec[AdminRoleRow] =
            TableCodec.make("admin_roles", id -> c -> n -> p -> {
                id = id, code = c, name = n, permissions = p
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("code", r -> r#code)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("permissions", r -> r#permissions)
                |> TableCodec.finish;

        let twoFaCodec: TableCodec[Admin2FaRow] =
            TableCodec.make("admin_two_factor", uid -> sec -> en -> rec -> upd -> {
                userId = uid, secretBase32 = sec, enabled = en, recoveryCodes = rec, updatedAt = upd
            })
                |> TableCodec.id64("user_id", r -> r#userId)
                |> TableCodec.textField("secret_base32", r -> r#secretBase32)
                |> TableCodec.intField("enabled", r -> r#enabled)
                |> TableCodec.textField("recovery_codes", r -> r#recoveryCodes)
                |> TableCodec.textField("updated_at", r -> r#updatedAt)
                |> TableCodec.finish;

        let idxCodec: TableCodec[IndexerRow] =
            TableCodec.make("system_indexers", c -> t -> st -> lr -> rc -> {
                code = c, title = t, status = st, lastRunAt = lr, recordCount = rc
            })
                |> TableCodec.pkText("code", r -> r#code)
                |> TableCodec.textField("title", r -> r#title)
                |> TableCodec.textField("status", r -> r#status)
                |> TableCodec.textField("last_run_at", r -> r#lastRunAt)
                |> TableCodec.int64Field("record_count", r -> r#recordCount)
                |> TableCodec.finish;

        TableCodec.toTableDef(invCodec) ::
        TableCodec.toTableDef(memoCodec) ::
        TableCodec.toTableDef(rolesCodec) ::
        TableCodec.toTableDef(twoFaCodec) ::
        TableCodec.toTableDef(idxCodec) ::
        Nil
    }

    pub def modifierTableDefs(): List[TableDef] = {
        let mgCodec: TableCodec[ModGroupRow] =
            TableCodec.make("modifier_groups", id -> pid -> n -> st -> rq -> mn -> mx -> pos -> {
                id = id, productId = pid, name = n, selectionType = st, required = rq, minSelect = mn, maxSelect = mx, position = pos
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("product_id", r -> r#productId)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("selection_type", r -> r#selectionType)
                |> TableCodec.intField("required", r -> r#required)
                |> TableCodec.intField("min_select", r -> r#minSelect)
                |> TableCodec.intField("max_select", r -> r#maxSelect)
                |> TableCodec.intField("position", r -> r#position)
                |> TableCodec.finish;

        let moCodec: TableCodec[ModOptionRow] =
            TableCodec.make("modifier_options", id -> gid -> n -> suf -> dl -> df -> pos -> {
                id = id, groupId = gid, name = n, skuSuffix = suf, priceDeltaCents = dl, isDefault = df, position = pos
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.int64Field("group_id", r -> r#groupId)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("sku_suffix", r -> r#skuSuffix)
                |> TableCodec.int64Field("price_delta_cents", r -> r#priceDeltaCents)
                |> TableCodec.intField("is_default", r -> r#isDefault)
                |> TableCodec.intField("position", r -> r#position)
                |> TableCodec.finish;

        let crCodec: TableCodec[CartRuleRow] =
            TableCodec.make("cart_price_rules", id -> n -> rk -> tc -> ts -> bq -> gq -> dp -> dc -> act -> pr -> {
                id = id, name = n, ruleKind = rk, targetCategory = tc, targetSku = ts, buyQty = bq, getQty = gq, discountPct = dp, discountCents = dc, active = act, priority = pr
            })
                |> TableCodec.id64("id", r -> r#id)
                |> TableCodec.textField("name", r -> r#name)
                |> TableCodec.textField("rule_kind", r -> r#ruleKind)
                |> TableCodec.nullableTextField("target_category", r -> r#targetCategory)
                |> TableCodec.nullableTextField("target_sku", r -> r#targetSku)
                |> TableCodec.intField("buy_qty", r -> r#buyQty)
                |> TableCodec.intField("get_qty", r -> r#getQty)
                |> TableCodec.intField("discount_pct", r -> r#discountPct)
                |> TableCodec.int64Field("discount_cents", r -> r#discountCents)
                |> TableCodec.intField("active", r -> r#active)
                |> TableCodec.intField("priority", r -> r#priority)
                |> TableCodec.finish;

        TableCodec.toTableDef(mgCodec) ::
        TableCodec.toTableDef(moCodec) ::
        TableCodec.toTableDef(crCodec) ::
        Nil
    }
}
