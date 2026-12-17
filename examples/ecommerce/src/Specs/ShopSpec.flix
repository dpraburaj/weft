pub mod Specs.ShopSpec {
    use Features.Api.AdminApiFeature
    use Specs.AdminContracts
    use Specs.CheckoutContracts
    use Specs.StorefrontContracts
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.SpecUi

    pub def portalUi(): SpecUi =
        SpecUi.make("Weft Commerce — Production E-Commerce Platform", "3.0.0")
            |> SpecUi.withDescription("Executable Domain Rules, Gateway-Agnostic PaymentGateway & Webhooks, Guest Checkout, Dynamic Shipping/Tax, RMA Returns, Pricing & Refund Decision Tables, Fulfillment & Financial State Lifecycles, Admin JWT API Contract Fuzzing & 100% Verified HTTP Coverage")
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
