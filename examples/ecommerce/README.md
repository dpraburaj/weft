# Weft Commerce — Magento CE 2.4.x Feature-Complete E-Commerce Platform

A self-hostable, white-label e-commerce storefront, guest & member checkout, **gateway-agnostic payment layer** (pluggable Stripe, Razorpay, Generic HTTP/BYOG, Manual/COD & Sandbox drivers), **Magento Community Edition 2.4.x enterprise commerce engine** (Customizable Options / Modifier Groups, Grouped / Bundle / Virtual & Downloadable Products, BOGO / Buy-X-Get-Y & Scoped Cart Price Rules, Customer Groups, Volume Tier Pricing, Catalog Price Rules, Table-Rate Shipping, Hierarchical Category Trees, Multi-Store Views & Currency Conversion, EAV Attributes, Up-Sell/Cross-Sell Links, Downloadable Digital Products, Product Comparison, Stock/Price Alerts, Formal Sales Invoices & Credit Memos, One-Click Reorder, CMS Static Blocks, 301/302 URL Rewrites, Search Synonyms, Newsletter, Storefront GraphQL Queries & Mutations, Runtime Admin ACL Enforcement, RFC 6238 TOTP 2FA Login Challenge Gate, and Cache/Indexer Management), self-service returns/RMA portal, merchant backoffice, JWT-authenticated Admin REST API, HMAC-signed webhook engine, and **Living E2E Behavior Portal (`/_behaviors`)** built with **Flix + Weft v0.23.0 + SQLite (WAL pooled) + HTMX (zero custom JavaScript)** using **Vertical Slice Architecture** and **19 Focused Algebraic-Effect Domain Stores**.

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
* **Discounts & Gift Cards:** Percentage, fixed-amount, free-shipping, automatic, usage-limited, and expiration-checked promo codes (`WELCOME10`, `SAVE15`, `FREESHIP`) plus atomic gift card redemption (`GIFT-WE-5000`).
* **Customer Portal, Wishlist, Password Reset & Returns/RMA:** Saved shipping addresses (`/account`), **Customer Wishlist** (`/wishlist`), token-hashed expiring **Password Reset** (`/forgot-password` -> `/reset-password/:token`), printable **Order Invoices** (`/orders/:id/invoice`), and self-service **Return Requests (RMA)** (`/orders/:id/return`).

### Magento Community Edition 2.4.x Enterprise Capabilities
* **Customizable Options / Modifier Groups:** Single-select (radio) and multi-select (checkbox) modifier groups per product with `required`, `min_select`, `max_select`, and per-option price deltas (`+$1.00`, `+$4.00`, etc.). Distinct modifier combinations create independent cart lines (keyed by `(owner_key, variant_id, modifier_signature)`), persist through checkout onto order receipts & invoices, expose full Admin CRUD (`/admin/products/:id/extras`), and are surfaced in GraphQL (`product { modifierGroups }`, `addSimpleProductsToCart(optionIds)`).
* **Product Types, EAV Layered Navigation, Links & Digital Commerce:** Supports `simple`, `configurable`, `virtual`, `downloadable`, `bundle` (required & optional component modifier groups), and `grouped` (multi-quantity add-to-bag via `POST /cart/grouped`) product types, virtual/downloadable-only carts auto-waiving shipping fees (`$0.00`) and physical address fields at checkout, hierarchical **Parent/Child Category Trees** with automatic parent-category rollup filtering (`/admin/categories`), **EAV Technical Attributes & Layered Facet Navigation** (`/?attr_code=...&attr_value=...`), per-product **Tax Classes** (`taxable` 100% / `reduced` 50% / `exempt` 0% computed per line at checkout), **Backorders & Min/Max Sale Qty Policies**, **Up-Sell** (PDP) and **Cross-Sell** (Cart) product links, **Downloadable Digital Deliverables** (`/account/downloads`, `/downloads/:token`), **Side-by-Side Product Comparison** (`/compare`), **Recently Viewed** shelf, and **Back-in-Stock / Price-Drop Alerts** (`/products/:id/alerts`).
* **Customer Groups, Tier Pricing, Catalog Rules, BOGO Cart Rules & Table-Rate Shipping:** Manage B2B/B2C **Customer Groups** (`General`, `Wholesale` tax-exempt, `VIP Club`), **Volume Tier Pricing** (displayed on PDP and auto-applied in bag/checkout), **Catalog Price Rules**, **BOGO / Buy-X-Get-Y & Scoped Cart Price Rules** (`bogo`, `buy_x_get_y`, `category_pct`, `sku_fixed` auto-evaluated in cart & checkout), and destination/actual-variant-weight/subtotal **Table-Rate Shipping** matrices (`/admin/pricing`).
* **Multi-Store Views, Multi-Currency Checkout, CMS Static Blocks, URL Rewrites, Search Synonyms & Newsletter:** Multi-storefront **Store Views** with live currency conversion (`USD`, `EUR`, `GBP`, `POST /store/switch`) persisted with currency code & exchange rate onto placed orders, separate **Billing vs Shipping Addresses**, reusable **CMS Static Blocks** (`/admin/cms-blocks`), **301/302 URL Rewrite Manager** (`/admin/url-rewrites`), **Search Terms Analytics, Synonyms & Redirects** (`/admin/search`), and **Newsletter Subscriptions** (`/newsletter/subscribe`, `/newsletter/unsubscribe/:token`).
* **Formal Sales Documents, Order Hold/Unhold, Customer Comments & Account Portal:** Numbered **Sales Invoices** (`INV-*`), numbered **Credit Memos** (`CM-*`), **Order Hold / Unhold**, **Customer-Visible Order Comments**, **One-Click Reorder** (`POST /orders/:id/reorder`), **Wishlist Move-to-Cart / Add-All-to-Cart**, and authenticated **Change Password** (`/account/password`).
* **Headless Storefront GraphQL API (`POST /graphql`):** Zero-dependency Flix GraphQL query & mutation engine supporting `storeConfig`, `storeViews`, `products`, `product` (with variants, EAV attributes, tier prices, modifier groups & downloadables), `categories` (with `parentId`), `collections`, `cmsBlocks`, `cmsPage`, `searchTerms`, `cart(cartId)`, `customer(token)` (HS256 JWT), plus mutations `createEmptyCart`, `addSimpleProductsToCart` (with `optionIds`), `updateCartItems`, `removeItemFromCart`, `applyCouponToCart`, `placeOrder`, `generateCustomerToken`, and `subscribeEmailToNewsletter`.
* **Enterprise Admin Security & System Ops:** Runtime per-module **Admin ACL Enforcement** (`catalog`, `sales`, `customers`, `marketing`, `content`, `stores`, `system` — returning `403` when denied), real **RFC 6238 TOTP Two-Factor Authentication** with live **Admin Login 2FA Challenge Gate** (`/login` -> `303 /login/2fa` before granting `/admin` access), and **Cache Flush + Indexer Reindexing UI** (`/admin/system`).

