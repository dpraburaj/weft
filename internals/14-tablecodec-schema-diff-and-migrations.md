[← Previous: Chapter 13](13-inside-weft-sql-ast-and-pagination.md) · [Table of Contents](README.md) · [Next: Chapter 15 →](15-transactional-outbox-workers-and-scheduler.md)

*Part IV · Relational Persistence, Schema Truth & Wire Drivers · Chapter 14*

# `TableCodec`, Live Catalog Introspection, `Schema.diff` & Zero-Downtime Migrations

> *Every team swears their ORM models and SQL migrations match—right up until a staging hotfix or a SQLite-vs-Postgres nullability quirk proves they drifted weeks ago.*

In Chapter 13, we saw how `Weft.Sql.*` compiles relational ASTs (`Expr`, `Query`, `Insert`, `Update`, `Delete`) with co-located bind parameters so SQL injection is structurally unrepresentable. Yet parameterized query builders alone cannot close the **Code-to-Catalog Gap**:

- Your Flix row decoder calls `Row.requireInt("discount_bps", row)` expecting a non-null `Int32`, while hand-written migration `0014` accidentally declared `discount_bps INTEGER` (nullable!)—so pure mocked unit tests pass while the first `NULL` row in production blows up with `ColumnDecodeError`.
- Conversely, your Flix model widens `notes` to `Option[String]`, nobody drops `NOT NULL` in PostgreSQL, and the first customer submitting an empty note crashes with `ConstraintViolation`.
- A teammate adds `audit_events.user_id REFERENCES users(id) ON DELETE CASCADE` without an index on `user_id`, planting a 45-second full-table sequential scan lock the first time an admin deletes a user.
- A rushed SQL migration adds a shadow table `_temp_backfill` or an extra index in staging, and six months later nobody knows whether live tables match `src/`.

Open [`src/Weft/Sql/Col.flix`](../src/Weft/Sql/Col.flix) (`275` lines), [`src/Weft/Sql/Table.flix`](../src/Weft/Sql/Table.flix) (`170` lines), [`src/Weft/Sql/TableCodec.flix`](../src/Weft/Sql/TableCodec.flix) (`523` lines), [`src/Weft/Sql/Schema.flix`](../src/Weft/Sql/Schema.flix) (`1,351` lines), and [`src/Weft/Migration.flix`](../src/Weft/Migration.flix) (`452` lines). Together, these five modules turn a single Flix value (`TableCodec[row]`) into: (1) compile-time typed `Col[t]` descriptors and stateless `Table[row]` CRUD/pagination projections; (2) dual-encoder (`encodeAll` vs. `encodeNew`) single-row and multi-row `INSERT` builders; (3) dialect-aware SQLite and PostgreSQL DDL rendering (`CREATE TABLE`, `FOREIGN KEY`, `CHECK`, partial `WHERE` indexes, and `ALTER TABLE`); (4) two-way live database catalog introspection (`Schema.verifyAllStrict`) with type-affinity and nullability parity checks; (5) Kahn-topologically-sorted declarative schema diffing (`Schema.diffSpecs`), six zero-downtime rolling-deploy safety lints, and reversible Flix migration codegen (`renderDiffMigrationFlix`); and (6) cluster-safe advisory-locked migration execution (`Migration.runAll`) powered by an 11-parameter character-level SQL lexer (`Migration.splitStatements`) that safely handles `E'...'` escapes, nested `/* /* ... */ */` comments, PostgreSQL `$tag$...$tag$` dollar quotes, and nested `CREATE TRIGGER ... BEGIN ... CASE ... END ... END;` blocks.

Let's take the entire mechanism apart from bottom to top.

---

## 1. From `Col[t]` and `Table[a]` to Curried `TableCodec[row]`

### `Col[t]`: Separating Qualified `sqlRef` From Bare `name`

At the base of the persistence layer sits `Col[t]` ([`src/Weft/Sql/Col.flix`](../src/Weft/Sql/Col.flix), `lines 22-29`):

```flix
pub enum Col[t] {
    case Col({ table = Option[String], name = String, read = Row -> t \ DbError, write = t -> SqlValue })
}
```

Why store `table: Option[String]` and `name: String` separately instead of concatenating `"p.price_cents"` into `name` when qualifying a column with `Col.of("p", colPrice())` (`Col.flix:84-87`)? Compare `Col.name` and `Col.sqlRef` (`Col.flix:91-101`):

- **`Col.sqlRef(col)`** returns `"p.price_cents"` when qualified (or `"price_cents"` when unqualified). Every `SELECT` expression (`Col.expr`, `Col.as_`), `WHERE` predicate (`Col.eq`, `Col.gte`, `Col.ilike`, `Col.inSubquery`), `JOIN` predicate (`Col.joinEq`), and `ORDER BY` helper (`Col.orderAsc`, `Col.orderDescNulls`) uses `sqlRef(col)` so multi-table joins never suffer ambiguous column errors.
- **`Col.name(col)`** always returns bare `"price_cents"`. Both `Col.setInsert` and `Col.setUpdate` (`Col.flix:248-255`)—and `TableCodec.field` (`TableCodec.flix:95`)—use `Col.name(col)`, because `INSERT INTO products (p.price_cents)` is a syntax error in SQL!

Notice also `Col.eq` and `Col.neq` (`Col.flix:152-162`): if `col` is a nullable column (`Col[Option[String]]`) and you pass `None`, `write(col, None)` produces `SqlValue.SqlNull`, and `Col.eq` automatically compiles `Expr.isNull(sqlRef(col))` (`price_cents IS NULL`) rather than the broken SQL anti-pattern `price_cents = NULL` (which evaluates to `UNKNOWN` and silently matches zero rows!).

### `Table[a]`: Stateless Read, CRUD & Pagination Projections

Above `Col[t]` sits `Table[a]` ([`src/Weft/Sql/Table.flix`](../src/Weft/Sql/Table.flix), `lines 24-30`), a three-field immutable value `{ name = String, columns = List[String], decode = Row -> a \ DbError }` with zero hidden connection state or lazy-loading proxies:

- **`Table.read(t)` (`lines 58-62`):** Builds `SELECT <columns> FROM <name>` so queries never depend on physical `SELECT *` column ordering (which breaks whenever an `ALTER TABLE ADD COLUMN` appends columns in a different order across environments).
- **`Table.readAs(asName, t)` (`lines 64-79`):** Builds `SELECT asName.c1, asName.c2, ... FROM name AS asName`, carefully checking `String.contains({substr = "."}, c) or String.contains({substr = " "}, c)` before prefixing `"${asName}."` so already-qualified columns or computed `expr AS alias` projections pass through untouched.
- **Direct Execution & Pagination Shortcuts (`lines 87-168`):** Pairs `Query.fetchAllWith`, `Query.fetchOneWith`, `Query.paginateWith`, and `Query.keysetPaginateWith` (`Table.keysetPaginate`, `lines 102-113`) with concise one-liners (`findBy`, `findAllBy`, `findByExpr`, `findAllByExpr`, `all`, `count`, `countWhere`, `exists`, `existsWhere`, `updateBy`, `deleteBy`, `deleteWhere`).

### Inside `TableCodec[row]` and `TableBuilder[whole, cur]`

`Table[a]` knows how to `SELECT` and decode rows, but it does not know DDL types, constraints, indexes, or how to encode a `row` record into an `INSERT`. That unification is the job of [`src/Weft/Sql/TableCodec.flix`](../src/Weft/Sql/TableCodec.flix).

