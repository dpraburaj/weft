mod Features.Auth.AuthViews {
    use Features.Catalog.CatalogViews
    use Shared.Codecs.{AddressFormInput, SetupWizardInput}
    use Shared.Domain.{CustomerAddress, CustomerDownload, Product, StoreCreditEntry, StoreSettings, User}
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.FormView
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.ValidationErrors
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, codeText, div, each, for_, form, frag,
        h1Text, h2Text, h3Text, href, id, input, label, link, method, name, p,
        pText, span, spanText, strongText, text, type_, value, when, whenSome
    }

    pub def setupWizardPage(
        fv: FormView[SetupWizardInput],
        errOpt: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let currencyOpts = List.map(match (code, _, lbl) -> (code, lbl), Money.currencies());
        let bodyView = div(Vector#{
            cls("panel"),
            div(Vector#{ cls("masthead-kicker"), text("FIRST-RUN STORE SETUP") }),
            h1Text("Launch Your Online Store"),
            p(Vector#{ cls("muted"), text("Configure your storefront identity, currency, and owner admin account. Once completed, this setup page locks automatically.") }),
            whenSome(errOpt, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            FormView.errorSummary(fv),
            form(Vector#{
                method("post"),
                action("/setup"),
                FormView.csrfInput(fv),
                FormView.textField("store_name", "Store Name", fv),
                div(Vector#{
                    cls("form-row"),
                    FormView.selectField("currency_code", "Primary Currency", currencyOpts, fv),
                    FormView.textField("support_email", "Support Email", fv)
                }),
                h3Text("Store Owner Account"),
                FormView.textField("admin_name", "Owner Full Name", fv),
                FormView.textField("admin_email", "Owner Email", fv),
                FormView.passwordField("admin_password", "Owner Password (min 8 chars)", fv),
                button(Vector#{ type_("submit"), attr("style", "width:100%;margin-top:0.5rem"), text("Create Store & Open Admin") })
            })
        });
        Shared.Layout.renderSetupShell("Welcome", csrfTok, bodyView)
    }

    pub def loginPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        emailVal: String,
        errOpt: Option[String],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        Shared.Layout.renderShellWithSettings(settings, "Sign In", csrfTok, userOpt, cartCount, flashOk, flashErr, renderLoginBody(settings, csrfTok, emailVal, errOpt))
    }

    pub def login2faPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        errOpt: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("panel"),
            attr("style", "max-width:440px;margin:1.5rem auto"),
            h1Text("Two-Factor Verification"),
            p(Vector#{ cls("muted"), text("Enter the 6-digit code from your authenticator app (or a recovery code) to complete admin sign-in.") }),
            whenSome(errOpt, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            form(Vector#{
                method("post"),
                action("/login/2fa"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("totp_code"), text("Authenticator Code") }),
                    input(Vector#{ id("totp_code"), type_("text"), name("totp_code"), attr("autocomplete", "one-time-code"), attr("required", "required") })
                }),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Verify & Sign In") })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "2FA Verification", csrfTok, userOpt, cartCount, None, None, bodyView)
    }

    pub def registerPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        nameVal: String,
        emailVal: String,
        errs: ValidationErrors
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        Shared.Layout.renderShellWithSettings(settings, "Create Account", csrfTok, userOpt, cartCount, None, None, renderRegisterBody(csrfTok, nameVal, emailVal, errs))
    }

    pub def forgotPasswordPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("panel"),
            attr("style", "max-width:460px;margin:1rem auto"),
            h1Text("Reset Password"),
            p(Vector#{ cls("muted"), text("Enter your account email and we will send a single-use reset link valid for 1 hour.") }),
            form(Vector#{
                method("post"),
                action("/forgot-password"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("fp-email"), text("Email Address") }),
                    input(Vector#{ id("fp-email"), type_("email"), name("email"), attr("required", "required") })
                }),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Send Reset Link") })
            }),
            p(Vector#{ cls("muted"), attr("style", "margin-top:1rem;font-size:0.88rem"), link("/login", "← Back to Sign In") })
        });
        Shared.Layout.renderShellWithSettings(settings, "Reset Password", csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)
    }

    pub def resetPasswordPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        token: String,
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("panel"),
            attr("style", "max-width:460px;margin:1rem auto"),
            h1Text("Choose a New Password"),
            form(Vector#{
                method("post"),
                action("/reset-password/${token}"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("rp-pass"), text("New Password (min 6 characters)") }),
                    input(Vector#{ id("rp-pass"), type_("password"), name("password"), attr("minlength", "6"), attr("required", "required") })
                }),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Update Password") })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "New Password", csrfTok, userOpt, cartCount, None, flashErr, bodyView)
    }

    pub def wishlistPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        products: List[Product],
        flashOk: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("page-intro"),
                div(Vector#{ cls("masthead-kicker"), text("SAVED ITEMS") }),
                h1Text("Your Wishlist"),
                p(Vector#{ cls("muted"), text("Keep track of products you plan to pick up later.") })
            }),
            if (List.isEmpty(products)) {
                div(Vector#{
                    cls("empty-catalog"),
                    h3Text("Your wishlist is empty"),
                    p(Vector#{ cls("muted"), text("Click Save on any product page to add it here.") }),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("Browse Catalog") })
                })
            } else {
                frag(Vector#{
                    div(Vector#{
                        attr("style", "margin-bottom:1rem;display:flex;justify-content:flex-end"),
                        form(Vector#{
                            method("post"),
                            action("/wishlist/add-all-to-cart"),
                            Shared.Layout.csrfInput(csrfTok),
                            button(Vector#{ cls("btn btn-sm"), type_("submit"), text("Add All to Bag") })
                        })
                    }),
                    div(Vector#{
                        cls("product-grid"),
                        each(products, p ->
                            div(Vector#{
                                CatalogViews.renderProductCard(settings, csrfTok, p),
                                form(Vector#{
                                    method("post"),
                                    action("/wishlist/${p#id}/move-to-cart"),
                                    attr("style", "margin-top:0.4rem"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    button(Vector#{ cls("btn btn-sm"), type_("submit"), attr("style", "width:100%"), text("Move to Bag") })
                                }),
                                form(Vector#{
                                    method("post"),
                                    action("/wishlist/toggle"),
                                    attr("style", "margin-top:0.4rem"),
                                    Shared.Layout.csrfInput(csrfTok),
                                    input(Vector#{ type_("hidden"), name("product_id"), value("${p#id}") }),
                                    input(Vector#{ type_("hidden"), name("return_to"), value("/wishlist") }),
                                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), attr("style", "width:100%"), text("Remove from Wishlist") })
                                })
                            })
                        )
                    })
                })
            }
        });
        Shared.Layout.renderShellWithSettings(settings, "Wishlist", csrfTok, userOpt, cartCount, flashOk, None, bodyView)
    }

    pub def accountPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        user: User,
        addresses: List[CustomerAddress],
        creditBalanceCents: Int64,
        creditLedger: List[StoreCreditEntry],
        addressForm: FormView[AddressFormInput],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("page-intro"),
                div(Vector#{ cls("masthead-kicker"), text("CUSTOMER PORTAL") }),
                h1Text("Your Account"),
                p(Vector#{ cls("muted"), text("Manage your profile, marketing preferences, wishlist, and saved shipping addresses.") })
            }),
            div(Vector#{
                cls("two-col"),
                div(Vector#{
                    div(Vector#{
                        cls("panel"),
                        h2Text("Profile & Preferences"),
                        form(Vector#{
                            method("post"),
                            action("/account/profile"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("acc-name"), text("Full Name") }),
                                input(Vector#{ id("acc-name"), type_("text"), name("name"), value(user#name) })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("acc-email"), text("Email") }),
                                input(Vector#{ id("acc-email"), type_("email"), value(user#email), attr("disabled", "disabled") })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("acc-phone"), text("Phone") }),
                                input(Vector#{ id("acc-phone"), type_("text"), name("phone"), value(user#phone), attr("placeholder", "+1 503 555 0199") })
                            }),
                            div(Vector#{
                                cls("form-group checkbox-group"),
                                label(Vector#{
                                    input(Vector#{
                                        type_("checkbox"),
                                        name("marketing_opt_in"),
                                        value("1"),
                                        when(user#marketingOptIn, attr("checked", "checked"))
                                    }),
                                    span(Vector#{ text(" Email me about new releases & offers") })
                                })
                            }),
                            button(Vector#{ type_("submit"), cls("btn-sm"), text("Save Profile") })
                        })
                    }),
                    div(Vector#{
                        cls("panel"),
                        attr("style", "margin-top:1.25rem"),
                        h2Text("Add Shipping Address"),
                        FormView.errorSummary(addressForm),
                        form(Vector#{
                            method("post"),
                            action("/account/addresses"),
                            FormView.csrfInput(addressForm),
                            FormView.textField("label", "Nickname (e.g. Home, Office)", addressForm),
                            FormView.textField("shipping_name", "Recipient Name", addressForm),
                            FormView.textField("address", "Street Address", addressForm),
                            div(Vector#{
                                cls("form-row"),
                                FormView.textField("city", "City", addressForm),
                                FormView.textField("region", "State / Region", addressForm)
                            }),
                            div(Vector#{
                                cls("form-row"),
                                FormView.textField("postal_code", "Postal Code", addressForm),
                                FormView.textField("country", "Country", addressForm)
                            }),
                            button(Vector#{ type_("submit"), cls("btn-sm"), text("Save Address") })
                        })
                    }),
                    div(Vector#{
                        cls("panel"),
                        attr("style", "margin-top:1.25rem"),
                        h2Text("Change Password"),
                        form(Vector#{
                            method("post"),
                            action("/account/password"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Current Password") }), input(Vector#{ type_("password"), name("current_password"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("New Password (min 8 characters)") }), input(Vector#{ type_("password"), name("new_password"), attr("minlength", "8"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ text("Confirm New Password") }), input(Vector#{ type_("password"), name("confirm_password"), attr("minlength", "8"), attr("required", "required") }) }),
                            button(Vector#{ type_("submit"), cls("btn-sm"), text("Update Password") })
                        })
                    })
                }),
                div(Vector#{
                    cls("panel"),
                    h2Text("Saved Addresses"),
                    if (List.isEmpty(addresses)) {
                        p(Vector#{ cls("muted"), text("No saved addresses yet. Add one to pre-fill checkout automatically.") })
                    } else {
                        each(addresses, addr ->
                            div(Vector#{
                                cls("address-card"),
                                div(Vector#{
                                    cls("address-card-head"),
                                    strongText(addr#label),
                                    when(addr#isDefault, span(Vector#{ cls("verified-badge"), text("Default") }))
                                }),
                                pText("${addr#shippingName}"),
                                p(Vector#{ cls("muted"), text("${addr#address}, ${addr#city} ${addr#stateRegion} ${addr#postalCode}, ${addr#country}") }),
                                div(Vector#{
                                    cls("address-actions"),
                                    when(not addr#isDefault,
                                        form(Vector#{
                                            method("post"),
                                            action("/account/addresses/${addr#id}/default"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Set Default") })
                                        })
                                    ),
                                    form(Vector#{
                                        method("post"),
                                        action("/account/addresses/${addr#id}/delete"),
                                        Shared.Layout.csrfInput(csrfTok),
                                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                    })
                                })
                            })
                        )
                    },
                    div(Vector#{
                        attr("style", "margin-top:1.25rem;padding-top:1rem;border-top:1px solid var(--border)"),
                        h3Text("Store Credit Balance: ${Money.formatCentsIn(settings#currencySymbol, creditBalanceCents)}"),
                        when(List.isEmpty(creditLedger), p(Vector#{ cls("muted"), text("No store credit transactions yet.") })),
                        each(creditLedger, e ->
                            div(Vector#{
                                cls("summary-line"),
                                spanText("${e#kind}: ${e#note}"),
                                spanText("${if (e#deltaCents >= 0i64) "+" else ""}${Money.formatCentsIn(settings#currencySymbol, e#deltaCents)} (bal ${Money.formatCentsIn(settings#currencySymbol, e#balanceAfterCents)})")
                            })
                        )
                    }),
                    div(Vector#{
                        attr("style", "margin-top:1rem;padding-top:1rem;border-top:1px solid var(--border);display:flex;gap:1rem;flex-wrap:wrap"),
                        link("/orders", "Order History →"),
                        link("/account/subscriptions", "My Subscriptions →"),
                        link("/account/downloads", "My Digital Downloads →"),
                        link("/wishlist", "Saved Wishlist →")
                    })
                })
            })
        });
        Shared.Layout.renderShellWithSettings(settings, "Account", csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)
    }

    pub def downloadsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        cartCount: Int32,
        downloads: List[CustomerDownload],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("page-intro"),
                div(Vector#{ cls("masthead-kicker"), text("DIGITAL LIBRARY") }),
                h1Text("My Downloadable Products"),
                p(Vector#{ cls("muted"), text("Access your purchased digital handbooks, recipes, and downloadable files.") })
            }),
            if (List.isEmpty(downloads)) {
                div(Vector#{
                    cls("panel"),
                    p(Vector#{ cls("muted"), text("You haven't purchased any downloadable digital products yet.") }),
                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/"), text("Browse Catalog") })
                })
            } else {
                div(Vector#{
                    cls("panel"),
                    each(downloads, dl -> {
                        let remaining = Int32.max(0, dl#maxDownloads - dl#downloadsUsed);
                        div(Vector#{
                            cls("address-card"),
                            div(Vector#{
                                cls("address-card-head"),
                                strongText(dl#linkTitle),
                                span(Vector#{ cls(if (remaining > 0) "chip chip-delivered" else "chip chip-cancelled"), text("${remaining} / ${dl#maxDownloads} left") })
                            }),
                            p(Vector#{ cls("muted"), text("${dl#productName} · Order #${dl#orderId} · Granted ${dl#createdAt}") }),
                            if (remaining > 0)
                                a(Vector#{ cls("btn btn-sm"), href("/downloads/${dl#accessToken}"), text("Download File") })
                            else
                                span(Vector#{ cls("muted"), text("Download limit reached") })
                        })
                    })
                })
            }
        });
        Shared.Layout.renderShellWithSettings(settings, "My Downloads", csrfTok, userOpt, cartCount, flashOk, flashErr, bodyView)
    }

    // --- Pure View Sections ---

    def renderLoginBody(settings: StoreSettings, csrfTok: String, emailVal: String, errOpt: Option[String]): View =
        div(Vector#{
            cls("panel"),
            attr("style", "max-width:460px;margin:1rem auto"),
            h1Text("Sign In"),
            whenSome(errOpt, msg -> div(Vector#{ cls("flash flash-err"), text(msg) })),
            form(Vector#{
                method("post"),
                action("/login"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("email"), text("Email") }),
                    input(Vector#{ id("email"), type_("email"), name("email"), value(emailVal) })
                }),
                div(Vector#{
                    cls("form-group"),
                    label(Vector#{ for_("password"), text("Password") }),
                    input(Vector#{ id("password"), type_("password"), name("password") })
                }),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Sign In") })
            }),
            div(Vector#{
                attr("style", "display:flex;justify-content:space-between;margin-top:1rem;font-size:0.88rem"),
                span(Vector#{ cls("muted"), text("New to ${settings#storeName}? "), link("/register", "Create account") }),
                link("/forgot-password", "Forgot password?")
            }),
            div(Vector#{
                attr("style", "margin-top:1rem;padding:0.75rem;background:var(--surface-alt);border:1px solid var(--border);border-radius:2px;font-size:0.84rem"),
                strongText("Demo accounts: "),
                codeText("ada@example.com / tech123"),
                text(" (customer) or "),
                codeText("admin@weftelectronics.com / admin123"),
                text(" (admin)")
            })
        })

    def renderRegisterBody(
        csrfTok: String,
        nameVal: String,
        emailVal: String,
        errs: ValidationErrors
    ): View =
        div(Vector#{
            cls("panel"),
            attr("style", "max-width:460px;margin:1rem auto"),
            h1Text("Create Account"),
            form(Vector#{
                method("post"),
                action("/register"),
                Shared.Layout.csrfInput(csrfTok),
                Shared.Layout.fieldGroup("name", "Full Name", "text", nameVal, "Ada Lovelace", errs),
                Shared.Layout.fieldGroup("email", "Email", "email", emailVal, "you@example.com", errs),
                Shared.Layout.fieldGroup("password", "Password (min 6 characters)", "password", "", "", errs),
                button(Vector#{ type_("submit"), attr("style", "width:100%"), text("Create Account") })
            }),
            p(Vector#{
                cls("muted"),
                attr("style", "margin-top:1rem;font-size:0.88rem"),
                text("Already have an account? "),
                link("/login", "Sign in")
            })
        })

}
