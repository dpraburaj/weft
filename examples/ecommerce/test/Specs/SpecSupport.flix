pub mod Specs.SpecSupport {
    use Assert.assertEq
    use Features.Cart.CartStore
    use Shared.Schema
    use Support.DbHarness
    use Support.Fixtures
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.SqliteDb
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.JobQueue
    use weft::Weft.Random
    use weft::Weft.Spec
    use weft::Weft.Spec.Invariant
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.SpecRecord

    ///
    /// Live SQLite executable domain invariants verified automatically after EVERY step and clause!
    ///
    pub def shopInvariants(db: SqliteDb): List[Invariant[{IO, Assert}]] =
        Spec.invariant(
            "Variant inventory stock is never negative in SQLite",
            () -> assertEq(expected = 0i64, DbHarness.negativeStockCount(db))
        ) ::
        Spec.invariant(
            "Every persisted order has positive subtotal and >= 1 line item",
            () -> assertEq(expected = 0i64, DbHarness.invalidOrderIntegrityCount(db))
        ) ::
        Spec.invariant(
            "Every gift card balance stays within [0, initial_cents]",
            () -> assertEq(expected = 0i64, DbHarness.invalidGiftCardBoundsCount(db))
        ) ::
        Nil

    pub def withIsolatedShop(
        f: (SqliteDb, App[IO]) -> JourneyReport \ IO
    ): Result[String, JourneyReport] \ IO =
        Sqlite.withInMemory(db -> {
            let initRes = run {
                Schema.initAndSeed(1000)
            } with Sqlite.runWith(db)
              with DbError.runToResult
              with Random.runWithSecureRandom;
            match initRes {
                case Err((k, msg)) =>
                    Spec.captureJourney("Setup", "Database seed failure", () ->
                        Assert.fail("Database init failed (${k}): ${msg}")
                    )
                case Ok(()) =>
                    let drainState = Health.makeDrainState();
                    let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
                    let wired = DbHarness.wireTestApp(db, drainState, Fixtures.defaultStaticAssets(), app);
                    f(db, wired)
            }
        })

    pub def runShopJourney(
        feature: String,
        rule: String,
        title: String,
        body: (SqliteDb, App[IO]) -> Unit \ {IO, Assert, SpecRecord}
    ): Result[String, JourneyReport] \ IO =
        withIsolatedShop((db, wired) ->
            Spec.captureJourneyUnder(feature, rule, title, () ->
                Spec.withInvariants(shopInvariants(db), () -> body(db, wired))
            )
        )

    pub def cartItemCount(db: SqliteDb, ownerKey: String): Int32 \ IO = {
        let res = run {
            CartStore.countItems(ownerKey)
        } with CartStore.runWithDb
          with JobQueue.runWithDb
          with Sqlite.runWith(db)
          with DbError.runToResult
          with Clock.runWithIO;
        Result.getWithDefault(-1, res)
    }

}