Open `TableCodec.flix` (`lines 32-138`) and read the exact representation and curried builder functions side by side:

```flix
pub enum TableCodec[row] {
    case TableCodec({
        name            = String,
        columnDefs      = List[ColumnDef],
        columns         = List[String],
        decode          = Row -> row \ DbError,
        encodeAll       = row -> List[(String, SqlValue)],
        encodeNew       = row -> List[(String, SqlValue)],
        tableTransforms = List[TableDef -> TableDef],
        indexes         = List[IndexDef]
    })
}

pub enum TableBuilder[whole, cur] {
    case TableBuilder({
        name       = String,
        revColDefs = List[ColumnDef],
        revCols    = List[String],
        decode     = Row -> cur \ DbError,
        encodeRev  = whole -> List[(String, Bool, SqlValue)]
    })
}
```

Just like `Weft.Codec.obj` (Chapter 7), `TableCodec.make` starts with a curried constructor `ctor: f1 -> f2 -> ... -> row`, and each `|> TableCodec.field(...)` call peels one type parameter `f` off `TableBuilder[whole, f -> next]` to yield `TableBuilder[whole, next]` (`TableCodec.flix:75-138`):

```flix
pub def make(tableName: String, ctor: cur): TableBuilder[whole, cur] =
    TableBuilder.TableBuilder({ name = tableName, revColDefs = Nil, revCols = Nil, decode = _ -> ctor, encodeRev = _ -> Nil })

pub def field(col: Col[f], colDef: ColumnDef, getter: whole -> f, b: TableBuilder[whole, f -> next]): TableBuilder[whole, next] = {
    let TableBuilder.TableBuilder(r) = b;
    let ColumnDef.ColumnDef(cd) = colDef;
    let colName = Col.name(col);
    let normalizedDef = ColumnDef.ColumnDef({ name = colName | cd });
    let nextDecode = row -> { let fn = (r#decode)(row); let fv = Col.read(col, row); fn(fv) };
    let nextEncodeRev = w -> (colName, cd#autoIncrement, Col.write(col, getter(w))) :: (r#encodeRev)(w);
    TableBuilder.TableBuilder({
        name = r#name, revColDefs = normalizedDef :: r#revColDefs, revCols = colName :: r#revCols,
        decode = nextDecode, encodeRev = nextEncodeRev
    })
}

pub def finish(b: TableBuilder[row, row]): TableCodec[row] = {
    let TableBuilder.TableBuilder(r) = b;
    let orderedDefs = List.reverse(r#revColDefs);
    let orderedCols = List.reverse(r#revCols);
    let encodeAllFn = w -> List.reverse((r#encodeRev)(w)) |> List.map(match (c, _, v) -> (c, v));
    let encodeNewFn = w -> List.reverse((r#encodeRev)(w)) |> List.filterMap(match (c, isAuto, v) -> if (isAuto) None else Some((c, v)));
    TableCodec.TableCodec({
        name = r#name, columnDefs = orderedDefs, columns = orderedCols, decode = r#decode,
        encodeAll = encodeAllFn, encodeNew = encodeNewFn, tableTransforms = Nil, indexes = Nil
    })
}
```

Study four design invariants packed into those 60 lines:

1. **Compile-Time Saturation via `TableBuilder[row, row]`:** `finish` accepts *only* `TableBuilder[row, row]`. If `ProductRow` has 4 fields and your pipeline only declares 3 `field` steps, `cur` is still `Int32 -> ProductRow` rather than `ProductRow`, and `flix check` refuses to compile. You can never forget to map a column.
2. **Single-Authority Column Naming (`normalizedDef`):** Even when a user calls `TableCodec.field(customCol, customColDef, getter, b)` directly, line `96` overwrites `cd#name` with `Col.name(col)`. It is impossible for `SELECT` / `INSERT` queries to use one column name while `CREATE TABLE` / `Schema.verify` uses a typoed second name.
3. **Auto-Increment Flagging (`id64`/`id32` vs. `pkInt64`/`pkText`):** Look at the four primary-key shorthands (`TableCodec.flix:143-187`):
   - `id64(colName, getter, b)` pairs `Col.int64(colName)` with `Schema.idCol(colName)` (`SqlType.BigInt`, `isPrimaryKey = true`, **`autoIncrement = true`**).
   - `id32(colName, getter, b)` pairs `Col.int(colName)` with `Schema.intCol(colName) |> Schema.primaryKey |> Schema.autoIncrement` (`SqlType.Int`, `isPrimaryKey = true`, **`autoIncrement = true`**).
   - `pkInt64` and `pkText` set `isPrimaryKey = true` with **`autoIncrement = false`** (for Snowflake IDs, UUID strings, slugs, or join tables).
   - Required fields (`intField`, `int64Field`, `floatField`, `textField`, `boolField`, `blobField`, `lines 190-235`) attach `|> Schema.notNull` alongside `Row.require*`, while nullable fields (`nullableIntField` .. `nullableBlobField`, `lines 238-309`) omit `Schema.notNull` and use `Row.optional*` (`Option[t]`). Nullability in Flix types and `NOT NULL` in SQL DDL are locked together by construction!
4. **Why `encodeAll` and `encodeNew` Both Exist (`insertRow` vs. `insertRowWithPk` vs. `insertBatch`):**
   Look at `TableCodec.flix:486-521`:

   ```flix
   def insertPairs(tableName: String, pairs: List[(String, SqlValue)]): Insert =
       List.foldLeft(
           (ins, pair) -> {
               let (colName, sqlVal) = pair;
               Insert.setExpr(colName, Expr.raw("?", sqlVal :: Nil), ins)
           },
           Insert.table(tableName),
           pairs
       )

   pub def insertRow(tc: TableCodec[row], value: row): Insert = {
       let TableCodec.TableCodec(r) = tc;
       insertPairs(r#name, (r#encodeNew)(value))
   }

   pub def insertRowWithPk(tc: TableCodec[row], value: row): Insert = {
       let TableCodec.TableCodec(r) = tc;
       insertPairs(r#name, (r#encodeAll)(value))
   }

   pub def insertBatch(tc: TableCodec[row], values: List[row]): Insert = {
       let TableCodec.TableCodec(r) = tc;
       let nonAutoCols = r#columnDefs |> List.filterMap(cd -> {
           let ColumnDef.ColumnDef(c) = cd;
           if (c#autoIncrement) None else Some(c#name)
       });
       let base = Insert.batch(r#name, nonAutoCols);
       List.foldLeft(
           (ins, v) -> {
               let rowVals = (r#encodeNew)(v) |> List.map(snd);
               Insert.addRow(rowVals, ins)
           },
           base,
           values
       )
   }
   ```

   - When inserting a newly constructed record `{ id = 0i64, slug = "lamp", priceCents = 4500 }` via `TableCodec.insertRow` (or bulk-inserting 500 records via `TableCodec.insertBatch`), `encodeNew` filters out every column with `cd#autoIncrement == true`. SQLite (`INTEGER PRIMARY KEY AUTOINCREMENT`) and PostgreSQL (`BIGSERIAL`) allocate fresh sequence values instead of inserting literal `id = 0` and colliding on the second insert—while on `pkText` / `pkInt64` tables (`autoIncrement == false`), `encodeNew` *keeps* the natural primary key automatically!
   - When seeding deterministic test rows or migrating historical data with fixed IDs, `TableCodec.insertRowWithPk` switches to `encodeAll` so explicit primary keys are written verbatim.
   - Notice `insertPairs` passes `SqlValue` directly via `Insert.setExpr(colName, Expr.raw("?", sqlVal :: Nil), ins)` because `Col.write` has already converted each typed field `f` into `SqlValue` inside `encodeRev`, avoiding any `ToSql` trait constraint on `TableCodec`.

