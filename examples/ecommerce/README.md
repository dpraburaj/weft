# Weft Commerce — Full-Featured Self-Hostable E-Commerce Platform

A self-hostable, white-label e-commerce storefront, guest & member checkout, **gateway-agnostic payment layer** (pluggable Stripe, Razorpay, Generic HTTP/BYOG, Manual/COD & Sandbox drivers), full enterprise commerce engine **inspired by both Magento Community Edition and Shopify**, self-service returns/exchanges portal, merchant backoffice, JWT-authenticated Admin REST API, Storefront GraphQL API, HMAC-signed webhook engine, and **Living E2E Behavior Portal (`/_behaviors`)** built with **Flix + Weft v0.33.0 + PostgreSQL (pooled) + HTMX (zero custom JavaScript)** using **Vertical Slice Architecture** and **24 Focused Algebraic-Effect Domain Stores** across **58 live-verified PostgreSQL tables**.

## Launch-Ready Capabilities

### Storefront, Merchandising & SEO
* **White-Label Branding & Multi-Currency:** Live store name, tagline, hero copy, accent color (`--accent`), support email, business address, announcement bar, and multi-currency formatting (`USD`, `EUR`, `GBP`, `CAD`, `AUD`, `JPY`, `INR`).
* **First-Run Setup Wizard (`/setup`):** Boot with `SEED_DEMO=false` for a blank store; `/` automatically redirects to `/setup` to configure store details, currency, and the initial owner admin account, then permanently locks `/setup` (`403` on POST, `303` on GET).
* **Catalog, Variants & Multi-Image Galleries:** Products (`active`/`draft`/`archived`, vendor, tags, compare-at sale pricing, SEO meta title/description), multi-option **Product Variants** with zero-JS HTMX variant picker (`HX-Replace-Url`), **Multi-Image Product Galleries** (`/media/images/:id`), **DB-Backed Categories**, **Manual & Automated Collections** (`/collections/:handle`), related products, **Faceted Search** (category, tag, min/max price, in-stock-only, sort, pagination), verified-buyer **Product Reviews** with moderation, and **CMS Pages** (`/pages/:handle`).
* **SEO & Social Metadata:** Dynamic `/robots.txt`, dynamic `/sitemap.xml` (products, collections, CMS pages), OpenGraph meta tags, and JSON-LD `Product` structured data on every product page.

### Shopping, Checkout, Payments & Post-Purchase
* **Guest Checkout & Order Tracking:** Shop and check out without creating an account, receive a private tokenized receipt link (`/orders/t/:token`), and look up orders anytime via **Public Order Tracking** (`/track` by order number + email).
* **Gateway-Agnostic `PaymentGateway` Algebraic Effect:** Commerce logic (`OrderStore`, `CheckoutFeature`, `PaymentWebhookFeature`) depends exclusively on the provider-independent `PaymentGateway` effect and canonical `NormalizedPaymentEvent` (`PaymentSucceeded`, `PaymentAuthorized`, `PaymentFailed`, `PaymentRefunded`) with a unified `POST /webhooks/payments/:provider` endpoint. Ships with pluggable drivers under `src/Features/Payments/Drivers/`: **Stripe** (`Stripe-Signature`), **Razorpay** (`X-Razorpay-Signature`), **Generic HTTP / Bring-Your-Own-Gateway** (`X-Payment-Signature`), **Manual/COD**, and **Sandbox** (`tok_visa_ok`, `tok_authorize_only`, `tok_declined`, `tok_insufficient_funds`). Every charge, authorization, capture, and refund is recorded in `payment_transactions`.
* **Idempotent Atomic Checkout:** Re-submitting with the same `idempotency_key` returns the existing order without double-charging or double-deducting inventory; declined cards or insufficient stock roll back the PostgreSQL transaction atomically.
* **Dynamic Shipping Rates & Regional Tax Rules:** Merchant-configurable shipping rates (with optional free-shipping thresholds) and country/state-region tax rules (`rate_bps`) live-recalculated via HTMX during checkout.
* **Discounts & Gift Cards:** Percentage, fixed-amount, free-shipping, automatic, usage-limited, and expiration-checked promo codes (`WELCOME10`, `SAVE15`, `FREESHIP`) plus atomic gift card redemption (`GIFT-WE-5000`).
* **Customer Portal, Wishlist, Password Reset & Returns/RMA:** Saved shipping addresses (`/account`), **Customer Wishlist** (`/wishlist`), token-hashed expiring **Password Reset** (`/forgot-password` -> `/reset-password/:token`), printable **Order Invoices** (`/orders/:id/invoice`), and self-service **Return Requests (RMA)** (`/orders/:id/return`).

