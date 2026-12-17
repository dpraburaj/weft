# Weft Commerce — Deployable Shopify/Magento-Grade E-Commerce Platform

A self-hostable, white-label e-commerce storefront, guest & member checkout, **gateway-agnostic payment layer** (pluggable Stripe, Razorpay, Generic HTTP/BYOG, Manual/COD & Sandbox drivers), self-service returns/RMA portal, merchant backoffice, JWT-authenticated Admin REST API, HMAC-signed webhook engine, and living executable specification built with **Flix + Weft v0.22.0 + SQLite (WAL pooled) + HTMX (zero custom JavaScript)** using **Vertical Slice Architecture** and **Algebraic-Effect Domain Stores**.

## Launch-Ready Capabilities

### Storefront, Merchandising & SEO
* **White-Label Branding & Multi-Currency:** Live store name, tagline, hero copy, accent color (`--accent`), support email, business address, announcement bar, and multi-currency formatting (`USD`, `EUR`, `GBP`, `CAD`, `AUD`, `JPY`, `INR`).
* **First-Run Setup Wizard (`/setup`):** Boot with `SEED_DEMO=false` for a blank store; `/` automatically redirects to `/setup` to configure store details, currency, and the initial owner admin account, then permanently locks `/setup` (`403` on POST, `303` on GET).
* **Catalog, Variants & Multi-Image Galleries:** Products (`active`/`draft`/`archived`, vendor, tags, compare-at sale pricing, SEO meta title/description), multi-option **Product Variants** with zero-JS HTMX variant picker (`HX-Replace-Url`), **Multi-Image Product Galleries** (`/media/images/:id`), **DB-Backed Categories**, **Manual & Automated Collections** (`/collections/:handle`), related products, **Faceted Search** (category, tag, min/max price, in-stock-only, sort, pagination), verified-buyer **Product Reviews** with moderation, and **CMS Pages** (`/pages/:handle`).
* **SEO & Social Metadata:** Dynamic `/robots.txt`, dynamic `/sitemap.xml` (products, collections, CMS pages), OpenGraph meta tags, and JSON-LD `Product` structured data on every product page.

### Shopping, Checkout, Payments & Post-Purchase
* **Guest Checkout & Order Tracking:** Shop and check out without creating an account, receive a private tokenized receipt link (`/orders/t/:token`), and look up orders anytime via **Public Order Tracking** (`/track` by order number + email).
* **Gateway-Agnostic `PaymentGateway` Algebraic Effect:** Commerce logic (`OrderStore`, `CheckoutFeature`, `PaymentWebhookFeature`) depends exclusively on the provider-independent `PaymentGateway` effect and canonical `NormalizedPaymentEvent` (`PaymentSucceeded`, `PaymentAuthorized`, `PaymentFailed`, `PaymentRefunded`) with a unified `POST /webhooks/payments/:provider` endpoint. Ships with pluggable drivers under `src/Features/Payments/Drivers/`: **Stripe** (`Stripe-Signature`), **Razorpay** (`X-Razorpay-Signature`), **Generic HTTP / Bring-Your-Own-Gateway** (`X-Payment-Signature`), **Manual/COD**, and **Sandbox** (`tok_visa_ok`, `tok_authorize_only`, `tok_declined`, `tok_insufficient_funds`). Every charge, authorization, capture, and refund is recorded in `payment_transactions`.
* **Idempotent Atomic Checkout:** Re-submitting with the same `idempotency_key` returns the existing order without double-charging or double-deducting inventory; declined cards or insufficient stock roll back the SQLite transaction atomically.
* **Dynamic Shipping Rates & Regional Tax Rules:** Merchant-configurable shipping rates (with optional free-shipping thresholds) and country/state-region tax rules (`rate_bps`) live-recalculated via HTMX during checkout.
* **Discounts & Gift Cards:** Percentage, fixed-amount, free-shipping, automatic, usage-limited, and expiration-checked promo codes (`WELCOME10`, `SAVE15`, `FREESHIP`) plus atomic gift card redemption (`GIFT-WR-5000`).
* **Customer Portal, Wishlist, Password Reset & Returns/RMA:** Saved shipping addresses (`/account`), **Customer Wishlist** (`/wishlist`), token-hashed expiring **Password Reset** (`/forgot-password` -> `/reset-password/:token`), printable **Order Invoices** (`/orders/:id/invoice`), and self-service **Return Requests (RMA)** (`/orders/:id/return`).

