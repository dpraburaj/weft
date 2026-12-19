pub mod Features.Catalog.TransferAndMetaStore {
    use Features.Catalog.InventoryStore
    use Features.Catalog.TransferAndMetaStore
    use Shared.Domain
    use Shared.Domain.{InventoryLevel, InventoryTransfer, Metafield, MetaobjectDef, MetaobjectEntry}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for Inventory Transfers / Purchase Orders and Custom Data (Metafields & Metaobjects).
    ///
    pub eff TransferAndMetaStore {
        def listTransfers(): List[InventoryTransfer]
        def createTransfer(refCode: String, srcLoc: String, dstLoc: String, supplier: String, variantId: Int64, qtyOrdered: Int32, note: String): Int64
        def markTransferInTransit(id: Int64): Option[InventoryTransfer]
        def receiveTransfer(id: Int64, qtyReceived: Int32): Option[InventoryTransfer]
        def cancelTransfer(id: Int64): Option[InventoryTransfer]

        def listInventoryLevels(variantIdOpt: Option[Int64]): List[InventoryLevel]
        def setInventoryLevel(variantId: Int64, locationId: Int64, locationName: String, available: Int32): InventoryLevel

        def listMetaobjectDefs(): List[MetaobjectDef]
        def createMetaobjectDef(typeCode: String, name: String, fieldsSpec: String): Int64
        def listMetaobjectEntries(typeCodeOpt: Option[String], onlyVisible: Bool): List[MetaobjectEntry]
        def saveMetaobjectEntry(typeCode: String, handle: String, fieldsJson: String, storefrontVisible: Bool): Int64

        def listMetafields(ownerType: String, ownerId: Int64, onlyVisible: Bool): List[Metafield]
        def listAllMetafields(): List[Metafield]
        def saveMetafield(ownerType: String, ownerId: Int64, namespace: String, fieldKey: String, valueType: String, fieldValue: String, storefrontVisible: Bool): Int64
        def deleteMetafield(id: Int64): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - TransferAndMetaStore) + InventoryStore =
        region rc {
            let trRef = Ref.fresh(rc, (Nil: List[InventoryTransfer]));
            let lvlRef = Ref.fresh(rc, (Nil: List[InventoryLevel]));
            let mdRef = Ref.fresh(rc, Domain.defaultMetaobjectDefs());
            let meRef = Ref.fresh(rc, Domain.defaultMetaobjectEntries());
            let mfRef = Ref.fresh(rc, Domain.defaultMetafields());
            let nextTr = Ref.fresh(rc, 1i64);
            let nextLvl = Ref.fresh(rc, 1i64);
            let nextMd = Ref.fresh(rc, 2i64);
            let nextMe = Ref.fresh(rc, 2i64);
            let nextMf = Ref.fresh(rc, 3i64);

            def upsertLevelPure(vid: Int64, lid: Int64, lnm: String, deltaOrSet: Int32, isDelta: Bool): InventoryLevel \ {Read[rc], Write[rc]} = {
                match List.find(lv -> lv#variantId == vid and lv#locationId == lid, Ref.get(lvlRef)) {
                    case Some(ex) =>
                        let nextAvail = Int32.max(0, if (isDelta) ex#available + deltaOrSet else deltaOrSet);
                        let upd = { available = nextAvail, locationName = lnm | ex };
                        Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), lvlRef);
                        upd
                    case None =>
                        let id = Ref.get(nextLvl);
                        Ref.put(id + 1i64, nextLvl);
                        let lv: InventoryLevel = {
                            id = id, variantId = vid, locationId = lid, locationName = lnm,
                            available = Int32.max(0, deltaOrSet), committed = 0, updatedAt = "2026-01-01"
                        };
                        Ref.transform(xs -> List.append(xs, lv :: Nil), lvlRef);
                        lv
                }
            };

            run {
                f()
            } with handler TransferAndMetaStore {
                def listTransfers(k) = k(Ref.get(trRef))
                def createTransfer(rf, src, dst, sup, vid, qo, nt, k) = {
                    let id = Ref.get(nextTr);
                    Ref.put(id + 1i64, nextTr);
                    let tr: InventoryTransfer = {
                        id = id, reference = rf, sourceLocation = src, destinationLocation = dst,
                        supplierName = sup, variantId = vid, qtyOrdered = Int32.max(1, qo),
                        qtyReceived = 0, status = "draft", note = nt, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> tr :: xs, trRef);
                    k(id)
                }
                def markTransferInTransit(id, k) =
                    match List.find(t -> t#id == id, Ref.get(trRef)) {
                        case None => k(None)
                        case Some(t) =>
                            let upd = { status = "in_transit" | t };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), trRef);
                            k(Some(upd))
                    }
                def receiveTransfer(id, qtyRec, k) =
                    match List.find(t -> t#id == id, Ref.get(trRef)) {
                        case None => k(None)
                        case Some(t) if t#status == "received" or t#status == "cancelled" => k(Some(t))
                        case Some(t) =>
                            let q = Int32.max(1, qtyRec);
                            let locs = InventoryStore.listLocations();
                            let srcLocOpt = List.find(l -> String.toLowerCase(l#name) == String.toLowerCase(t#sourceLocation), locs);
                            let dstLocOpt = List.find(l -> String.toLowerCase(l#name) == String.toLowerCase(t#destinationLocation), locs);
                            match (srcLocOpt, dstLocOpt) {
                                case (Some(sl), Some(dl)) if sl#id != dl#id =>
                                    let _ = upsertLevelPure(t#variantId, sl#id, sl#name, 0 - q, true);
                                    let _ = upsertLevelPure(t#variantId, dl#id, dl#name, q, true);
                                    ()
                                case _ =>
                                    let _ = InventoryStore.adjustVariantStock(t#variantId, q, "transfer_receive", t#destinationLocation, "Received transfer ${t#reference}");
                                    Option.forEach(dl -> { let _ = upsertLevelPure(t#variantId, dl#id, dl#name, q, true); () }, dstLocOpt)
                            };
                            let upd = { qtyReceived = t#qtyReceived + q, status = "received" | t };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), trRef);
                            k(Some(upd))
                    }
                def cancelTransfer(id, k) =
                    match List.find(t -> t#id == id, Ref.get(trRef)) {
                        case None => k(None)
                        case Some(t) =>
                            let upd = { status = "cancelled" | t };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), trRef);
                            k(Some(upd))
                    }
                def listInventoryLevels(vidOpt, k) =
                    k(match vidOpt {
                        case Some(vid) => List.filter(lv -> lv#variantId == vid, Ref.get(lvlRef))
                        case None      => Ref.get(lvlRef)
                    })
                def setInventoryLevel(vid, lid, lnm, avail, k) =
                    k(upsertLevelPure(vid, lid, lnm, avail, false))
                def listMetaobjectDefs(k) = k(Ref.get(mdRef))
                def createMetaobjectDef(tc, nm, fs, k) = {
                    let id = Ref.get(nextMd);
                    Ref.put(id + 1i64, nextMd);
                    let d: MetaobjectDef = { id = id, typeCode = tc, name = nm, fieldsSpec = fs, createdAt = "2026-01-01" };
                    Ref.transform(xs -> List.append(xs, d :: Nil), mdRef);
                    k(id)
                }
                def listMetaobjectEntries(tcOpt, onlyVis, k) = {
                    let xs = Ref.get(meRef)
                        |> List.filter(e -> match tcOpt { case Some(tc) => e#typeCode == tc case None => true })
                        |> List.filter(e -> not onlyVis or e#storefrontVisible);
                    k(xs)
                }
                def saveMetaobjectEntry(tc, handle, fj, vis, k) = {
                    match List.find(e -> e#typeCode == tc and e#handle == handle, Ref.get(meRef)) {
                        case Some(ex) =>
                            let upd = { fieldsJson = fj, storefrontVisible = vis | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), meRef);
                            k(ex#id)
                        case None =>
                            let id = Ref.get(nextMe);
                            Ref.put(id + 1i64, nextMe);
                            let entry: MetaobjectEntry = {
                                id = id, typeCode = tc, handle = handle, fieldsJson = fj,
                                storefrontVisible = vis, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> List.append(xs, entry :: Nil), meRef);
                            k(id)
                    }
                }
                def listMetafields(ot, oid, onlyVis, k) =
                    k(Ref.get(mfRef) |> List.filter(m -> m#ownerType == ot and m#ownerId == oid and (not onlyVis or m#storefrontVisible)))
                def listAllMetafields(k) = k(Ref.get(mfRef))
                def saveMetafield(ot, oid, ns, fk, vt, fv, vis, k) = {
                    match List.find(m -> m#ownerType == ot and m#ownerId == oid and m#namespace == ns and m#fieldKey == fk, Ref.get(mfRef)) {
                        case Some(ex) =>
                            let upd = { valueType = vt, fieldValue = fv, storefrontVisible = vis | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), mfRef);
                            k(ex#id)
                        case None =>
                            let id = Ref.get(nextMf);
                            Ref.put(id + 1i64, nextMf);
                            let mf: Metafield = {
                                id = id, ownerType = ot, ownerId = oid, namespace = ns, fieldKey = fk,
                                valueType = vt, fieldValue = fv, storefrontVisible = vis, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> List.append(xs, mf :: Nil), mfRef);
                            k(id)
                    }
                }
                def deleteMetafield(id, k) = {
                    let before = List.length(Ref.get(mfRef));
                    Ref.transform(xs -> List.filter(m -> m#id != id, xs), mfRef);
                    k(List.length(Ref.get(mfRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - TransferAndMetaStore) + {Db, DbError, InventoryStore} =
        run {
            f()
        } with handler TransferAndMetaStore {
            def listTransfers(k)                              = k(dbListTransfers())
            def createTransfer(rf, s, d, sup, v, q, n, k)     = k(dbCreateTransfer(rf, s, d, sup, v, q, n))
            def markTransferInTransit(id, k)                  = k(dbSetTransferStatus(id, "in_transit"))
            def receiveTransfer(id, q, k)                     = k(dbReceiveTransfer(id, q))
            def cancelTransfer(id, k)                         = k(dbSetTransferStatus(id, "cancelled"))
            def listInventoryLevels(vidOpt, k)                = k(dbListLevels(vidOpt))
            def setInventoryLevel(vid, lid, lnm, av, k)       = k(dbSetLevel(vid, lid, lnm, av))
            def listMetaobjectDefs(k)                         = k(dbListMetaDefs())
            def createMetaobjectDef(tc, nm, fs, k)            = k(dbCreateMetaDef(tc, nm, fs))
            def listMetaobjectEntries(tcOpt, vis, k)          = k(dbListMetaEntries(tcOpt, vis))
            def saveMetaobjectEntry(tc, h, fj, vis, k)        = k(dbSaveMetaEntry(tc, h, fj, vis))
            def listMetafields(ot, oid, vis, k)               = k(dbListMetafields(ot, oid, vis))
            def listAllMetafields(k)                          = k(dbListAllMetafields())
            def saveMetafield(ot, oi, ns, fk, vt, fv, v, k)   = k(dbSaveMetafield(ot, oi, ns, fk, vt, fv, v))
            def deleteMetafield(id, k)                        = k(dbDeleteMetafield(id))
        }

    def trFromRow(r: Row): InventoryTransfer \ DbError = {
        id = Row.requireInt64("id", r),
        reference = Row.requireString("reference", r),
        sourceLocation = Row.requireString("source_location", r),
        destinationLocation = Row.requireString("destination_location", r),
        supplierName = Row.requireString("supplier_name", r),
        variantId = Row.requireInt64("variant_id", r),
        qtyOrdered = Row.requireInt("qty_ordered", r),
        qtyReceived = Row.requireInt("qty_received", r),
        status = Row.requireString("status", r),
        note = Row.requireString("note", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbListTransfers(): List[InventoryTransfer] \ {Db, DbError} =
        Query.table("inventory_transfers") |> Query.orderByDesc("id") |> Query.fetchAllWith(trFromRow)

    def dbCreateTransfer(rf: String, src: String, dst: String, sup: String, vid: Int64, qo: Int32, nt: String): Int64 \ {Db, DbError} =
        Insert.table("inventory_transfers")
            |> Insert.set("reference", rf)
            |> Insert.set("source_location", src)
            |> Insert.set("destination_location", dst)
            |> Insert.set("supplier_name", sup)
            |> Insert.set("variant_id", vid)
            |> Insert.set("qty_ordered", Int32.max(1, qo))
            |> Insert.set("qty_received", 0)
            |> Insert.set("status", "draft")
            |> Insert.set("note", nt)
            |> Insert.insertAndGetId

    def dbSetTransferStatus(id: Int64, status: String): Option[InventoryTransfer] \ {Db, DbError} = {
        let _ = Update.table("inventory_transfers")
            |> Update.set("status", status)
            |> Update.whereEq("id", id)
            |> Update.execute;
        Query.table("inventory_transfers") |> Query.whereEq("id", id) |> Query.fetchOneWith(trFromRow)
    }

    def lvlFromRow(r: Row): InventoryLevel \ DbError = {
        id = Row.requireInt64("id", r),
        variantId = Row.requireInt64("variant_id", r),
        locationId = Row.requireInt64("location_id", r),
        locationName = Row.requireString("location_name", r),
        available = Row.requireInt("available", r),
        committed = Row.requireInt("committed", r),
        updatedAt = Row.requireString("updated_at", r)
    }

    def dbListLevels(vidOpt: Option[Int64]): List[InventoryLevel] \ {Db, DbError} = {
        let q0 = Query.table("inventory_levels");
        let q1 = match vidOpt { case Some(vid) => Query.whereEq("variant_id", vid, q0) case None => q0 };
        q1 |> Query.orderByAsc("variant_id") |> Query.orderByAsc("location_id") |> Query.fetchAllWith(lvlFromRow)
    }

    def dbUpsertLevel(vid: Int64, lid: Int64, lnm: String, valInt: Int32, isDelta: Bool): InventoryLevel \ {Db, DbError} = {
        let exOpt = Query.table("inventory_levels")
            |> Query.whereEq("variant_id", vid)
            |> Query.whereEq("location_id", lid)
            |> Query.fetchOneWith(lvlFromRow);
        match exOpt {
            case Some(ex) =>
                let nextAvail = Int32.max(0, if (isDelta) ex#available + valInt else valInt);
                let _ = Update.table("inventory_levels")
                    |> Update.set("location_name", lnm)
                    |> Update.set("available", nextAvail)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                { available = nextAvail, locationName = lnm | ex }
            case None =>
                let nextAvail = Int32.max(0, valInt);
                let id = Insert.table("inventory_levels")
                    |> Insert.set("variant_id", vid)
                    |> Insert.set("location_id", lid)
                    |> Insert.set("location_name", lnm)
                    |> Insert.set("available", nextAvail)
                    |> Insert.set("committed", 0)
                    |> Insert.insertAndGetId;
                { id = id, variantId = vid, locationId = lid, locationName = lnm, available = nextAvail, committed = 0, updatedAt = "now" }
        }
    }

    def dbSetLevel(vid: Int64, lid: Int64, lnm: String, avail: Int32): InventoryLevel \ {Db, DbError} =
        dbUpsertLevel(vid, lid, lnm, avail, false)

    def dbReceiveTransfer(id: Int64, qtyRec: Int32): Option[InventoryTransfer] \ {Db, DbError, InventoryStore} =
        match Query.table("inventory_transfers") |> Query.whereEq("id", id) |> Query.fetchOneWith(trFromRow) {
            case None => None
            case Some(t) if t#status == "received" or t#status == "cancelled" => Some(t)
            case Some(t) =>
                let q = Int32.max(1, qtyRec);
                let locs = InventoryStore.listLocations();
                let srcLocOpt = List.find(l -> String.toLowerCase(l#name) == String.toLowerCase(t#sourceLocation), locs);
                let dstLocOpt = List.find(l -> String.toLowerCase(l#name) == String.toLowerCase(t#destinationLocation), locs);
                match (srcLocOpt, dstLocOpt) {
                    case (Some(sl), Some(dl)) if sl#id != dl#id =>
                        let _ = dbUpsertLevel(t#variantId, sl#id, sl#name, 0 - q, true);
                        let _ = dbUpsertLevel(t#variantId, dl#id, dl#name, q, true);
                        ()
                    case _ =>
                        let _ = InventoryStore.adjustVariantStock(t#variantId, q, "transfer_receive", t#destinationLocation, "Received transfer ${t#reference}");
                        Option.forEach(dl -> { let _ = dbUpsertLevel(t#variantId, dl#id, dl#name, q, true); () }, dstLocOpt)
                };
                let _ = Update.table("inventory_transfers")
                    |> Update.set("qty_received", t#qtyReceived + q)
                    |> Update.set("status", "received")
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                Query.table("inventory_transfers") |> Query.whereEq("id", id) |> Query.fetchOneWith(trFromRow)
        }

    def dbListMetaDefs(): List[MetaobjectDef] \ {Db, DbError} =
        Query.table("metaobject_definitions")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r),
                typeCode = Row.requireString("type_code", r),
                name = Row.requireString("name", r),
                fieldsSpec = Row.requireString("fields_spec", r),
                createdAt = Row.requireString("created_at", r)
            })

    def dbCreateMetaDef(tc: String, nm: String, fs: String): Int64 \ {Db, DbError} =
        Insert.table("metaobject_definitions")
            |> Insert.set("type_code", tc)
            |> Insert.set("name", nm)
            |> Insert.set("fields_spec", fs)
            |> Insert.onConflictDoNothing("type_code" :: Nil)
            |> Insert.insertAndGetId

    def meFromRow(r: Row): MetaobjectEntry \ DbError = {
        id = Row.requireInt64("id", r),
        typeCode = Row.requireString("type_code", r),
        handle = Row.requireString("handle", r),
        fieldsJson = Row.requireString("fields_json", r),
        storefrontVisible = Row.requireInt("storefront_visible", r) != 0,
        createdAt = Row.requireString("created_at", r)
    }

    def dbListMetaEntries(tcOpt: Option[String], onlyVis: Bool): List[MetaobjectEntry] \ {Db, DbError} = {
        let q0 = Query.table("metaobject_entries");
        let q1 = match tcOpt { case Some(tc) => Query.whereEq("type_code", tc, q0) case None => q0 };
        let q2 = if (onlyVis) Query.whereEq("storefront_visible", 1, q1) else q1;
        q2 |> Query.orderByAsc("id") |> Query.fetchAllWith(meFromRow)
    }

    def dbSaveMetaEntry(tc: String, h: String, fj: String, vis: Bool): Int64 \ {Db, DbError} = {
        let exOpt = Query.table("metaobject_entries")
            |> Query.whereEq("type_code", tc)
            |> Query.whereEq("handle", h)
            |> Query.fetchOneWith(meFromRow);
        match exOpt {
            case Some(ex) =>
                let _ = Update.table("metaobject_entries")
                    |> Update.set("fields_json", fj)
                    |> Update.set("storefront_visible", if (vis) 1 else 0)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                ex#id
            case None =>
                Insert.table("metaobject_entries")
                    |> Insert.set("type_code", tc)
                    |> Insert.set("handle", h)
                    |> Insert.set("fields_json", fj)
                    |> Insert.set("storefront_visible", if (vis) 1 else 0)
                    |> Insert.insertAndGetId
        }
    }

    def mfFromRow(r: Row): Metafield \ DbError = {
        id = Row.requireInt64("id", r),
        ownerType = Row.requireString("owner_type", r),
        ownerId = Row.requireInt64("owner_id", r),
        namespace = Row.requireString("namespace", r),
        fieldKey = Row.requireString("field_key", r),
        valueType = Row.requireString("value_type", r),
        fieldValue = Row.requireString("field_value", r),
        storefrontVisible = Row.requireInt("storefront_visible", r) != 0,
        createdAt = Row.requireString("created_at", r)
    }

    def dbListMetafields(ot: String, oid: Int64, onlyVis: Bool): List[Metafield] \ {Db, DbError} = {
        let q0 = Query.table("metafields") |> Query.whereEq("owner_type", ot) |> Query.whereEq("owner_id", oid);
        let q1 = if (onlyVis) Query.whereEq("storefront_visible", 1, q0) else q0;
        q1 |> Query.orderByAsc("namespace") |> Query.orderByAsc("field_key") |> Query.fetchAllWith(mfFromRow)
    }

    def dbListAllMetafields(): List[Metafield] \ {Db, DbError} =
        Query.table("metafields") |> Query.orderByDesc("id") |> Query.fetchAllWith(mfFromRow)

    def dbSaveMetafield(ot: String, oid: Int64, ns: String, fk: String, vt: String, fv: String, vis: Bool): Int64 \ {Db, DbError} = {
        let exOpt = Query.table("metafields")
            |> Query.whereEq("owner_type", ot)
            |> Query.whereEq("owner_id", oid)
            |> Query.whereEq("namespace", ns)
            |> Query.whereEq("field_key", fk)
            |> Query.fetchOneWith(mfFromRow);
        match exOpt {
            case Some(ex) =>
                let _ = Update.table("metafields")
                    |> Update.set("value_type", vt)
                    |> Update.set("field_value", fv)
                    |> Update.set("storefront_visible", if (vis) 1 else 0)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                ex#id
            case None =>
                Insert.table("metafields")
                    |> Insert.set("owner_type", ot)
                    |> Insert.set("owner_id", oid)
                    |> Insert.set("namespace", ns)
                    |> Insert.set("field_key", fk)
                    |> Insert.set("value_type", vt)
                    |> Insert.set("field_value", fv)
                    |> Insert.set("storefront_visible", if (vis) 1 else 0)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteMetafield(id: Int64): Bool \ {Db, DbError} =
        Delete.table("metafields") |> Delete.whereEq("id", id) |> Delete.execute > 0
}
