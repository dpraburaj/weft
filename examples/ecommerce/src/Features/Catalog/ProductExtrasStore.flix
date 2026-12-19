pub mod Features.Catalog.ProductExtrasStore {
    use Features.Catalog.ProductExtrasStore
    use Shared.Domain.{
        CustomerDownload, DownloadableLink, ProductAttribute, ProductLink, ProductMetaInfo, StockAlert
    }
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for Enterprise Commerce Product Types (`simple`/`configurable`/`virtual`/
    /// `downloadable`/`bundle`/`grouped`), EAV Product Attributes, Up-Sell/Cross-Sell/Bundle Links,
    /// Downloadable Digital Links & Customer Entitlements, and Back-in-Stock Alerts.
    ///
    pub eff ProductExtrasStore {
        def getProductMeta(productId: Int64): ProductMetaInfo
        def setProductMeta(productId: Int64, productType: String, taxClass: String): Unit
        def setProductInventoryPolicy(productId: Int64, allowBackorders: Bool, minSaleQty: Int32, maxSaleQty: Int32): Unit

        def listAttributes(productId: Int64): List[ProductAttribute]
        def listAllAttributeFacets(): List[(String, String, String, Int32)]
        def findProductIdsByAttribute(attrCode: String, attrValue: String): List[Int64]
        def saveAttribute(productId: Int64, attrCode: String, attrLabel: String, attrValue: String): Int64
        def deleteAttribute(id: Int64): Bool

        def listProductLinks(productId: Int64, linkType: String): List[ProductLink]
        def addProductLink(productId: Int64, linkedProductId: Int64, linkType: String): Int64
        def deleteProductLink(id: Int64): Bool

        def listDownloadableLinks(productId: Int64): List[DownloadableLink]
        def addDownloadableLink(productId: Int64, title: String, fileUrl: String, fileContent: String, mimeType: String, maxDownloads: Int32): Int64
        def deleteDownloadableLink(id: Int64): Bool

        def grantDownloadsForOrder(userIdOpt: Option[Int64], orderId: Int64, productIds: List[(Int64, String)], tokenPrefix: String): List[CustomerDownload]
        def listCustomerDownloads(userId: Int64): List[CustomerDownload]
        def consumeDownload(accessToken: String): Result[String, (CustomerDownload, DownloadableLink)]

        def subscribeStockAlert(productId: Int64, email: String, alertType: String): Int64
        def listStockAlerts(productIdOpt: Option[Int64]): List[StockAlert]
        def markStockAlertsNotified(productId: Int64): Int32
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ProductExtrasStore) =
        region rc {
            let metaRef = Ref.fresh(rc, Map#{
                11i64 => { productId = 11i64, productType = "downloadable", taxClass = "exempt",  allowBackorders = false, minSaleQty = 1, maxSaleQty = 99 },
                12i64 => { productId = 12i64, productType = "bundle",       taxClass = "taxable", allowBackorders = false, minSaleQty = 1, maxSaleQty = 99 },
                13i64 => { productId = 13i64, productType = "grouped",      taxClass = "taxable", allowBackorders = false, minSaleQty = 1, maxSaleQty = 99 }
            });
            let attrsRef = Ref.fresh(rc,
                { id = 1i64, productId = 1i64, attrCode = "interface", attrLabel = "Interface", attrValue = "USB-C 3.2 Gen 2" } ::
                { id = 2i64, productId = 1i64, attrCode = "impedance", attrLabel = "Impedance", attrValue = "32 Ohm" } ::
                { id = 3i64, productId = 1i64, attrCode = "finish",    attrLabel = "Finish",    attrValue = "Anodized" } ::
                { id = 4i64, productId = 2i64, attrCode = "interface", attrLabel = "Interface", attrValue = "3.5mm Balanced" } ::
                { id = 5i64, productId = 2i64, attrCode = "finish",    attrLabel = "Finish",    attrValue = "Bead-Blasted Aluminum" } ::
                Nil
            );
            let linksRef = Ref.fresh(rc,
                { id = 1i64, productId = 1i64, linkedProductId = 2i64, linkType = "upsell", position = 1 } ::
                { id = 2i64, productId = 1i64, linkedProductId = 3i64, linkType = "crosssell", position = 1 } ::
                { id = 3i64, productId = 13i64, linkedProductId = 1i64, linkType = "grouped", position = 1 } ::
                { id = 4i64, productId = 13i64, linkedProductId = 2i64, linkType = "grouped", position = 2 } ::
                { id = 5i64, productId = 13i64, linkedProductId = 3i64, linkType = "grouped", position = 3 } ::
                Nil
            );
            let dlLinksRef = Ref.fresh(rc,
                { id = 1i64, productId = 11i64, title = "QMK Firmware & Audio DSP Manual v2.4 (Complete Guide)", fileUrl = "dsp-manual-v2.4.txt", fileContent = "# Weft QMK Firmware & Audio DSP Manual v2.4\n\n1. QMK Flashing: Hold Boot + Plug USB-C, flash via qmk flash.\n", mimeType = "text/plain; charset=utf-8", maxDownloads = 5 } ::
                Nil
            );
            let custDlRef = Ref.fresh(rc, Nil);
            let alertsRef = Ref.fresh(rc, Nil);
            let nextId = Ref.fresh(rc, 50i64);
            def freshId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextId); Ref.put(i + 1i64, nextId); i };
            run {
                f()
            } with handler ProductExtrasStore {
                def getProductMeta(pid, k) =
                    k(Map.get(pid, Ref.get(metaRef)) |> Option.getWithDefault({
                        productId = pid, productType = "simple", taxClass = "taxable",
                        allowBackorders = false, minSaleQty = 1, maxSaleQty = 99
                    }))
                def setProductMeta(pid, pt, tc, k) = {
                    let cur = Map.get(pid, Ref.get(metaRef)) |> Option.getWithDefault({
                        productId = pid, productType = "simple", taxClass = "taxable",
                        allowBackorders = false, minSaleQty = 1, maxSaleQty = 99
                    });
                    Ref.transform(m -> Map.insert(pid, { productType = pt, taxClass = tc | cur }, m), metaRef);
                    k()
                }
                def setProductInventoryPolicy(pid, allowBo, minQ, maxQ, k) = {
                    let cur = Map.get(pid, Ref.get(metaRef)) |> Option.getWithDefault({
                        productId = pid, productType = "simple", taxClass = "taxable",
                        allowBackorders = false, minSaleQty = 1, maxSaleQty = 99
                    });
                    let lo = Int32.max(1, minQ);
                    let hi = Int32.max(lo, maxQ);
                    Ref.transform(m -> Map.insert(pid, { allowBackorders = allowBo, minSaleQty = lo, maxSaleQty = hi | cur }, m), metaRef);
                    k()
                }
                def listAttributes(pid, k) = k(List.filter(a -> a#productId == pid, Ref.get(attrsRef)))
                def listAllAttributeFacets(k) = {
                    let all = Ref.get(attrsRef);
                    let counts = List.foldLeft((acc, a) -> {
                        let key = "${a#attrCode}::${a#attrValue}";
                        match Map.get(key, acc) {
                            case Some((c, l, v, n)) => Map.insert(key, (c, l, v, n + 1), acc)
                            case None               => Map.insert(key, (a#attrCode, a#attrLabel, a#attrValue, 1), acc)
                        }
                    }, Map.empty(), all);
                    k(Map.valuesOf(counts))
                }
                def findProductIdsByAttribute(code, value, k) = {
                    let normC = String.toLowerCase(String.trim(code));
                    let normV = String.toLowerCase(String.trim(value));
                    k(Ref.get(attrsRef)
                        |> List.filter(a -> String.toLowerCase(a#attrCode) == normC and String.toLowerCase(a#attrValue) == normV)
                        |> List.map(a -> a#productId))
                }
                def saveAttribute(pid, code, label, value, k) = {
                    let norm = Shared.Money.slugify(code);
                    match List.find(a -> a#productId == pid and a#attrCode == norm, Ref.get(attrsRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(a -> if (a#id == old#id) { attrLabel = label, attrValue = value | a } else a, xs), attrsRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let a: ProductAttribute = { id = id, productId = pid, attrCode = norm, attrLabel = label, attrValue = value };
                            Ref.transform(xs -> List.append(xs, a :: Nil), attrsRef);
                            k(id)
                    }
                }
                def deleteAttribute(id, k) = {
                    let before = List.length(Ref.get(attrsRef));
                    Ref.transform(xs -> List.filter(a -> a#id != id, xs), attrsRef);
                    k(List.length(Ref.get(attrsRef)) < before)
                }

                def listProductLinks(pid, lt, k) =
                    k(List.filter(l -> l#productId == pid and l#linkType == lt, Ref.get(linksRef)))
                def addProductLink(pid, linkedPid, lt, k) = {
                    let id = freshId();
                    let l: ProductLink = { id = id, productId = pid, linkedProductId = linkedPid, linkType = lt, position = 1 };
                    Ref.transform(xs -> List.append(xs, l :: Nil), linksRef);
                    k(id)
                }
                def deleteProductLink(id, k) = {
                    let before = List.length(Ref.get(linksRef));
                    Ref.transform(xs -> List.filter(l -> l#id != id, xs), linksRef);
                    k(List.length(Ref.get(linksRef)) < before)
                }

                def listDownloadableLinks(pid, k) =
                    k(List.filter(d -> d#productId == pid, Ref.get(dlLinksRef)))
                def addDownloadableLink(pid, title, furl, content, mime, maxDl, k) = {
                    let id = freshId();
                    let dl: DownloadableLink = {
                        id = id, productId = pid, title = title, fileUrl = furl,
                        fileContent = content, mimeType = mime, maxDownloads = Int32.max(1, maxDl)
                    };
                    Ref.transform(xs -> List.append(xs, dl :: Nil), dlLinksRef);
                    k(id)
                }
                def deleteDownloadableLink(id, k) = {
                    let before = List.length(Ref.get(dlLinksRef));
                    Ref.transform(xs -> List.filter(d -> d#id != id, xs), dlLinksRef);
                    k(List.length(Ref.get(dlLinksRef)) < before)
                }

                def grantDownloadsForOrder(uidOpt, oid, prodPairs, tokPrefix, k) = {
                    let created = List.flatMap(match (pid, pName) -> {
                        let links = List.filter(d -> d#productId == pid, Ref.get(dlLinksRef));
                        List.map(dl -> {
                            let id = freshId();
                            let cd: CustomerDownload = {
                                id = id, userId = uidOpt, orderId = oid, linkId = dl#id,
                                productName = pName, linkTitle = dl#title, downloadsUsed = 0,
                                maxDownloads = dl#maxDownloads, accessToken = "${tokPrefix}-${id}",
                                createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> cd :: xs, custDlRef);
                            cd
                        }, links)
                    }, prodPairs);
                    k(created)
                }
                def listCustomerDownloads(uid, k) =
                    k(List.filter(d -> d#userId == Some(uid), Ref.get(custDlRef)))
                def consumeDownload(tok, k) = {
                    match List.find(d -> d#accessToken == tok, Ref.get(custDlRef)) {
                        case None => k(Err("Download link not found"))
                        case Some(cd) if cd#downloadsUsed >= cd#maxDownloads =>
                            k(Err("Maximum download limit (${cd#maxDownloads}) reached"))
                        case Some(cd) =>
                            match List.find(l -> l#id == cd#linkId, Ref.get(dlLinksRef)) {
                                case None => k(Err("Downloadable file no longer available"))
                                case Some(dl) =>
                                    let upd = { downloadsUsed = cd#downloadsUsed + 1 | cd };
                                    Ref.transform(xs -> List.map(x -> if (x#id == cd#id) upd else x, xs), custDlRef);
                                    k(Ok((upd, dl)))
                            }
                    }
                }

                def subscribeStockAlert(pid, email, aType, k) = {
                    let id = freshId();
                    let a: StockAlert = { id = id, productId = pid, email = String.toLowerCase(String.trim(email)), alertType = aType, notified = false, createdAt = "2026-01-01" };
                    Ref.transform(xs -> a :: xs, alertsRef);
                    k(id)
                }
                def listStockAlerts(pidOpt, k) = {
                    let all = Ref.get(alertsRef);
                    k(match pidOpt { case Some(pid) => List.filter(a -> a#productId == pid, all) case None => all })
                }
                def markStockAlertsNotified(pid, k) = {
                    let cnt = List.count(a -> a#productId == pid and not a#notified, Ref.get(alertsRef));
                    Ref.transform(xs -> List.map(a -> if (a#productId == pid) { notified = true | a } else a, xs), alertsRef);
                    k(cnt)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ProductExtrasStore) + {Db, DbError} =
        run {
            f()
        } with handler ProductExtrasStore {
            def getProductMeta(pid, k)               = k(dbGetProductMeta(pid))
            def setProductMeta(pid, pt, tc, k)       = { dbSetProductMeta(pid, pt, tc); k() }
            def setProductInventoryPolicy(p, bo, mn, mx, k) = { dbSetProductInventoryPolicy(p, bo, mn, mx); k() }
            def listAttributes(pid, k)               = k(dbListAttributes(pid))
            def listAllAttributeFacets(k)            = k(dbListAllAttributeFacets())
            def findProductIdsByAttribute(c, v, k)   = k(dbFindProductIdsByAttribute(c, v))
            def saveAttribute(p, c, l, v, k)         = k(dbSaveAttribute(p, c, l, v))
            def deleteAttribute(id, k)               = k(dbDeleteAttribute(id))

            def listProductLinks(pid, lt, k)         = k(dbListProductLinks(pid, lt))
            def addProductLink(pid, lpid, lt, k)     = k(dbAddProductLink(pid, lpid, lt))
            def deleteProductLink(id, k)             = k(dbDeleteProductLink(id))

            def listDownloadableLinks(pid, k)        = k(dbListDownloadableLinks(pid))
            def addDownloadableLink(p, t, u, c, m, mx, k) = k(dbAddDownloadableLink(p, t, u, c, m, mx))
            def deleteDownloadableLink(id, k)        = k(dbDeleteDownloadableLink(id))

            def grantDownloadsForOrder(u, o, ps, tp, k) = k(dbGrantDownloadsForOrder(u, o, ps, tp))
            def listCustomerDownloads(uid, k)        = k(dbListCustomerDownloads(uid))
            def consumeDownload(tok, k)              = k(dbConsumeDownload(tok))

            def subscribeStockAlert(pid, em, at, k)  = k(dbSubscribeStockAlert(pid, em, at))
            def listStockAlerts(pidOpt, k)           = k(dbListStockAlerts(pidOpt))
            def markStockAlertsNotified(pid, k)      = k(dbMarkStockAlertsNotified(pid))
        }

    def dbGetProductMeta(pid: Int64): ProductMetaInfo \ {Db, DbError} =
        Query.table("products")
            |> Query.columns("id" :: "product_type" :: "tax_class" :: "allow_backorders" :: "min_sale_qty" :: "max_sale_qty" :: Nil)
            |> Query.whereEq("id", pid)
            |> Query.fetchOneWith(r -> {
                productId       = Row.requireInt64("id", r),
                productType     = Row.requireString("product_type", r),
                taxClass        = Row.requireString("tax_class", r),
                allowBackorders = Row.requireInt("allow_backorders", r) != 0,
                minSaleQty      = Int32.max(1, Row.requireInt("min_sale_qty", r)),
                maxSaleQty      = Int32.max(1, Row.requireInt("max_sale_qty", r))
            })
            |> Option.getWithDefault({
                productId = pid, productType = "simple", taxClass = "taxable",
                allowBackorders = false, minSaleQty = 1, maxSaleQty = 99
            })

    def dbSetProductMeta(pid: Int64, pt: String, tc: String): Unit \ {Db, DbError} = {
        let _ = Update.table("products")
            |> Update.set("product_type", pt)
            |> Update.set("tax_class", tc)
            |> Update.whereEq("id", pid)
            |> Update.execute;
        ()
    }

    def dbSetProductInventoryPolicy(pid: Int64, allowBo: Bool, minQ: Int32, maxQ: Int32): Unit \ {Db, DbError} = {
        let lo = Int32.max(1, minQ);
        let hi = Int32.max(lo, maxQ);
        let _ = Update.table("products")
            |> Update.set("allow_backorders", if (allowBo) 1 else 0)
            |> Update.set("min_sale_qty", lo)
            |> Update.set("max_sale_qty", hi)
            |> Update.whereEq("id", pid)
            |> Update.execute;
        ()
    }

    def dbListAllAttributeFacets(): List[(String, String, String, Int32)] \ {Db, DbError} = {
        let all = Query.table("product_attributes")
            |> Query.columns("attr_code" :: "attr_label" :: "attr_value" :: Nil)
            |> Query.orderByAsc("attr_code")
            |> Query.fetchAllWith(r -> (
                Row.requireString("attr_code", r),
                Row.requireString("attr_label", r),
                Row.requireString("attr_value", r)
            ));
        let counts = List.foldLeft((acc, tup) -> {
            let (c, l, v) = tup;
            let key = "${c}::${v}";
            match Map.get(key, acc) {
                case Some((cc, ll, vv, n)) => Map.insert(key, (cc, ll, vv, n + 1), acc)
                case None                  => Map.insert(key, (c, l, v, 1), acc)
            }
        }, Map.empty(), all);
        Map.valuesOf(counts)
    }

    def dbFindProductIdsByAttribute(code: String, value: String): List[Int64] \ {Db, DbError} = {
        let normC = String.toLowerCase(String.trim(code));
        let normV = String.toLowerCase(String.trim(value));
        Query.table("product_attributes")
            |> Query.columns("product_id" :: "attr_code" :: "attr_value" :: Nil)
            |> Query.fetchAllWith(r -> (
                Row.requireInt64("product_id", r),
                Row.requireString("attr_code", r),
                Row.requireString("attr_value", r)
            ))
            |> List.filterMap(tup -> {
                let (pid, c, v) = tup;
                if (String.toLowerCase(c) == normC and String.toLowerCase(v) == normV) Some(pid) else None
            })
    }

    def dbListAttributes(pid: Int64): List[ProductAttribute] \ {Db, DbError} =
        Query.table("product_attributes")
            |> Query.columns("id" :: "product_id" :: "attr_code" :: "attr_label" :: "attr_value" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id        = Row.requireInt64("id", r),
                productId = Row.requireInt64("product_id", r),
                attrCode  = Row.requireString("attr_code", r),
                attrLabel = Row.requireString("attr_label", r),
                attrValue = Row.requireString("attr_value", r)
            })

    def dbSaveAttribute(pid: Int64, code: String, label: String, value: String): Int64 \ {Db, DbError} = {
        let norm = Shared.Money.slugify(code);
        let existing = Query.table("product_attributes") |> Query.columns("id" :: Nil)
            |> Query.whereEq("product_id", pid) |> Query.whereEq("attr_code", norm)
            |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("product_attributes")
                    |> Update.set("attr_label", label)
                    |> Update.set("attr_value", value)
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                Insert.table("product_attributes")
                    |> Insert.set("product_id", pid)
                    |> Insert.set("attr_code", norm)
                    |> Insert.set("attr_label", label)
                    |> Insert.set("attr_value", value)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteAttribute(id: Int64): Bool \ {Db, DbError} =
        Delete.table("product_attributes") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def dbListProductLinks(pid: Int64, lt: String): List[ProductLink] \ {Db, DbError} =
        Query.table("product_links")
            |> Query.columns("id" :: "product_id" :: "linked_product_id" :: "link_type" :: "position" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.whereEq("link_type", lt)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id              = Row.requireInt64("id", r),
                productId       = Row.requireInt64("product_id", r),
                linkedProductId = Row.requireInt64("linked_product_id", r),
                linkType        = Row.requireString("link_type", r),
                position        = Row.requireInt("position", r)
            })

    def dbAddProductLink(pid: Int64, linkedPid: Int64, lt: String): Int64 \ {Db, DbError} = {
        let existing = Query.table("product_links") |> Query.columns("id" :: Nil)
            |> Query.whereEq("product_id", pid) |> Query.whereEq("linked_product_id", linkedPid)
            |> Query.whereEq("link_type", lt)
            |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) => id
            case None =>
                Insert.table("product_links")
                    |> Insert.set("product_id", pid)
                    |> Insert.set("linked_product_id", linkedPid)
                    |> Insert.set("link_type", lt)
                    |> Insert.set("position", 1)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteProductLink(id: Int64): Bool \ {Db, DbError} =
        Delete.table("product_links") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def decodeDownloadLink(r: Row): DownloadableLink \ DbError = {
        id           = Row.requireInt64("id", r),
        productId    = Row.requireInt64("product_id", r),
        title        = Row.requireString("title", r),
        fileUrl      = Row.requireString("file_url", r),
        fileContent  = Row.requireString("file_content", r),
        mimeType     = Row.requireString("mime_type", r),
        maxDownloads = Row.requireInt("max_downloads", r)
    }

    def dbListDownloadableLinks(pid: Int64): List[DownloadableLink] \ {Db, DbError} =
        Query.table("downloadable_links")
            |> Query.columns("id" :: "product_id" :: "title" :: "file_url" :: "file_content" :: "mime_type" :: "max_downloads" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(decodeDownloadLink)

    def dbAddDownloadableLink(pid: Int64, title: String, furl: String, content: String, mime: String, maxDl: Int32): Int64 \ {Db, DbError} =
        Insert.table("downloadable_links")
            |> Insert.set("product_id", pid)
            |> Insert.set("title", title)
            |> Insert.set("file_url", furl)
            |> Insert.set("file_content", content)
            |> Insert.set("mime_type", mime)
            |> Insert.set("max_downloads", Int32.max(1, maxDl))
            |> Insert.insertAndGetId

    def dbDeleteDownloadableLink(id: Int64): Bool \ {Db, DbError} =
        Delete.table("downloadable_links") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def decodeCustomerDownload(r: Row): CustomerDownload \ DbError = {
        id            = Row.requireInt64("id", r),
        userId        = Row.optionalInt64("user_id", r),
        orderId       = Row.requireInt64("order_id", r),
        linkId        = Row.requireInt64("link_id", r),
        productName   = Row.requireString("product_name", r),
        linkTitle     = Row.requireString("link_title", r),
        downloadsUsed = Row.requireInt("downloads_used", r),
        maxDownloads  = Row.requireInt("max_downloads", r),
        accessToken   = Row.requireString("access_token", r),
        createdAt     = Row.requireString("created_at", r)
    }

    def dbGrantDownloadsForOrder(userIdOpt: Option[Int64], orderId: Int64, prodPairs: List[(Int64, String)], tokPrefix: String): List[CustomerDownload] \ {Db, DbError} = {
        let uidVal = match userIdOpt { case Some(u) => SqlValue.int64(u) case None => SqlValue.nullVal() };
        List.flatMap(match (pid, pName) -> {
            let links = dbListDownloadableLinks(pid);
            List.map(dl -> {
                let tok = "${tokPrefix}-${orderId}-${dl#id}";
                let id = Insert.table("customer_downloads")
                    |> Insert.set("user_id", uidVal)
                    |> Insert.set("order_id", orderId)
                    |> Insert.set("link_id", dl#id)
                    |> Insert.set("product_name", pName)
                    |> Insert.set("link_title", dl#title)
                    |> Insert.set("downloads_used", 0)
                    |> Insert.set("max_downloads", dl#maxDownloads)
                    |> Insert.set("access_token", tok)
                    |> Insert.insertAndGetId;
                {
                    id = id, userId = userIdOpt, orderId = orderId, linkId = dl#id,
                    productName = pName, linkTitle = dl#title, downloadsUsed = 0,
                    maxDownloads = dl#maxDownloads, accessToken = tok, createdAt = ""
                }
            }, links)
        }, prodPairs)
    }

    def dbListCustomerDownloads(uid: Int64): List[CustomerDownload] \ {Db, DbError} =
        Query.table("customer_downloads")
            |> Query.columns("id" :: "user_id" :: "order_id" :: "link_id" :: "product_name" :: "link_title" :: "downloads_used" :: "max_downloads" :: "access_token" :: "created_at" :: Nil)
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeCustomerDownload)

    def dbConsumeDownload(tok: String): Result[String, (CustomerDownload, DownloadableLink)] \ {Db, DbError} =
        Db.transactionResult(() -> {
            let cdOpt = Query.table("customer_downloads")
                |> Query.columns("id" :: "user_id" :: "order_id" :: "link_id" :: "product_name" :: "link_title" :: "downloads_used" :: "max_downloads" :: "access_token" :: "created_at" :: Nil)
                |> Query.whereEq("access_token", tok)
                |> Query.fetchOneWith(decodeCustomerDownload);
            match cdOpt {
                case None => Err("Download link not found")
                case Some(cd) if cd#downloadsUsed >= cd#maxDownloads =>
                    Err("Maximum download limit (${cd#maxDownloads}) reached")
                case Some(cd) =>
                    let dlOpt = Query.table("downloadable_links")
                        |> Query.columns("id" :: "product_id" :: "title" :: "file_url" :: "file_content" :: "mime_type" :: "max_downloads" :: Nil)
                        |> Query.whereEq("id", cd#linkId)
                        |> Query.fetchOneWith(decodeDownloadLink);
                    match dlOpt {
                        case None => Err("Downloadable file no longer available")
                        case Some(dl) =>
                            let _ = Update.table("customer_downloads")
                                |> Update.set("downloads_used", cd#downloadsUsed + 1)
                                |> Update.whereEq("id", cd#id)
                                |> Update.execute;
                            Ok(({ downloadsUsed = cd#downloadsUsed + 1 | cd }, dl))
                    }
            }
        })

    def dbSubscribeStockAlert(pid: Int64, email: String, aType: String): Int64 \ {Db, DbError} = {
        let clean = String.toLowerCase(String.trim(email));
        let existing = Query.table("stock_alerts") |> Query.columns("id" :: Nil)
            |> Query.whereEq("product_id", pid) |> Query.whereEq("email", clean) |> Query.whereEq("alert_type", aType)
            |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("stock_alerts") |> Update.set("notified", 0) |> Update.whereEq("id", id) |> Update.execute;
                id
            case None =>
                Insert.table("stock_alerts")
                    |> Insert.set("product_id", pid)
                    |> Insert.set("email", clean)
                    |> Insert.set("alert_type", aType)
                    |> Insert.set("notified", 0)
                    |> Insert.insertAndGetId
        }
    }

    def dbListStockAlerts(pidOpt: Option[Int64]): List[StockAlert] \ {Db, DbError} = {
        let q = Query.table("stock_alerts") |> Query.columns("id" :: "product_id" :: "email" :: "alert_type" :: "notified" :: "created_at" :: Nil);
        let q2 = match pidOpt { case Some(pid) => q |> Query.whereEq("product_id", pid) case None => q };
        q2 |> Query.orderByDesc("id")
            |> Query.fetchAllWith(r -> {
                id        = Row.requireInt64("id", r),
                productId = Row.requireInt64("product_id", r),
                email     = Row.requireString("email", r),
                alertType = Row.requireString("alert_type", r),
                notified  = Row.requireInt("notified", r) != 0,
                createdAt = Row.requireString("created_at", r)
            })
    }

    def dbMarkStockAlertsNotified(pid: Int64): Int32 \ {Db, DbError} =
        Update.table("stock_alerts") |> Update.set("notified", 1) |> Update.whereEq("product_id", pid) |> Update.whereEq("notified", 0) |> Update.execute

}