Finally, after `TableCodec.finish`, table-level constraints (`withPrimaryKey`, `withUnique`, `withCheck`, `withForeignKey`, `lines 327-365`) push `TableDef -> TableDef` transforms onto `tableTransforms`, and `withIndex` / `withUniqueIndex` / `withIndexDef` (`lines 370-391`) push `IndexDef` values onto `indexes`. Calling `TableCodec.toTableDef(tc)` (`lines 398-406`) folds `columnDefs` and `List.reverse(r#tableTransforms)` onto `Schema.createTable(r#name) |> Schema.ifNotExists`, and `TableCodec.toTableSpec(tc)` (`lines 412-413`) pairs `(toTableDef(tc), indexes(tc))` ready for `Schema.diffSpecs`.

---

## 2. Cross-Dialect DDL Compilation (`Schema.flix` & `Dialect.flix`)

Open [`src/Weft/Sql/Schema.flix`](../src/Weft/Sql/Schema.flix) (`lines 24-418`) and [`src/Weft/Sql/Dialect.flix`](../src/Weft/Sql/Dialect.flix) (`lines 22-105`). Every column in `TableDef` is represented by `ColumnDef` (`Schema.flix:45-57`):

```flix
pub enum ColumnDef {
    case ColumnDef({
        name          = String,
        sqlType       = SqlType,
        isPrimaryKey  = Bool,
        autoIncrement = Bool,
        isNotNull     = Bool,
        isUnique      = Bool,
        defaultSql    = Option[String],
        checkSql      = Option[String],
        foreignKey    = Option[(String, String, Option[ForeignKeyAction], Option[ForeignKeyAction])]
    })
}
```

where `ForeignKeyAction` (`Schema.flix:24-40`) renders `Cascade` → `"CASCADE"`, `SetNull` → `"SET NULL"`, `SetDefault` → `"SET DEFAULT"`, `Restrict` → `"RESTRICT"`, and `NoAction` → `"NO ACTION"`.

Now look closely at `renderColumnDef` (`Schema.flix:329-362`):

```flix
def renderColumnDef(dialect: Dialect, c: ColumnDef): String = {
    let ColumnDef.ColumnDef(r) = c;
    let baseType = match (dialect, r#sqlType, r#isPrimaryKey, r#autoIncrement) {
        case (Dialect.Sqlite, _, true, true) =>
            "INTEGER PRIMARY KEY AUTOINCREMENT"
        case (Dialect.Postgres, SqlType.BigInt, true, true) =>
            "BIGSERIAL PRIMARY KEY"
        case (Dialect.Postgres, SqlType.Int, true, true) =>
            "SERIAL PRIMARY KEY"
        case (_, t, true, true) =>
            "${Dialect.renderType(dialect, t)} GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY"
        case (_, t, true, false) =>
            "${Dialect.renderType(dialect, t)} PRIMARY KEY"
        case (_, t, _, _) =>
            Dialect.renderType(dialect, t)
    };
    let parts0 = "${r#name} ${baseType}" :: Nil;
    let parts1 = if (r#isNotNull and not r#isPrimaryKey) List.append(parts0, "NOT NULL" :: Nil) else parts0;
    let parts2 = if (r#isUnique) List.append(parts1, "UNIQUE" :: Nil) else parts1;
    let parts3 = match r#defaultSql {
        case Some(d) => List.append(parts2, "DEFAULT ${d}" :: Nil)
        case None    => parts2
    };
    let parts4 = match r#checkSql {
        case Some(ch) => List.append(parts3, "CHECK (${ch})" :: Nil)
        case None     => parts3
    };
    let parts5 = match r#foreignKey {
        case None => parts4
        case Some((refTbl, refCol, onDel, onUpd)) =>
            List.append(parts4, "REFERENCES ${refTbl} (${refCol})${renderFkActions(onDel, onUpd)}" :: Nil)
    };
    String.intercalate(" ", parts5)
}
```

> [!WARNING]
> **Maintainer Landmine: Why SQLite `SqlType.BigInt` Must Render as `INTEGER PRIMARY KEY AUTOINCREMENT`, Never `BIGINT PRIMARY KEY AUTOINCREMENT`**
> Look at the first match arm (`(Dialect.Sqlite, _, true, true)`). In SQLite's grammar, `AUTOINCREMENT` is *only* legal on a column declared with the exact spelling **`INTEGER PRIMARY KEY`** (which aliases SQLite's native 64-bit signed `rowid`)! Writing `BIGINT PRIMARY KEY AUTOINCREMENT` is a hard SQLite syntax error (`AUTOINCREMENT is only allowed on an INTEGER PRIMARY KEY`). Meanwhile, on `Dialect.Postgres`, `SqlType.BigInt` + `autoIncrement` compiles to `BIGSERIAL PRIMARY KEY` (64-bit sequence), `SqlType.Int` + `autoIncrement` compiles to `SERIAL PRIMARY KEY` (32-bit sequence), and `Dialect.Standard` emits SQL:2003 `GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY`.

Notice three more subtleties in `Schema.flix`'s DDL renderer:

1. **Primary-Key `NOT NULL` Suppression (`line 346`):** `if (r#isNotNull and not r#isPrimaryKey)` suppresses redundant `NOT NULL` on column-level primary keys (`PRIMARY KEY` already implies `NOT NULL`), while composite primary keys use `int64Field` / `textField` (`isNotNull = true, isPrimaryKey = false`) combined with `TableCodec.withPrimaryKey("tenant_id" :: "slug" :: Nil)` (`TableConstraint.PrimaryKey(cols)` in `renderTableConstraint`, `lines 364-373`).
2. **Stored Reversed Lists Unwound Once at Render Time (`renderCreateTable`, `lines 375-382`):** `Schema.column` and `Schema.primaryKeyCols` / `uniqueCols` / `checkConstraint` / `foreignKey` cons onto `r#columns` and `r#constraints` in *O*(1), and `renderCreateTable` reverses both lists once (`List.reverse(r#columns)` followed by `List.reverse(r#constraints)`). Note one subtle detail if you construct `TableDef` directly via `Schema.column` vs. `TableCodec.toTableDef`: `TableCodec.finish` *already* reverses `r#revColDefs` into forward order, and `TableCodec.toTableDef` (`TableCodec.flix:398-406`) folds `Schema.column` left-to-right (re-reversing into `TableDef#columns`) so `Schema.renderCreateTable`'s `List.reverse(r#columns)` restores exact declaration order!
3. **Partial Indexes & Single-Op `ALTER TABLE` (`lines 387-418`):** `renderCreateIndex` appends ` WHERE ${w}` when `Schema.indexWhere(condExpr, idx)` (`lines 276-279`) is set (using `Expr.toDebugSql(condExpr)` just like `Schema.check` and `Schema.checkConstraint`), and `renderAlterTable` emits *one `ALTER TABLE` SQL string per `AlterOp`* because SQLite forbids comma-chained multi-action `ALTER TABLE t ADD COLUMN a INT, ADD COLUMN b TEXT` statements!

---

## 3. Live Catalog Introspection, Type-Affinity Matrix & Two-Way Drift Verification

How does `Schema.verifyAllStrict(tables, ignoreTables)` (`Schema.flix:521-551`) prove in `<3ms` during `flix test` (`DbTest.assertSchemaStrict`) that your live SQLite or PostgreSQL database and your Flix `TableCodec` definitions agree in both directions?

