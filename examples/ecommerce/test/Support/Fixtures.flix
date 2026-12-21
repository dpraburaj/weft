pub mod Support.Fixtures {
    use weft::Weft.Body

    pub def testSecret(): String = "test-session-secret-0123456789-abcdef"
    pub def testPaymentWebhookSecret(): String = "whsec_test_payment_secret_0123456789"
    pub def testBaseUrl(): String = "https://shop.example.com"

    pub def defaultStaticAssets(): Map[String, Vector[Int8]] =
        Map#{
            "styles.css"     => Body.utf8Bytes("body { margin: 0; font-family: sans-serif; background: #f4f6f9; }"),
            "brand-mark.svg" => Body.utf8Bytes("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
        }

}