### Merchant Backoffice, Bulk Operations & Headless API
* **Full Order Lifecycle & RMA:** Dual financial/fulfillment statuses, payment **Capture**, split **Fulfillments** with tracking emails, partial/full **Refunds** with inventory restock (`no_restock`/`cancel`/`return`), **Returns/RMA approval & restock** (`/admin/returns`), **Order Cancellations**, **Activity Timeline & Notes**, **Draft Orders**, and **Order CSV Export** (`/admin/orders/export.csv`).
* **Bulk Catalog Operations & Multi-Location Inventory:** **Product CSV Export** (`/admin/products/export.csv`) and RFC 4180 **Bulk CSV Product Import** (`/admin/products/import`), full variant & gallery CRUD, manual collection product picker, review moderation (`/admin/reviews`), multi-location warehouses (`/admin/inventory`), **Admin Audit Log**, and **Staff Role Management** (`customer`/`admin`).
* **Analytics, CRM, Webhooks & Headless Admin API:** SQL CTE + Window analytics (`/admin/analytics`), LTV-ranked Customers CRM (`/admin/customers`), HS256 JWT **Admin REST API** (`/api/admin/v1/*`) with O(1) keyset cursor pagination and OpenAPI 3.1 / Swagger UI (`/_specs/swagger`), and HMAC-SHA256 signed outgoing webhooks.

## Clean Project, Spec & Test Organization

```text
examples/ecommerce/
├── public/
│   └── styles.css                       # Editorial storefront + calm high-density admin CSS
├── src/
│   ├── App.flix                         # Composition root & middleware pipeline (zero Db coupling)
│   ├── Main.flix                        # Production edge wiring (SQLite WAL, S3/LocalDir, Pluggable Payment Drivers, Resend/Log, Workers)
│   ├── Shared/                          # Shared kernel
│   │   ├── Config.flix                  # Env config loader + APP_ENV=production startup guard
│   │   ├── Domain.flix                  # Domain types, dynamic shipping/tax/checkout pricing engine
│   │   ├── Money.flix                   # Multi-currency formatting & store catalogs
│   │   ├── Csv.flix                     # RFC 4180 CSV encoder & parser
│   │   ├── Seo.flix                     # robots.txt, sitemap.xml, Product JSON-LD
│   │   ├── Codecs.flix                  # Codec-bound form/API validators
│   │   ├── Schema.flix                  # SQLite DDL (`initSchemaOnly` + `initAndSeed`)
│   │   ├── TableCodecs.flix             # 17 live-verified TableCodecs (split cleanly by domain)
│   │   ├── Layout.flix                  # White-label storefront, setup wizard & admin shells
│   │   ├── Artwork.flix                 # Procedural editorial SVG product artwork
│   │   └── Mailer.flix                  # Transactional email templates
│   ├── Specs/                           # Executable domain & HTTP wire contract definitions
│   │   ├── StorefrontContracts.flix     # Public catalog, SEO, auth, setup, cart & account contracts
│   │   ├── CheckoutContracts.flix       # Guest checkout, tracking, returns & gateway-agnostic payment webhook contracts
│   │   ├── AdminContracts.flix          # Merchant backoffice & Admin REST API contracts
│   │   └── ShopSpec.flix                # Unified spec aggregator & SpecUi portal
│   └── Features/                        # Vertical slices
│       ├── Payments/                    # Gateway-agnostic PaymentGateway effect, /webhooks/payments/:provider & Drivers/ (Stripe, Razorpay, GenericHttp, Sandbox)
│       ├── Catalog/                     # Focused domain effects: CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore + Views & Feature
│       ├── Cart/                        # CartStore + Views & Feature
│       ├── Auth/                        # UserStore + Views & Feature (Setup Wizard, Wishlist, Password Reset, Account)
│       ├── Checkout/                    # Focused domain effects: OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore + Views, Feature & Jobs
│       ├── Admin/                       # AdminFeature + AdminCatalogHandlers + AdminCommerceHandlers + modular Views & Jobs
│       └── Api/                         # AdminApiFeature (HS256 JWT + ContractRouter + Keyset pagination)
└── test/
    ├── Support/                         # Shared test infrastructure
    │   ├── Fixtures.flix                # Deterministic pure fixtures, users, orders & webhook secrets
    │   ├── PureHarness.flix             # 100% pure zero-IO full-app harness (`runPureShop`, `runPureFreshStore`)
    │   └── DbHarness.flix               # Real SQLite WAL + in-memory Storage + JobWorker test harness
    ├── Unit/                            # Fast zero-IO vertical-slice & domain unit suites
    │   ├── TestCatalogAndSeo.flix
    │   ├── TestCartAndPricing.flix
    │   ├── TestAuthSetupAndWishlist.flix
    │   ├── TestCheckoutAndPayments.flix
    │   ├── TestAdminBackoffice.flix
    │   ├── TestAdminCsvAndImport.flix
    │   └── TestAdminApi.flix
    ├── Integration/                     # Real SQLite ACID, WAL, Storage, Scheduler & Webhook E2E suites
    │   ├── TestAtomicCheckoutAndWebhooks.flix
    │   ├── TestStorageAnalyticsAndReturns.flix
    │   └── TestWalHealthAndScheduler.flix
    └── Specs/                           # Modular living executable specifications
        ├── SpecSupport.flix
        ├── PricingAndCartSpecs.flix
        ├── CheckoutAndPaymentSpecs.flix
        ├── OrderLifecycleSpecs.flix
        ├── StorefrontAndApiSpecs.flix
        └── SpecRunner.flix              # Full spec verification, 100% coverage & 17-table SQLite drift check
```

