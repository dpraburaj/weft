pub mod Specs.AdminContracts {
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.Status

    pub def endpoints(): List[EndpointMeta] = {
        let adminDashEp = Endpoint.get("/admin")
            |> Endpoint.summary("Open Merchant Admin dashboard")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.seeOther(), "Unauthenticated visitors redirected to /login")
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access");
        let adminStockEp = Endpoint.post("/admin/products/:id/stock")
            |> Endpoint.summary("Update product warehouse stock")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access");
        let adminOrderStatusEp = Endpoint.post("/admin/orders/:id/status")
            |> Endpoint.summary("Transition order fulfillment status")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access")
            |> Endpoint.errorResponse(Status.badRequest(), "Undeclared order fulfillment status")
            |> Endpoint.errorResponse(Status.notFound(), "Order ID does not exist");
        let adminOrdersCsvEp = Endpoint.get("/admin/orders/export.csv")
            |> Endpoint.summary("Export all orders as RFC 4180 CSV for accounting")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.textResponse(Status.ok());
        let adminProductsCsvEp = Endpoint.get("/admin/products/export.csv")
            |> Endpoint.summary("Export full product catalog as RFC 4180 CSV")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.textResponse(Status.ok());
        let metricsEp = Endpoint.get("/metrics")
            |> Endpoint.summary("Prometheus / OpenMetrics scrape endpoint")
            |> Endpoint.tag("Observability")
            |> Endpoint.textResponse(Status.ok());
        let healthzEp = Endpoint.get("/healthz")
            |> Endpoint.summary("Kubernetes liveness probe")
            |> Endpoint.tag("Observability")
            |> Endpoint.textResponse(Status.ok());
        let readyzEp = Endpoint.get("/readyz")
            |> Endpoint.summary("Kubernetes readiness probe with SQLite ping & shutdown DrainState")
            |> Endpoint.tag("Observability")
            |> Endpoint.textResponse(Status.ok());

        let adminPricingEp = Endpoint.get("/admin/pricing")
            |> Endpoint.summary("Manage Customer Groups, Volume Tier Prices, Catalog Price Rules & Table-Rate Shipping")
            |> Endpoint.tag("Magento Admin")
            |> Endpoint.htmlResponse(Status.ok());
        let adminSecurityEp = Endpoint.get("/admin/security")
            |> Endpoint.summary("Manage Granular Admin ACL Roles & RFC 6238 TOTP Two-Factor Authentication")
            |> Endpoint.tag("Magento Admin")
            |> Endpoint.htmlResponse(Status.ok());
        let adminSystemEp = Endpoint.get("/admin/system")
            |> Endpoint.summary("Manage Storefront Cache, Catalog/Inventory Indexers & Customer Stock Alerts")
            |> Endpoint.tag("Magento Admin")
            |> Endpoint.htmlResponse(Status.ok());
        let adminInvoicesEp = Endpoint.get("/admin/invoices")
            |> Endpoint.summary("Manage formal numbered Sales Invoices (INV-*)")
            |> Endpoint.tag("Magento Admin")
            |> Endpoint.htmlResponse(Status.ok());
        let adminCreditMemosEp = Endpoint.get("/admin/credit-memos")
            |> Endpoint.summary("Manage formal numbered Credit Memos (CM-*)")
            |> Endpoint.tag("Magento Admin")
            |> Endpoint.htmlResponse(Status.ok());

        Endpoint.meta(adminDashEp) ::
        Endpoint.meta(adminStockEp) ::
        Endpoint.meta(adminOrderStatusEp) ::
        Endpoint.meta(adminOrdersCsvEp) ::
        Endpoint.meta(adminProductsCsvEp) ::
        Endpoint.meta(adminPricingEp) ::
        Endpoint.meta(adminSecurityEp) ::
        Endpoint.meta(adminSystemEp) ::
        Endpoint.meta(adminInvoicesEp) ::
        Endpoint.meta(adminCreditMemosEp) ::
        Endpoint.meta(metricsEp) ::
        Endpoint.meta(healthzEp) ::
        Endpoint.meta(readyzEp) ::
        Nil
    }

}
