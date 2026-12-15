mod TestSpecDriven {
    use Assert.assertEq
    use Assert.assertTrue
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.Spec
    use weft::Weft.SpecTrace
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects

    @Test
    def testExecutableBehavioralSpecAndFullCoverage(): Unit \ Assert = {
        let report = SpecDriven.runLiveSpecsPure();
        Spec.assertAll(report);
        Spec.assertFullCoverage(report);
        assertEq(expected = 5, Spec.reportTotalScenarios(report));
        assertEq(expected = 100, Spec.coveragePercent(report));

        let md = Spec.toMarkdown(report);
        assertTrue(String.contains({substr = "Support Tickets API"}, md));
        assertTrue(String.contains({substr = "App->>JobQueue: enqueue"}, md))
    }

    @Test
    def testUnifiedSpecUiPortalRoutes(): Unit \ Assert = {
        let app = SpecDriven.buildApp();
        let runReq = path ->
            run { TestClient.get(path, app) }
                with SpecTrace.runSilent
                with SpecDriven.runPureTicketStore
                with JobQueue.runWithStore
                with JobStore.runPure
                with TestEffects.runStandard(1000i64, 42i64);

        let home = runReq("/_specs");
        TestAssert.ok(home);
        TestAssert.bodyContains("Support Tickets API", home);
        TestAssert.bodyContains("5/5 scenarios passing", home);
        TestAssert.bodyContains("100% route coverage", home);
        TestAssert.bodyContains("Opening a ticket persists it and enqueues triage", home);
        TestAssert.bodyContains("Business Guarantees", home);
        TestAssert.bodyContains("seq-svg", home);
        TestAssert.bodyContains("/_specs/swagger", home);

        let swagger = runReq("/_specs/swagger");
        TestAssert.ok(swagger);
        TestAssert.bodyContains("/_specs/openapi.json", swagger);

        let oa = runReq("/_specs/openapi.json");
        TestAssert.ok(oa);
        TestAssert.bodyContains("/api/tickets/{id}/close", oa);
        TestAssert.bodyContains("CreateTicket", oa);

        let md = runReq("/_specs/spec.md");
        TestAssert.ok(md);
        TestAssert.bodyContains("# Support Tickets API (v1.0.0)", md)
    }

}
