mod Specs.SpecRunner {
    use Assert.{assertEq, assertTrue}
    use Shared.TableCodecs
    use Specs.CheckoutAndPaymentSpecs
    use Specs.MagentoCeSpecs
    use Specs.OrderLifecycleSpecs
    use Specs.PricingAndCartSpecs
    use Specs.ShopSpec
    use Specs.StorefrontAndApiSpecs
    use Support.DbHarness
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.HtmlDoc
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecUi
    use weft::Weft.Sql.TableCodec
    use weft::Weft.TestAssert
    use weft::Weft.TestClient

    def executeFullSpecSuite(): Result[String, (SpecReport, String)] \ IO = {
        let runners: List[Unit -> Result[String, JourneyReport] \ IO] =
            List.flatten(
                PricingAndCartSpecs.runners() ::
                CheckoutAndPaymentSpecs.runners() ::
                OrderLifecycleSpecs.runners() ::
                StorefrontAndApiSpecs.runners() ::
                MagentoCeSpecs.runners() ::
                Nil
            );

        def collect(rem: List[Unit -> Result[String, JourneyReport] \ IO], acc: List[JourneyReport]): Result[String, List[JourneyReport]] \ IO =
            match rem {
                case Nil => Ok(List.reverse(acc))
                case f :: rest =>
                    match f() {
                        case Err(e) => Err(e)
                        case Ok(j)  => collect(rest, j :: acc)
                    }
            };

        match collect(runners, Nil) {
            case Err(e) => Err(e)
            case Ok(allJourneys) =>
                let rep = Spec.report("Weft Commerce — Magento CE 2.4.x Specification", "4.0.0", allJourneys)
                    |> Spec.withReportDescription("Pricing, Tax, Gift Card & Refund Decision Tables, Guest Checkout & Gateway-Agnostic Webhooks, Fulfillment & Financial State Lifecycles, Magento CE Enterprise Features (GraphQL, Compare, Multi-Store, Tier Pricing, Downloads, Invoices, Credit Memos, ACL/2FA, Indexers), Generative Admin API Contract Fuzzing, Runtime SQLite Invariants & 100% Route Coverage.")
                    |> Spec.withRouteCoverage(ShopSpec.businessEndpointSpecs());

                let portal = ShopSpec.portalUi()
                    |> SpecUi.withReport(rep);

                match SpecUi.writeArtifacts("build", portal) {
                    case Err(e) => Err(e)
                    case Ok(()) => Ok((rep, HtmlDoc.toHtmlString(SpecUi.renderHtml(portal))))
                }
        }
    }

    @Test
    pub def testFullEcommerceDomainAndWireSpecifications(): Unit \ {IO, Assert} =
        match executeFullSpecSuite() {
            case Err(msg) => Assert.fail(msg)
            case Ok((rep, html)) =>
                Spec.assertAll(rep);
                Spec.assertFullCoverage(rep);
                Spec.assertFullOutcomeCoverage(rep);
                assertEq(expected = 15, Spec.reportTotalJourneys(rep));
                assertEq(expected = 100, Spec.coveragePercent(rep));
                assertEq(expected = 100, Spec.outcomeCoveragePercent(rep));
                assertEq(expected = 3, List.length(Spec.reportInvariants(rep)));
                assertTrue(String.contains({substr = "Weft Commerce"}, html));
                assertTrue(String.contains({substr = "state-svg"}, html));
                assertTrue(String.contains({substr = "100% route coverage"}, html));

                DbHarness.withTestEnv((_db, app) -> {
                    let specsRes = TestClient.get("/_specs", app);
                    TestAssert.ok(specsRes);
                    TestAssert.bodyContains("VERIFIED", specsRes);
                    TestAssert.ok(TestClient.get("/_specs/swagger", app));
                    TestAssert.ok(TestClient.get("/_specs/openapi.json", app));
                    TestAssert.ok(TestClient.get("/_specs/spec.md", app));
                    TestAssert.ok(TestClient.get("/_specs/report.json", app))
                })
        }

    @Test
    pub def testLiveSqliteSchemaMatchesAllTableCodecs(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, _app) -> {
            let checkRes = run {
                TableCodec.assertAllSqlite(TableCodecs.allTableMetas())
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match checkRes {
                case Ok(())        => ()
                case Err((_, msg)) => Assert.fail("Schema verification DB error: ${msg}")
            }
        })

}