```mermaid
flowchart TD
    TC["Declared TableCodec Specs\n(TableDef + List[IndexDef])"] --> Diff["Schema.verifyAllStrict & Schema.diffSpecs"]
    LiveSQ["SQLite Catalog\nsqlite_master + PRAGMA table_info\n+ PRAGMA index_list (origin == 'c')"] --> Diff
    LivePG["PostgreSQL Catalog\ninformation_schema.tables & columns\n+ pg_indexes minus pg_constraint"] --> Diff
    Diff --> V["Two-Way Drift Verification\n1. Missing or undeclared tables\n2. Dialect type compatibility\n3. Bidirectional NOT NULL parity"]
    Diff --> Ops["Declarative DiffOp Plan\nKahn FK-sorted CreateTable,\nAdd/Alter/Drop Column & Index"]
    Ops --> Lints["6 Rolling-Deploy Safety Lints\nADD_NOT_NULL_NO_DEFAULT · UNINDEXED_FOREIGN_KEY\nDROP_TABLE/COLUMN · ALTER_TYPE/SET_NOT_NULL"]
    Ops --> Gen["Reversible Flix Codegen\nrenderDiffMigrationFlix (Up + Down + \\$ escape)"]
```

To make live introspection 100% reliable across SQLite and PostgreSQL without false positives—or worse, missed silent bugs—`Schema.flix` solves four real catalog traps.

### Trap 1: Schema-Qualified Tables & SQLite's `notnull == 0` Primary-Key Quirk

First, `splitSchemaQualified(rawName)` (`Schema.flix:506-514`) splits `"billing.invoices"` into `(Some("billing"), "invoices")` (or `(None, "invoices")` when unqualified). On SQLite (`verifySqliteTable`, `lines 592-613`), that routes attached databases cleanly to `PRAGMA "billing".table_info("invoices")` via `Dialect.quoteIdent`; on PostgreSQL (`verifyPostgresTable`, `lines 615-647`), it switches from `WHERE table_schema = current_schema()` to `WHERE LOWER(table_schema) = LOWER(?) AND LOWER(table_name) = LOWER(?)`.

Second, if you create `CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL)` in SQLite and run `PRAGMA table_info("notes")`, SQLite returns **`notnull = 0`** and **`pk = 1`** on `id`! Historically, SQLite kept `notnull = 0` in `table_info` because `INSERT INTO notes (id, title) VALUES (NULL, 'hi')` is legacy SQLite shorthand for "auto-assign next `rowid`", even though no stored row can ever have a `NULL` `INTEGER PRIMARY KEY`. Meanwhile, PostgreSQL reports `is_nullable = 'NO'` for `BIGSERIAL PRIMARY KEY`.

Look at how `verifySqliteTable` (`lines 602-609`), `introspectLiveTables` (`lines 1161-1168`), and `diffColumns` (`lines 560-590`) align both engines:

- On the live SQLite catalog side, effective non-nullability is computed as `let notNull = Option.getWithDefault(0, Row.getInt("notnull", row)) != 0; let isPk = Option.getWithDefault(0, Row.getInt("pk", row)) > 0; ... notNull or isPk` (notice `pk > 0`, because composite primary keys in SQLite number `pk` as `1`, `2`, `3`!).
- On the declared Flix side, `tablePrimaryKeyCols(r#constraints)` (`lines 553-558`) gathers all lowercased column names participating in any `TableConstraint.PrimaryKey(cols)`, and `diffColumns` (`line 579`) computes:
  ```flix
  let expectedNonNull = c#isNotNull or c#isPrimaryKey or Set.memberOf(colLow, compositePkCols);
  ```
- Then `diffColumns` (`lines 581-585`) checks `expectedNonNull == liveNotNull` **in both directions**:
  - `expectedNonNull == true` and `liveNotNull == false` → `"expected NOT NULL in schema, but live column is nullable"` (prevents runtime `Row.require*` decode crashes).
  - `expectedNonNull == false` and `liveNotNull == true` → `"declared nullable (Option) in schema, but live column is NOT NULL"` (prevents runtime `None` insert/update `ConstraintViolation`s).

### Trap 2: The Cross-Dialect Type-Affinity & `udt_name` Compatibility Matrix

SQLite uses loose substring *type affinities* (`INT`, `CHAR`/`CLOB`/`TEXT`, `BLOB`, `REAL`/`FLOA`/`DOUB`), whereas PostgreSQL's `information_schema.columns` splits human `data_type` (`"integer"`, `"character varying"`, `"timestamp with time zone"`, `"USER-DEFINED"`) from internal `udt_name` (`"int4"`, `"varchar"`, `"timestamptz"`).

In `verifyPostgresTable` (`line 642`) and `introspectLiveTables` (`line 1149`), Weft combines both columns into `matchType = "${String.toUpperCase(dataType)} (${String.toUpperCase(udtName)})"`, while keeping `displayType = dataType` for clean human error messages and rollback DDL! Look at the exact compatibility rules in `sqliteTypeCompatible` and `postgresTypeCompatible` (`Schema.flix:649-687`):

| `Dialect.SqlType` | Rendered DDL (SQLite / Postgres) | `sqliteTypeCompatible` (`Schema.flix:649-669`) | `postgresTypeCompatible` (`Schema.flix:671-687`) |
|---|---|---|---|
| `SqlType.Int` | `INTEGER` / `INTEGER` | Contains `"INT"` | Contains `"INT4"`, `"INTEGER"`, or `"INT2"` |
| `SqlType.BigInt` | `INTEGER` / `BIGINT` | Contains `"INT"` | Contains `"INT8"` or `"BIGINT"` |
| `SqlType.Float` | `REAL` / `DOUBLE PRECISION` | Contains `"REAL"`, `"FLOA"`, `"DOUB"`, `"NUM"`, or `"DEC"` | Contains `"FLOAT"`, `"DOUBLE"`, or `"REAL"` |
| `SqlType.Numeric(p, s)` | `REAL` / `NUMERIC(p, s)` | Contains `"REAL"`, `"NUM"`, `"DEC"`, or `"INT"` | Contains `"NUMERIC"` or `"DECIMAL"` |
| `SqlType.Text` & `Varchar(n)` | `TEXT` / `TEXT` or `VARCHAR(n)` | `textLike` (`"TEXT"`, `"CHAR"`, or `"CLOB"`) | Contains `"TEXT"` or `"CHAR"` |
| `SqlType.Boolean` | `INTEGER` / `BOOLEAN` | Contains `"INT"` or `"BOOL"` | Contains `"BOOL"` |
| `SqlType.Blob` | `BLOB` / `BYTEA` | Contains `"BLOB"` or `String.isEmpty(upper)` | Contains `"BYTEA"` |
| `SqlType.Timestamp` | `TEXT` / `TIMESTAMP` | `textLike` or `"DATE"`, `"TIME"`, `"INT"` | Contains `"TIMESTAMP"` **and NOT** `"WITH TIME ZONE"` / `"TIMESTAMPTZ"` |
| `SqlType.TimestampTz` | `TEXT` / `TIMESTAMPTZ` | `textLike` or `"DATE"`, `"TIME"`, `"INT"` | Contains `"TIMESTAMPTZ"` or `"WITH TIME ZONE"` |
| `SqlType.Date` | `TEXT` / `DATE` | `textLike` or `"DATE"` | Contains `"DATE"` |
| `SqlType.Uuid` | `TEXT` / `UUID` | `textLike` or `"UUID"` | Contains `"UUID"` |
| `SqlType.Json` | `TEXT` / `JSON` | `textLike` or `"JSON"` | Contains `"JSON"` **and NOT** `"JSONB"` |
| `SqlType.Jsonb` | `TEXT` / `JSONB` | `textLike` or `"JSON"` | Contains `"JSONB"` |
| `SqlType.Custom(_)` | Raw SQL type | Always `true` (escape hatch) | Always `true` (escape hatch) |