### Enterprise Commerce, Subscriptions, Content & Custom Data
* **Customizable Options / Modifier Groups:** Single-select (radio) and multi-select (checkbox) modifier groups per product with `required`, `min_select`, `max_select`, and per-option price deltas. Distinct modifier combinations create independent cart lines, persist through checkout onto receipts & invoices, and are surfaced in Storefront GraphQL.
* **Product Types, EAV Layered Navigation, Links & Digital Commerce:** Supports `simple`, `configurable`, `virtual`, `downloadable`, `bundle`, and `grouped` product types, virtual/downloadable-only carts auto-waiving shipping, hierarchical **Parent/Child Category Trees**, **EAV Technical Attributes & Layered Facet Navigation**, per-product **Tax Classes** (`taxable`/`reduced`/`exempt`), **Backorders & Min/Max Sale Qty Policies**, **Up-Sell** and **Cross-Sell** product links, **Downloadable Digital Deliverables**, **Product Comparison** (`/compare`), **Recently Viewed** shelf, **Back-in-Stock / Price-Drop Alerts**, and **Predictive Live Search JSON API** (`/search/suggest.json?q=...`).
* **Customer Groups, Tier Pricing, BOGO, Shareable Discounts & Subscriptions ("Subscribe & Save"):** B2B/B2C **Customer Groups** (with tax-exempt wholesale support), **Volume Tier Pricing**, **Catalog & Cart Price Rules** (BOGO / Buy-X-Get-Y), **Shareable Discount Links** (`/discount/:code?redirect=...` with open-redirect guard), **Table-Rate Shipping** matrices, **Selling Plans & Subscriptions** (`/admin/selling-plans`, PDP selector, checkout percentage discount, customer self-service pause/resume/skip/cancel on `/account/subscriptions`, and live **Subscription Billing Renewal** execution generating paid `WE-REN-*` orders).
* **Abandoned Checkouts, Store Credit, Segments & Post-Purchase Operations:** **Abandoned Checkout Capture & Tokenized Cart Recovery** (`/checkout/save-progress`, `/checkout/recover/:token`, `/admin/abandoned-checkouts`), **Customer Store Credit Ledger & Checkout Redemption** (`/admin/customers/:id/store-credit`, `/account`, `/cart/store-credit`), **Dynamic Customer Segments** with live rule evaluation (`/admin/segments`), **Pre-Fulfillment Order Editing** (add/update qty/remove line items with stock & total recalculation, blocked once fulfilled), **Return Variant Exchanges & Store-Credit Refunds** (`/admin/returns/:id/exchange`), **Checkout Order Tipping**, **Marketing UTM Attribution Analytics** (`/admin/marketing-attribution`), **Printable Fulfillment Packing Slips** (no prices, `/admin/orders/:id/packing-slip`), and **Bulk Order & Product Actions** (`/admin/orders/bulk`, `/admin/products/bulk`).
* **Multi-Location Inventory Levels & Warehouse Transfers / Purchase Orders:** Track per-warehouse stock allocations (`/admin/inventory/levels`) and full **Inventory Transfers & Purchase Orders** (`draft` → `in_transit` → `received` / `cancelled`, supporting both supplier restock POs and warehouse-to-warehouse stock rebalancing on `/admin/transfers`).
* **Online Store Blog, Menus, Legal Policies, Contact Inbox, Markets & Password Gate:** **Blog & Journal with Reader Comments & Moderation** (`/blog`, `/admin/blog`), **Navigation Menus** (`/admin/menus`), **Legal Store Policies** (`/policies/:kind`, `/admin/policies`), **Contact Us Form & Merchant Inquiries Inbox** (`/contact`, `/admin/inquiries`), **Multi-Store Views & International Markets** (country lists, tax-inclusive pricing, import duty bps on `/admin/stores` & `/admin/markets`), **CMS Pages & Static Blocks**, **301/302 URL Rewrites**, **Search Terms & Synonyms**, **Newsletter**, and **Password-Protected Storefront Mode** ("Coming Soon" gate on `/password`, `/admin/settings/password-gate`).
* **Custom Data (Metafields & Metaobjects) & Headless Storefront GraphQL API (`POST /graphql`):** Define custom **Metaobjects** and attach storefront-visible **Metafields** to products/customers/orders (`/admin/custom-data`, rendered on PDP and queryable via GraphQL `metaobjects`, `product { metafields sellingPlans }`, `menus`, `policies`, `blogArticles`, plus full catalog, cart, checkout, customer JWT, and newsletter GraphQL queries & mutations).
* **Formal Sales Documents, Enterprise Security & System Ops:** Numbered **Sales Invoices** (`INV-*`), **Credit Memos** (`CM-*`), **Order Hold/Unhold**, **Customer-Visible Comments**, **One-Click Reorder**, runtime per-module **Admin ACL Enforcement**, **RFC 6238 TOTP Two-Factor Authentication** with login challenge gate, **CSV Exports** (Products, Orders, Customers) & **CSV Product Import**, and **Cache Flush + Indexer Reindexing** (`/admin/system`).

