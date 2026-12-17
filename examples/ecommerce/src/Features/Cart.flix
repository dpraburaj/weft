pub mod Features.Cart {
    use Features.Cart.CartStore
    use Shared.Domain
    use Shared.Domain.{CartSummary, GiftCard, PromoCode, ShippingRate, TaxRule}
    use weft::Weft.OptionalAuth
    use weft::Weft.Session

    pub def activePromo(): Option[PromoCode] \ {Session, CartStore} =
        match Session.get("promo_code") {
            case None    => None
            case Some(c) => CartStore.findPromo(c)
        }

    pub def activeGiftCard(): Option[GiftCard] \ {Session, CartStore} =
        match Session.get("gift_card_code") {
            case None    => None
            case Some(c) => CartStore.findGiftCard(c)
        }

    pub def activeShippingMethod(): String \ Session =
        Session.get("shipping_method") |> Option.getWithDefault("standard")

    pub def activeCartNote(): String \ Session =
        Session.get("cart_note") |> Option.getWithDefault("")

    pub def summaryForOwnerWithRates(
        ownerKey: String,
        shippingMethod: String,
        country: String,
        stateRegion: String,
        freeShipThresholdCents: Int64,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule]
    ): CartSummary \ {Session, CartStore} =
        Domain.summarizeCheckoutWithRates(
            CartStore.getLines(ownerKey),
            activePromo(),
            CartStore.listActiveAutomaticDiscounts(),
            shippingMethod,
            country,
            stateRegion,
            activeGiftCard(),
            freeShipThresholdCents,
            shippingRates,
            taxRules,
            activeCartNote()
        )

    pub def summaryForOwnerWithGeo(
        ownerKey: String,
        shippingMethod: String,
        country: String,
        stateRegion: String,
        freeShipThresholdCents: Int64
    ): CartSummary \ {Session, CartStore} =
        summaryForOwnerWithRates(ownerKey, shippingMethod, country, stateRegion, freeShipThresholdCents, Nil, Nil)

    pub def summaryForOwner(ownerKey: String): CartSummary \ {Session, CartStore} =
        summaryForOwnerWithGeo(ownerKey, activeShippingMethod(), "", "", 7500i64)

    pub def currentSummary(): CartSummary \ {OptionalAuth, Session, CartStore} =
        match Shared.CartContext.existingOwner() {
            case None =>
                Domain.summarizeCheckout(
                    Nil,
                    activePromo(),
                    CartStore.listActiveAutomaticDiscounts(),
                    activeShippingMethod(),
                    "",
                    "",
                    activeGiftCard(),
                    7500i64,
                    activeCartNote()
                )
            case Some(owner) => summaryForOwner(owner)
        }

}
