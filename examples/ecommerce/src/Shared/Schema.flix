pub mod Shared.Schema {
    use Shared.Money
    use weft::Weft.Cache
    use weft::Weft.Crypto
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobStore
    use weft::Weft.Migration
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.ScheduleStore
    use weft::Weft.SessionStore
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.SqlValue
    use weft::Weft.ToSql

    ///
    /// Versioned SQLite migrations for the production Weft Commerce platform.
    ///
    pub def migrations(): List[Migration] =
        Migration.make(
            1,
            "create_core_commerce_tables",
            "CREATE TABLE users (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  email TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  password_hash TEXT NOT NULL," +
            "  role TEXT NOT NULL DEFAULT 'customer'," +
            "  phone TEXT NOT NULL DEFAULT ''," +
            "  tags TEXT NOT NULL DEFAULT ''," +
            "  marketing_opt_in INTEGER NOT NULL DEFAULT 0," +
            "  notes TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE password_resets (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE," +
            "  token_hash TEXT NOT NULL UNIQUE," +
            "  expires_at_ms INTEGER NOT NULL," +
            "  used INTEGER NOT NULL DEFAULT 0," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_password_resets_user ON password_resets(user_id);" +
            "CREATE TABLE customer_addresses (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE," +
            "  label TEXT NOT NULL," +
            "  shipping_name TEXT NOT NULL," +
            "  address TEXT NOT NULL," +
            "  city TEXT NOT NULL," +
            "  region TEXT NOT NULL DEFAULT ''," +
            "  postal_code TEXT NOT NULL," +
            "  country TEXT NOT NULL," +
            "  is_default INTEGER NOT NULL DEFAULT 0" +
            ");" +
            "CREATE INDEX idx_addresses_user ON customer_addresses(user_id);" +
            "CREATE TABLE categories (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  slug TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  description TEXT NOT NULL DEFAULT ''," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE products (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  sku TEXT NOT NULL UNIQUE," +
            "  slug TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  category TEXT NOT NULL," +
            "  vendor TEXT NOT NULL DEFAULT 'Store Brand'," +
            "  status TEXT NOT NULL DEFAULT 'active'," +
            "  tags TEXT NOT NULL DEFAULT ''," +
            "  description TEXT NOT NULL," +
            "  meta_title TEXT NOT NULL DEFAULT ''," +
            "  meta_description TEXT NOT NULL DEFAULT ''," +
            "  price_cents INTEGER NOT NULL CHECK (price_cents > 0)," +
            "  compare_at_price_cents INTEGER," +
            "  stock INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0)," +
            "  image_mime TEXT," +
            "  image_blob BLOB," +
            "  image_key TEXT," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_products_category ON products(category);" +
            "CREATE INDEX idx_products_status ON products(status);" +
            "CREATE TABLE product_images (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  image_key TEXT NOT NULL," +
            "  mime TEXT NOT NULL DEFAULT 'image/jpeg'," +
            "  alt_text TEXT NOT NULL DEFAULT ''," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE INDEX idx_product_images_prod ON product_images(product_id);" +
            "CREATE TABLE product_variants (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  title TEXT NOT NULL," +
            "  sku TEXT NOT NULL UNIQUE," +
            "  option1 TEXT NOT NULL DEFAULT 'Default'," +
            "  option2 TEXT NOT NULL DEFAULT ''," +
            "  price_cents INTEGER NOT NULL CHECK (price_cents > 0)," +
            "  compare_at_price_cents INTEGER," +
            "  cost_cents INTEGER NOT NULL DEFAULT 0 CHECK (cost_cents >= 0)," +
            "  stock INTEGER NOT NULL DEFAULT 0 CHECK (stock >= 0)," +
            "  committed INTEGER NOT NULL DEFAULT 0 CHECK (committed >= 0)," +
            "  track_inventory INTEGER NOT NULL DEFAULT 1," +
            "  weight_grams INTEGER NOT NULL DEFAULT 250," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE INDEX idx_variants_product ON product_variants(product_id);" +
            "CREATE TABLE collections (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  handle TEXT NOT NULL UNIQUE," +
            "  title TEXT NOT NULL," +
            "  description TEXT NOT NULL," +
            "  collection_type TEXT NOT NULL DEFAULT 'manual'," +
            "  rule_field TEXT," +
            "  rule_value TEXT" +
            ");" +
            "CREATE TABLE collection_products (" +
            "  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  PRIMARY KEY (collection_id, product_id)" +
            ");" +
            "CREATE TABLE product_reviews (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  user_id INTEGER REFERENCES users(id) ON DELETE SET NULL," +
            "  author_name TEXT NOT NULL," +
            "  rating INTEGER NOT NULL CHECK (rating >= 1 AND rating <= 5)," +
            "  title TEXT NOT NULL," +
            "  body TEXT NOT NULL," +
            "  verified_buyer INTEGER NOT NULL DEFAULT 0," +
            "  status TEXT NOT NULL DEFAULT 'published'," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_reviews_product ON product_reviews(product_id);" +
            "CREATE TABLE wishlist_items (" +
            "  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  PRIMARY KEY (user_id, product_id)" +
            ");" +
            "CREATE TABLE inventory_locations (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  name TEXT NOT NULL UNIQUE," +
            "  city TEXT NOT NULL," +
            "  country TEXT NOT NULL," +
            "  is_default INTEGER NOT NULL DEFAULT 0" +
            ");" +
            "CREATE TABLE inventory_adjustments (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  variant_id INTEGER NOT NULL REFERENCES product_variants(id) ON DELETE CASCADE," +
            "  location_name TEXT NOT NULL DEFAULT 'Main Warehouse'," +
            "  delta INTEGER NOT NULL," +
            "  new_qty INTEGER NOT NULL CHECK (new_qty >= 0)," +
            "  reason TEXT NOT NULL," +
            "  note TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_inv_adj_variant ON inventory_adjustments(variant_id);" +
            "CREATE TABLE shipping_rates (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  code TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  description TEXT NOT NULL DEFAULT ''," +
            "  price_cents INTEGER NOT NULL DEFAULT 0 CHECK (price_cents >= 0)," +
            "  free_over_cents INTEGER," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE tax_rules (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  country TEXT NOT NULL," +
            "  region TEXT NOT NULL DEFAULT ''," +
            "  name TEXT NOT NULL," +
            "  rate_bps INTEGER NOT NULL DEFAULT 0 CHECK (rate_bps >= 0)," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  UNIQUE(country, region)" +
            ");" +
            "CREATE TABLE cart_items (" +
            "  owner_key TEXT NOT NULL," +
            "  variant_id INTEGER NOT NULL REFERENCES product_variants(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  quantity INTEGER NOT NULL CHECK (quantity > 0)," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  PRIMARY KEY (owner_key, variant_id)" +
            ");" +
            "CREATE TABLE promo_codes (" +
            "  code TEXT PRIMARY KEY," +
            "  kind TEXT NOT NULL DEFAULT 'percentage'," +
            "  value_cents INTEGER NOT NULL DEFAULT 0," +
            "  percent_off INTEGER NOT NULL DEFAULT 0," +
            "  free_ship INTEGER NOT NULL DEFAULT 0," +
            "  min_subtotal_cents INTEGER NOT NULL DEFAULT 0," +
            "  usage_limit INTEGER," +
            "  usage_count INTEGER NOT NULL DEFAULT 0," +
            "  expires_at TEXT," +
            "  automatic INTEGER NOT NULL DEFAULT 0," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  description TEXT NOT NULL" +
            ");" +
            "CREATE TABLE gift_cards (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  code TEXT NOT NULL UNIQUE," +
            "  initial_cents INTEGER NOT NULL CHECK (initial_cents > 0)," +
            "  balance_cents INTEGER NOT NULL CHECK (balance_cents >= 0)," +
            "  recipient_email TEXT NOT NULL DEFAULT ''," +
            "  note TEXT NOT NULL DEFAULT ''," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE orders (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_number TEXT NOT NULL UNIQUE," +
            "  user_id INTEGER REFERENCES users(id) ON DELETE SET NULL," +
            "  customer_email TEXT NOT NULL," +
            "  access_token TEXT NOT NULL UNIQUE," +
            "  idempotency_key TEXT UNIQUE," +
            "  payment_method TEXT NOT NULL DEFAULT 'card'," +
            "  currency_code TEXT NOT NULL DEFAULT 'USD'," +
            "  shipping_name TEXT NOT NULL," +
            "  address TEXT NOT NULL," +
            "  city TEXT NOT NULL," +
            "  region TEXT NOT NULL DEFAULT ''," +
            "  postal_code TEXT NOT NULL," +
            "  country TEXT NOT NULL," +
            "  shipping_method TEXT NOT NULL DEFAULT 'standard'," +
            "  promo_code TEXT," +
            "  gift_card_code TEXT," +
            "  subtotal_cents INTEGER NOT NULL," +
            "  discount_cents INTEGER NOT NULL DEFAULT 0," +
            "  shipping_cents INTEGER NOT NULL DEFAULT 0," +
            "  tax_cents INTEGER NOT NULL DEFAULT 0," +
            "  gift_card_cents INTEGER NOT NULL DEFAULT 0," +
            "  total_cents INTEGER NOT NULL," +
            "  refunded_cents INTEGER NOT NULL DEFAULT 0," +
            "  status TEXT NOT NULL DEFAULT 'paid'," +
            "  financial_status TEXT NOT NULL DEFAULT 'paid'," +
            "  fulfillment_status TEXT NOT NULL DEFAULT 'unfulfilled'," +
            "  customer_note TEXT NOT NULL DEFAULT ''," +
            "  internal_note TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_orders_user ON orders(user_id);" +
            "CREATE INDEX idx_orders_email ON orders(customer_email);" +
            "CREATE INDEX idx_orders_fulfillment ON orders(fulfillment_status);" +
            "CREATE TABLE order_items (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id)," +
            "  variant_id INTEGER NOT NULL REFERENCES product_variants(id)," +
            "  variant_title TEXT NOT NULL DEFAULT 'Default'," +
            "  sku TEXT NOT NULL," +
            "  product_name TEXT NOT NULL," +
            "  unit_cents INTEGER NOT NULL," +
            "  quantity INTEGER NOT NULL," +
            "  fulfilled_quantity INTEGER NOT NULL DEFAULT 0," +
            "  refunded_quantity INTEGER NOT NULL DEFAULT 0," +
            "  line_total_cents INTEGER NOT NULL" +
            ");" +
            "CREATE TABLE payment_transactions (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  kind TEXT NOT NULL," +
            "  gateway TEXT NOT NULL," +
            "  gateway_ref TEXT NOT NULL," +
            "  amount_cents INTEGER NOT NULL," +
            "  currency_code TEXT NOT NULL DEFAULT 'USD'," +
            "  status TEXT NOT NULL DEFAULT 'succeeded'," +
            "  error_message TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_pay_tx_order ON payment_transactions(order_id);" +
            "CREATE INDEX idx_pay_tx_ref ON payment_transactions(gateway_ref);" +
            "CREATE TABLE fulfillments (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  carrier TEXT NOT NULL," +
            "  tracking_number TEXT NOT NULL," +
            "  status TEXT NOT NULL DEFAULT 'success'," +
            "  item_count INTEGER NOT NULL DEFAULT 1," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE refunds (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  amount_cents INTEGER NOT NULL CHECK (amount_cents > 0)," +
            "  restock_type TEXT NOT NULL DEFAULT 'no_restock'," +
            "  reason TEXT NOT NULL," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE return_requests (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  customer_email TEXT NOT NULL," +
            "  reason TEXT NOT NULL," +
            "  status TEXT NOT NULL DEFAULT 'requested'," +
            "  refund_cents INTEGER NOT NULL DEFAULT 0," +
            "  restock INTEGER NOT NULL DEFAULT 1," +
            "  resolution_note TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_returns_order ON return_requests(order_id);" +
            "CREATE TABLE order_events (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  event_type TEXT NOT NULL," +
            "  message TEXT NOT NULL," +
            "  actor TEXT NOT NULL DEFAULT 'system'," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_order_events_order ON order_events(order_id);" +
            "CREATE TABLE draft_orders (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  draft_number TEXT NOT NULL UNIQUE," +
            "  customer_email TEXT NOT NULL," +
            "  customer_name TEXT NOT NULL," +
            "  status TEXT NOT NULL DEFAULT 'open'," +
            "  note TEXT NOT NULL DEFAULT ''," +
            "  subtotal_cents INTEGER NOT NULL DEFAULT 0," +
            "  shipping_cents INTEGER NOT NULL DEFAULT 0," +
            "  total_cents INTEGER NOT NULL DEFAULT 0," +
            "  converted_order_id INTEGER REFERENCES orders(id)," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE draft_order_items (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  draft_order_id INTEGER NOT NULL REFERENCES draft_orders(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id)," +
            "  variant_id INTEGER NOT NULL REFERENCES product_variants(id)," +
            "  sku TEXT NOT NULL," +
            "  title TEXT NOT NULL," +
            "  unit_cents INTEGER NOT NULL," +
            "  quantity INTEGER NOT NULL CHECK (quantity > 0)," +
            "  line_total_cents INTEGER NOT NULL" +
            ");" +
            "CREATE TABLE cms_pages (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  handle TEXT NOT NULL UNIQUE," +
            "  title TEXT NOT NULL," +
            "  body TEXT NOT NULL," +
            "  published INTEGER NOT NULL DEFAULT 1," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE store_settings (" +
            "  id INTEGER PRIMARY KEY CHECK (id = 1)," +
            "  store_name TEXT NOT NULL," +
            "  tagline TEXT NOT NULL," +
            "  announcement_text TEXT NOT NULL," +
            "  free_ship_threshold_cents INTEGER NOT NULL DEFAULT 7500," +
            "  support_email TEXT NOT NULL," +
            "  store_address TEXT NOT NULL DEFAULT ''," +
            "  currency_code TEXT NOT NULL DEFAULT 'USD'," +
            "  currency_symbol TEXT NOT NULL DEFAULT '$'," +
            "  hero_kicker TEXT NOT NULL DEFAULT 'SEASONAL COLLECTION'," +
            "  hero_title TEXT NOT NULL DEFAULT 'Curated goods crafted for everyday rituals.'," +
            "  hero_subtitle TEXT NOT NULL DEFAULT ''," +
            "  accent_color TEXT NOT NULL DEFAULT '#9a4b26'," +
            "  payment_mode TEXT NOT NULL DEFAULT 'sandbox'," +
            "  guest_checkout_enabled INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE admin_audit_log (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  actor TEXT NOT NULL," +
            "  action TEXT NOT NULL," +
            "  resource TEXT NOT NULL," +
            "  detail TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE webhooks (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  topic TEXT NOT NULL," +
            "  target_url TEXT NOT NULL," +
            "  secret TEXT NOT NULL," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE webhook_deliveries (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  subscription_id INTEGER NOT NULL REFERENCES webhooks(id) ON DELETE CASCADE," +
            "  topic TEXT NOT NULL," +
            "  target_url TEXT NOT NULL," +
            "  status_code INTEGER NOT NULL DEFAULT 0," +
            "  success INTEGER NOT NULL DEFAULT 0," +
            "  duration_ms INTEGER NOT NULL DEFAULT 0," +
            "  payload_preview TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");"
        ) ::
        Migration.make(
            2,
            "add_product_updated_at_trigger",
            "CREATE TRIGGER trg_products_updated_at AFTER UPDATE ON products " +
            "BEGIN " +
            "  UPDATE products SET updated_at = CURRENT_TIMESTAMP WHERE id = NEW.id; " +
            "END;"
        ) ::
        Migration.make(
            3,
            "add_magento_ce_tables",
            "ALTER TABLE categories ADD COLUMN parent_id INTEGER REFERENCES categories(id) ON DELETE SET NULL;" +
            "ALTER TABLE products ADD COLUMN product_type TEXT NOT NULL DEFAULT 'simple';" +
            "ALTER TABLE products ADD COLUMN tax_class TEXT NOT NULL DEFAULT 'taxable';" +
            "ALTER TABLE users ADD COLUMN customer_group_id INTEGER NOT NULL DEFAULT 1;" +
            "ALTER TABLE users ADD COLUMN admin_role_code TEXT NOT NULL DEFAULT 'super_admin';" +
            "CREATE TABLE customer_groups (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  code TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  tax_exempt INTEGER NOT NULL DEFAULT 0," +
            "  default_disc_pct INTEGER NOT NULL DEFAULT 0" +
            ");" +
            "CREATE TABLE tier_prices (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  customer_group_id INTEGER REFERENCES customer_groups(id) ON DELETE SET NULL," +
            "  min_qty INTEGER NOT NULL," +
            "  unit_price_cents INTEGER NOT NULL" +
            ");" +
            "CREATE INDEX idx_tier_prices_prod ON tier_prices(product_id);" +
            "CREATE TABLE catalog_price_rules (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  name TEXT NOT NULL," +
            "  category TEXT," +
            "  customer_group_id INTEGER REFERENCES customer_groups(id) ON DELETE SET NULL," +
            "  discount_kind TEXT NOT NULL DEFAULT 'percent'," +
            "  discount_value INTEGER NOT NULL DEFAULT 0," +
            "  priority INTEGER NOT NULL DEFAULT 10," +
            "  active INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE table_rate_rules (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  country TEXT NOT NULL DEFAULT '*'," +
            "  region TEXT NOT NULL DEFAULT '*'," +
            "  condition_type TEXT NOT NULL DEFAULT 'weight'," +
            "  min_condition INTEGER NOT NULL DEFAULT 0," +
            "  max_condition INTEGER," +
            "  price_cents INTEGER NOT NULL DEFAULT 0," +
            "  active INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE store_views (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  code TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  locale TEXT NOT NULL DEFAULT 'en_US'," +
            "  currency_code TEXT NOT NULL DEFAULT 'USD'," +
            "  currency_symbol TEXT NOT NULL DEFAULT '$'," +
            "  rate_bps INTEGER NOT NULL DEFAULT 10000," +
            "  is_default INTEGER NOT NULL DEFAULT 0," +
            "  active INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE TABLE cms_blocks (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  identifier TEXT NOT NULL UNIQUE," +
            "  title TEXT NOT NULL," +
            "  content TEXT NOT NULL," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE url_rewrites (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  request_path TEXT NOT NULL UNIQUE," +
            "  target_path TEXT NOT NULL," +
            "  redirect_code INTEGER NOT NULL DEFAULT 301," +
            "  description TEXT NOT NULL DEFAULT ''" +
            ");" +
            "CREATE TABLE search_terms (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  query_text TEXT NOT NULL UNIQUE," +
            "  synonym_for TEXT NOT NULL DEFAULT ''," +
            "  redirect_url TEXT NOT NULL DEFAULT ''," +
            "  hits INTEGER NOT NULL DEFAULT 1," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE newsletter_subscribers (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  email TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL DEFAULT ''," +
            "  status TEXT NOT NULL DEFAULT 'subscribed'," +
            "  token TEXT NOT NULL UNIQUE," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE product_attributes (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  attr_code TEXT NOT NULL," +
            "  attr_label TEXT NOT NULL," +
            "  attr_value TEXT NOT NULL," +
            "  UNIQUE(product_id, attr_code)" +
            ");" +
            "CREATE INDEX idx_prod_attrs_prod ON product_attributes(product_id);" +
            "CREATE TABLE product_links (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  linked_product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  link_type TEXT NOT NULL," +
            "  position INTEGER NOT NULL DEFAULT 0," +
            "  UNIQUE(product_id, linked_product_id, link_type)" +
            ");" +
            "CREATE TABLE downloadable_links (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  title TEXT NOT NULL," +
            "  file_url TEXT NOT NULL DEFAULT ''," +
            "  file_content TEXT NOT NULL DEFAULT ''," +
            "  mime_type TEXT NOT NULL DEFAULT 'text/plain; charset=utf-8'," +
            "  max_downloads INTEGER NOT NULL DEFAULT 5" +
            ");" +
            "CREATE TABLE customer_downloads (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  user_id INTEGER REFERENCES users(id) ON DELETE SET NULL," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  link_id INTEGER NOT NULL REFERENCES downloadable_links(id) ON DELETE CASCADE," +
            "  product_name TEXT NOT NULL," +
            "  link_title TEXT NOT NULL," +
            "  downloads_used INTEGER NOT NULL DEFAULT 0," +
            "  max_downloads INTEGER NOT NULL DEFAULT 5," +
            "  access_token TEXT NOT NULL UNIQUE," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE stock_alerts (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  email TEXT NOT NULL," +
            "  alert_type TEXT NOT NULL DEFAULT 'stock'," +
            "  notified INTEGER NOT NULL DEFAULT 0," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  UNIQUE(product_id, email, alert_type)" +
            ");" +
            "CREATE TABLE sales_invoices (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  invoice_number TEXT NOT NULL UNIQUE," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  status TEXT NOT NULL DEFAULT 'paid'," +
            "  subtotal_cents INTEGER NOT NULL," +
            "  tax_cents INTEGER NOT NULL," +
            "  shipping_cents INTEGER NOT NULL," +
            "  total_cents INTEGER NOT NULL," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_sales_invoices_order ON sales_invoices(order_id);" +
            "CREATE TABLE credit_memos (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  memo_number TEXT NOT NULL UNIQUE," +
            "  order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE," +
            "  subtotal_cents INTEGER NOT NULL," +
            "  adjustment_positive INTEGER NOT NULL DEFAULT 0," +
            "  adjustment_negative INTEGER NOT NULL DEFAULT 0," +
            "  total_cents INTEGER NOT NULL," +
            "  restock INTEGER NOT NULL DEFAULT 1," +
            "  reason TEXT NOT NULL DEFAULT ''," +
            "  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE INDEX idx_credit_memos_order ON credit_memos(order_id);" +
            "CREATE TABLE admin_roles (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  code TEXT NOT NULL UNIQUE," +
            "  name TEXT NOT NULL," +
            "  permissions TEXT NOT NULL DEFAULT 'all'" +
            ");" +
            "CREATE TABLE admin_two_factor (" +
            "  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE," +
            "  secret_base32 TEXT NOT NULL," +
            "  enabled INTEGER NOT NULL DEFAULT 0," +
            "  recovery_codes TEXT NOT NULL DEFAULT ''," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP" +
            ");" +
            "CREATE TABLE system_indexers (" +
            "  code TEXT PRIMARY KEY," +
            "  title TEXT NOT NULL," +
            "  status TEXT NOT NULL DEFAULT 'ready'," +
            "  last_run_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  record_count INTEGER NOT NULL DEFAULT 0" +
            ");"
        ) ::
        Migration.make(
            4,
            "add_modifiers_bogo_and_cart_extras",
            "CREATE TABLE modifier_groups (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  name TEXT NOT NULL," +
            "  selection_type TEXT NOT NULL DEFAULT 'single'," +
            "  required INTEGER NOT NULL DEFAULT 0," +
            "  min_select INTEGER NOT NULL DEFAULT 0," +
            "  max_select INTEGER NOT NULL DEFAULT 1," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE INDEX idx_mod_groups_prod ON modifier_groups(product_id);" +
            "CREATE TABLE modifier_options (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  group_id INTEGER NOT NULL REFERENCES modifier_groups(id) ON DELETE CASCADE," +
            "  name TEXT NOT NULL," +
            "  sku_suffix TEXT NOT NULL DEFAULT ''," +
            "  price_delta_cents INTEGER NOT NULL DEFAULT 0," +
            "  is_default INTEGER NOT NULL DEFAULT 0," +
            "  position INTEGER NOT NULL DEFAULT 1" +
            ");" +
            "CREATE INDEX idx_mod_opts_grp ON modifier_options(group_id);" +
            "CREATE TABLE cart_price_rules (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  name TEXT NOT NULL," +
            "  rule_kind TEXT NOT NULL DEFAULT 'bogo'," +
            "  target_category TEXT," +
            "  target_sku TEXT," +
            "  buy_qty INTEGER NOT NULL DEFAULT 1," +
            "  get_qty INTEGER NOT NULL DEFAULT 1," +
            "  discount_pct INTEGER NOT NULL DEFAULT 100," +
            "  discount_cents INTEGER NOT NULL DEFAULT 0," +
            "  active INTEGER NOT NULL DEFAULT 1," +
            "  priority INTEGER NOT NULL DEFAULT 10" +
            ");" +
            "CREATE TABLE cart_items_v2 (" +
            "  id INTEGER PRIMARY KEY AUTOINCREMENT," +
            "  owner_key TEXT NOT NULL," +
            "  variant_id INTEGER NOT NULL REFERENCES product_variants(id) ON DELETE CASCADE," +
            "  product_id INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE," +
            "  quantity INTEGER NOT NULL CHECK (quantity > 0)," +
            "  modifier_signature TEXT NOT NULL DEFAULT ''," +
            "  modifiers_summary TEXT NOT NULL DEFAULT ''," +
            "  modifier_delta_cents INTEGER NOT NULL DEFAULT 0," +
            "  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP," +
            "  UNIQUE(owner_key, variant_id, modifier_signature)" +
            ");" +
            "INSERT INTO cart_items_v2 (owner_key, variant_id, product_id, quantity, updated_at) " +
            "  SELECT owner_key, variant_id, product_id, quantity, updated_at FROM cart_items;" +
            "DROP TABLE cart_items;" +
            "ALTER TABLE cart_items_v2 RENAME TO cart_items;" +
            "ALTER TABLE order_items ADD COLUMN modifiers_summary TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE order_items ADD COLUMN modifier_delta_cents INTEGER NOT NULL DEFAULT 0;"
        ) ::
        Migration.make(
            5,
            "add_billing_currency_backorders_and_comments",
            "ALTER TABLE orders ADD COLUMN exchange_rate_bps INTEGER NOT NULL DEFAULT 10000;" +
            "ALTER TABLE orders ADD COLUMN billing_name TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE orders ADD COLUMN billing_address TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE orders ADD COLUMN billing_city TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE orders ADD COLUMN billing_region TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE orders ADD COLUMN billing_postal_code TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE orders ADD COLUMN billing_country TEXT NOT NULL DEFAULT '';" +
            "ALTER TABLE products ADD COLUMN allow_backorders INTEGER NOT NULL DEFAULT 0;" +
            "ALTER TABLE products ADD COLUMN min_sale_qty INTEGER NOT NULL DEFAULT 1;" +
            "ALTER TABLE products ADD COLUMN max_sale_qty INTEGER NOT NULL DEFAULT 99;" +
            "ALTER TABLE order_events ADD COLUMN visible_to_customer INTEGER NOT NULL DEFAULT 0;"
        ) ::
        Nil

    ///
    /// Runs all schema migrations + framework tables WITHOUT seeding demo users/products.
    /// Use this for fresh production deployments (`SEED_DEMO=false`) so the merchant runs `/setup`.
    ///
    pub def initSchemaOnly(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(migrations());
        SessionStore.initSchema();
        JobStore.initSchema();
        RateLimiter.initSchema();
        Cache.initSchema();
        ScheduleStore.initSchema();
        seedBaselineShippingAndTax();
        seedBaselineMagentoConfig()
    }

    ///
    /// Runs all application + Weft framework migrations and seeds the demo storefront idempotently.
    ///
    pub def initAndSeed(passwordIterations: Int32): Unit \ {Db, DbError, Random} = {
        initSchemaOnly();
        seedDemoData(passwordIterations)
    }

    def seedBaselineShippingAndTax(): Unit \ {Db, DbError} = {
        let shipCnt = Query.table("shipping_rates") |> Query.count;
        if (shipCnt == 0i64) {
            let _ = Insert.batch("shipping_rates", "code" :: "name" :: "description" :: "price_cents" :: "free_over_cents" :: "active" :: "position" :: Nil)
                |> Insert.addRow(ToSql.toSql("standard") :: ToSql.toSql("Standard Ground") :: ToSql.toSql("3-5 business days") :: ToSql.toSql(800i64) :: ToSql.toSql(7500i64) :: ToSql.toSql(1) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("express") :: ToSql.toSql("Express 2-Day Air") :: ToSql.toSql("2 business days") :: ToSql.toSql(1800i64) :: SqlValue.nullVal() :: ToSql.toSql(1) :: ToSql.toSql(2) :: Nil)
                |> Insert.addRow(ToSql.toSql("pickup") :: ToSql.toSql("Local Store Pickup") :: ToSql.toSql("Ready in 2 hours") :: ToSql.toSql(0i64) :: SqlValue.nullVal() :: ToSql.toSql(1) :: ToSql.toSql(3) :: Nil)
                |> Insert.onConflictDoNothing("code" :: Nil)
                |> Insert.execute;
            ()
        } else ();
        let taxCnt = Query.table("tax_rules") |> Query.count;
        if (taxCnt == 0i64) {
            let _ = Insert.batch("tax_rules", "country" :: "region" :: "name" :: "rate_bps" :: "active" :: Nil)
                |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("OR") :: ToSql.toSql("Oregon Sales Tax") :: ToSql.toSql(0i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("CA") :: ToSql.toSql("California Sales Tax") :: ToSql.toSql(825i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("NY") :: ToSql.toSql("New York Sales Tax") :: ToSql.toSql(888i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("WA") :: ToSql.toSql("Washington Sales Tax") :: ToSql.toSql(650i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("TX") :: ToSql.toSql("Texas Sales Tax") :: ToSql.toSql(625i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("Denmark") :: ToSql.toSql("") :: ToSql.toSql("Denmark VAT") :: ToSql.toSql(2500i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("Germany") :: ToSql.toSql("") :: ToSql.toSql("Germany VAT") :: ToSql.toSql(1900i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("United Kingdom") :: ToSql.toSql("UK") :: ToSql.toSql("UK VAT") :: ToSql.toSql(2000i64) :: ToSql.toSql(1) :: Nil)
                |> Insert.onConflictDoNothing("country" :: "region" :: Nil)
                |> Insert.execute;
            ()
        } else ()
    }

    def seedDemoData(passwordIterations: Int32): Unit \ {Db, DbError, Random} = {
        let existingCount = Query.table("products") |> Query.count;
        if (existingCount == 0i64) {
            seedStoreSettings();
            seedCategories();
            seedLocations();
            seedProductsAndVariants();
            seedCollections();
            seedPromoCodes();
            seedGiftCards();
            seedUsersAndAddresses(passwordIterations);
            seedReviews();
            seedCmsPages();
            seedMagentoDemoExtras();
            let bundlePid = seedDigitalAndBundleProducts();
            seedModifierGroupsAndBogoRules(bundlePid)
        } else ()
    }

    def seedBaselineMagentoConfig(): Unit \ {Db, DbError} = {
        if (Query.table("customer_groups") |> Query.count == 0i64) {
            let _ = Insert.batch("customer_groups", "code" :: "name" :: "tax_exempt" :: "default_disc_pct" :: Nil)
                |> Insert.addRow(ToSql.toSql("general") :: ToSql.toSql("General") :: ToSql.toSql(0) :: ToSql.toSql(0) :: Nil)
                |> Insert.addRow(ToSql.toSql("wholesale") :: ToSql.toSql("Wholesale") :: ToSql.toSql(1) :: ToSql.toSql(15) :: Nil)
                |> Insert.addRow(ToSql.toSql("vip") :: ToSql.toSql("VIP Club") :: ToSql.toSql(0) :: ToSql.toSql(10) :: Nil)
                |> Insert.onConflictDoNothing("code" :: Nil)
                |> Insert.execute;
            ()
        } else ();
        if (Query.table("store_views") |> Query.count == 0i64) {
            let _ = Insert.batch("store_views", "code" :: "name" :: "locale" :: "currency_code" :: "currency_symbol" :: "rate_bps" :: "is_default" :: "active" :: Nil)
                |> Insert.addRow(ToSql.toSql("default") :: ToSql.toSql("US Store (USD)") :: ToSql.toSql("en_US") :: ToSql.toSql("USD") :: ToSql.toSql("$") :: ToSql.toSql(10000i64) :: ToSql.toSql(1) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("eu") :: ToSql.toSql("EU Store (EUR)") :: ToSql.toSql("de_DE") :: ToSql.toSql("EUR") :: ToSql.toSql("€") :: ToSql.toSql(9200i64) :: ToSql.toSql(0) :: ToSql.toSql(1) :: Nil)
                |> Insert.addRow(ToSql.toSql("uk") :: ToSql.toSql("UK Store (GBP)") :: ToSql.toSql("en_GB") :: ToSql.toSql("GBP") :: ToSql.toSql("£") :: ToSql.toSql(7900i64) :: ToSql.toSql(0) :: ToSql.toSql(1) :: Nil)
                |> Insert.onConflictDoNothing("code" :: Nil)
                |> Insert.execute;
            ()
        } else ();
        if (Query.table("admin_roles") |> Query.count == 0i64) {
            let _ = Insert.batch("admin_roles", "code" :: "name" :: "permissions" :: Nil)
                |> Insert.addRow(ToSql.toSql("super_admin") :: ToSql.toSql("Super Administrator") :: ToSql.toSql("all") :: Nil)
                |> Insert.addRow(ToSql.toSql("catalog_manager") :: ToSql.toSql("Catalog Manager") :: ToSql.toSql("catalog,content,marketing") :: Nil)
                |> Insert.addRow(ToSql.toSql("sales_manager") :: ToSql.toSql("Sales & Fulfillment") :: ToSql.toSql("sales,customers") :: Nil)
                |> Insert.addRow(ToSql.toSql("support_agent") :: ToSql.toSql("Customer Support") :: ToSql.toSql("sales,customers") :: Nil)
                |> Insert.onConflictDoNothing("code" :: Nil)
                |> Insert.execute;
            ()
        } else ();
        if (Query.table("system_indexers") |> Query.count == 0i64) {
            let _ = Insert.batch("system_indexers", "code" :: "title" :: "status" :: "record_count" :: Nil)
                |> Insert.addRow(ToSql.toSql("catalog_product_price") :: ToSql.toSql("Product Price & Catalog Rules") :: ToSql.toSql("ready") :: ToSql.toSql(10i64) :: Nil)
                |> Insert.addRow(ToSql.toSql("catalog_category_tree") :: ToSql.toSql("Category Hierarchy & Flat Tree") :: ToSql.toSql("ready") :: ToSql.toSql(4i64) :: Nil)
                |> Insert.addRow(ToSql.toSql("catalog_search_fulltext") :: ToSql.toSql("Catalog Search & Synonyms") :: ToSql.toSql("ready") :: ToSql.toSql(10i64) :: Nil)
                |> Insert.addRow(ToSql.toSql("inventory_stock_ledger") :: ToSql.toSql("Multi-Location Inventory Stock") :: ToSql.toSql("ready") :: ToSql.toSql(24i64) :: Nil)
                |> Insert.onConflictDoNothing("code" :: Nil)
                |> Insert.execute;
            ()
        } else ()
    }

    def seedMagentoDemoExtras(): Unit \ {Db, DbError} = {
        // Seed Tier Prices (Volume Discounts) on Colombia Huila Pink Bourbon (#2) & Velvet Espresso (#3)
        let _ = Insert.batch("tier_prices", "product_id" :: "customer_group_id" :: "min_qty" :: "unit_price_cents" :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: SqlValue.nullVal() :: ToSql.toSql(3) :: ToSql.toSql(2100i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: SqlValue.nullVal() :: ToSql.toSql(6) :: ToSql.toSql(1900i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(3i64) :: ToSql.toSql(2i64) :: ToSql.toSql(5) :: ToSql.toSql(1500i64) :: Nil)
            |> Insert.execute;
        // Seed Table-Rate Shipping rules
        let _ = Insert.batch("table_rate_rules", "country" :: "region" :: "condition_type" :: "min_condition" :: "max_condition" :: "price_cents" :: "active" :: Nil)
            |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("*") :: ToSql.toSql("weight") :: ToSql.toSql(0i64) :: ToSql.toSql(1000i64) :: ToSql.toSql(650i64) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql("United States") :: ToSql.toSql("*") :: ToSql.toSql("weight") :: ToSql.toSql(1001i64) :: SqlValue.nullVal() :: ToSql.toSql(1200i64) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql("*") :: ToSql.toSql("*") :: ToSql.toSql("weight") :: ToSql.toSql(0i64) :: SqlValue.nullVal() :: ToSql.toSql(1900i64) :: ToSql.toSql(1) :: Nil)
            |> Insert.execute;
        // Seed CMS Static Blocks
        let _ = Insert.batch("cms_blocks", "identifier" :: "title" :: "content" :: "active" :: Nil)
            |> Insert.addRow(ToSql.toSql("home_promo") :: ToSql.toSql("Volume Tier Pricing") :: ToSql.toSql("Buy 3+ bags of Colombia Huila Pink Bourbon for $21.00 each, or 6+ for $19.00 each — automatically applied in your bag.") :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql("footer_guarantee") :: ToSql.toSql("Freshness Guarantee") :: ToSql.toSql("Roasted to order in Portland & Copenhagen with 30-day self-service RMA returns.") :: ToSql.toSql(1) :: Nil)
            |> Insert.onConflictDoNothing("identifier" :: Nil)
            |> Insert.execute;
        // Seed URL Rewrite (301 redirect example)
        let _ = Insert.batch("url_rewrites", "request_path" :: "target_path" :: "redirect_code" :: "description" :: Nil)
            |> Insert.addRow(ToSql.toSql("/espresso") :: ToSql.toSql("/products/velvet-espresso-blend") :: ToSql.toSql(301) :: ToSql.toSql("Legacy marketing short URL") :: Nil)
            |> Insert.addRow(ToSql.toSql("/guide") :: ToSql.toSql("/pages/brew-guide") :: ToSql.toSql(302) :: ToSql.toSql("Brew guide shortcut") :: Nil)
            |> Insert.onConflictDoNothing("request_path" :: Nil)
            |> Insert.execute;
        // Seed Search Synonym & Term
        let _ = Insert.batch("search_terms", "query_text" :: "synonym_for" :: "redirect_url" :: "hits" :: Nil)
            |> Insert.addRow(ToSql.toSql("dripper") :: ToSql.toSql("pour-over") :: ToSql.toSql("") :: ToSql.toSql(12) :: Nil)
            |> Insert.addRow(ToSql.toSql("burr") :: ToSql.toSql("grinder") :: ToSql.toSql("") :: ToSql.toSql(8) :: Nil)
            |> Insert.onConflictDoNothing("query_text" :: Nil)
            |> Insert.execute;
        // Seed Product Attributes (EAV) & Up-Sell / Cross-Sell Links
        let _ = Insert.batch("product_attributes", "product_id" :: "attr_code" :: "attr_label" :: "attr_value" :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql("origin") :: ToSql.toSql("Origin") :: ToSql.toSql("Gedeb, Yirgacheffe, Ethiopia") :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql("elevation") :: ToSql.toSql("Elevation") :: ToSql.toSql("2,050m") :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql("process") :: ToSql.toSql("Process") :: ToSql.toSql("Washed") :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: ToSql.toSql("origin") :: ToSql.toSql("Origin") :: ToSql.toSql("Huila, Colombia") :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: ToSql.toSql("elevation") :: ToSql.toSql("Elevation") :: ToSql.toSql("1,850m") :: Nil)
            |> Insert.addRow(ToSql.toSql(2i64) :: ToSql.toSql("process") :: ToSql.toSql("Process") :: ToSql.toSql("Washed Pink Bourbon") :: Nil)
            |> Insert.addRow(ToSql.toSql(5i64) :: ToSql.toSql("burr_size") :: ToSql.toSql("Burr Size") :: ToSql.toSql("64mm DLC Flat Steel") :: Nil)
            |> Insert.onConflictDoNothing("product_id" :: "attr_code" :: Nil)
            |> Insert.execute;
        let _ = Insert.batch("product_links", "product_id" :: "linked_product_id" :: "link_type" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql(2i64) :: ToSql.toSql("upsell") :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql(7i64) :: ToSql.toSql("crosssell") :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(1i64) :: ToSql.toSql(9i64) :: ToSql.toSql("crosssell") :: ToSql.toSql(2) :: Nil)
            |> Insert.addRow(ToSql.toSql(5i64) :: ToSql.toSql(8i64) :: ToSql.toSql("upsell") :: ToSql.toSql(1) :: Nil)
            |> Insert.onConflictDoNothing("product_id" :: "linked_product_id" :: "link_type" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedDigitalAndBundleProducts(): Int64 \ {Db, DbError} = {
        // Seed a Downloadable Digital Product (#11: Dial-In Brewing Handbook PDF/Markdown)
        let dlPid = Insert.table("products")
            |> Insert.set("sku", "DIG-BREW-01")
            |> Insert.set("slug", "master-dial-in-handbook")
            |> Insert.set("name", "Master Dial-In Brewing Handbook (Digital)")
            |> Insert.set("category", "brewers")
            |> Insert.set("vendor", "Weft Roasters")
            |> Insert.set("status", "active")
            |> Insert.set("tags", "digital,downloadable,guide,pour-over,espresso")
            |> Insert.set("description", "Instant downloadable digital guide covering water chemistry, extraction yield charts, and 24 pour-over & espresso recipes.")
            |> Insert.set("meta_title", "Master Dial-In Brewing Handbook (Digital Download)")
            |> Insert.set("meta_description", "Downloadable coffee extraction & brewing handbook.")
            |> Insert.set("price_cents", 1400i64)
            |> Insert.set("compare_at_price_cents", SqlValue.nullVal())
            |> Insert.set("stock", 999)
            |> Insert.set("product_type", "downloadable")
            |> Insert.set("tax_class", "exempt")
            |> Insert.insertAndGetId;
        let _ = insertVariant(dlPid, "Instant Digital Download", "DIG-BREW-01", "Digital", "", 1400i64, None, 0i64, 999, 0, 1);
        let _ = Insert.table("downloadable_links")
            |> Insert.set("product_id", dlPid)
            |> Insert.set("title", "Master Dial-In Handbook v2.4 (Complete Guide)")
            |> Insert.set("file_url", "handbook-v2.4.txt")
            |> Insert.set("file_content", "# Weft Master Dial-In Brewing Handbook v2.4\n\n1. Filter Baseline: 18g coffee : 300g water (93C), 2:45 total brew.\n2. Espresso Baseline: 19g in -> 40g out in 29s at 9 bar.\n3. Water Chemistry: 60ppm GH / 25ppm KH.\n")
            |> Insert.set("mime_type", "text/plain; charset=utf-8")
            |> Insert.set("max_downloads", 5)
            |> Insert.execute;
        // Seed Bundle Product (#12) & Grouped Product (#13)
        let bundlePid = Insert.table("products")
            |> Insert.set("sku", "BND-START-01")
            |> Insert.set("slug", "home-barista-starter-bundle")
            |> Insert.set("name", "Home Barista Starter Bundle")
            |> Insert.set("category", "brewers")
            |> Insert.set("vendor", "Weft Roasters")
            |> Insert.set("status", "active")
            |> Insert.set("tags", "bundle,pour-over,gift")
            |> Insert.set("description", "Configurable starter bundle with a ceramic pour-over dripper, your choice of single-origin coffee lot, and optional precision accessories.")
            |> Insert.set("meta_title", "Home Barista Starter Bundle")
            |> Insert.set("meta_description", "Build-your-own pour-over coffee starter bundle.")
            |> Insert.set("price_cents", 4900i64)
            |> Insert.set("compare_at_price_cents", SqlValue.int64(5600i64))
            |> Insert.set("stock", 20)
            |> Insert.set("product_type", "bundle")
            |> Insert.set("tax_class", "taxable")
            |> Insert.insertAndGetId;
        let _ = insertVariant(bundlePid, "Starter Bundle Base", "BND-START-01", "Base", "", 4900i64, Some(5600i64), 2400i64, 20, 700, 1);

        let groupedPid = Insert.table("products")
            |> Insert.set("sku", "GRP-FLIGHT-01")
            |> Insert.set("slug", "tasting-flight-grouped")
            |> Insert.set("name", "Roaster's Tasting Flight (Grouped)")
            |> Insert.set("category", "coffee")
            |> Insert.set("vendor", "Weft Roasters")
            |> Insert.set("status", "active")
            |> Insert.set("tags", "grouped,coffee,flight")
            |> Insert.set("description", "Pick individual bag quantities across our signature single-origin & espresso lots in one step.")
            |> Insert.set("meta_title", "Roaster's Tasting Flight")
            |> Insert.set("meta_description", "Grouped coffee tasting flight.")
            |> Insert.set("price_cents", 1950i64)
            |> Insert.set("compare_at_price_cents", SqlValue.nullVal())
            |> Insert.set("stock", 25)
            |> Insert.set("product_type", "grouped")
            |> Insert.set("tax_class", "taxable")
            |> Insert.insertAndGetId;
        let _ = insertVariant(groupedPid, "Grouped Set", "GRP-FLIGHT-01", "Grouped", "", 1950i64, None, 950i64, 25, 250, 1);
        let _ = Insert.batch("product_links", "product_id" :: "linked_product_id" :: "link_type" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(groupedPid) :: ToSql.toSql(1i64) :: ToSql.toSql("grouped") :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(groupedPid) :: ToSql.toSql(2i64) :: ToSql.toSql("grouped") :: ToSql.toSql(2) :: Nil)
            |> Insert.addRow(ToSql.toSql(groupedPid) :: ToSql.toSql(3i64) :: ToSql.toSql("grouped") :: ToSql.toSql(3) :: Nil)
            |> Insert.onConflictDoNothing("product_id" :: "linked_product_id" :: "link_type" :: Nil)
            |> Insert.execute;

        // Seed Hierarchical Sub-Category (Single-Origin under Coffee)
        let _ = Insert.table("categories")
            |> Insert.set("slug", "single-origin-coffee")
            |> Insert.set("name", "Single-Origin Micro-Lots")
            |> Insert.set("description", "Traceable single-farm washed and honey lots.")
            |> Insert.set("position", 10)
            |> Insert.set("parent_id", 1i64)
            |> Insert.onConflictDoNothing("slug" :: Nil)
            |> Insert.execute;
        bundlePid
    }

    def seedModifierGroupsAndBogoRules(bundlePid: Int64): Unit \ {Db, DbError} = {
        // Seed Modifier Groups & Options (Product #1 optional modifiers + Bundle #12 required lot selector)
        let g1 = Insert.table("modifier_groups")
            |> Insert.set("product_id", 1i64) |> Insert.set("name", "Grind Preference")
            |> Insert.set("selection_type", "single") |> Insert.set("required", 0)
            |> Insert.set("min_select", 0) |> Insert.set("max_select", 1) |> Insert.set("position", 1)
            |> Insert.insertAndGetId;
        let _ = Insert.batch("modifier_options", "group_id" :: "name" :: "sku_suffix" :: "price_delta_cents" :: "is_default" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(g1) :: ToSql.toSql("Whole Bean") :: ToSql.toSql("WB") :: ToSql.toSql(0i64) :: ToSql.toSql(1) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(g1) :: ToSql.toSql("Pour-Over (V60)") :: ToSql.toSql("V60") :: ToSql.toSql(0i64) :: ToSql.toSql(0) :: ToSql.toSql(2) :: Nil)
            |> Insert.addRow(ToSql.toSql(g1) :: ToSql.toSql("Fine Espresso") :: ToSql.toSql("ESP") :: ToSql.toSql(100i64) :: ToSql.toSql(0) :: ToSql.toSql(3) :: Nil)
            |> Insert.execute;
        let g2 = Insert.table("modifier_groups")
            |> Insert.set("product_id", 1i64) |> Insert.set("name", "Gift & Brewing Add-Ons")
            |> Insert.set("selection_type", "multi") |> Insert.set("required", 0)
            |> Insert.set("min_select", 0) |> Insert.set("max_select", 2) |> Insert.set("position", 2)
            |> Insert.insertAndGetId;
        let _ = Insert.batch("modifier_options", "group_id" :: "name" :: "sku_suffix" :: "price_delta_cents" :: "is_default" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(g2) :: ToSql.toSql("Gift Box") :: ToSql.toSql("GIFT") :: ToSql.toSql(400i64) :: ToSql.toSql(0) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(g2) :: ToSql.toSql("Tasting Notes Card") :: ToSql.toSql("CARD") :: ToSql.toSql(150i64) :: ToSql.toSql(0) :: ToSql.toSql(2) :: Nil)
            |> Insert.addRow(ToSql.toSql(g2) :: ToSql.toSql("Reusable Airtight Tin") :: ToSql.toSql("TIN") :: ToSql.toSql(600i64) :: ToSql.toSql(0) :: ToSql.toSql(3) :: Nil)
            |> Insert.execute;
        let g3 = Insert.table("modifier_groups")
            |> Insert.set("product_id", bundlePid) |> Insert.set("name", "Select Bundle Coffee Lot")
            |> Insert.set("selection_type", "single") |> Insert.set("required", 1)
            |> Insert.set("min_select", 1) |> Insert.set("max_select", 1) |> Insert.set("position", 1)
            |> Insert.insertAndGetId;
        let _ = Insert.batch("modifier_options", "group_id" :: "name" :: "sku_suffix" :: "price_delta_cents" :: "is_default" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(g3) :: ToSql.toSql("Ethiopia Yirgacheffe 250g") :: ToSql.toSql("ETH") :: ToSql.toSql(0i64) :: ToSql.toSql(1) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(g3) :: ToSql.toSql("Colombia Pink Bourbon 250g") :: ToSql.toSql("COL") :: ToSql.toSql(200i64) :: ToSql.toSql(0) :: ToSql.toSql(2) :: Nil)
            |> Insert.execute;
        let g4 = Insert.table("modifier_groups")
            |> Insert.set("product_id", bundlePid) |> Insert.set("name", "Bundle Accessories")
            |> Insert.set("selection_type", "multi") |> Insert.set("required", 0)
            |> Insert.set("min_select", 0) |> Insert.set("max_select", 2) |> Insert.set("position", 2)
            |> Insert.insertAndGetId;
        let _ = Insert.batch("modifier_options", "group_id" :: "name" :: "sku_suffix" :: "price_delta_cents" :: "is_default" :: "position" :: Nil)
            |> Insert.addRow(ToSql.toSql(g4) :: ToSql.toSql("Add Digital Pour Scale") :: ToSql.toSql("SCL") :: ToSql.toSql(5500i64) :: ToSql.toSql(0) :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql(g4) :: ToSql.toSql("Add 100 V60 Filters") :: ToSql.toSql("FLT") :: ToSql.toSql(700i64) :: ToSql.toSql(0) :: ToSql.toSql(2) :: Nil)
            |> Insert.execute;

        // Seed BOGO / Buy-2-Get-1 Cart Price Rule on Accessories
        let _ = Insert.table("cart_price_rules")
            |> Insert.set("name", "Buy 2 Get 1 Free Accessories")
            |> Insert.set("rule_kind", "buy_x_get_y")
            |> Insert.set("target_category", "accessories")
            |> Insert.set("target_sku", SqlValue.nullVal())
            |> Insert.set("buy_qty", 2)
            |> Insert.set("get_qty", 1)
            |> Insert.set("discount_pct", 100)
            |> Insert.set("discount_cents", 0i64)
            |> Insert.set("active", 1)
            |> Insert.set("priority", 10)
            |> Insert.execute;
        ()
    }

    def seedStoreSettings(): Unit \ {Db, DbError} = {
        let _ = Insert.table("store_settings")
            |> Insert.set("id", 1i64)
            |> Insert.set("store_name", "Weft Roasters")
            |> Insert.set("tagline", "Portland & Copenhagen · Small-batch coffee & precision brew ware.")
            |> Insert.set("announcement_text", "ROASTED TO ORDER IN SMALL LOTS  ·  FREE SHIPPING OVER $75  ·  CODE WELCOME10 FOR 10% OFF  ·  SAVE15 ON $60+")
            |> Insert.set("free_ship_threshold_cents", 7500i64)
            |> Insert.set("support_email", "support@weftroasters.com")
            |> Insert.set("store_address", "412 NW 11th Ave, Portland, OR 97209")
            |> Insert.set("currency_code", "USD")
            |> Insert.set("currency_symbol", "$")
            |> Insert.set("hero_kicker", "AUTUMN HARVEST · ISSUE 04")
            |> Insert.set("hero_title", "Seasonal single-origin coffee & precision brew ware.")
            |> Insert.set("hero_subtitle", "Washed and honey-processed micro-lots roasted every Tuesday and Friday, alongside tools built for quiet morning rituals.")
            |> Insert.set("accent_color", "#9a4b26")
            |> Insert.set("payment_mode", "sandbox")
            |> Insert.set("guest_checkout_enabled", 1)
            |> Insert.onConflictDoNothing("id" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedCategories(): Unit \ {Db, DbError} = {
        let cats = Money.defaultCategories();
        List.forEachWithIndex((idx, item) -> {
            let (slug, name, desc) = item;
            let _ = Insert.table("categories")
                |> Insert.set("slug", slug)
                |> Insert.set("name", name)
                |> Insert.set("description", desc)
                |> Insert.set("position", idx + 1)
                |> Insert.onConflictDoNothing("slug" :: Nil)
                |> Insert.execute;
            ()
        }, cats)
    }

    def seedLocations(): Unit \ {Db, DbError} = {
        let _ = Insert.batch("inventory_locations", "name" :: "city" :: "country" :: "is_default" :: Nil)
            |> Insert.addRow(ToSql.toSql("Portland Roastery") :: ToSql.toSql("Portland, OR") :: ToSql.toSql("United States") :: ToSql.toSql(1) :: Nil)
            |> Insert.addRow(ToSql.toSql("Copenhagen Hub") :: ToSql.toSql("Copenhagen") :: ToSql.toSql("Denmark") :: ToSql.toSql(0) :: Nil)
            |> Insert.onConflictDoNothing("name" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedProductsAndVariants(): Unit \ {Db, DbError} = {
        let items =
            ("COF-ETH-01", "ethiopia-yirgacheffe", "Ethiopia Yirgacheffe Washed", "coffee",
             "Weft Roasters", "single-origin,washed,light-roast,pour-over",
             "Floral jasmine, bergamot zest, and white peach notes. Roasted light for pour-over clarity.",
             2200i64, None, 24) ::
            ("COF-COL-02", "colombia-huila-pink-bourbon", "Colombia Huila Pink Bourbon", "coffee",
             "Weft Roasters", "single-origin,pink-bourbon,seasonal,featured",
             "Silky blood orange, panela sweetness, and crisp hibiscus finish from 1,850m high farms.",
             2400i64, Some(2800i64), 18) ::
            ("COF-ESP-03", "velvet-espresso-blend", "Velvet Espresso Blend", "coffee",
             "Weft Roasters", "espresso,blend,medium-roast,bestseller",
             "Dark chocolate, toasted hazelnut, and caramelized fig balanced for espresso & milk drinks.",
             1950i64, None, 35) ::
            ("COF-DEC-04", "colombia-sugarcane-decaf", "Colombia Sugarcane Decaf", "coffee",
             "Weft Roasters", "single-origin,decaf,espresso,pour-over",
             "Naturally decaffeinated with ethyl acetate from fermented sugarcane. Milk chocolate & cherry.",
             2050i64, None, 14) ::
            ("GRD-BUR-01", "precision-flat-burr-grinder", "Precision 64mm Flat Burr Grinder", "grinders",
             "Atelier Millworks", "hardware,espresso,grinder,featured",
             "Low-retention single-dose electric grinder with stepless dial for espresso to cold brew.",
             34900i64, Some(38900i64), 6) ::
            ("GRD-HND-02", "field-steel-hand-grinder", "Field Stainless Hand Grinder", "grinders",
             "Atelier Millworks", "hardware,travel,grinder,pour-over",
             "CNC-machined heptagonal steel burrs with 40-click external adjustment for travel brewing.",
             8900i64, None, 12) ::
            ("BRW-V60-01", "ceramic-ribbed-pour-over", "Ceramic Ribbed Pour-Over Dripper", "brewers",
             "Kuro Studio", "hardware,pour-over,ceramic",
             "Heat-retaining stoneware cone with spiral ribs for even extraction and clean cups.",
             3200i64, Some(3800i64), 20) ::
            ("BRW-KET-02", "gooseneck-variable-kettle", "Gooseneck Variable Temp Kettle", "brewers",
             "Kuro Studio", "hardware,pour-over,kettle,bestseller",
             "1-degree precision PID temperature control, built-in brew stopwatch, matte obsidian steel.",
             14500i64, None, 9) ::
            ("ACC-SCL-01", "barista-flow-scale", "Barista Flow-Rate Digital Scale", "accessories",
             "Kuro Studio", "hardware,espresso,pour-over,scale",
             "0.1g resolution waterproof scale with real-time pour rate indicator and USB-C charging.",
             6400i64, None, 15) ::
            ("ACC-MUG-02", "stoneware-tasting-cups", "Stoneware Tasting Cups (Set of 2)", "accessories",
             "Kuro Studio", "ceramic,gift,featured",
             "Hand-glazed 8oz double-walled ceramic cups engineered to concentrate coffee aromatics.",
             3800i64, None, 4) ::
            Nil;

        List.forEach(item -> {
            let (sku, slug, name, cat, vendor, tags, desc, price, cmpOpt, stock) = item;
            let cmpVal = match cmpOpt {
                case Some(c) => SqlValue.int64(c)
                case None    => SqlValue.nullVal()
            };
            let pid = Insert.table("products")
                |> Insert.set("sku", sku)
                |> Insert.set("slug", slug)
                |> Insert.set("name", name)
                |> Insert.set("category", cat)
                |> Insert.set("vendor", vendor)
                |> Insert.set("status", "active")
                |> Insert.set("tags", tags)
                |> Insert.set("description", desc)
                |> Insert.set("meta_title", name)
                |> Insert.set("meta_description", desc)
                |> Insert.set("price_cents", price)
                |> Insert.set("compare_at_price_cents", cmpVal)
                |> Insert.set("stock", stock)
                |> Insert.insertAndGetId;

            let unitCost = price / 2i64;
            if (cat == "coffee") {
                let v1 = insertVariant(pid, "250g / Whole Bean", sku, "250g", "Whole Bean", price, cmpOpt, unitCost, stock, 250, 1);
                let _ = insertVariant(pid, "250g / Pour-Over Grind", "${sku}-PO", "250g", "Pour-Over Grind", price, cmpOpt, unitCost, Int32.max(4, stock / 2), 250, 2);
                let _ = insertVariant(pid, "1kg / Whole Bean", "${sku}-1KG", "1kg", "Whole Bean", price * 3i64 + 600i64, None, unitCost * 3i64, Int32.max(3, stock / 3), 1000, 3);
                seedInitialLedger(v1, stock)
            } else if (cat == "grinders" or cat == "brewers") {
                let v1 = insertVariant(pid, "Obsidian Matte", sku, "Obsidian Matte", "", price, cmpOpt, unitCost, stock, 900, 1);
                let _ = insertVariant(pid, "Warm Linen", "${sku}-LIN", "Warm Linen", "", price + 500i64, None, unitCost, Int32.max(2, stock / 2), 900, 2);
                seedInitialLedger(v1, stock)
            } else {
                let v1 = insertVariant(pid, "Standard", sku, "Standard", "", price, cmpOpt, unitCost, stock, 420, 1);
                seedInitialLedger(v1, stock)
            }
        }, items)
    }

    def insertVariant(
        pid: Int64,
        title: String,
        sku: String,
        opt1: String,
        opt2: String,
        priceCents: Int64,
        cmpOpt: Option[Int64],
        costCents: Int64,
        stock: Int32,
        weightGrams: Int32,
        pos: Int32
    ): Int64 \ {Db, DbError} = {
        let cmpVal = match cmpOpt {
            case Some(c) => SqlValue.int64(c)
            case None    => SqlValue.nullVal()
        };
        Insert.table("product_variants")
            |> Insert.set("product_id", pid)
            |> Insert.set("title", title)
            |> Insert.set("sku", sku)
            |> Insert.set("option1", opt1)
            |> Insert.set("option2", opt2)
            |> Insert.set("price_cents", priceCents)
            |> Insert.set("compare_at_price_cents", cmpVal)
            |> Insert.set("cost_cents", costCents)
            |> Insert.set("stock", stock)
            |> Insert.set("committed", 0)
            |> Insert.set("track_inventory", 1)
            |> Insert.set("weight_grams", weightGrams)
            |> Insert.set("position", pos)
            |> Insert.insertAndGetId
    }

    def seedInitialLedger(variantId: Int64, qty: Int32): Unit \ {Db, DbError} = {
        let _ = Insert.table("inventory_adjustments")
            |> Insert.set("variant_id", variantId)
            |> Insert.set("location_name", "Portland Roastery")
            |> Insert.set("delta", qty)
            |> Insert.set("new_qty", qty)
            |> Insert.set("reason", "restock")
            |> Insert.set("note", "Initial opening stock")
            |> Insert.execute;
        ()
    }

    def seedCollections(): Unit \ {Db, DbError} = {
        let _ = Insert.table("collections")
            |> Insert.set("handle", "single-origin")
            |> Insert.set("title", "Single-Origin Lots")
            |> Insert.set("description", "Automated collection of traceable washed & honey micro-lots tagged single-origin.")
            |> Insert.set("collection_type", "smart")
            |> Insert.set("rule_field", SqlValue.text("tag"))
            |> Insert.set("rule_value", SqlValue.text("single-origin"))
            |> Insert.insertAndGetId;
        let _ = Insert.table("collections")
            |> Insert.set("handle", "on-sale")
            |> Insert.set("title", "Seasonal Offers")
            |> Insert.set("description", "Automated collection of items with compare-at sale pricing.")
            |> Insert.set("collection_type", "smart")
            |> Insert.set("rule_field", SqlValue.text("on_sale"))
            |> Insert.set("rule_value", SqlValue.text("true"))
            |> Insert.insertAndGetId;
        let _ = Insert.table("collections")
            |> Insert.set("handle", "under-40")
            |> Insert.set("title", "Gifts Under $40")
            |> Insert.set("description", "Automated collection of specialty bags and ceramics priced under $40.")
            |> Insert.set("collection_type", "smart")
            |> Insert.set("rule_field", SqlValue.text("price_under"))
            |> Insert.set("rule_value", SqlValue.text("4000"))
            |> Insert.insertAndGetId;
        let cManual = Insert.table("collections")
            |> Insert.set("handle", "barista-picks")
            |> Insert.set("title", "Editor's Picks")
            |> Insert.set("description", "Hand-picked manual collection curated weekly by our team.")
            |> Insert.set("collection_type", "manual")
            |> Insert.set("rule_field", SqlValue.nullVal())
            |> Insert.set("rule_value", SqlValue.nullVal())
            |> Insert.insertAndGetId;
        let _ = Insert.batch("collection_products", "collection_id" :: "product_id" :: Nil)
            |> Insert.addRow(ToSql.toSql(cManual) :: ToSql.toSql(1i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(cManual) :: ToSql.toSql(2i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(cManual) :: ToSql.toSql(5i64) :: Nil)
            |> Insert.addRow(ToSql.toSql(cManual) :: ToSql.toSql(8i64) :: Nil)
            |> Insert.onConflictDoNothing("collection_id" :: "product_id" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedPromoCodes(): Unit \ {Db, DbError} = {
        let _ = Insert.batch(
            "promo_codes",
            "code" :: "kind" :: "value_cents" :: "percent_off" :: "free_ship" :: "min_subtotal_cents" :: "usage_limit" :: "usage_count" :: "expires_at" :: "automatic" :: "active" :: "description" :: Nil
        )
            |> Insert.addRow(
                ToSql.toSql("WELCOME10") :: ToSql.toSql("percentage") :: ToSql.toSql(0i64) ::
                ToSql.toSql(10) :: ToSql.toSql(false) :: ToSql.toSql(0i64) ::
                SqlValue.nullVal() :: ToSql.toSql(0) :: SqlValue.nullVal() :: ToSql.toSql(false) :: ToSql.toSql(true) ::
                ToSql.toSql("10% off your order") :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql("FREESHIP") :: ToSql.toSql("free_shipping") :: ToSql.toSql(0i64) ::
                ToSql.toSql(0) :: ToSql.toSql(true) :: ToSql.toSql(0i64) ::
                SqlValue.nullVal() :: ToSql.toSql(0) :: SqlValue.nullVal() :: ToSql.toSql(false) :: ToSql.toSql(true) ::
                ToSql.toSql("Complimentary shipping") :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql("SAVE15") :: ToSql.toSql("fixed_amount") :: ToSql.toSql(1500i64) ::
                ToSql.toSql(0) :: ToSql.toSql(false) :: ToSql.toSql(6000i64) ::
                ToSql.toSql(100) :: ToSql.toSql(0) :: SqlValue.nullVal() :: ToSql.toSql(false) :: ToSql.toSql(true) ::
                ToSql.toSql("$15 off orders $60+") :: Nil
            )
            |> Insert.onConflictDoNothing("code" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedGiftCards(): Unit \ {Db, DbError} = {
        let _ = Insert.batch("gift_cards", "code" :: "initial_cents" :: "balance_cents" :: "recipient_email" :: "note" :: "active" :: Nil)
            |> Insert.addRow(
                ToSql.toSql("GIFT-WR-5000") :: ToSql.toSql(5000i64) :: ToSql.toSql(5000i64) ::
                ToSql.toSql("ada@example.com") :: ToSql.toSql("Enjoy fresh autumn micro-lots!") :: ToSql.toSql(1) :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql("GIFT-WR-2500") :: ToSql.toSql(2500i64) :: ToSql.toSql(2500i64) ::
                ToSql.toSql("friends@example.com") :: ToSql.toSql("Store tasting gift card") :: ToSql.toSql(1) :: Nil
            )
            |> Insert.onConflictDoNothing("code" :: Nil)
            |> Insert.execute;
        ()
    }

    def seedUsersAndAddresses(passwordIterations: Int32): Unit \ {Db, DbError, Random} = {
        let custHash = Crypto.hashPasswordWithIterations(passwordIterations, "coffee123");
        let adminHash = Crypto.hashPasswordWithIterations(passwordIterations, "admin123");
        let adaId = Insert.table("users")
            |> Insert.set("email", "ada@example.com")
            |> Insert.set("name", "Ada Lovelace")
            |> Insert.set("password_hash", custHash)
            |> Insert.set("role", "customer")
            |> Insert.set("phone", "+44 20 7946 0958")
            |> Insert.set("tags", "pour-over,early-supporter")
            |> Insert.set("marketing_opt_in", 1)
            |> Insert.set("notes", "Prefers washed Ethiopian light roasts.")
            |> Insert.insertAndGetId;
        let _ = Insert.table("users")
            |> Insert.set("email", "admin@weftroasters.com")
            |> Insert.set("name", "Store Admin")
            |> Insert.set("password_hash", adminHash)
            |> Insert.set("role", "admin")
            |> Insert.set("tags", "staff")
            |> Insert.insertAndGetId;
        let _ = Insert.table("customer_addresses")
            |> Insert.set("user_id", adaId)
            |> Insert.set("label", "Home Studio")
            |> Insert.set("shipping_name", "Ada Lovelace")
            |> Insert.set("address", "12 Analytical Engine Way")
            |> Insert.set("city", "Portland")
            |> Insert.set("region", "OR")
            |> Insert.set("postal_code", "97209")
            |> Insert.set("country", "United States")
            |> Insert.set("is_default", 1)
            |> Insert.execute;
        ()
    }

    def seedReviews(): Unit \ {Db, DbError} = {
        let _ = Insert.batch("product_reviews", "product_id" :: "user_id" :: "author_name" :: "rating" :: "title" :: "body" :: "verified_buyer" :: "status" :: Nil)
            |> Insert.addRow(
                ToSql.toSql(1i64) :: ToSql.toSql(1i64) :: ToSql.toSql("Ada Lovelace") :: ToSql.toSql(5) ::
                ToSql.toSql("Crystalline jasmine aromatics") ::
                ToSql.toSql("Dialed at 1:16 on the ceramic ribbed dripper at 94C. Bright bergamot finish with zero bitterness.") ::
                ToSql.toSql(1) :: ToSql.toSql("published") :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql(5i64) :: SqlValue.nullVal() :: ToSql.toSql("Soren Lind") :: ToSql.toSql(5) ::
                ToSql.toSql("Near-zero retention out of the box") ::
                ToSql.toSql("Consistent unimodal particle distribution for both light-roast filter and syrupy espresso shots.") ::
                ToSql.toSql(0) :: ToSql.toSql("published") :: Nil
            )
            |> Insert.execute;
        ()
    }

    def seedCmsPages(): Unit \ {Db, DbError} = {
        let _ = Insert.batch("cms_pages", "handle" :: "title" :: "body" :: "published" :: Nil)
            |> Insert.addRow(
                ToSql.toSql("our-story") ::
                ToSql.toSql("Our Sourcing & Quality Ethos") ::
                ToSql.toSql("We partner directly with independent producers and craft workshops. Every lot is inspected in small batches and dispatched within 24 hours so peak quality arrives intact.") ::
                ToSql.toSql(1) :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql("brew-guide") ::
                ToSql.toSql("Pour-Over & Espresso Guide") ::
                ToSql.toSql("Filter baseline: 18g coffee to 300g soft water (93C), 45g bloom for 40 seconds, two steady concentric pours finishing at 2:45. Espresso baseline: 19g in, 40g out in 29 seconds at 9 bar.") ::
                ToSql.toSql(1) :: Nil
            )
            |> Insert.addRow(
                ToSql.toSql("shipping-policy") ::
                ToSql.toSql("Shipping, Returns & Dispatch Policy") ::
                ToSql.toSql("Orders placed before noon ship next business day. Standard ground shipping is $8 flat and complimentary on orders over $75. Express 2-day air is $18, and local pickup is always free. Returns are accepted within 30 days via your order portal.") ::
                ToSql.toSql(1) :: Nil
            )
            |> Insert.onConflictDoNothing("handle" :: Nil)
            |> Insert.execute;
        ()
    }

}