### Merchant Backoffice, Bulk Operations & Headless API
* **Full Order Lifecycle & RMA:** Dual financial/fulfillment statuses, payment **Capture**, split **Fulfillments** with tracking emails, partial/full **Refunds** with inventory restock (`no_restock`/`cancel`/`return`), **Returns/RMA approval & restock** (`/admin/returns`), **Order Cancellations**, **Activity Timeline & Notes**, **Draft Orders**, and **Order CSV Export** (`/admin/orders/export.csv`).
* **Bulk Catalog Operations & Multi-Location Inventory:** **Product CSV Export** (`/admin/products/export.csv`) and RFC 4180 **Bulk CSV Product Import** (`/admin/products/import`), full variant & gallery CRUD, manual collection product picker, review moderation (`/admin/reviews`), multi-location warehouses (`/admin/inventory`), **Admin Audit Log**, and **Staff Role Management** (`customer`/`admin`).
* **Analytics, CRM, Webhooks, Headless API & Living Behavior Portal:** SQL CTE + Window analytics (`/admin/analytics`), LTV-ranked Customers CRM (`/admin/customers`), HS256 JWT **Admin REST API** (`/api/admin/v1/*`) with O(1) keyset cursor pagination and OpenAPI 3.1 / Swagger UI (`/_docs/swagger`), HMAC-SHA256 signed outgoing webhooks, and the **Living E2E Behavior Portal (`/_behaviors`)** — a zero-JS UI for Product Managers, QA, and Engineering automatically populated from every E2E test run against real PostgreSQL (with area/persona/search filters, live verification badges, expandable recorded HTTP journeys, `/_behaviors/spec.md`, and `/_behaviors/report.json`).

## Clean Project, Spec & Test Organization