### Merchant Backoffice, Bulk Operations & Headless API
* **Full Order Lifecycle & RMA:** Dual financial/fulfillment statuses, payment **Capture**, split **Fulfillments** with tracking emails, partial/full **Refunds** with inventory restock (`no_restock`/`cancel`/`return`), **Returns/RMA approval & restock** (`/admin/returns`), **Order Cancellations**, **Activity Timeline & Notes**, **Draft Orders**, and **Order CSV Export** (`/admin/orders/export.csv`).
* **Bulk Catalog Operations & Multi-Location Inventory:** **Product CSV Export** (`/admin/products/export.csv`) and RFC 4180 **Bulk CSV Product Import** (`/admin/products/import`), full variant & gallery CRUD, manual collection product picker, review moderation (`/admin/reviews`), multi-location warehouses (`/admin/inventory`), **Admin Audit Log**, and **Staff Role Management** (`customer`/`admin`).
* **Analytics, CRM, Webhooks, Headless API & Living Behavior Portal:** SQL CTE + Window analytics (`/admin/analytics`), LTV-ranked Customers CRM (`/admin/customers`), HS256 JWT **Admin REST API** (`/api/admin/v1/*`) with O(1) keyset cursor pagination and OpenAPI 3.1 / Swagger UI (`/_docs/swagger`), HMAC-SHA256 signed outgoing webhooks, and the **Living E2E Behavior Portal (`/_behaviors`)** — a zero-JS UI for Product Managers, QA, and Engineering automatically populated from every dual-mode E2E test run (with area/persona/search filters, Pure + SQLite verification badges, expandable recorded HTTP journeys, `/_behaviors/spec.md`, and `/_behaviors/report.json`).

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
│   │   ├── Schema.flix                  # SQLite DDL (`initSchemaOnly` + `initAndSeed`, 5 migrations)
│   │   ├── TableCodecs.flix             # Core TableCodecs + MagentoTableCodecs.flix (39 live-verified SQLite tables)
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
│       ├── Admin/                       # AdminFeature + AdminCatalogHandlers + AdminCommerceHandlers + modular Views & Jobs
│       └── Api/                         # AdminApiFeature (HS256 JWT + ContractRouter) & GraphQlFeature (/_behaviors powered by Weft.BehaviorUi)
└── test/                                # Feature-mirrored tests (1-to-1 with src/Features/, no Integration/ silo)
    ├── Support/                         # Shared test infrastructure
    │   ├── Fixtures.flix                # Deterministic pure fixtures, users, orders & webhook secrets
    │   ├── PureHarness.flix             # 100% pure zero-IO full-app harness (`runPureShop`, `runPureFreshStore`)
    │   ├── DbHarness.flix               # Real SQLite WAL + in-memory Storage + JobWorker test harness
    │   └── E2EHarness.flix              # Dual-mode E2E runner + live HTTP behavior recorder (`E2E_MODE=pure|real|both`)
    ├── Admin/                           # Security/ACL/2FA, branding/analytics/CRM/webhooks, cache/indexers/WAL/schema
    │   ├── TestAdminSecurityAndAcl.flix
    │   ├── TestAdminSettingsAnalyticsAndCrm.flix
    │   └── TestAdminSystemAndDbHealth.flix
    ├── Api/                             # Admin JWT REST API, Storefront GraphQL queries & mutations, /_behaviors & OpenAPI
    │   ├── TestAdminRestApi.flix
    │   ├── TestStorefrontGraphQl.flix
    │   └── TestBehaviorPortalAndOpenApi.flix
    ├── Auth/                            # First-run setup, registration/login/429, account/wishlist, digital downloads/reorder
    │   ├── TestSetupAndAuthentication.flix
    │   ├── TestAccountAddressesAndWishlist.flix
    │   └── TestDigitalDownloadsAndReorder.flix
    ├── Cart/                            # HTMX cart CRUD/CSRF/stock/merge, promos/gift cards/BOGO/admin discounts
    │   ├── TestCartOperations.flix
    │   └── TestPromosGiftCardsAndBogo.flix
    ├── Catalog/                         # Products/variants, categories/collections, EAV/modifiers/bundles, reviews/compare, inventory/gallery/CSV
    │   ├── TestProductsAndVariants.flix
    │   ├── TestCategoriesAndCollections.flix
    │   ├── TestSpecsModifiersAndBundles.flix
    │   ├── TestMerchandisingAndReviews.flix
    │   └── TestInventoryMediaAndCsv.flix
    ├── Checkout/                        # Guest/EU multi-currency/billing/digital checkout, sales docs/fulfillment/hold, drafts/RMA/rollbacks
    │   ├── TestGuestAndMultiCurrencyCheckout.flix
    │   ├── TestOrderFulfillmentAndSalesDocs.flix
    │   └── TestDraftOrdersReturnsAndRollbacks.flix
    ├── Payments/                        # Authorize & capture, pluggable payment driver protocol, multi-provider webhooks
    │   ├── TestCardAuthorizationAndDrivers.flix
    │   └── TestPaymentWebhooks.flix
    ├── Pricing/                         # Volume tier pricing, catalog rules, wholesale tax exemption, tax classes & table-rate shipping
    │   ├── TestTierPricingAndCatalogRules.flix
    │   └── TestTaxClassesAndTableShipping.flix
    └── StoreViews/                      # Multi-store views & CMS blocks/pages, 301/302 URL rewrites, search synonyms, newsletter & SEO
        ├── TestStoreViewsAndCms.flix
        └── TestSeoRewritesSearchAndNewsletter.flix