Look at two sharp details in that matrix:
- On PostgreSQL, `SqlType.Timestamp` explicitly excludes `"WITH TIME ZONE"` and `"TIMESTAMPTZ"`, and `SqlType.Json` explicitly excludes `"JSONB"`, so accidentally creating a naive `TIMESTAMP` when your codec declared `TIMESTAMPTZ` (or `JSON` instead of indexable `JSONB`) is flagged immediately!
- On SQLite, `SqlType.Blob` accepts `String.isEmpty(upper)` because untyped columns in SQLite (`CREATE TABLE raw_kv (k TEXT, v)`) default to `BLOB`/`NONE` affinity per SQLite's type-determination rules.

### Trap 3: Excluding Constraint-Backing Indexes From `introspectLiveIndexes`

Every `PRIMARY KEY` and `UNIQUE` constraint creates an implicit B-tree index in both SQLite (`sqlite_autoindex_products_1`) and PostgreSQL (`products_pkey`, `products_slug_key`). If `introspectLiveIndexes` (`Schema.flix:1173-1203`) included constraint-backing indexes, `Schema.diffSpecs` would see `products_slug_key` wasn't in `TableCodec.indexes(tc)` and emit `DROP INDEX IF EXISTS products_slug_key`—which fails on PostgreSQL (`ERROR: cannot drop index products_slug_key because constraint products_slug_key on table products requires it`)!

Look at how both branches in `introspectLiveIndexes` isolate *explicit* `CREATE INDEX` objects:

- **PostgreSQL (`lines 1175-1190`):**
  ```sql
  SELECT LOWER(i.tablename) AS tbl, i.indexname AS name
  FROM pg_indexes i
  WHERE i.schemaname = current_schema()
    AND i.tablename NOT LIKE '\_weft\_%' ESCAPE '\'
    AND NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conname = i.indexname)
  ORDER BY i.tablename, i.indexname
  ```
- **SQLite (`lines 1191-1202`):** Runs `PRAGMA index_list(${Dialect.quoteIdent(tblLow)})` and filters `origin == "c" and not String.isEmpty(nm) and not String.startsWith({prefix = "sqlite_"}, nm)`—ignoring `"pk"` (`PRIMARY KEY`) and `"u"` (`UNIQUE` constraint) origins!

### Trap 4: Internal `_weft_*` Tables & Two-Way `verifyAllStrict`

Both `verifyAllStrict` (`Schema.flix:521-551`) and `introspectLiveTables` (`Schema.flix:1127-1171`) automatically ignore SQLite internal tables (`sqlite\_%`) and Weft's own engine tables (`\_weft\_%` with `ESCAPE '\'`—notice the backslash escape so `_` is matched literally rather than as SQL `LIKE`'s single-character wildcard!). `Schema.verifyAll(tables)` checks forward parity (every declared table/column exists in the DB), and `Schema.verifyAllStrict(tables, ignoreTables)` adds the reverse check so any live non-`_weft_*` table lacking a `TableDef`/`TableCodec` fails the build with `"Table '${t}' exists in database but has no declared TableDef/TableCodec"`.

---

## 4. Declarative Diffing, Kahn FK Topological Sort, Lints & Codegen

Open `Schema.flix` (`lines 801-1350`). `Schema.diffSpecs(specs, ignoreTables)` introspects live tables and indexes once and delegates to pure `Schema.diffPure(dialect, tables, indexes, liveTables, liveIndexes, ignoreTables)` (`lines 838-948`)—which means the entire diffing, topological-sorting, linting, and codegen engine can be tested 100% purely in memory without touching JDBC!

### Ordering Operations & Kahn's FK Topological Sort (`orderTablesByDependencies`)

`diffPure` orders its `ops: List[DiffOp]` into five deterministic phases (`lines 938-945`):
`createTableOps` → `alterColOps` (`AddColumn`, `AlterColumnType`, `AlterColumnNullability`, then sorted `DropColumn`) → `createIndexOps` → `dropIndexOps` → `dropTableOps`.

Why must `createTableOps` themselves be topologically sorted? Because if a feature adds `users`, `orders` (`user_id REFERENCES users(id)`), and `order_lines` (`order_id REFERENCES orders(id)`), passing `orderLinesTable :: ordersTable :: usersTable :: Nil` in alphabetical order would execute `CREATE TABLE order_lines` before `orders` exists!

Read `orderTablesByDependencies` verbatim (`Schema.flix:950-991`):

```flix
def orderTablesByDependencies(tables: List[TableDef]): List[TableDef] = {
    let nameSet = tables |> List.map(declaredTableBareName) |> List.toSet;
    def refsOf(td: TableDef): Set[String] = {
        let TableDef.TableDef(r) = td;
        let selfBare = declaredTableBareName(td);
        let colRefs = r#columns |> List.filterMap(cd -> {
            let ColumnDef.ColumnDef(c) = cd;
            match c#foreignKey {
                case Some((refTbl, _, _, _)) =>
                    let (_, bare) = splitSchemaQualified(refTbl);
                    let low = String.toLowerCase(bare);
                    if (low != selfBare and Set.memberOf(low, nameSet)) Some(low) else None
                case None => None
            }
        });
        let conRefs = r#constraints |> List.filterMap(con -> match con {
            case TableConstraint.ForeignKey(_, _, refTbl, _, _, _) =>
                let (_, bare) = splitSchemaQualified(refTbl);
                let low = String.toLowerCase(bare);
                if (low != selfBare and Set.memberOf(low, nameSet)) Some(low) else None
            case _ => None
        });
        List.append(colRefs, conRefs) |> List.toSet
    };
    def step(remaining: List[TableDef], placed: Set[String], accRev: List[TableDef]): List[TableDef] =
        if (List.isEmpty(remaining))
            List.reverse(accRev)
        else {
            let ready = List.filter(td -> Set.isSubsetOf(refsOf(td), placed), remaining);
            match ready {
                case Nil =>
                    List.append(List.reverse(accRev), remaining)
                case _ =>
                    let readyNames = ready |> List.map(declaredTableBareName) |> List.toSet;
                    let nextPlaced = Set.union(placed, readyNames);
                    let nextRem = List.filter(td -> not Set.memberOf(declaredTableBareName(td), readyNames), remaining);
                    let nextAcc = List.foldLeft((a, td) -> td :: a, accRev, ready);
                    step(nextRem, nextPlaced, nextAcc)
            }
        };
    step(tables, Set.empty(), Nil)
}
```

