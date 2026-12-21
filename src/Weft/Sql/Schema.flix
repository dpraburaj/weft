pub mod Weft.Sql.Schema {
    use Weft.Db
    use Weft.DbError
    use Weft.Migration
    use Weft.Row
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Schema.AlterTable
    use Weft.Sql.Schema.ColumnDef
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.TableDef
    use Weft.SqlValue
    use Weft.ToSql

    ///
    /// Referential action for `ON DELETE` / `ON UPDATE` foreign key constraints.
    ///
    pub enum ForeignKeyAction with Eq {
        case Cascade
        case SetNull
        case SetDefault
        case Restrict
        case NoAction
    }

    instance ToString[ForeignKeyAction] {
        pub def toString(a: ForeignKeyAction): String = match a {
            case ForeignKeyAction.Cascade    => "CASCADE"
            case ForeignKeyAction.SetNull    => "SET NULL"
            case ForeignKeyAction.SetDefault => "SET DEFAULT"
            case ForeignKeyAction.Restrict   => "RESTRICT"
            case ForeignKeyAction.NoAction   => "NO ACTION"
        }
    }

    ///
    /// Declarative SQL column definition (SQLAlchemy `Column(...)`).
    ///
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

    enum TableConstraint {
        case PrimaryKey(List[String])
        case Unique(Option[String], List[String])
        case Check(Option[String], String)
        case ForeignKey(Option[String], List[String], String, List[String], Option[ForeignKeyAction], Option[ForeignKeyAction])
    }

    ///
    /// Declarative `CREATE TABLE` DDL builder (SQLAlchemy `Table(...)` / `CreateTable`).
    ///
    pub enum TableDef {
        case TableDef({
            name        = String,
            ifNotExists = Bool,
            columns     = List[ColumnDef],
            constraints = List[TableConstraint]
        })
    }

    ///
    /// Declarative `CREATE [UNIQUE] INDEX` DDL builder (supports partial `WHERE` indexes).
    ///
    pub enum IndexDef {
        case IndexDef({
            name        = String,
            table       = String,
            columns     = List[String],
            isUnique    = Bool,
            ifNotExists = Bool,
            whereSql    = Option[String]
        })
    }

    enum AlterOp {
        case AddColumn(ColumnDef)
        case DropColumn(String)
        case RenameColumn(String, String)
        case RenameTable(String)
    }

    ///
    /// Declarative `ALTER TABLE` DDL builder.
    ///
    pub enum AlterTable {
        case AlterTable({
            table = String,
            ops   = List[AlterOp]
        })
    }

    // --- ColumnDef Builders ---

    pub def col(name: String, sqlType: SqlType): ColumnDef =
        ColumnDef.ColumnDef({
            name          = name,
            sqlType       = sqlType,
            isPrimaryKey  = false,
            autoIncrement = false,
            isNotNull     = false,
            isUnique      = false,
            defaultSql    = None,
            checkSql      = None,
            foreignKey    = None
        })

    pub def idCol(name: String): ColumnDef =
        col(name, SqlType.BigInt) |> primaryKey |> autoIncrement

    pub def intCol(name: String): ColumnDef         = col(name, SqlType.Int)
    pub def bigIntCol(name: String): ColumnDef      = col(name, SqlType.BigInt)
    pub def floatCol(name: String): ColumnDef       = col(name, SqlType.Float)
    pub def textCol(name: String): ColumnDef        = col(name, SqlType.Text)
    pub def varcharCol(name: String, n: Int32): ColumnDef = col(name, SqlType.Varchar(n))
    pub def boolCol(name: String): ColumnDef        = col(name, SqlType.Boolean)
    pub def blobCol(name: String): ColumnDef        = col(name, SqlType.Blob)
    pub def timestampCol(name: String): ColumnDef   = col(name, SqlType.Timestamp)
    pub def timestampTzCol(name: String): ColumnDef = col(name, SqlType.TimestampTz)
    pub def uuidCol(name: String): ColumnDef        = col(name, SqlType.Uuid)
    pub def jsonbCol(name: String): ColumnDef       = col(name, SqlType.Jsonb)

    pub def primaryKey(c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ isPrimaryKey = true | r })
    }

    pub def autoIncrement(c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ autoIncrement = true | r })
    }

    pub def notNull(c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ isNotNull = true | r })
    }

    pub def unique(c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ isUnique = true | r })
    }

    pub def defaultVal(v: a, c: ColumnDef): ColumnDef with ToSql[a] = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ defaultSql = Some(Dialect.formatLiteral(ToSql.toSql(v))) | r })
    }

    pub def defaultRaw(rawExpr: String, c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ defaultSql = Some(rawExpr) | r })
    }

    pub def check(condExpr: Expr, c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ checkSql = Some(Expr.toDebugSql(condExpr)) | r })
    }

    pub def references(refTable: String, refCol: String, c: ColumnDef): ColumnDef =
        referencesWith(refTable, refCol, None, None, c)

    pub def referencesOnDelete(
        refTable: String,
        refCol: String,
        onDelete: ForeignKeyAction,
        c: ColumnDef
    ): ColumnDef =
        referencesWith(refTable, refCol, Some(onDelete), None, c)

    pub def referencesWith(
        refTable: String,
        refCol: String,
        onDelete: Option[ForeignKeyAction],
        onUpdate: Option[ForeignKeyAction],
        c: ColumnDef
    ): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ foreignKey = Some((refTable, refCol, onDelete, onUpdate)) | r })
    }

    // --- TableDef Builders ---

    pub def createTable(name: String): TableDef =
        TableDef.TableDef({
            name        = name,
            ifNotExists = false,
            columns     = Nil,
            constraints = Nil
        })

    pub def ifNotExists(t: TableDef): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({ ifNotExists = true | r })
    }

    pub def column(c: ColumnDef, t: TableDef): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({ columns = c :: r#columns | r })
    }

    pub def primaryKeyCols(cols: List[String], t: TableDef): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({ constraints = TableConstraint.PrimaryKey(cols) :: r#constraints | r })
    }

    pub def uniqueCols(constraintName: Option[String], cols: List[String], t: TableDef): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({ constraints = TableConstraint.Unique(constraintName, cols) :: r#constraints | r })
    }

    pub def checkConstraint(constraintName: Option[String], condExpr: Expr, t: TableDef): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({ constraints = TableConstraint.Check(constraintName, Expr.toDebugSql(condExpr)) :: r#constraints | r })
    }

    pub def foreignKey(
        constraintName: Option[String],
        cols: List[String],
        refTable: String,
        refCols: List[String],
        onDelete: Option[ForeignKeyAction],
        onUpdate: Option[ForeignKeyAction],
        t: TableDef
    ): TableDef = {
        let TableDef.TableDef(r) = t;
        TableDef.TableDef({
            constraints = TableConstraint.ForeignKey(constraintName, cols, refTable, refCols, onDelete, onUpdate) :: r#constraints
            | r
        })
    }

    pub def tableName(t: TableDef): String =
        let TableDef.TableDef(r) = t;
        r#name

    // --- IndexDef Builders ---

    pub def createIndex(name: String, table: String, cols: List[String]): IndexDef =
        IndexDef.IndexDef({
            name        = name,
            table       = table,
            columns     = cols,
            isUnique    = false,
            ifNotExists = false,
            whereSql    = None
        })

    pub def uniqueIndex(idx: IndexDef): IndexDef = {
        let IndexDef.IndexDef(r) = idx;
        IndexDef.IndexDef({ isUnique = true | r })
    }

    pub def indexIfNotExists(idx: IndexDef): IndexDef = {
        let IndexDef.IndexDef(r) = idx;
        IndexDef.IndexDef({ ifNotExists = true | r })
    }

    ///
    /// Adds a partial index predicate (`CREATE INDEX ... WHERE <cond>`).
    ///
    pub def indexWhere(condExpr: Expr, idx: IndexDef): IndexDef = {
        let IndexDef.IndexDef(r) = idx;
        IndexDef.IndexDef({ whereSql = Some(Expr.toDebugSql(condExpr)) | r })
    }

    pub def indexName(idx: IndexDef): String =
        let IndexDef.IndexDef(r) = idx;
        r#name

    // --- AlterTable Builders ---

    pub def alterTable(table: String): AlterTable =
        AlterTable.AlterTable({ table = table, ops = Nil })

    pub def addColumn(c: ColumnDef, a: AlterTable): AlterTable = {
        let AlterTable.AlterTable(r) = a;
        AlterTable.AlterTable({ ops = AlterOp.AddColumn(c) :: r#ops | r })
    }

    pub def dropColumn(colName: String, a: AlterTable): AlterTable = {
        let AlterTable.AlterTable(r) = a;
        AlterTable.AlterTable({ ops = AlterOp.DropColumn(colName) :: r#ops | r })
    }

    pub def renameColumn(oldName: String, newName: String, a: AlterTable): AlterTable = {
        let AlterTable.AlterTable(r) = a;
        AlterTable.AlterTable({ ops = AlterOp.RenameColumn(oldName, newName) :: r#ops | r })
    }

    pub def renameTo(newTableName: String, a: AlterTable): AlterTable = {
        let AlterTable.AlterTable(r) = a;
        AlterTable.AlterTable({ ops = AlterOp.RenameTable(newTableName) :: r#ops | r })
    }

    // --- Dialect-Aware DDL Rendering ---

    def renderFkActions(onDel: Option[ForeignKeyAction], onUpd: Option[ForeignKeyAction]): String = {
        let delSql = match onDel {
            case Some(a) => " ON DELETE ${a}"
            case None    => ""
        };
        let updSql = match onUpd {
            case Some(a) => " ON UPDATE ${a}"
            case None    => ""
        };
        "${delSql}${updSql}"
    }

    def renderConstraintPrefix(nameOpt: Option[String]): String = match nameOpt {
        case Some(n) => "CONSTRAINT ${n} "
        case None    => ""
    }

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

    def renderTableConstraint(tc: TableConstraint): String = match tc {
        case TableConstraint.PrimaryKey(cols) =>
            "PRIMARY KEY (${String.intercalate(", ", cols)})"
        case TableConstraint.Unique(nameOpt, cols) =>
            "${renderConstraintPrefix(nameOpt)}UNIQUE (${String.intercalate(", ", cols)})"
        case TableConstraint.Check(nameOpt, chSql) =>
            "${renderConstraintPrefix(nameOpt)}CHECK (${chSql})"
        case TableConstraint.ForeignKey(nameOpt, cols, refTbl, refCols, onDel, onUpd) =>
            "${renderConstraintPrefix(nameOpt)}FOREIGN KEY (${String.intercalate(", ", cols)}) REFERENCES ${refTbl} (${String.intercalate(", ", refCols)})${renderFkActions(onDel, onUpd)}"
    }

    pub def renderCreateTable(dialect: Dialect, t: TableDef): String = {
        let TableDef.TableDef(r) = t;
        let ine = if (r#ifNotExists) "IF NOT EXISTS " else "";
        let colSqls = List.reverse(r#columns) |> List.map(renderColumnDef(dialect));
        let conSqls = List.reverse(r#constraints) |> List.map(renderTableConstraint);
        let body = String.intercalate(", ", List.append(colSqls, conSqls));
        "CREATE TABLE ${ine}${r#name} (${body})"
    }

    pub def renderDropTable(ifExists: Bool, name: String): String =
        if (ifExists) "DROP TABLE IF EXISTS ${name}" else "DROP TABLE ${name}"

    pub def renderCreateIndex(_dialect: Dialect, idx: IndexDef): String = {
        let IndexDef.IndexDef(r) = idx;
        let uniq = if (r#isUnique) "UNIQUE " else "";
        let ine = if (r#ifNotExists) "IF NOT EXISTS " else "";
        let colsStr = String.intercalate(", ", r#columns);
        let whereStr = match r#whereSql {
            case Some(w) => " WHERE ${w}"
            case None    => ""
        };
        "CREATE ${uniq}INDEX ${ine}${r#name} ON ${r#table} (${colsStr})${whereStr}"
    }

    pub def renderDropIndex(ifExists: Bool, name: String): String =
        if (ifExists) "DROP INDEX IF EXISTS ${name}" else "DROP INDEX ${name}"

    ///
    /// Renders `AlterTable` into a list of individual `ALTER TABLE` SQL statements
    /// (one per operation for maximum SQLite & PostgreSQL compatibility).
    ///
    pub def renderAlterTable(dialect: Dialect, a: AlterTable): List[String] = {
        let AlterTable.AlterTable(r) = a;
        List.reverse(r#ops) |> List.map(op -> match op {
            case AlterOp.AddColumn(c) =>
                "ALTER TABLE ${r#table} ADD COLUMN ${renderColumnDef(dialect, c)}"
            case AlterOp.DropColumn(colName) =>
                "ALTER TABLE ${r#table} DROP COLUMN ${colName}"
            case AlterOp.RenameColumn(oldName, newName) =>
                "ALTER TABLE ${r#table} RENAME COLUMN ${oldName} TO ${newName}"
            case AlterOp.RenameTable(newTbl) =>
                "ALTER TABLE ${r#table} RENAME TO ${newTbl}"
        })
    }

    // --- Direct Execution (Automatic `Db.dialect()` Detection) & Reversible Migration Bridge ---

    pub def execCreateTable(t: TableDef): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderCreateTable(Db.dialect(), t));
        ()
    }

    pub def execDropTable(ifExists: Bool, name: String): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderDropTable(ifExists, name));
        ()
    }

    pub def execCreateIndex(idx: IndexDef): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderCreateIndex(Db.dialect(), idx));
        ()
    }

    pub def execDropIndex(ifExists: Bool, name: String): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderDropIndex(ifExists, name));
        ()
    }

    pub def execAlterTable(a: AlterTable): Unit \ {Db, DbError} = {
        let d = Db.dialect();
        List.forEach(sql -> {
            let _ = Db.executeSql(sql);
            ()
        }, renderAlterTable(d, a))
    }

    ///
    /// Builds a reversible `Weft.Migration` from `tables` and `indexes` for `dialect`,
    /// automatically generating both `upSql` (create tables then indexes) and `downSql`
    /// (drop indexes then drop tables in reverse dependency order)!
    ///
    pub def toMigration(
        version: Int32,
        migrationName: String,
        dialect: Dialect,
        tables: List[TableDef],
        indexes: List[IndexDef]
    ): Migration = {
        let upStmts = List.append(
            List.map(renderCreateTable(dialect), tables),
            List.map(renderCreateIndex(dialect), indexes)
        );
        let downStmts = List.append(
            List.reverse(indexes) |> List.map(idx -> renderDropIndex(true, indexName(idx))),
            List.reverse(tables) |> List.map(t -> renderDropTable(true, tableName(t)))
        );
        let upSql = String.intercalate(";\n", upStmts) + ";";
        let downSql = String.intercalate(";\n", downStmts) + ";";
        Migration.makeReversible(version, migrationName, upSql, downSql)
    }

    // =========================================================================
    // Live Database Schema Drift Verification (Dialect-Aware: SQLite & PostgreSQL)
    // =========================================================================

    ///
    /// Verifies a single `TableDef` against the active live database (automatically
    /// inspecting `PRAGMA table_info` on SQLite or `information_schema.columns` on PostgreSQL).
    ///
    pub def verify(table: TableDef): Result[List[String], Unit] \ {Db, DbError} =
        match Db.dialect() {
            case Dialect.Postgres => verifyPostgresTable(table)
            case _                => verifySqliteTable(table)
        }

    ///
    /// Verifies all `TableDef`s against the active live database (`Db.dialect()`).
    ///
    pub def verifyAll(tables: List[TableDef]): Result[List[String], Unit] \ {Db, DbError} = {
        let errors = tables |> List.flatMap(t -> match verify(t) {
            case Ok(())    => Nil
            case Err(errs) => errs
        });
        if (List.isEmpty(errors)) Ok(()) else Err(errors)
    }

    ///
    /// Strict two-way live schema verification (works on both SQLite and PostgreSQL via `Db.dialect()`):
    /// 1. Verifies every declared `TableDef` in `tables` against live columns.
    /// 2. Verifies every non-internal live table (ignoring `sqlite_*`, `_weft_*`, and `ignoreTables`)
    ///    is covered by `tables`, catching newly migrated tables missing a schema/codec declaration!
    ///
    def splitSchemaQualified(rawName: String): (Option[String], String) =
        match String.indexOfLeft({substr = "."}, rawName) {
            case Some(idx) =>
                let sch = String.sliceLeft({end = idx}, rawName);
                let tbl = String.sliceRight({start = idx + 1}, rawName);
                if (String.isEmpty(sch) or String.isEmpty(tbl)) (None, rawName)
                else (Some(sch), tbl)
            case None => (None, rawName)
        }

    def declaredTableBareName(t: TableDef): String = {
        let (_, bare) = splitSchemaQualified(tableName(t));
        String.toLowerCase(bare)
    }

    pub def verifyAllStrict(tables: List[TableDef], ignoreTables: List[String]): Result[List[String], Unit] \ {Db, DbError} = {
        let colErrs = match verifyAll(tables) {
            case Ok(())    => Nil
            case Err(errs) => errs
        };
        let declaredNames = List.flatMap(t -> String.toLowerCase(tableName(t)) :: declaredTableBareName(t) :: Nil, tables);
        let ignoredLower = List.map(String.toLowerCase, ignoreTables);
        let liveTables = match Db.dialect() {
            case Dialect.Postgres =>
                Db.queryRows(
                    "SELECT table_name AS name FROM information_schema.tables " +
                    "WHERE table_schema = current_schema() AND table_type = 'BASE TABLE' " +
                    "AND table_name NOT LIKE '\\_weft\\_%' ESCAPE '\\' ORDER BY table_name",
                    Nil
                ) |> List.map(Row.requireString("name"))
            case _ =>
                Db.queryRows(
                    "SELECT name FROM sqlite_master WHERE type = 'table' " +
                    "AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' AND name NOT LIKE '\\_weft\\_%' ESCAPE '\\' ORDER BY name",
                    Nil
                ) |> List.map(Row.requireString("name"))
        };
        let uncoveredErrs = liveTables
            |> List.filter(t -> {
                let low = String.toLowerCase(t);
                not List.memberOf(low, declaredNames) and not List.memberOf(low, ignoredLower)
            })
            |> List.map(t -> "Table '${t}' exists in database but has no declared TableDef/TableCodec");
        let allErrs = List.append(colErrs, uncoveredErrs);
        if (List.isEmpty(allErrs)) Ok(()) else Err(allErrs)
    }

    def tablePrimaryKeyCols(constraints: List[TableConstraint]): Set[String] =
        List.foldLeft((acc, con) -> match con {
            case TableConstraint.PrimaryKey(cols) =>
                List.foldLeft((s, c) -> Set.insert(String.toLowerCase(c), s), acc, cols)
            case _ => acc
        }, Set.empty(), constraints)

    def diffColumns(
        tblName: String,
        dialect: Dialect,
        backendLabel: String,
        typeCompatible: (SqlType, String) -> Bool,
        expectedCols: List[ColumnDef],
        compositePkCols: Set[String],
        liveMap: Map[String, (String, String, Bool)]
    ): Result[List[String], Unit] = {
        let drifts = expectedCols |> List.flatMap(cd -> {
            let ColumnDef.ColumnDef(c) = cd;
            let colLow = String.toLowerCase(c#name);
            match Map.get(colLow, liveMap) {
                case None =>
                    "Table '${tblName}' column '${c#name}': missing in live ${backendLabel} table" :: Nil
                case Some((displayType, matchType, liveNotNull)) =>
                    let typeErrs =
                        if (typeCompatible(c#sqlType, matchType)) Nil
                        else "Table '${tblName}' column '${c#name}': expected type compatible with ${Dialect.renderType(dialect, c#sqlType)}, found '${displayType}'" :: Nil;
                    let expectedNonNull = c#isNotNull or c#isPrimaryKey or Set.memberOf(colLow, compositePkCols);
                    let nullErrs =
                        if (expectedNonNull == liveNotNull) Nil
                        else if (expectedNonNull)
                            "Table '${tblName}' column '${c#name}': expected NOT NULL in schema, but live column is nullable" :: Nil
                        else
                            "Table '${tblName}' column '${c#name}': declared nullable (Option) in schema, but live column is NOT NULL" :: Nil;
                    List.append(typeErrs, nullErrs)
            }
        });
        if (List.isEmpty(drifts)) Ok(()) else Err(drifts)
    }

    def verifySqliteTable(table: TableDef): Result[List[String], Unit] \ {Db, DbError} = {
        let TableDef.TableDef(r) = table;
        let pragmaSql = match splitSchemaQualified(r#name) {
            case (Some(sch), tbl) => "PRAGMA ${Dialect.quoteIdent(sch)}.table_info(${Dialect.quoteIdent(tbl)})"
            case (None, tbl)      => "PRAGMA table_info(${Dialect.quoteIdent(tbl)})"
        };
        let pragmaRows = Db.querySql(pragmaSql);
        if (List.isEmpty(pragmaRows))
            Err("Table '${r#name}': missing in SQLite database" :: Nil)
        else {
            let liveMap = List.foldLeft((acc, row) -> {
                let colName = Option.getWithDefault("", Row.getString("name", row));
                let rawType = Option.getWithDefault("", Row.getString("type", row));
                let notNull = Option.getWithDefault(0, Row.getInt("notnull", row)) != 0;
                let isPk = Option.getWithDefault(0, Row.getInt("pk", row)) > 0;
                if (String.isEmpty(colName)) acc
                else Map.insert(String.toLowerCase(colName), (rawType, rawType, notNull or isPk), acc)
            }, Map.empty(), pragmaRows);
            let pkSet = tablePrimaryKeyCols(r#constraints);
            diffColumns(r#name, Dialect.Sqlite, "SQLite", sqliteTypeCompatible, List.reverse(r#columns), pkSet, liveMap)
        }
    }

    def verifyPostgresTable(table: TableDef): Result[List[String], Unit] \ {Db, DbError} = {
        let TableDef.TableDef(r) = table;
        let rows = match splitSchemaQualified(r#name) {
            case (Some(sch), tbl) =>
                Db.queryRows(
                    "SELECT column_name, data_type, udt_name, is_nullable " +
                    "FROM information_schema.columns " +
                    "WHERE LOWER(table_schema) = LOWER(?) AND LOWER(table_name) = LOWER(?)",
                    SqlValue.text(sch) :: SqlValue.text(tbl) :: Nil
                )
            case (None, tbl) =>
                Db.queryRows(
                    "SELECT column_name, data_type, udt_name, is_nullable " +
                    "FROM information_schema.columns " +
                    "WHERE table_schema = current_schema() AND LOWER(table_name) = LOWER(?)",
                    SqlValue.text(tbl) :: Nil
                )
        };
        if (List.isEmpty(rows))
            Err("Table '${r#name}': missing in PostgreSQL schema" :: Nil)
        else {
            let liveMap = List.foldLeft((acc, row) -> {
                let colName = Option.getWithDefault("", Row.getString("column_name", row));
                let dataType = Option.getWithDefault("", Row.getString("data_type", row));
                let udtName = Option.getWithDefault("", Row.getString("udt_name", row));
                let notNull = String.toUpperCase(Option.getWithDefault("YES", Row.getString("is_nullable", row))) == "NO";
                if (String.isEmpty(colName)) acc
                else Map.insert(String.toLowerCase(colName), (dataType, "${String.toUpperCase(dataType)} (${String.toUpperCase(udtName)})", notNull), acc)
            }, Map.empty(), rows);
            let pkSet = tablePrimaryKeyCols(r#constraints);
            diffColumns(r#name, Dialect.Postgres, "PostgreSQL", postgresTypeCompatible, List.reverse(r#columns), pkSet, liveMap)
        }
    }

    def sqliteTypeCompatible(expected: SqlType, actualRaw: String): Bool = {
        let upper = String.toUpperCase(String.trim(actualRaw));
        let textLike = String.contains({substr = "TEXT"}, upper) or String.contains({substr = "CHAR"}, upper) or String.contains({substr = "CLOB"}, upper);
        match expected {
            case SqlType.Custom(_)     => true
            case SqlType.Int           => String.contains({substr = "INT"}, upper)
            case SqlType.BigInt        => String.contains({substr = "INT"}, upper)
            case SqlType.Boolean       => String.contains({substr = "INT"}, upper) or String.contains({substr = "BOOL"}, upper)
            case SqlType.Float         => String.contains({substr = "REAL"}, upper) or String.contains({substr = "FLOA"}, upper) or String.contains({substr = "DOUB"}, upper) or String.contains({substr = "NUM"}, upper) or String.contains({substr = "DEC"}, upper)
            case SqlType.Numeric(_, _) => String.contains({substr = "REAL"}, upper) or String.contains({substr = "NUM"}, upper) or String.contains({substr = "DEC"}, upper) or String.contains({substr = "INT"}, upper)
            case SqlType.Blob          => String.contains({substr = "BLOB"}, upper) or String.isEmpty(upper)
            case SqlType.Text          => textLike
            case SqlType.Varchar(_)    => textLike
            case SqlType.Timestamp     => textLike or String.contains({substr = "DATE"}, upper) or String.contains({substr = "TIME"}, upper) or String.contains({substr = "INT"}, upper)
            case SqlType.TimestampTz   => textLike or String.contains({substr = "DATE"}, upper) or String.contains({substr = "TIME"}, upper) or String.contains({substr = "INT"}, upper)
            case SqlType.Date          => textLike or String.contains({substr = "DATE"}, upper)
            case SqlType.Uuid          => textLike or String.contains({substr = "UUID"}, upper)
            case SqlType.Json          => textLike or String.contains({substr = "JSON"}, upper)
            case SqlType.Jsonb         => textLike or String.contains({substr = "JSON"}, upper)
        }
    }

    def postgresTypeCompatible(expected: SqlType, upperCombined: String): Bool = match expected {
        case SqlType.Custom(_)     => true
        case SqlType.Int           => String.contains({substr = "INT4"}, upperCombined) or String.contains({substr = "INTEGER"}, upperCombined) or String.contains({substr = "INT2"}, upperCombined)
        case SqlType.BigInt        => String.contains({substr = "INT8"}, upperCombined) or String.contains({substr = "BIGINT"}, upperCombined)
        case SqlType.Float         => String.contains({substr = "FLOAT"}, upperCombined) or String.contains({substr = "DOUBLE"}, upperCombined) or String.contains({substr = "REAL"}, upperCombined)
        case SqlType.Numeric(_, _) => String.contains({substr = "NUMERIC"}, upperCombined) or String.contains({substr = "DECIMAL"}, upperCombined)
        case SqlType.Text          => String.contains({substr = "TEXT"}, upperCombined) or String.contains({substr = "CHAR"}, upperCombined)
        case SqlType.Varchar(_)    => String.contains({substr = "CHAR"}, upperCombined) or String.contains({substr = "TEXT"}, upperCombined)
        case SqlType.Boolean       => String.contains({substr = "BOOL"}, upperCombined)
        case SqlType.Blob          => String.contains({substr = "BYTEA"}, upperCombined)
        case SqlType.Timestamp     => String.contains({substr = "TIMESTAMP"}, upperCombined) and not String.contains({substr = "WITH TIME ZONE"}, upperCombined) and not String.contains({substr = "TIMESTAMPTZ"}, upperCombined)
        case SqlType.TimestampTz   => String.contains({substr = "TIMESTAMPTZ"}, upperCombined) or String.contains({substr = "WITH TIME ZONE"}, upperCombined)
        case SqlType.Date          => String.contains({substr = "DATE"}, upperCombined)
        case SqlType.Uuid          => String.contains({substr = "UUID"}, upperCombined)
        case SqlType.Json          => String.contains({substr = "JSON"}, upperCombined) and not String.contains({substr = "JSONB"}, upperCombined)
        case SqlType.Jsonb         => String.contains({substr = "JSONB"}, upperCombined)
    }

}