```

## Running & Deploying

### Local Demo Mode (Pre-Seeded)

```bash
cd examples/ecommerce

# Run all 100 feature-mirrored tests (91 dual-mode E2E behaviors + 9 contract/unit checks; default E2E_MODE=both generates build/behaviors/*.json for /_behaviors!)
flix test

# Run E2E behaviors in pure zero-IO mode or real SQLite handler mode:
E2E_MODE=pure flix test
E2E_MODE=real flix test

# Start the server on http://127.0.0.1:8080 (open /_behaviors for the PM/QA/Eng Behavior Portal and /_docs/swagger for Admin API docs)
flix run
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
| `DB_PATH` / `DB_READ_POOL_SIZE` | `weft-electronics.db` / `4` | SQLite WAL database path and reader pool size. |
| `PAYMENT_PROVIDER` | `sandbox` | `stripe`, `razorpay`, `custom` (any HTTP payment gateway), `manual` (COD/invoice), or `sandbox` (dev/test tokens). |
| `PAYMENT_WEBHOOK_SECRET` | dev default | Shared HMAC-SHA256 secret for `POST /webhooks/payments/:provider` (also accepts `STRIPE_WEBHOOK_SECRET` / `RAZORPAY_WEBHOOK_SECRET`). |
| `STRIPE_SECRET_KEY` | — | Required when `PAYMENT_PROVIDER=stripe`. |
| `RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` | — | Required when `PAYMENT_PROVIDER=razorpay`. |
| `PAYMENT_API_BASE_URL` / `PAYMENT_API_KEY` | — | Required when `PAYMENT_PROVIDER=custom` (`POST /charge`, `/capture`, `/refund`). Optional `PAYMENT_PROVIDER_NAME`. |
| `STORAGE_BACKEND` | `local` | `local` (`UPLOAD_DIR`, default `uploads`) or `s3` (AWS S3 / Cloudflare R2 / MinIO via `S3_*` vars). |
| `RESEND_API_KEY` | — | Optional Resend API key for real transactional emails; defaults to structured logging mailer. |