```text
examples/ecommerce/
├── public/
│   └── styles.css                       # Editorial storefront + calm high-density admin CSS
├── src/
│   ├── App.flix                         # Composition root & middleware pipeline (zero Db coupling)
│   ├── Main.flix                        # Production edge wiring (PostgreSQL pool, S3/LocalDir, Pluggable Payment Drivers, Resend/Log, Workers)
│   ├── Shared/                          # Shared kernel
│   │   ├── Config.flix                  # Env config loader + APP_ENV=production startup guard
│   │   ├── Domain.flix                  # Domain types, dynamic shipping/tax/checkout pricing engine
│   │   ├── Money.flix                   # Multi-currency formatting & store catalogs
│   │   ├── Csv.flix                     # RFC 4180 CSV encoder & parser
│   │   ├── Seo.flix                     # robots.txt, sitemap.xml, Product JSON-LD
│   │   ├── Codecs.flix                  # Codec-bound form/API validators
│   │   ├── Schema.flix                  # PostgreSQL DDL (`initSchemaOnly` + `initAndSeed`, 7 migrations)
│   │   ├── TableCodecs.flix             # Core + CommerceTableCodecs + StorefrontTableCodecs (58 live-verified PostgreSQL tables)
│   │   ├── ModifierEngine.flix          # Pure Modifier Group validation/pricing & BOGO/Buy-X-Get-Y Cart Price Rules engine
│   │   ├── Layout.flix                  # White-label storefront, setup wizard & admin shells
│   │   ├── Artwork.flix                 # Procedural editorial SVG product artwork
│   │   └── Mailer.flix                  # Transactional email templates
│   └── Features/                        # Vertical slices
│       ├── Payments/                    # Gateway-agnostic PaymentGateway effect, /webhooks/payments/:provider & Drivers/ (Stripe, Razorpay, GenericHttp, Sandbox)
│       ├── Catalog/                     # Focused domain effects: CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore + Views & Feature
│       ├── Cart/                        # CartStore + Views & Feature
│       ├── Auth/                        # UserStore + Views & Feature (Setup Wizard, Wishlist, Password Reset, Account)
│       ├── Checkout/                    # Focused domain effects: OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore + Views, Feature & Jobs
│       ├── Admin/                       # AdminFeature, AdminConsole (`Weft.Admin` at `/admin/console`), AdminCatalogHandlers, AdminCommerceHandlers & Jobs
│       └── Api/                         # AdminApiFeature (HS256 JWT + ContractRouter) & GraphQlFeature (/_behaviors powered by Weft.BehaviorUi)
└── test/                                # Feature-mirrored tests (1-to-1 with src/Features/, no Integration/ silo)
    ├── Support/                         # Shared test infrastructure
    │   ├── Fixtures.flix                # Test secrets, base URL, and static assets
    │   ├── DbHarness.flix               # Real PostgreSQL rollback sessions (`DbTest.withPostgresRollbackSession`) + template-cloned pooled DB (`DbTest.withTemplatePostgres`) + pure edge mocks
    │   └── E2EHarness.flix              # Live E2E behavior runner (`Weft.BehaviorRunner.makeReal`) publishing `/_behaviors`
    ├── Admin/                           # Weft.Admin Console (`/admin/console`), Security/ACL/2FA, branding/analytics/CRM/webhooks, cache/indexers/Postgres health/schema
    │   ├── TestAdminConsole.flix
    │   ├── TestAdminSecurityAndAcl.flix
    │   ├── TestAdminSettingsAnalyticsAndCrm.flix
    │   └── TestAdminSystemAndDbHealth.flix
    ├── Api/                             # Admin JWT REST API, Storefront GraphQL queries & mutations, /_behaviors & OpenAPI
    │   ├── TestAdminRestApi.flix
    │   ├── TestStorefrontGraphQl.flix
    │   └── TestBehaviorPortalAndOpenApi.flix
    ├── Auth/                            # First-run setup, registration/login/429, account/wishlist, downloads/reorder, store credit & segments
    │   ├── TestSetupAndAuthentication.flix
    │   ├── TestAccountAddressesAndWishlist.flix
    │   ├── TestDigitalDownloadsAndReorder.flix
    │   └── TestStoreCreditAndSegments.flix
    ├── Cart/                            # HTMX cart CRUD/CSRF/stock/merge, promos/gift cards/BOGO/admin discounts
    │   ├── TestCartOperations.flix
    │   └── TestPromosGiftCardsAndBogo.flix
    ├── Catalog/                         # Products/variants, categories/collections, EAV/modifiers/bundles, reviews, inventory/CSV, transfers/levels/custom data
    │   ├── TestProductsAndVariants.flix
    │   ├── TestCategoriesAndCollections.flix
    │   ├── TestSpecsModifiersAndBundles.flix
    │   ├── TestMerchandisingAndReviews.flix
    │   ├── TestInventoryMediaAndCsv.flix
    │   └── TestTransfersAndCustomData.flix
    ├── Checkout/                        # Guest/EU checkout, sales docs/fulfillment, drafts/RMA/rollbacks, abandoned recovery/order edits/exchanges/tips/packing slips
    │   ├── TestGuestAndMultiCurrencyCheckout.flix
    │   ├── TestOrderFulfillmentAndSalesDocs.flix
    │   ├── TestDraftOrdersReturnsAndRollbacks.flix
    │   └── TestAbandonedCheckoutsAndOrderEdits.flix
    ├── Payments/                        # Authorize & capture, pluggable payment driver protocol, multi-provider webhooks
    │   ├── TestCardAuthorizationAndDrivers.flix
    │   └── TestPaymentWebhooks.flix
    ├── Pricing/                         # Volume tier pricing, catalog rules, tax classes, table-rate shipping, selling plans & subscriptions
    │   ├── TestTierPricingAndCatalogRules.flix
    │   ├── TestTaxClassesAndTableShipping.flix
    │   └── TestSellingPlansAndSubscriptions.flix
    └── StoreViews/                      # Multi-store views & CMS, URL rewrites, search, newsletter, blog, menus, policies, password gate, discount links, contact & markets
        ├── TestStoreViewsAndCms.flix
        ├── TestSeoRewritesSearchAndNewsletter.flix
        └── TestBlogMenusPoliciesAndPasswordGate.flix
```

