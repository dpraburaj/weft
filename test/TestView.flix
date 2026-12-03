mod TestView {
    use Assert.assertEq
    use Assert.assertTrue
    use Weft.Auth
    use Weft.Csrf
    use Weft.CsrfConfig
    use Weft.HtmlDoc
    use Weft.Middleware
    use Weft.Principal
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.TestClient
    use Weft.ValidationErrors
    use Weft.View
    use Weft.View.{
        a, action, attr, boolAttr, br, button, checked, cls, clsIf, data,
        disabled, div, each, form, frag, h1Text, hr, hxGet, hxSwap, hxTarget,
        img, input, li, link, main_, method, name, pText, raw, required,
        span, spanText, stylesheet, text, type_, ul, when, whenSome
    }
    use Weft.WithStatus

    @Test
    def testPureViewEscapingClassMergingAndVoidElements(): Unit \ Assert = {
        let v = form(Vector#{
            cls("card"),
            clsIf(true, "card-active"),
            clsIf(false, "card-hidden"),
            attr("class", "padded"),
            action("/submit"),
            method("post"),
            attr("data-msg", "a \"quoted\" & <tag>"),
            input(Vector#{
                type_("checkbox"),
                name("agree"),
                checked(),
                boolAttr("disabled", false),
                required()
            }),
            br(),
            hr(),
            pText("<script>alert('xss')</script> & \"friends\""),
            raw("<!-- trusted -->"),
            button(Vector#{ type_("submit"), disabled(), text("Save") })
        });

        assertEq(
            expected = "<form class=\"card card-active padded\" action=\"/submit\" method=\"post\" data-msg=\"a &quot;quoted&quot; &amp; &lt;tag&gt;\"><input type=\"checkbox\" name=\"agree\" checked required><br><hr><p>&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt; &amp; &quot;friends&quot;</p><!-- trusted --><button type=\"submit\" disabled>Save</button></form>",
            View.renderString(v)
        )
    }

    @Test
    def testPureViewControlFlowFragmentsAndNestedAttrs(): Unit \ Assert = {
        let items = "Alpha" :: "Beta" :: Nil;
        let banner: Option[String] = Some("Saved!");
        let emptyBanner: Option[String] = None;
        let sharedAttrs = frag(Vector#{ cls("btn"), attr("data-kind", "primary") });

        let v = main_(Vector#{
            whenSome(banner, msg -> div(Vector#{ cls("alert"), text(msg) })),
            whenSome(emptyBanner, msg -> div(Vector#{ text(msg) })),
            when(true, h1Text("Items")),
            when(false, h1Text("Hidden")),
            ul(Vector#{
                each(items, item ->
                    li(Vector#{
                        data("item", item),
                        link("/items/${item}", item)
                    })
                )
            }),
            button(Vector#{
                sharedAttrs,
                cls("btn-lg"),
                hxGet("/more"),
                hxTarget("#list"),
                hxSwap("beforeend"),
                text("Load more")
            })
        });

        assertEq(
            expected = "<main><div class=\"alert\">Saved!</div><h1>Items</h1><ul><li data-item=\"Alpha\"><a href=\"/items/Alpha\">Alpha</a></li><li data-item=\"Beta\"><a href=\"/items/Beta\">Beta</a></li></ul><button class=\"btn btn-lg\" data-kind=\"primary\" hx-get=\"/more\" hx-target=\"#list\" hx-swap=\"beforeend\">Load more</button></main>",
            View.renderString(v)
        )
    }

    @Test
    def testPureViewPageWithHeadIntoResponseAndValidationFieldError(): Unit \ Assert = {
        let doc = View.pageWithHead(
            "My <App>",
            stylesheet("/app.css"),
            frag(Vector#{
                h1Text("Hello"),
                img("/logo.png", "Weft Logo")
            })
        );
        assertEq(
            expected = "<!DOCTYPE html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>My &lt;App&gt;</title><link rel=\"stylesheet\" href=\"/app.css\"></head><body><h1>Hello</h1><img src=\"/logo.png\" alt=\"Weft Logo\"></body></html>",
            HtmlDoc.toHtmlString(doc)
        );

        let errs = ValidationErrors.empty() |> ValidationErrors.add("email", "Invalid email");
        assertEq(
            expected = "<p class=\"field-error\" role=\"alert\">Invalid email</p>",
            View.renderString(ValidationErrors.fieldError("email", errs))
        );
        assertEq(expected = "", View.renderString(ValidationErrors.fieldError("name", errs)));
        assertEq(
            expected = "<p class=\"field-error\" role=\"alert\">Invalid email</p>",
            View.renderString(ValidationErrors.fieldErrorView("email", errs))
        );

        // Pure CSRF token helpers & escapeHtml
        assertEq(
            expected = "<input type=\"hidden\" name=\"_csrf\" value=\"tok&lt;1&gt;\">",
            View.renderString(Csrf.hiddenInputForToken("tok<1>"))
        );
        assertEq(
            expected = "<meta name=\"csrf-token\" content=\"tok&quot;2&quot;\">",
            View.renderString(Csrf.metaTagForToken("tok\"2\""))
        );
        let customCsrf = CsrfConfig.default() |> CsrfConfig.withFieldName("_token");
        assertEq(
            expected = "<input type=\"hidden\" name=\"_token\" value=\"abc\">",
            View.renderString(Csrf.hiddenInputForTokenWith(customCsrf, "abc"))
        );
        assertEq(expected = "a &amp; &lt;b&gt; &quot;c&quot; &#39;d&#39;", View.escapeHtml("a & <b> \"c\" 'd'"));
        assertEq(expected = "plain text", View.escapeHtml("plain text"));

        // Direct `IntoResponse[View]`, `WithStatus[HtmlDoc]`, `View.page`, and `Middleware.errorHtml`
        def userBadge(userName: String): View =
            span(Vector#{
                cls("user-badge"),
                text("Signed in as ${userName}")
            });

        let verify = tok -> if (tok == "tok") Some(Principal.make("1", "Ada <Lovelace>", Nil)) else None;

        let protectedRoutes = Router.empty()
            |> Router.get("/profile/:tab", () -> {
                let tab = Req.requireParam("tab");
                View.page("Profile", frag(Vector#{
                    userBadge(Auth.userName()),
                    pText("Tab: ${tab}")
                }))
            })
            |> Router.withMiddleware(Middleware.bearerAuth(verify));

        let app = Router.empty()
            |> Router.get("/hello", () -> div(Vector#{ cls("hi"), spanText("Pure View!") }))
            |> Router.get("/created", () -> WithStatus.WithStatus(Status.created(), View.render(spanText("created"))))
            |> Router.merge(protectedRoutes)
            |> Router.toApp
            |> Middleware.errorHtml;

        let res = TestClient.get("/hello", app);
        assertEq(expected = Status.ok(), Response.status(res));
        assertEq(expected = Some("text/html; charset=utf-8"), Response.header("Content-Type", res));
        assertTrue(Response.body(res) == "<div class=\"hi\"><span>Pure View!</span></div>");

        let okRes = TestClient.send(Request.get("/profile/settings") |> Request.withBearer("tok"), app);
        assertEq(expected = Status.ok(), Response.status(okRes));
        assertEq(expected = Some("text/html; charset=utf-8"), Response.header("Content-Type", okRes));
        assertTrue(String.contains({substr = "Signed in as Ada &lt;Lovelace&gt;"}, Response.body(okRes)));
        assertTrue(String.contains({substr = "<p>Tab: settings</p>"}, Response.body(okRes)));

        let createdRes = TestClient.get("/created", app);
        assertEq(expected = Status.created(), Response.status(createdRes));
        assertEq(expected = "<span>created</span>", Response.body(createdRes));

        // 404 renders as escaped HTML via Middleware.errorHtml
        let r404 = TestClient.get("/missing/<bad>", app);
        assertEq(expected = Status.notFound(), Response.status(r404));
        assertEq(expected = Some("text/html; charset=utf-8"), Response.header("Content-Type", r404));
        assertTrue(String.contains({substr = "<h1>404 Not Found</h1>"}, Response.body(r404)));
        assertTrue(String.contains({substr = "&lt;bad&gt;"}, Response.body(r404)))
    }

}