Trace every guard in `refsOf` and `step`:
- **Both FK locations are scanned:** Column-level `c#foreignKey` (`Schema.references`) *and* table-level `TableConstraint.ForeignKey` (`TableCodec.withForeignKey`).
- **Self-referential FKs are ignored (`low != selfBare`):** A tree table like `categories(id, parent_id REFERENCES categories(id))` does not deadlock waiting for itself to be created first.
- **Already-live parent tables are ignored (`Set.memberOf(low, nameSet)`):** Only dependencies *within the batch of newly created tables* hold back a table; references to existing live tables are already satisfied.
- **Cycle-safe termination (`case Nil => ...`):** If two tables have mutual foreign keys (`a -> b` and `b -> a`), `ready` becomes `Nil`; instead of recursing forever, `step` appends `remaining` in input order and terminates cleanly.
- **Bonus rollback symmetry:** Because `renderDiffDownSql` (`Schema.flix:1247-1279`) runs `List.reverse(diffOps(d))`, `DROP TABLE` statements in `downSql` automatically execute in **child-first, parent-last** order (`order_lines` → `orders` → `users`), avoiding FK drop failures on rollback!

### The Six Zero-Downtime Rolling-Deploy Lints (`lintDiffOps`)

During a rolling deployment, old v1 application instances and new v2 instances serve live traffic concurrently against the migrated database. `lintDiffOps` (`Schema.flix:993-1123`) inspects `ops` before you commit a migration:

First, lines `999-1031` construct `tableIndexedMap: Map[String, Set[String]]`, mapping each lowercased bare table name to the set of **B-tree leading columns** across:
1. every declared `IndexDef` (`case firstCol :: _ => ...`),
2. every single-column `c#isPrimaryKey or c#isUnique` `ColumnDef`, and
3. every table-level `TableConstraint.PrimaryKey(firstCol :: _)` or `TableConstraint.Unique(_, firstCol :: _)`.

Why *only* `firstCol`? Because in a composite B-tree index on `(created_at, user_id)`, entries are sorted primarily by `created_at`; when a parent `users` row is deleted or its PK is updated, PostgreSQL and SQLite still cannot use `(created_at, user_id)` to probe `WHERE user_id = ?` and fall back to scanning the entire child table while holding parent row locks! Checking `firstCol` matches actual B-tree prefix physics.

Then `lintDiffOps` (`lines 1033-1122`) emits six structured `SchemaLint` diagnostics:

| Lint Code | `SafetyLevel` | Triggering `DiffOp` (`Schema.flix:1033-1122`) | Operational Hazard & Zero-Downtime Fix |
|---|---|---|---|
| `ADD_NOT_NULL_NO_DEFAULT` | `Unsafe` (`UNSAFE`) | `AddColumn(tbl, cd)` where `c#isNotNull and Option.isEmpty(c#defaultSql)` | Fails immediately on any non-empty table and breaks v1 inserts that don't supply the new column. Add nullable or attach `Schema.defaultVal(...)`, backfill, then tighten. |
| `DROP_TABLE_DESTRUCTIVE` | `Unsafe` (`UNSAFE`) | `DropTable(tbl)` | Permanently destroys table rows and crashes v1 pods still querying `tbl` during rollout. Remove code references in release N, drop table in release N+1. |
| `DROP_COLUMN_DESTRUCTIVE` | `Warning` (`WARN`) | `DropColumn(tbl, colName)` | Crashes in-flight v1 `SELECT colName` queries (`Table.read`!) until v1 pods finish draining. Use two-step expand-and-contract. |
| `ALTER_COLUMN_TYPE_LOCK` | `Warning` (`WARN`) | `AlterColumnType(tbl, colName, targetType, curRaw)` | Acquires an `ACCESS EXCLUSIVE` full-table rewrite lock in PostgreSQL (blocking all reads & writes!) and requires a manual table rebuild in SQLite. |
| `SET_NOT_NULL_LOCK` | `Warning` (`WARN`) | `AlterColumnNullability(tbl, colName, true)` | Scans the entire table under an exclusive lock in Postgres (unless backed by a pre-validated `CHECK ... NOT VALID` constraint) and fails if any `NULL` row remains. |
| `UNINDEXED_FOREIGN_KEY` | `Warning` (`WARN`) | `CreateTable(td)` (column or table FKs) and `AddColumn(tbl, cd)` where `not isIndexed(tbl, firstCol)` | Parent `DELETE` / `UPDATE` triggers sequential full-table scans on the child table. Add `TableCodec.withIndex("idx_...", col :: Nil)`. |

### Reversible Migration Synthesis & `$` Interpolation Escaping

Look at `renderDiffUpSql`, `renderDiffDownSql`, `joinSqlStatements`, `escapeFlixString`, and `renderDiffMigrationFlix` (`Schema.flix:1210-1330`):

- **Dialect-honest SQLite rebuild comments (`lines 1221-1236`, `1262-1278`):** Neither SQLite `ALTER TABLE` nor JDBC can execute `ALTER COLUMN TYPE` or `ALTER COLUMN SET NOT NULL` in place on SQLite. Rather than generating invalid SQL that crashes at runtime, `renderDiffUpSql` and `renderDiffDownSql` emit `-- MANUAL SQLITE MIGRATION REQUIRED: ... via table rebuild` (and `-- IRREVERSIBLE: ...` on `DropTable`, `DropColumn`, `DropIndex` rollbacks). Notice `joinSqlStatements` (`lines 1281-1287`) checks `if (String.startsWith({prefix = "--"}, String.trim(s))) s else "${s};"` so comment lines are never given stray semicolons—and as we will see in Section 5, `Migration.splitStatements` skips comment-only chunks via `hasExecutableSql`!
- **Flix String-Interpolation Escaping (`escapeFlixString`, `lines 1298-1302`):**
  ```flix
  def escapeFlixString(s: String): String =
      s
          |> String.replace({src = "\\"}, {dst = "\\\\"})
          |> String.replace({src = "\""}, {dst = "\\\""})
          |> String.replace({src = "$"}, {dst = "\\$"})
  ```
  In Flix, double-quoted string literals treat `${expr}` (and bare `$`) as string interpolation! If a `CHECK` constraint, `DEFAULT`, or Postgres dollar-quoted trigger contains `$`, omitting `String.replace({src = "$"}, {dst = "\\$"})` would synthesize Flix source code that fails `flix check`.

---

## 5. Cluster Advisory Locks, Savepoint Self-Upgrade & The 11-State SQL Lexer (`Migration.flix`)

Open [`src/Weft/Migration.flix`](../src/Weft/Migration.flix) (`lines 1-452`). Every `Migration` pairs `{ version = Int32, name = String, sql = String, downSql = Option[String] }` with a deterministic SHA-256 content hash (`checksum(m) = Crypto.sha256Hex(sql(m))`, `lines 48-49`).

### Savepoint-Guarded Self-Upgrade & Cluster Serialization (`runAll` & `runPending`)

Walk through what happens when 8 Kubernetes pods boot simultaneously against PostgreSQL and call `Migration.runAll(migrations)` (`Migration.flix:51-157`):

1. **Cluster-Wide Transaction Advisory Lock (`lines 80-89`):**
   On `Dialect.Postgres`, `runAll` opens `Db.transaction` and immediately executes:
   ```sql
   SELECT pg_advisory_xact_lock(728391042)
   ```
   Unlike session-level `pg_advisory_lock` (which leaks forever if a connection drops or returns to a pool before `pg_advisory_unlock`!), `pg_advisory_xact_lock(728391042)` is bound to the enclosing PostgreSQL transaction and **releases automatically on commit or rollback**. Pod #1 acquires lock `728391042`, applies all pending DDL, records `_weft_migrations`, and commits; Pods #2–#8 unblock one by one, see all versions already applied, and return `Nil` in `<1ms` with zero DDL deadlocks.
