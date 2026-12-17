pub mod Shared.Mailer {
    use weft::Weft.Email
    use weft::Weft.View

    pub def senderAddress(): String = "orders@weftcommerce.example"

    pub def orderConfirmationEmail(
        to: String,
        customerName: String,
        orderNumber: String,
        totalDisplay: String
    ): Email = {
        let html = View.page(
            "Order ${orderNumber} Confirmed",
            View.main_(Vector#{
                View.h1Text("Thank you for your order, ${customerName}!"),
                View.pText("Your order ${orderNumber} totaling ${totalDisplay} is confirmed."),
                View.pText("We are preparing your items and will email you with tracking once fulfilled.")
            })
        );
        Email.make(senderAddress(), to, "Order ${orderNumber} Confirmed")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, thank you for your order ${orderNumber} totaling ${totalDisplay}. We are preparing your order now!")
            |> Email.withHtml(html)
    }

    pub def orderStatusEmail(
        to: String,
        customerName: String,
        orderNumber: String,
        status: String
    ): Email = {
        let html = View.page(
            "Order ${orderNumber} Update",
            View.main_(Vector#{
                View.h1Text("Order ${orderNumber} is now ${status}"),
                View.pText("Hi ${customerName}, your order ${orderNumber} status has been updated to: ${status}.")
            })
        );
        Email.make(senderAddress(), to, "Order ${orderNumber} is now ${status}")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, your order ${orderNumber} status has been updated to: ${status}.")
            |> Email.withHtml(html)
    }

    pub def fulfillmentTrackingEmail(
        to: String,
        customerName: String,
        orderNumber: String,
        carrier: String,
        trackingNumber: String
    ): Email = {
        let html = View.page(
            "Order ${orderNumber} Shipped",
            View.main_(Vector#{
                View.h1Text("Your order ${orderNumber} is on the way!"),
                View.pText("Hi ${customerName}, your shipment has been dispatched via ${carrier}."),
                View.pText("Tracking number: ${trackingNumber}")
            })
        );
        Email.make(senderAddress(), to, "Order ${orderNumber} shipped via ${carrier} (${trackingNumber})")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, order ${orderNumber} shipped via ${carrier}. Tracking: ${trackingNumber}.")
            |> Email.withHtml(html)
    }

    pub def refundConfirmationEmail(
        to: String,
        customerName: String,
        orderNumber: String,
        amountDisplay: String,
        reason: String
    ): Email = {
        let html = View.page(
            "Refund Issued for ${orderNumber}",
            View.main_(Vector#{
                View.h1Text("Refund issued for order ${orderNumber}"),
                View.pText("Hi ${customerName}, we have processed a refund of ${amountDisplay} for order ${orderNumber}."),
                View.pText("Reason: ${reason}")
            })
        );
        Email.make(senderAddress(), to, "Refund of ${amountDisplay} issued for ${orderNumber}")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, a refund of ${amountDisplay} has been issued for ${orderNumber}. Reason: ${reason}.")
            |> Email.withHtml(html)
    }

    pub def draftInvoiceEmail(
        to: String,
        customerName: String,
        draftNumber: String,
        totalDisplay: String
    ): Email = {
        let html = View.page(
            "Invoice ${draftNumber}",
            View.main_(Vector#{
                View.h1Text("Custom Order Invoice ${draftNumber}"),
                View.pText("Hi ${customerName}, your custom order invoice ${draftNumber} totaling ${totalDisplay} is ready for confirmation.")
            })
        );
        Email.make(senderAddress(), to, "Invoice ${draftNumber} (${totalDisplay})")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, your custom invoice ${draftNumber} totaling ${totalDisplay} is ready.")
            |> Email.withHtml(html)
    }

    pub def giftCardIssuedEmail(
        to: String,
        code: String,
        amountDisplay: String,
        note: String
    ): Email = {
        let html = View.page(
            "You received a Gift Card",
            View.main_(Vector#{
                View.h1Text("You received a ${amountDisplay} Gift Card!"),
                View.pText("Redeem at checkout with code: ${code}"),
                View.pText(note)
            })
        );
        Email.make(senderAddress(), to, "Your ${amountDisplay} Gift Card (${code})")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("You received a ${amountDisplay} Gift Card! Code: ${code}. ${note}")
            |> Email.withHtml(html)
    }

    pub def passwordResetEmail(
        to: String,
        customerName: String,
        resetUrl: String
    ): Email = {
        let html = View.page(
            "Reset your password",
            View.main_(Vector#{
                View.h1Text("Password Reset Request"),
                View.pText("Hi ${customerName}, click the link below to reset your password (expires in 1 hour):"),
                View.p(Vector#{ View.link(resetUrl, resetUrl) })
            })
        );
        Email.make(senderAddress(), to, "Reset your password")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Hi ${customerName}, reset your password using this one-time link: ${resetUrl}")
            |> Email.withHtml(html)
    }

    pub def returnStatusEmail(
        to: String,
        orderNumber: String,
        status: String,
        note: String
    ): Email = {
        let html = View.page(
            "Return Request Update — ${orderNumber}",
            View.main_(Vector#{
                View.h1Text("Return Update for Order ${orderNumber}"),
                View.pText("Your return request status is now: ${status}."),
                View.pText(note)
            })
        );
        Email.make(senderAddress(), to, "Return request for ${orderNumber} is ${status}")
            |> Email.withReplyTo("support@weftcommerce.example")
            |> Email.withText("Your return request for order ${orderNumber} is now ${status}. ${note}")
            |> Email.withHtml(html)
    }

}
