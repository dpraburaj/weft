pub mod Specs.ShopSpec {
    use Features.Api.AdminApiFeature
    use Specs.AdminContracts
    use Specs.CheckoutContracts
    use Specs.StorefrontContracts
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.SpecUi

    pub def portalUi(): SpecUi =
        SpecUi.make("Weft Commerce — Magento CE 2.4.x Feature-Complete Platform", "4.0.0")
            |> SpecUi.withDescription("Executable Domain Rules, Gateway-Agnostic PaymentGateway, Customer Groups, Volume Tier Pricing, Catalog Price Rules, Table-Rate Shipping, Multi-Store Views & Currency Conversion, Product Comparison, Downloadable Digital Products, Formal Sales Invoices & Credit Memos, URL Rewrites, Search Synonyms, Storefront GraphQL API, Granular Admin ACL, RFC 6238 TOTP 2FA, Cache/Indexers & 100% Verified HTTP Coverage")
            |> SpecUi.withEndpoints(businessEndpointSpecs())

    pub def apiEndpointSpecs(): List[EndpointMeta] =
        List.append(
            StorefrontContracts.apiEndpoints(),
            AdminApiFeature.adminEndpointMetas()
        )

    pub def businessEndpointSpecs(): List[EndpointMeta] =
        List.flatten(
            apiEndpointSpecs() ::
            StorefrontContracts.webEndpoints() ::
            CheckoutContracts.endpoints() ::
            AdminContracts.endpoints() ::
            Nil
        )

}