2. **Duplicate-Version Fail-Fast (`checkNoDuplicateVersions`, `lines 91-102`):** Before touching the database, `runPending` folds over `migrations` to guarantee two feature branches didn't both claim migration version `14` (`DbError.migrationFailed("Duplicate migration version ${v}: '${prevName}' and '${name(m)}'")`).
3. **`25P02`-Safe `_weft_migrations` Self-Upgrade (`ensureMigrationsTable`, `lines 51-69`):**
   ```flix
   def ensureMigrationsTable(): Unit \ {Db, DbError} = {
       let _ = Db.executeSql(
           "CREATE TABLE IF NOT EXISTS _weft_migrations (" +
           "version INTEGER PRIMARY KEY, " +
           "name TEXT NOT NULL, " +
           "checksum TEXT, " +
           "applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)"
       );
       let _ = DbError.runToResult(() ->
           Db.transaction(() ->
               Db.executeSql("ALTER TABLE _weft_migrations ADD COLUMN checksum TEXT")
           )
       );
       ()
   }
   ```
   Look closely at lines `63-67`. Early Weft databases created `_weft_migrations` without a `checksum` column. On every subsequent boot after `checksum` exists, `ALTER TABLE _weft_migrations ADD COLUMN checksum TEXT` fails (`duplicate column name: checksum` on SQLite, `SQLSTATE 42701` on Postgres). Because `runAll` on Postgres is *already inside an outer `Db.transaction`* (holding `pg_advisory_xact_lock`), executing that failing `ALTER TABLE` directly would poison the outer Postgres transaction (`SQLSTATE 25P02: current transaction is aborted`)! Wrapping it inside `Db.transaction` creates a nested JDBC **`SAVEPOINT`** (Chapter 12): when `42701` fires, JDBC rolls back *only* that savepoint and `DbError.runToResult` swallows the expected error cleanly!
4. **Per-Migration Savepoint & Race Recovery (`lines 116-156`):** Each pending migration runs inside `DbError.runToResult(() -> Db.transaction(() -> ...))`, re-checking `SELECT version FROM _weft_migrations WHERE version = ?`, executing `splitStatements(sql(m))` statement by statement, and inserting `(version, name, checksum)`. If two SQLite processes ever race on `version` and hit `Kind.ConstraintViolation`, lines `145-153` re-query `_weft_migrations` and treat it as cleanly applied if the sibling process committed `version`.
5. **Checksum Drift Detection & Descending Rollbacks (`lines 165-261`):**
   - `Migration.verifyChecksums(migrations)` compares non-empty stored `checksum` digests against `Crypto.sha256Hex(sql(m))`, catching any edited-after-merge historical migration.
   - `Migration.rollbackLast(migrations)` and `Migration.rollbackTo(targetVersion, migrations)` query `WHERE version > ? ORDER BY version DESC` and execute each `downSql` + `DELETE FROM _weft_migrations WHERE version = ?` inside its own `Db.transaction` (`rollbackOne`, `lines 239-261`), raising `Kind.MigrationFailed` before touching DDL if `downSql` is `None`.

### Line-by-Line Inside `Migration.splitStatements` (`Migration.flix:271-450`)

JDBC drivers (`org.sqlite.JDBC` in `PreparedStatement`/`Statement.executeUpdate` and `org.postgresql.Driver` when mixing DDL/triggers) require multi-statement migration scripts to be split into individual SQL statements. Calling `String.splitOn({substr = ";"}, rawSql)` looks tempting—until your very first real production migration breaks on one of seven SQL constructs.

Open `Migration.flix:271-450` and look at the 11 state parameters of `loop`:

```flix
def loop(
    i: Int32, stmtStart: Int32, inSingle: Bool, escapeSingle: Bool, inDouble: Bool,
    inLineComment: Bool, blockDepth: Int32, dollarTag: Option[String],
    beginDepth: Int32, caseDepth: Int32, acc: List[String]
): List[String]
```

Every single parameter exists to defeat a specific real-world SQL lexing trap:

1. **`dollarTag: Option[String]` (`matchDollarTagAt`, `lines 290-307`, `376-381`, `423-429`):**
   PostgreSQL PL/pgSQL functions (`CREATE FUNCTION f() RETURNS trigger AS $body$ BEGIN NEW.updated_at := NOW(); RETURN NEW; END; $body$ LANGUAGE plpgsql;`) wrap whole function bodies—full of semicolons, quotes, and `BEGIN ... END;` blocks—inside `$$...$$` or `$tag$...$tag$`.
   - Look at `matchDollarTagAt(i)` (`line 301`): `else if (isWordChar(ch) and (j > i + 1 or not Char.isAsciiDigit(ch)))`. Why **`j > i + 1 or not Char.isAsciiDigit(ch)`**? Because in PostgreSQL, `$1` and `$2` are positional parameters (`SELECT $1 + $2`)! Disallowing an ASCII digit as the *first* character of a dollar-quote tag matches PostgreSQL's own `scan.l` lexer rule, so `$1; SELECT $2` never misinterprets `$1...$` as an opening dollar-quote tag!
   - While `dollarTag == Some(tag)`, all quotes, comments, `BEGIN`s, and `;`s are ignored verbatim until `startsWithAt(i, tag)` closes the dollar string.
2. **`inLineComment: Bool` and Nested `blockDepth: Int32` (`lines 384-395`, `412-415`):**
   - `--` outside quotes/comments sets `inLineComment = true` until `\n`.
   - Unlike C, the ISO SQL:1999 standard (and PostgreSQL!) specifies **nested** `/* ... /* ... */ ... */` block comments! Tracking `blockDepth: Int32` (`+ 1` on `/*`, `- 1` on `*/`) instead of a mere `inBlockComment: Bool` prevents an inner `*/` from prematurely exiting an outer commented-out migration block containing `;`.
3. **`inSingle: Bool` + `escapeSingle: Bool` (`lines 396-404`, `416-420`):**
   - Standard SQL escapes `'` inside `'...'` by doubling it (`'it''s;fine'`, `lines 399-400`).
   - PostgreSQL *also* supports C-style backslash escapes via `E'...'` (`E'line1\';line2'`). Look at lines `416-418`:
     ```flix
     } else if ((c == 'E' or c == 'e') and i + 1 < len and String.charAt(i + 1, rawSql) == '\'' and
                (i == 0 or not isWordChar(String.charAt(i - 1, rawSql)))) {
         loop(i + 2, stmtStart, true, true, false, false, 0, None, beginDepth, caseDepth, acc)
     ```
     Notice both guards: `escapeSingle` (`c == '\\'` skipping `i + 2`) is *only* enabled on `E'...'` / `e'...'` (because in standard SQL `standard_conforming_strings = on`, `'abc\'` ends the string at `'` with a literal trailing backslash!), and `(i == 0 or not isWordChar(String.charAt(i - 1, rawSql)))` ensures an identifier immediately preceding a quote isn't misread as an `E'...'` prefix!