## Running & Deploying

### Local Demo Mode (Pre-Seeded)

```bash
cd examples/ecommerce

# Run all 150 feature-mirrored tests against real PostgreSQL (auto-uses TEST_DATABASE_URL if set,
# or auto-starts a fast ephemeral local PostgreSQL server tuned with fsync=off and rollback sessions!)
flix test

# Or point tests at an already-running Docker / CI PostgreSQL instance (0ms startup):
TEST_DATABASE_URL="postgres://postgres:postgres@127.0.0.1:5432/postgres" flix test

# Start the server on http://127.0.0.1:8080 (open /_behaviors for the PM/QA/Eng Behavior Portal and /_docs/swagger for Admin API docs)
DATABASE_URL="postgres://postgres:postgres@127.0.0.1:5432/weft_commerce" flix run
```

**Demo Credentials & Codes:**
* **Customer:** `ada@example.com` / `tech123`
* **Admin:** `admin@weftelectronics.com` / `admin123`
* **Discount Codes:** `WELCOME10` (10% off) · `SAVE15` ($15 off $60+) · `FREESHIP` (free shipping)
* **Gift Card:** `GIFT-WE-5000` ($50.00 balance)
* **Sandbox Payment Tokens:** `tok_visa_ok` (capture) · `tok_authorize_only` (authorize) · `tok_declined` (decline) · `tok_insufficient_funds` (decline)

### Production Deployment (Blank Store + Setup Wizard)

```bash
APP_ENV=production \
SEED_DEMO=false \
HOST=0.0.0.0 \
PORT=8080 \
BASE_URL=https://shop.yourdomain.com \
SESSION_SECRET="$(openssl rand -hex 32)" \
DATABASE_URL="postgres://weft:secret@db.internal:5432/weft_commerce?sslmode=require" \
DB_MAX_CONNECTIONS=20 \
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
| `DATABASE_URL` / `DB_MAX_CONNECTIONS` | `postgres://postgres:postgres@127.0.0.1:5432/weft_commerce` / `10` | PostgreSQL connection URL (`postgres://`, `postgresql://`, or `jdbc:postgresql://`) and pool size. |
| `TEST_DATABASE_URL` | *(auto local PG)* | Optional external PostgreSQL admin URL for `flix test` (0ms startup); defaults to auto-started ephemeral local PostgreSQL (`fsync=off`). |
| `PAYMENT_PROVIDER` | `sandbox` | `stripe`, `razorpay`, `custom` (any HTTP payment gateway), `manual` (COD/invoice), or `sandbox` (dev/test tokens). |
| `PAYMENT_WEBHOOK_SECRET` | dev default | Shared HMAC-SHA256 secret for `POST /webhooks/payments/:provider` (also accepts `STRIPE_WEBHOOK_SECRET` / `RAZORPAY_WEBHOOK_SECRET`). |
| `STRIPE_SECRET_KEY` | — | Required when `PAYMENT_PROVIDER=stripe`. |
| `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` | — | Required when `PAYMENT_PROVIDER=razorpay`. |
| `PAYMENT_API_BASE_URL` / `PAYMENT_API_KEY` | — | Required when `PAYMENT_PROVIDER=custom` (`POST /charge`, `/capture`, `/refund`). Optional `PAYMENT_PROVIDER_NAME`. |
| `STORAGE_BACKEND` | `local` | `local` (`UPLOAD_DIR`, default `uploads`) or `s3` (AWS S3 / Cloudflare R2 / MinIO via `S3_*` vars). |
| `RESEND_API_KEY` | — | Optional Resend API key for real transactional emails; defaults to structured logging mailer. |
