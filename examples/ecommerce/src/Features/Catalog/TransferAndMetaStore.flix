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
