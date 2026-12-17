pub mod Features.Payments.Drivers.SandboxDriver {
    use Features.Payments.Drivers.RazorpayDriver
    use Features.Payments.Drivers.StripeDriver
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError
    }

    ///
    /// Deterministic pure / sandbox `PaymentGateway` handler for local development and tests:
    /// - `paymentMethod == "manual"` -> pending manual payment (`manual_<n>`)
    /// - `paymentToken == "tok_declined"` -> `Err("Your card was declined.")`
    /// - `paymentToken == "tok_insufficient_funds"` -> `Err("Card declined: insufficient funds.")`
    /// - `paymentToken == "tok_authorize_only"` -> authorized payment (`authorized`, ready for capture)
    /// - Any other token -> instant succeeded charge (`pay_sandbox_<n>`)
    ///
    /// Also dispatches inbound webhook verification & parsing across all bundled provider formats
    /// (`stripe`, `razorpay`, or canonical `generic` / `sandbox` / custom slugs) so any provider's
    /// webhook flow can be verified without external API keys.
    ///
    pub def runGateway(webhookSecret: String, f: Unit -> a \ ef): a \ (ef - PaymentGateway) =
        region rc {
            let seqRef = Ref.fresh(rc, 1000i64);
            run {
                f()
            } with handler PaymentGateway {
                def providerName(k) = k("sandbox")
                def charge(amountCents, _currency, paymentMethod, paymentToken, _idem, _desc, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    if (amountCents <= 0i64)
                        k(Ok({ gateway = "gift_card", gatewayRef = "gc_${n}", kind = "sale", status = "succeeded" }))
                    else if (paymentMethod == "manual")
                        k(Ok({ gateway = "manual", gatewayRef = "manual_${n}", kind = "authorization", status = "pending" }))
                    else if (paymentToken == "tok_declined")
                        k(Err("Your card was declined."))
                    else if (paymentToken == "tok_insufficient_funds")
                        k(Err("Card declined: insufficient funds."))
                    else if (paymentToken == "tok_authorize_only")
                        k(Ok({ gateway = "sandbox", gatewayRef = "pay_auth_${n}", kind = "authorization", status = "authorized" }))
                    else
                        k(Ok({ gateway = "sandbox", gatewayRef = "pay_sandbox_${n}", kind = "sale", status = "succeeded" }))
                }
                def capture(gatewayRef, _amountCents, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    k(Ok({ gateway = "sandbox", gatewayRef = "${gatewayRef}_cap_${n}", kind = "capture", status = "succeeded" }))
                }
                def refund(gatewayRef, _amountCents, _reason, k) = {
                    let n = Ref.get(seqRef);
                    Ref.put(n + 1i64, seqRef);
                    k(Ok({ gateway = "sandbox", gatewayRef = "re_${n}_${gatewayRef}", kind = "refund", status = "succeeded" }))
                }
                def verifyAndParseWebhook(provider, rawPayload, headers, k) = {
                    let normProvider = String.toLowerCase(String.trim(provider));
                    let res: Result[PaymentWebhookError, NormalizedPaymentEvent] = match normProvider {
                        case "stripe"   => StripeDriver.verifyAndParseWebhook(webhookSecret, rawPayload, headers)
                        case "razorpay" => RazorpayDriver.verifyAndParseWebhook(webhookSecret, rawPayload, headers)
                        case other      => PaymentGateway.verifyAndParseGenericWebhook(webhookSecret, other, rawPayload, headers)
                    };
                    k(res)
                }
            }
        }

}