## Running & Deploying

### Local Demo Mode (Pre-Seeded)

```bash
cd examples/ecommerce

# Run all 22 unit, integration & living-spec suites (writes build/spec-report.html, build/SPEC.md, build/spec-portal.html)
flix test

# Start the server on http://127.0.0.1:8080 with demo data
flix run
```

**Demo Credentials & Codes:**
* **Customer:** `ada@example.com` / `coffee123`
* **Admin:** `admin@weftroasters.com` / `admin123`
* **Discount Codes:** `WELCOME10` (10% off) · `SAVE15` ($15 off $60+) · `FREESHIP` (free shipping)
* **Gift Card:** `GIFT-WR-5000` ($50.00 balance)
* **Sandbox Payment Tokens:** `tok_visa_ok` (capture) · `tok_authorize_only` (authorize) · `tok_declined` (decline) · `tok_insufficient_funds` (decline)

### Production Deployment (Blank Store + Setup Wizard)

```bash
APP_ENV=production \
SEED_DEMO=false \
HOST=0.0.0.0 \
PORT=8080 \
BASE_URL=https://shop.yourdomain.com \
SESSION_SECRET="$(openssl rand -hex 32)" \
DB_PATH=/var/lib/weft-shop/store.db \
PAYMENT_PROVIDER=custom \
PAYMENT_PROVIDER_NAME=acme-pay \
PAYMENT_API_BASE_URL=https://payments.yourdomain.com \
PAYMENT_API_KEY=pk_live_... \
PAYMENT_WEBHOOK_SECRET=whsec_... \
# Or swap to Stripe (`PAYMENT_PROVIDER=stripe`, `STRIPE_SECRET_KEY=...`)
# or Razorpay (`PAYMENT_PROVIDER=razorpay`, `RAZORPAY_KEY_ID=...`, `RAZORPAY_KEY_SECRET=...`)
# or offline (`PAYMENT_PROVIDER=manual`) without changing any application code.
STORAGE_BACKEND=s3 \
S3_ENDPOINT=https://<account>.r2.cloudflarestorage.com \
S3_BUCKET=my-store-media \
S3_ACCESS_KEY=... \
S3_SECRET_KEY=... \
RESEND_API_KEY=re_... \
flix run
```

Then open `https://shop.yourdomain.com` to complete the one-time **Store Setup Wizard** (`/setup`).

### Environment Variables

| Variable | Default | Description |
|---|---|---|
| `APP_ENV` | `development` | Set to `production` to enforce non-default `SESSION_SECRET` (`>= 24` chars) and block sandbox payment provider. |
| `SEED_DEMO` | `true` | Set to `false` for a clean blank store that launches the `/setup` wizard on first visit. |
| `HOST` / `PORT` | `127.0.0.1` / `8080` | Bind address and port. |
| `BASE_URL` | `http://127.0.0.1:8080` | Public canonical URL used in emails, SEO links, and `sitemap.xml`. |
| `SESSION_SECRET` | dev default | Secret used for HMAC-signed sessions, CSRF tokens, and Admin API JWTs. **Required in production.** |
| `DB_PATH` / `DB_READ_POOL_SIZE` | `weft-roasters.db` / `4` | SQLite WAL database path and reader pool size. |
| `PAYMENT_PROVIDER` | `sandbox` | `stripe`, `razorpay`, `custom` (any HTTP payment gateway), `manual` (COD/invoice), or `sandbox` (dev/test tokens). |
| `PAYMENT_WEBHOOK_SECRET` | dev default | Shared HMAC-SHA256 secret for `POST /webhooks/payments/:provider` (also accepts `STRIPE_WEBHOOK_SECRET` / `RAZORPAY_WEBHOOK_SECRET`). |
| `STRIPE_SECRET_KEY` | — | Required when `PAYMENT_PROVIDER=stripe`. |
| `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` | — | Required when `PAYMENT_PROVIDER=razorpay`. |
| `PAYMENT_API_BASE_URL` / `PAYMENT_API_KEY` | — | Required when `PAYMENT_PROVIDER=custom` (`POST /charge`, `/capture`, `/refund`). Optional `PAYMENT_PROVIDER_NAME`. |
| `STORAGE_BACKEND` | `local` | `local` (`UPLOAD_DIR`, default `uploads`) or `s3` (AWS S3 / Cloudflare R2 / MinIO via `S3_*` vars). |
| `RESEND_API_KEY` | — | Optional Resend API key for real transactional emails; defaults to structured logging mailer. |
