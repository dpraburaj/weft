mod TestMediumFindingsBatch2 {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Weft.Accept
    use Weft.Body
    use Weft.Compression
    use Weft.Headers
    use Weft.HttpError
    use Weft.Middleware
    use Weft.Multipart
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Server
    use Weft.StaticFiles
    use Weft.Status
    use Weft.StreamWriter
    use Weft.TestClient

    import java.io.{File => JFile}
    import java.io.IOException
    import java.lang.System
    import java.nio.charset.StandardCharsets
    import java.nio.file.Files

    @Test
    def testCompressionQNaNAndAcceptQZeroExclusions(): Unit \ Assert = {
        let cfg = Compression.defaultConfig();
        // gzip;q=NaN must NOT fall through to Some("deflate")
        assertEq(expected = None, Compression.negotiateEncoding(cfg, Some("gzip;q=NaN")));
        assertEq(expected = Some("deflate"), Compression.negotiateEncoding(cfg, Some("gzip;q=Infinity, deflate;q=0.5")));
        assertEq(expected = None, Compression.negotiateEncoding(cfg, Some("gzip;q=-0.5")));

        // Accept: explicit q=0 MUST exclude media type BEFORE matching */* wildcard
        assertEq(
            expected = Some("text/plain"),
            Accept.negotiate("application/json" :: "text/plain" :: Nil, Some("application/json;q=0, */*;q=0.8"))
        );
        assertEq(
            expected = None,
            Accept.negotiate("application/json" :: Nil, Some("application/json;q=0, */*;q=0.8"))
        );
        assertEq(
            expected = None,
            Accept.negotiate("application/json" :: Nil, Some("application/json;q=NaN"))
        )
    }

    @Test
    def testRouterScaleHeadContentLengthAndMidPatternWildcards(): Unit \ Assert = {
        // 1. 1,500 routes mixed pure + Req effect: O(1) stack frames, no StackOverflowError
        def buildMany(i: Int32, acc: Router[{Req}]): Router[{Req}] =
            if (i >= 1500) acc
            else {
                let next = if (Int32.modulo(i, 2) == 0)
                    Router.get("/r/${i}", () -> "pure-${i}", acc)
                else
                    Router.get("/r/${i}", () -> "req-${Req.path()}", acc);
                buildMany(i + 1, next)
            };
        let bigRouter = buildMany(0, Router.empty() |> Router.get("/first", () -> "first-pure") |> Router.widen);
        let bigApp = Router.toApp(bigRouter) |> Middleware.errorText;
        assertEq(expected = "first-pure", Response.body(TestClient.get("/first", bigApp)));
        assertEq(expected = "pure-0", Response.body(TestClient.get("/r/0", bigApp)));
        assertEq(expected = "req-/r/1499", Response.body(TestClient.get("/r/1499", bigApp)));

        // 2. HEAD fallback preserves Content-Length while stripping body
        // 3. Mid-pattern wildcard respects trailing suffix segments
        let app = Router.empty()
            |> Router.get("/item", () -> Response.text("hello world"))
            |> Router.get("/files/*path/download", () -> "dl:${Option.getWithDefault("", Req.param("path"))}")
            |> Router.toApp
            |> Middleware.errorText;

        let headRes = TestClient.head("/item", app);
        assertEq(expected = Status.ok(), Response.status(headRes));
        assertEq(expected = "", Response.body(headRes));
        assertEq(expected = Some("11"), Response.header("Content-Length", headRes));

        let dlOk = TestClient.get("/files/docs/2026/report.pdf/download", app);
        assertEq(expected = Status.ok(), Response.status(dlOk));
        assertEq(expected = "dl:docs/2026/report.pdf", Response.body(dlOk));

        let dlWrongSuffix = TestClient.get("/files/docs/2026/report.pdf/view", app);
        assertEq(expected = Status.notFound(), Response.status(dlWrongSuffix))
    }

    @Test
    def testRequestCookieSyncAndResponseMultiVary(): Unit \ Assert = {
        // Request.withHeader("Cookie", ...) replaces stale cookies instead of unioning them
        let r1 = Request.get("/")
            |> Request.withCookie("old", "1")
            |> Request.withHeader("Cookie", "fresh=2");
        assertEq(expected = None, Request.cookie("old", r1));
        assertEq(expected = Some("2"), Request.cookie("fresh", r1));

        // Request.withoutHeader("Cookie") clears cookies
        let r2 = Request.withoutHeader("Cookie", r1);
        assertEq(expected = None, Request.cookie("fresh", r2));
        assertTrue(Map.isEmpty(Request.cookies(r2)));

        // Request.withHeaders without Cookie header clears stale cookies
        let r3 = Request.withHeaders(Headers.singleton("X-Test", "1"), r1);
        assertTrue(Map.isEmpty(Request.cookies(r3)));

        // Response.appendVary preserves ALL existing Vary lines and avoids duplicating tokens on 2nd+ line
        let res0 = Response.ok("ok")
            |> Response.addHeader("Vary", "Origin")
            |> Response.addHeader("Vary", "Accept-Language");
        let res1 = Response.appendVary("Accept-Encoding", res0);
        let vary1 = Option.getWithDefault("", Response.header("Vary", res1));
        assertTrue(String.contains({substr = "Origin"}, vary1));
        assertTrue(String.contains({substr = "Accept-Language"}, vary1));
        assertTrue(String.contains({substr = "Accept-Encoding"}, vary1));

        // Appending a token that was on the 2nd Vary header line does not duplicate it
        let res2 = Response.appendVary("accept-language", res0);
        let allVary2 = Headers.getAll("Vary", Response.headers(res2));
        assertEq(expected = 2, List.length(allVary2))
    }

    @Test
    def testMultipartKmpLinearSearchAndCrlfEncodeSanitization(): Unit \ Assert = {
        // 1. Adversarial near-match payload parses linearly without CPU stall
        let boundary = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab";
        let repeatedA = String.repeat(20000, "a");
        let encoded = Multipart.encode(boundary, ("big", repeatedA) :: Nil, Nil);
        match Multipart.parse(boundary, encoded) {
            case Err(e) => Assert.fail("Expected valid multipart parse, got: ${e}")
            case Ok(f)  => assertEq(expected = Some(repeatedA), Multipart.field("big", f))
        };

        // 2. CRLF/NUL stripped from encoded field names, filenames, and Content-Type
        let badFile = Multipart.makeUploadedFile("up\r\nX-Inj: 1", "a.txt\r\nEvil: 2", "text/plain\r\nX-Bad: 3", Body.utf8Bytes("hi"));
        let rawEncoded = Body.utf8String(Multipart.encode("b123\r\nX-B: 1", ("f\r\nH: 1", "val") :: Nil, badFile :: Nil));
        assertFalse(String.contains({substr = "\r\nX-Inj:"}, rawEncoded));
        assertFalse(String.contains({substr = "\r\nEvil:"}, rawEncoded));
        assertFalse(String.contains({substr = "\r\nX-Bad:"}, rawEncoded));
        assertFalse(String.contains({substr = "\r\nX-B:"}, rawEncoded));
        assertFalse(String.contains({substr = "\r\nH:"}, rawEncoded))
    }

    @Test
    def testServerNormalizedStreamPrefixAndStaticFilesTruncationDetection(): Unit \ {Assert, IO} = {
        // 1. Stream prefix matches decoded & normalized paths, blocks traversal bypass
        assertTrue(Server.matchesStreamPrefix("/uploads" :: Nil, "/%75ploads/video.mp4"));
        assertTrue(Server.matchesStreamPrefix("/uploads" :: Nil, "/uploads/./nested/file.bin"));
        assertFalse(Server.matchesStreamPrefix("/uploads" :: Nil, "/uploads/../admin/secret"));
        assertFalse(Server.matchesStreamPrefix("/uploads" :: Nil, "/uploads2/file.bin"));

        // 2. StaticFiles.serveFileStream detects file truncation before/during streaming (throws IOException)
        let dir = new JFile(System.getProperty("java.io.tmpdir"), "weft-static-toctou-${System.nanoTime()}");
        let _ = dir.mkdirs();
        let file = new JFile(dir, "doc.txt");
        let _ = Files.writeString(file.toPath(), "0123456789ABCDEF", StandardCharsets.UTF_8);

        let res = HttpError.runAsText(() ->
            Req.runWith(Request.get("/doc.txt"), () ->
                StaticFiles.serveFileStream(StaticFiles.defaultConfig(), dir.getAbsolutePath(), "doc.txt")
            )
        );
        assertEq(expected = Status.ok(), Response.status(res));
        assertEq(expected = Some("16"), Response.header("Content-Length", res));

        // Truncate file on disk BEFORE draining the lazy stream callback
        let _ = Files.writeString(file.toPath(), "short", StandardCharsets.UTF_8);
        let threwIo = match Response.bodyValue(res) {
            case Body.Stream(fn) =>
                try {
                    let sink = StreamWriter.make(_ -> (), () -> ());
                    fn(sink);
                    false
                } catch {
                    case _: IOException => true
                }
            case _ => false
        };
        let _ = file.delete();
        let _ = dir.delete();
        assertTrue(threwIo)
    }

}