4. **`inDouble: Bool` (`lines 405-411`, `421-422`):** Protects quoted identifiers like `"semi;colon"` (and escaped `""` inside them).
5. **`beginDepth: Int32` vs. `isTxBeginAt(i)` (`lines 320-330`, `430-431`):**
   SQLite triggers (`CREATE TRIGGER tr AFTER UPDATE ON orders BEGIN UPDATE audit SET n = n + 1; INSERT INTO log VALUES (NEW.id); END;`) contain multiple semicolon-terminated statements inside `BEGIN ... END;`. If we incremented `beginDepth` on *every* `BEGIN` keyword, an explicit `BEGIN;` or `BEGIN IMMEDIATE;` transaction statement at the top of a script would increment `beginDepth` to `1` with no matching `END` (it closes with `COMMIT;`), swallowing the rest of the file into one giant unsplit string!
   Look at `isTxBeginAt(i)` (`lines 320-330`):
   ```flix
   def isTxBeginAt(i: Int32): Bool = {
       let afterBegin = skipWsFrom(i + 5);
       if (afterBegin >= len) true
       else if (String.charAt(afterBegin, rawSql) == ';') true
       else
           matchKeywordAt(afterBegin, "TRANSACTION") or
           matchKeywordAt(afterBegin, "DEFERRED") or
           matchKeywordAt(afterBegin, "IMMEDIATE") or
           matchKeywordAt(afterBegin, "EXCLUSIVE") or
           matchKeywordAt(afterBegin, "WORK")
   };
   ```
   `BEGIN` followed by EOF, `;`, `TRANSACTION`, `DEFERRED`, `IMMEDIATE`, `EXCLUSIVE`, or `WORK` is recognized as a standalone transaction command (`beginDepth` stays `0`); any other `BEGIN` (such as a trigger body `BEGIN UPDATE ...`) increments `beginDepth + 1`!
6. **`caseDepth: Int32` Inside `beginDepth > 0` (`lines 432-439`):**
   Now look at the nastiest trap of all:
   ```sql
   CREATE TRIGGER tr_tier AFTER INSERT ON orders
   BEGIN
       UPDATE users
       SET tier = CASE WHEN NEW.total >= 10000 THEN 'gold;vip' ELSE 'std' END
       WHERE id = NEW.user_id;
       INSERT INTO events(kind) VALUES ('order_created');
   END;
   ```
   Trace the state transitions across that trigger:

   | Token Reached | `inSingle` | `beginDepth` | `caseDepth` | Action Taken by `splitStatements` |
   |---|---|---|---|---|
   | `BEGIN` (line 2) | `false` | `0 → 1` | `0` | `not isTxBeginAt` (`UPDATE` follows) → enters compound block |
   | `CASE` (line 4) | `false` | `1` | `0 → 1` | `beginDepth > 0 and matchKeywordAt("CASE")` → tracks inner `CASE` |
   | `'gold;vip'` | `true → false` | `1` | `1` | `;` inside single quotes ignored |
   | `END` (line 4) | `false` | `1` | `1 → 0` | **`caseDepth > 0` → closes `CASE`, NOT `BEGIN`!** |
   | `;` (line 5) | `false` | `1` | `0` | `beginDepth != 0` → does **not** split mid-trigger! |
   | `END` (line 7) | `false` | `1 → 0` | `0` | `caseDepth == 0` → closes trigger `BEGIN` (`beginDepth = 0`) |
   | `;` (line 7) | `false` | `0` | `0` | `c == ';' and beginDepth == 0` → emits complete `CREATE TRIGGER`! |

7. **`hasExecutableSql(chunk)` (`lines 332-356`, `373`, `441`):** Before emitting any chunk (either at `;` or trailing EOF), `hasExecutableSql` scans past whitespace, `-- ... \n` line comments, and nested `/* ... */` block comments. Trailing comment blocks after the final semicolon—or `-- MANUAL SQLITE MIGRATION REQUIRED` lines generated by `Schema.renderDiffMigrationFlix`—are cleanly discarded instead of sending comment-only statements that trip `SQLException: query does not return results` on JDBC drivers!

---

## 6. Mainstream Comparison & Maintainer Landmines

### Mainstream Comparison: Schema Truth, Diffing & Migration Engines

| Capability | Flyway / Liquibase (JVM) | Alembic + SQLAlchemy (Python) | Rails `ActiveRecord::Migration` | SQLx (`sqlx-cli`, Rust) | Atlas (`ariga/atlas`, Go CLI) | **Weft (`TableCodec` + `Schema` + `Migration`)** |
|---|---|---|---|---|---|---|
| **Single Definition for Row Codec + Queries + DDL** | Separate JPA `@Entity` + `.sql` files | Separate ORM model + migration scripts | `db/schema.rb` + loose dynamic attributes | Compile-time SQL check against dev DB; separate `.sql` DDL | External `.hcl` / `.sql` files | **One pure Flix `TableCodec[row]` drives `Col`, `Table`, `Insert`, `TableDef`, `IndexDef`, and `verify`** |
| **Two-Way Live Code-vs-DB Drift Check** | None (`ddl-auto=validate` is one-way & misses extra tables) | Manual `alembic check` CLI | `schema.rb` dump drifts from raw SQL | Compile-time per-query check (doesn't catch shadow tables) | External Go CLI + dev DB container | **In-process 1-line `DbTest.assertSchemaStrict` (`<3ms` in `flix test` across SQLite & Postgres!)** |
| **Declarative Diff → Reversible Migration** | Commercial / external plugins | `alembic revision --autogenerate` | Manual `rails g migration` | Manual `sqlx migrate add` | First-class HCL/SQL diffing | **`Schema.diffSpecs` + `renderDiffMigrationFlix` (Kahn FK-sorted Up + Down Flix code)** |
| **Zero-Downtime Rolling-Deploy Lints** | Paid enterprise rules | External `squawk` CLI | `strong_migrations` gem (runtime hook) | External linter needed | Built-in lint analyzer | **6 built-in `lintDiffOps` rules + `./bin/weft migrate lint --strict`** |
| **Cluster Lock + Trigger/Dollar Lexer** | Per-database parser jars | Relies on SQLAlchemy / DBAPI | `pg_advisory_lock` | Driver multi-statement protocol | Built into Go binary | **Zero-dep `pg_advisory_xact_lock(728391042)` + 11-state `splitStatements` lexer** |

### Maintainer Landmines Checklist

1. **Never replace `notNull or isPk` in `verifySqliteTable` / `introspectLiveTables` (`Schema.flix:608`, `1167`):** SQLite `PRAGMA table_info` always reports `notnull == 0` for `INTEGER PRIMARY KEY`, even though stored primary keys are non-null. Dropping `or isPk` will break every `TableCodec.id64` table under `Schema.verify`!
2. **Never remove the inner `Db.transaction` around `ALTER TABLE _weft_migrations ADD COLUMN checksum TEXT` (`Migration.flix:63-67`):** On PostgreSQL, `Migration.runAll` wraps `runPending` in an outer transaction holding `pg_advisory_xact_lock(728391042)`. Without that inner `Db.transaction` (`SAVEPOINT`), the expected `42701 duplicate_column` failure on every subsequent boot aborts the outer Postgres transaction with `SQLSTATE 25P02`.
3. **Never simplify `matchDollarTagAt` (`Migration.flix:301`) to allow leading digits:** Allowing `$1` to start a dollar-quote tag breaks parameterized PostgreSQL queries (`$1 ... $2`) containing multiple `$` placeholders.
4. **Keep `escapeFlixString`'s `$ -> \$` replacement (`Schema.flix:1302`):** Flix interpolates `${...}` inside string literals; unescaped `$` signs in generated `Migration.makeReversible` source snippets will fail compilation or silently interpolate local variables.

Next, Chapter 15 builds reliable asynchronous execution directly atop these relational guarantees: how `JobStore`, `JobWorker`, `JobContract`, `WorkerHandle`, and `Scheduler` implement a zero-dual-write SQL transactional outbox with monotonic Kleppmann attempt fencing and cluster-safe UTC cron.

---

[← Previous: Chapter 13](13-inside-weft-sql-ast-and-pagination.md) · [Table of Contents](README.md) · [Next: Chapter 15 →](15-transactional-outbox-workers-and-scheduler.md)
