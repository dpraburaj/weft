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
    use Weft.Sql.Schema.DiffOp
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.SafetyLevel
    use Weft.Sql.Schema.SchemaDiff
    use Weft.Sql.Schema.SchemaLint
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

    // =========================================================================
    // Declarative Schema Diffing, Zero-Downtime Lints & Migration Synthesis
    // =========================================================================

    ///
    /// Deployment risk classification for a detected schema migration hazard.
    ///
    pub enum SafetyLevel with Eq {
        case Safe
        case Warning
        case Unsafe
    }

    instance ToString[SafetyLevel] {
        pub def toString(lvl: SafetyLevel): String = match lvl {
            case SafetyLevel.Safe    => "SAFE"
            case SafetyLevel.Warning => "WARN"
            case SafetyLevel.Unsafe  => "UNSAFE"
        }
    }

    ///
    /// Actionable zero-downtime / operational safety lint attached to a `SchemaDiff`.
    ///
    pub enum SchemaLint {
        case SchemaLint({
            level   = SafetyLevel,
            code    = String,
            table   = String,
            message = String
        })
    }

    instance Eq[SchemaLint] {
        pub def eq(a: SchemaLint, b: SchemaLint): Bool =
            let SchemaLint.SchemaLint(x) = a;
            let SchemaLint.SchemaLint(y) = b;
            x#level == y#level and x#code == y#code and x#table == y#table and x#message == y#message
    }

    instance ToString[SchemaLint] {
        pub def toString(l: SchemaLint): String =
            let SchemaLint.SchemaLint(r) = l;
            "[${r#level}] ${r#code} (${r#table}): ${r#message}"
    }

    pub def lintLevel(l: SchemaLint): SafetyLevel = let SchemaLint.SchemaLint(r) = l; r#level
    pub def lintCode(l: SchemaLint): String       = let SchemaLint.SchemaLint(r) = l; r#code
    pub def lintTable(l: SchemaLint): String      = let SchemaLint.SchemaLint(r) = l; r#table
    pub def lintMessage(l: SchemaLint): String    = let SchemaLint.SchemaLint(r) = l; r#message

    ///
    /// Individual structural change computed between declared `TableDef`/`IndexDef`s
    /// and a live SQLite or PostgreSQL database.
    ///
    pub enum DiffOp {
        case CreateTable(TableDef)
        case DropTable(String)
        case AddColumn(String, ColumnDef)
        case DropColumn(String, String)
        case AlterColumnType(String, String, SqlType, String)
        case AlterColumnNullability(String, String, Bool)
        case CreateIndex(IndexDef)
        case DropIndex(String, String)
    }

    instance ToString[DiffOp] {
        pub def toString(op: DiffOp): String = match op {
            case DiffOp.CreateTable(td) =>
                "CREATE TABLE ${tableName(td)}"
            case DiffOp.DropTable(tbl) =>
                "DROP TABLE ${tbl}"
            case DiffOp.AddColumn(tbl, cd) =>
                let ColumnDef.ColumnDef(c) = cd;
                "ADD COLUMN ${tbl}.${c#name}"
            case DiffOp.DropColumn(tbl, colName) =>
                "DROP COLUMN ${tbl}.${colName}"
            case DiffOp.AlterColumnType(tbl, colName, targetType, curRaw) =>
                "ALTER COLUMN TYPE ${tbl}.${colName} (${curRaw} -> ${Dialect.renderType(Dialect.Postgres, targetType)})"
            case DiffOp.AlterColumnNullability(tbl, colName, targetNotNull) =>
                let mode = if (targetNotNull) "SET NOT NULL" else "DROP NOT NULL";
                "ALTER COLUMN ${tbl}.${colName} ${mode}"
            case DiffOp.CreateIndex(idx) =>
                "CREATE INDEX ${indexName(idx)}"
            case DiffOp.DropIndex(tbl, idxName) =>
                "DROP INDEX ${idxName} ON ${tbl}"
        }
    }

    ///
    /// Full result of diffing declared schema objects against a target database.
    ///
    pub enum SchemaDiff {
        case SchemaDiff({
            dialect = Dialect,
            ops     = List[DiffOp],
            lints   = List[SchemaLint]
        })
    }

    pub def diffDialect(d: SchemaDiff): Dialect         = let SchemaDiff.SchemaDiff(r) = d; r#dialect
    pub def diffOps(d: SchemaDiff): List[DiffOp]        = let SchemaDiff.SchemaDiff(r) = d; r#ops
    pub def diffLints(d: SchemaDiff): List[SchemaLint]  = let SchemaDiff.SchemaDiff(r) = d; r#lints
    pub def diffIsEmpty(d: SchemaDiff): Bool            = List.isEmpty(diffOps(d))
    pub def diffHasUnsafe(d: SchemaDiff): Bool          = List.exists(l -> lintLevel(l) == SafetyLevel.Unsafe, diffLints(d))
    pub def diffHasWarnings(d: SchemaDiff): Bool        = List.exists(l -> lintLevel(l) != SafetyLevel.Safe, diffLints(d))

    ///
    /// Introspects the active live database (`Db.dialect()`) and computes a deterministic
    /// `SchemaDiff` (operations + zero-downtime safety lints) between `tables`/`indexes`
    /// and the current database state, ignoring `sqlite_*`, `_weft_*`, and `ignoreTables`.
    ///
    pub def diff(
        tables: List[TableDef],
        indexes: List[IndexDef],
        ignoreTables: List[String]
    ): SchemaDiff \ {Db, DbError} = {
        let d = Db.dialect();
        let liveTables = introspectLiveTables(d);
        let liveIndexes = introspectLiveIndexes(d, Map.keysOf(liveTables) |> Set.toList);
        diffPure(d, tables, indexes, liveTables, liveIndexes, ignoreTables)
    }

    ///
    /// Convenience wrapper accepting `(TableDef, List[IndexDef])` pairs (e.g. from `TableCodec.toTableSpec`).
    ///
    pub def diffSpecs(
        specs: List[(TableDef, List[IndexDef])],
        ignoreTables: List[String]
    ): SchemaDiff \ {Db, DbError} = {
        let tables = List.map(fst, specs);
        let indexes = List.flatMap(snd, specs);
        diff(tables, indexes, ignoreTables)
    }

    ///
    /// Diffs `tables` (with no separate `IndexDef` list) against the active live database.
    ///
    pub def diffTables(
        tables: List[TableDef],
        ignoreTables: List[String]
    ): SchemaDiff \ {Db, DbError} =
        diff(tables, Nil, ignoreTables)

    ///
    /// Pure diff engine operating on introspected live metadata maps:
    /// - `liveTables`: `lowercase(tableName) -> (canonicalName, Map[lowercase(col), (displayType, matchType, notNull)])`
    /// - `liveIndexes`: `lowercase(tableName) -> List[indexName]`
    ///
    pub def diffPure(
        dialect: Dialect,
        tables: List[TableDef],
        indexes: List[IndexDef],
        liveTables: Map[String, (String, Map[String, (String, String, Bool)])],
        liveIndexes: Map[String, List[String]],
        ignoreTables: List[String]
    ): SchemaDiff = {
        let typeCompat = match dialect {
            case Dialect.Postgres => postgresTypeCompatible
            case _                => sqliteTypeCompatible
        };
        let ignoredSet = ignoreTables |> List.map(String.toLowerCase) |> List.toSet;
        let declaredBareSet = tables |> List.map(declaredTableBareName) |> List.toSet;

        // 1. Missing tables (CreateTable) & existing table column diffs
        let missingTablesRev = List.foldLeft((acc, td) -> {
            let bare = declaredTableBareName(td);
            match Map.get(bare, liveTables) {
                case None    => td :: acc
                case Some(_) => acc
            }
        }, Nil, tables);
        let createTableOps = orderTablesByDependencies(List.reverse(missingTablesRev))
            |> List.map(td -> DiffOp.CreateTable(td));

        let alterColOps = tables |> List.flatMap(td -> {
            let TableDef.TableDef(tr) = td;
            let bare = declaredTableBareName(td);
            match Map.get(bare, liveTables) {
                case None => Nil
                case Some((_, liveColMap)) =>
                    let orderedCols = List.reverse(tr#columns);
                    let pkSet = tablePrimaryKeyCols(tr#constraints);
                    let declaredColSet = orderedCols |> List.map(cd -> {
                        let ColumnDef.ColumnDef(c) = cd;
                        String.toLowerCase(c#name)
                    }) |> List.toSet;

                    let addAndAlter = orderedCols |> List.flatMap(cd -> {
                        let ColumnDef.ColumnDef(c) = cd;
                        let colLow = String.toLowerCase(c#name);
                        match Map.get(colLow, liveColMap) {
                            case None =>
                                DiffOp.AddColumn(tr#name, cd) :: Nil
                            case Some((displayType, matchType, liveNotNull)) =>
                                let typeOp =
                                    if (typeCompat(c#sqlType, matchType)) Nil
                                    else DiffOp.AlterColumnType(tr#name, c#name, c#sqlType, displayType) :: Nil;
                                let expectedNonNull = c#isNotNull or c#isPrimaryKey or Set.memberOf(colLow, pkSet);
                                let nullOp =
                                    if (expectedNonNull == liveNotNull) Nil
                                    else DiffOp.AlterColumnNullability(tr#name, c#name, expectedNonNull) :: Nil;
                                List.append(typeOp, nullOp)
                        }
                    });

                    let dropCols = Map.keysOf(liveColMap)
                        |> Set.toList
                        |> List.sort
                        |> List.filter(colLow -> not Set.memberOf(colLow, declaredColSet))
                        |> List.map(colLow -> DiffOp.DropColumn(tr#name, colLow));

                    List.append(addAndAlter, dropCols)
            }
        });

        // 2. Index diffs (CreateIndex for missing declared indexes, DropIndex for extra live indexes)
        let declaredIdxNames = indexes |> List.map(idx -> String.toLowerCase(indexName(idx))) |> List.toSet;
        let allLiveIdxSet = Map.valuesOf(liveIndexes)
            |> List.flatten
            |> List.map(String.toLowerCase)
            |> List.toSet;

        let createIndexOps = indexes
            |> List.filter(idx -> not Set.memberOf(String.toLowerCase(indexName(idx)), allLiveIdxSet))
            |> List.map(idx -> DiffOp.CreateIndex(idx));

        let dropIndexOps = Map.toList(liveIndexes)
            |> List.sortBy(fst)
            |> List.flatMap(match (tblLow, idxNames) ->
                if (Set.memberOf(tblLow, ignoredSet) or not Set.memberOf(tblLow, declaredBareSet))
                    Nil
                else
                    idxNames
                        |> List.sort
                        |> List.filter(n -> not Set.memberOf(String.toLowerCase(n), declaredIdxNames))
                        |> List.map(n -> DiffOp.DropIndex(tblLow, n))
            );

        // 3. Extra live tables not in declared tables or ignoreTables -> DropTable
        let dropTableOps = Map.toList(liveTables)
            |> List.sortBy(fst)
            |> List.filterMap(match (tblLow, (canonName, _)) ->
                if (Set.memberOf(tblLow, declaredBareSet) or Set.memberOf(tblLow, ignoredSet))
                    None
                else
                    Some(DiffOp.DropTable(canonName))
            );

        let ops = List.flatten(
            createTableOps ::
            alterColOps ::
            createIndexOps ::
            dropIndexOps ::
            dropTableOps ::
            Nil
        );
        let lints = lintDiffOps(dialect, tables, indexes, ops);
        SchemaDiff.SchemaDiff({ dialect = dialect, ops = ops, lints = lints })
    }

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

    def lintDiffOps(
        dialect: Dialect,
        tables: List[TableDef],
        indexes: List[IndexDef],
        ops: List[DiffOp]
    ): List[SchemaLint] = {
        let idxLeadingMap = List.foldLeft((acc, idx) -> {
            let IndexDef.IndexDef(ir) = idx;
            let tblLow = String.toLowerCase(ir#table);
            match ir#columns {
                case firstCol :: _ =>
                    let prev = Map.getWithDefault(tblLow, Set.empty(), acc);
                    Map.insert(tblLow, Set.insert(String.toLowerCase(firstCol), prev), acc)
                case Nil => acc
            }
        }, Map.empty(), indexes);

        let tableIndexedMap = List.foldLeft((acc, td) -> {
            let TableDef.TableDef(tr) = td;
            let tblLow = declaredTableBareName(td);
            let prev = Map.getWithDefault(tblLow, Set.empty(), acc);
            let fromCols = List.foldLeft((s, cd) -> {
                let ColumnDef.ColumnDef(c) = cd;
                if (c#isPrimaryKey or c#isUnique) Set.insert(String.toLowerCase(c#name), s) else s
            }, prev, tr#columns);
            let fromCons = List.foldLeft((s, con) -> match con {
                case TableConstraint.PrimaryKey(firstCol :: _) => Set.insert(String.toLowerCase(firstCol), s)
                case TableConstraint.Unique(_, firstCol :: _)  => Set.insert(String.toLowerCase(firstCol), s)
                case _                                         => s
            }, fromCols, tr#constraints);
            Map.insert(tblLow, fromCons, acc)
        }, idxLeadingMap, tables);

        let isIndexed = (tblName: String, colName: String) -> {
            let (_, bare) = splitSchemaQualified(tblName);
            let tblLow = String.toLowerCase(bare);
            let colLow = String.toLowerCase(colName);
            Set.memberOf(colLow, Map.getWithDefault(tblLow, Set.empty(), tableIndexedMap))
        };

        ops |> List.flatMap(op -> match op {
            case DiffOp.CreateTable(td) =>
                let TableDef.TableDef(tr) = td;
                let colFkLints = List.reverse(tr#columns) |> List.filterMap(cd -> {
                    let ColumnDef.ColumnDef(c) = cd;
                    match c#foreignKey {
                        case Some((refTbl, refCol, _, _)) if not isIndexed(tr#name, c#name) =>
                            Some(SchemaLint.SchemaLint({
                                level   = SafetyLevel.Warning,
                                code    = "UNINDEXED_FOREIGN_KEY",
                                table   = tr#name,
                                message = "Foreign key column '${c#name}' (-> ${refTbl}.${refCol}) has no index; add TableCodec.withIndex(\"idx_${tr#name}_${c#name}\", \"${c#name}\" :: Nil) to avoid parent-delete table scans."
                            }))
                        case _ => None
                    }
                });
                let conFkLints = List.reverse(tr#constraints) |> List.filterMap(con -> match con {
                    case TableConstraint.ForeignKey(_, firstCol :: _, refTbl, _, _, _) if not isIndexed(tr#name, firstCol) =>
                        Some(SchemaLint.SchemaLint({
                            level   = SafetyLevel.Warning,
                            code    = "UNINDEXED_FOREIGN_KEY",
                            table   = tr#name,
                            message = "Table foreign key leading column '${firstCol}' (-> ${refTbl}) has no covering index."
                        }))
                    case _ => None
                });
                List.append(colFkLints, conFkLints)

            case DiffOp.AddColumn(tbl, cd) =>
                let ColumnDef.ColumnDef(c) = cd;
                let notNullLint =
                    if (c#isNotNull and Option.isEmpty(c#defaultSql))
                        SchemaLint.SchemaLint({
                            level   = SafetyLevel.Unsafe,
                            code    = "ADD_NOT_NULL_NO_DEFAULT",
                            table   = tbl,
                            message = "Adding NOT NULL column '${c#name}' without a DEFAULT fails on non-empty tables and breaks rolling deploys; add nullable or provide Schema.defaultVal(...), backfill, then tighten."
                        }) :: Nil
                    else Nil;
                let fkLint = match c#foreignKey {
                    case Some((refTbl, refCol, _, _)) if not isIndexed(tbl, c#name) =>
                        SchemaLint.SchemaLint({
                            level   = SafetyLevel.Warning,
                            code    = "UNINDEXED_FOREIGN_KEY",
                            table   = tbl,
                            message = "Added foreign key column '${c#name}' (-> ${refTbl}.${refCol}) has no covering index."
                        }) :: Nil
                    case _ => Nil
                };
                List.append(notNullLint, fkLint)

            case DiffOp.DropTable(tbl) =>
                SchemaLint.SchemaLint({
                    level   = SafetyLevel.Unsafe,
                    code    = "DROP_TABLE_DESTRUCTIVE",
                    table   = tbl,
                    message = "Dropping table '${tbl}' permanently destroys data and breaks running application pods that still query it."
                }) :: Nil

            case DiffOp.DropColumn(tbl, colName) =>
                SchemaLint.SchemaLint({
                    level   = SafetyLevel.Warning,
                    code    = "DROP_COLUMN_DESTRUCTIVE",
                    table   = tbl,
                    message = "Dropping column '${tbl}.${colName}' deletes data and breaks older app instances during zero-downtime rollouts; stop reading it in a prior release first."
                }) :: Nil

            case DiffOp.AlterColumnType(tbl, colName, targetType, curRaw) =>
                let targetRendered = Dialect.renderType(dialect, targetType);
                let note = if (dialect == Dialect.Postgres)
                    "requires an ACCESS EXCLUSIVE table rewrite lock in PostgreSQL"
                else
                    "requires recreating the table in SQLite";
                SchemaLint.SchemaLint({
                    level   = SafetyLevel.Warning,
                    code    = "ALTER_COLUMN_TYPE_LOCK",
                    table   = tbl,
                    message = "Changing '${tbl}.${colName}' from '${curRaw}' to '${targetRendered}' ${note}; prefer expand-and-contract for large tables."
                }) :: Nil

            case DiffOp.AlterColumnNullability(tbl, colName, true) =>
                SchemaLint.SchemaLint({
                    level   = SafetyLevel.Warning,
                    code    = "SET_NOT_NULL_LOCK",
                    table   = tbl,
                    message = "Tightening '${tbl}.${colName}' to NOT NULL fails if NULL rows exist and scans the table; backfill NULLs first."
                }) :: Nil

            case _ => Nil
        })
    }

    // --- Live Introspection Helpers for Schema.diff ---

    def introspectLiveTables(dialect: Dialect): Map[String, (String, Map[String, (String, String, Bool)])] \ {Db, DbError} =
        match dialect {
            case Dialect.Postgres =>
                let tblNames = Db.queryRows(
                    "SELECT table_name AS name FROM information_schema.tables " +
                    "WHERE table_schema = current_schema() AND table_type = 'BASE TABLE' " +
                    "AND table_name NOT LIKE '\\_weft\\_%' ESCAPE '\\' ORDER BY table_name",
                    Nil
                ) |> List.map(Row.requireString("name"));
                List.foldLeft((acc, tbl) -> {
                    let rows = Db.queryRows(
                        "SELECT column_name, data_type, udt_name, is_nullable " +
                        "FROM information_schema.columns " +
                        "WHERE table_schema = current_schema() AND LOWER(table_name) = LOWER(?)",
                        SqlValue.text(tbl) :: Nil
                    );
                    let colMap = List.foldLeft((cm, row) -> {
                        let colName = Option.getWithDefault("", Row.getString("column_name", row));
                        let dataType = Option.getWithDefault("", Row.getString("data_type", row));
                        let udtName = Option.getWithDefault("", Row.getString("udt_name", row));
                        let notNull = String.toUpperCase(Option.getWithDefault("YES", Row.getString("is_nullable", row))) == "NO";
                        if (String.isEmpty(colName)) cm
                        else Map.insert(String.toLowerCase(colName), (dataType, "${String.toUpperCase(dataType)} (${String.toUpperCase(udtName)})", notNull), cm)
                    }, Map.empty(), rows);
                    Map.insert(String.toLowerCase(tbl), (tbl, colMap), acc)
                }, Map.empty(), tblNames)
            case _ =>
                let tblNames = Db.queryRows(
                    "SELECT name FROM sqlite_master WHERE type = 'table' " +
                    "AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' AND name NOT LIKE '\\_weft\\_%' ESCAPE '\\' ORDER BY name",
                    Nil
                ) |> List.map(Row.requireString("name"));
                List.foldLeft((acc, tbl) -> {
                    let pragmaRows = Db.querySql("PRAGMA table_info(${Dialect.quoteIdent(tbl)})");
                    let colMap = List.foldLeft((cm, row) -> {
                        let colName = Option.getWithDefault("", Row.getString("name", row));
                        let rawType = Option.getWithDefault("", Row.getString("type", row));
                        let notNull = Option.getWithDefault(0, Row.getInt("notnull", row)) != 0;
                        let isPk = Option.getWithDefault(0, Row.getInt("pk", row)) > 0;
                        if (String.isEmpty(colName)) cm
                        else Map.insert(String.toLowerCase(colName), (rawType, rawType, notNull or isPk), cm)
                    }, Map.empty(), pragmaRows);
                    Map.insert(String.toLowerCase(tbl), (tbl, colMap), acc)
                }, Map.empty(), tblNames)
        }

    def introspectLiveIndexes(dialect: Dialect, tableNamesLow: List[String]): Map[String, List[String]] \ {Db, DbError} =
        match dialect {
            case Dialect.Postgres =>
                let rows = Db.queryRows(
                    "SELECT LOWER(i.tablename) AS tbl, i.indexname AS name " +
                    "FROM pg_indexes i " +
                    "WHERE i.schemaname = current_schema() " +
                    "AND i.tablename NOT LIKE '\\_weft\\_%' ESCAPE '\\' " +
                    "AND NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conname = i.indexname) " +
                    "ORDER BY i.tablename, i.indexname",
                    Nil
                );
                List.foldLeft((acc, row) -> {
                    let tbl = Row.requireString("tbl", row);
                    let nm = Row.requireString("name", row);
                    let prev = Map.getWithDefault(tbl, Nil, acc);
                    Map.insert(tbl, List.append(prev, nm :: Nil), acc)
                }, Map.empty(), rows)
            case _ =>
                List.foldLeft((acc, tblLow) -> {
                    let rows = Db.querySql("PRAGMA index_list(${Dialect.quoteIdent(tblLow)})");
                    let names = rows |> List.filterMap(row -> {
                        let nm = Option.getWithDefault("", Row.getString("name", row));
                        let origin = Option.getWithDefault("", Row.getString("origin", row));
                        if (origin == "c" and not String.isEmpty(nm) and not String.startsWith({prefix = "sqlite_"}, nm))
                            Some(nm)
                        else None
                    });
                    if (List.isEmpty(names)) acc else Map.insert(tblLow, names, acc)
                }, Map.empty(), tableNamesLow)
        }

    // --- Diff Rendering & Reversible Migration Synthesis ---

    ///
    /// Renders forward (`UP`) SQL statements for `diff` in `diffDialect(diff)`.
    ///
    pub def renderDiffUpSql(d: SchemaDiff): List[String] = {
        let dialect = diffDialect(d);
        diffOps(d) |> List.map(op -> match op {
            case DiffOp.CreateTable(td) =>
                renderCreateTable(dialect, td)
            case DiffOp.DropTable(tbl) =>
                renderDropTable(true, tbl)
            case DiffOp.AddColumn(tbl, cd) =>
                "ALTER TABLE ${tbl} ADD COLUMN ${renderColumnDef(dialect, cd)}"
            case DiffOp.DropColumn(tbl, colName) =>
                "ALTER TABLE ${tbl} DROP COLUMN ${colName}"
            case DiffOp.AlterColumnType(tbl, colName, targetType, curRaw) =>
                let rendered = Dialect.renderType(dialect, targetType);
                match dialect {
                    case Dialect.Postgres =>
                        "ALTER TABLE ${tbl} ALTER COLUMN ${colName} TYPE ${rendered}"
                    case _ =>
                        "-- MANUAL SQLITE MIGRATION REQUIRED: alter ${tbl}.${colName} (${curRaw} -> ${rendered}) via table rebuild"
                }
            case DiffOp.AlterColumnNullability(tbl, colName, targetNotNull) =>
                let action = if (targetNotNull) "SET NOT NULL" else "DROP NOT NULL";
                match dialect {
                    case Dialect.Postgres =>
                        "ALTER TABLE ${tbl} ALTER COLUMN ${colName} ${action}"
                    case _ =>
                        "-- MANUAL SQLITE MIGRATION REQUIRED: ${tbl}.${colName} ${action} via table rebuild"
                }
            case DiffOp.CreateIndex(idx) =>
                renderCreateIndex(dialect, idx)
            case DiffOp.DropIndex(_, idxName) =>
                renderDropIndex(true, idxName)
        })
    }

    ///
    /// Renders best-effort rollback (`DOWN`) SQL statements in reverse order for `diff`.
    ///
    pub def renderDiffDownSql(d: SchemaDiff): List[String] = {
        let dialect = diffDialect(d);
        List.reverse(diffOps(d)) |> List.map(op -> match op {
            case DiffOp.CreateTable(td) =>
                renderDropTable(true, tableName(td))
            case DiffOp.DropTable(tbl) =>
                "-- IRREVERSIBLE: recreate dropped table '${tbl}' manually"
            case DiffOp.AddColumn(tbl, cd) =>
                let ColumnDef.ColumnDef(c) = cd;
                "ALTER TABLE ${tbl} DROP COLUMN ${c#name}"
            case DiffOp.DropColumn(tbl, colName) =>
                "-- IRREVERSIBLE: restore dropped column '${tbl}.${colName}' manually"
            case DiffOp.AlterColumnType(tbl, colName, _, curRaw) =>
                match dialect {
                    case Dialect.Postgres =>
                        "ALTER TABLE ${tbl} ALTER COLUMN ${colName} TYPE ${curRaw}"
                    case _ =>
                        "-- MANUAL SQLITE ROLLBACK REQUIRED: restore ${tbl}.${colName} to ${curRaw}"
                }
            case DiffOp.AlterColumnNullability(tbl, colName, targetNotNull) =>
                let reverseAction = if (targetNotNull) "DROP NOT NULL" else "SET NOT NULL";
                match dialect {
                    case Dialect.Postgres =>
                        "ALTER TABLE ${tbl} ALTER COLUMN ${colName} ${reverseAction}"
                    case _ =>
                        "-- MANUAL SQLITE ROLLBACK REQUIRED: ${tbl}.${colName} ${reverseAction} via table rebuild"
                }
            case DiffOp.CreateIndex(idx) =>
                renderDropIndex(true, indexName(idx))
            case DiffOp.DropIndex(tbl, idxName) =>
                "-- IRREVERSIBLE: recreate dropped index '${idxName}' on '${tbl}' manually"
        })
    }

    def joinSqlStatements(stmts: List[String]): String =
        stmts
            |> List.map(s ->
                if (String.startsWith({prefix = "--"}, String.trim(s))) s
                else "${s};"
            )
            |> String.intercalate("\n")

    ///
    /// Converts a `SchemaDiff` into an executable reversible `Weft.Migration`.
    ///
    pub def diffToMigration(version: Int32, migrationName: String, d: SchemaDiff): Migration = {
        let upSql = joinSqlStatements(renderDiffUpSql(d));
        let downSql = joinSqlStatements(renderDiffDownSql(d));
        Migration.makeReversible(version, migrationName, upSql, downSql)
    }

    def escapeFlixString(s: String): String =
        s
            |> String.replace({src = "\\"}, {dst = "\\\\"})
            |> String.replace({src = "\""}, {dst = "\\\""})
            |> String.replace({src = "$"}, {dst = "\\$"})

    def renderFlixSqlConcat(stmts: List[String]): String = {
        if (List.isEmpty(stmts))
            "\"\""
        else
            stmts
                |> List.map(s -> {
                    let terminated = if (String.startsWith({prefix = "--"}, String.trim(s))) "${s}\\n" else "${s};\\n";
                    "        \"${escapeFlixString(terminated)}\""
                })
                |> String.intercalate(" +\n")
    }

    ///
    /// Renders a ready-to-paste Flix `Migration.makeReversible(...)` snippet with zero-downtime
    /// safety lint annotations above the migration.
    ///
    pub def renderDiffMigrationFlix(version: Int32, migrationName: String, d: SchemaDiff): String = {
        let lintHeader = match diffLints(d) {
            case Nil => "// Schema safety lints: all operations SAFE\n"
            case ls  =>
                let lines = ls |> List.map(l -> "// ${l}") |> String.intercalate("\n");
                "// Schema safety lints (${List.length(ls)}):\n${lines}\n"
        };
        let upCode = renderFlixSqlConcat(renderDiffUpSql(d));
        let downCode = renderFlixSqlConcat(renderDiffDownSql(d));
        "${lintHeader}Migration.makeReversible(\n    ${version},\n    \"${escapeFlixString(migrationName)}\",\n${upCode},\n${downCode}\n)"
    }

    ///
    /// Formats a human-readable report summarizing every diff operation and safety lint.
    ///
    pub def formatDiffReport(d: SchemaDiff): String =
        if (diffIsEmpty(d))
            "Schema is up to date (0 pending changes)."
        else {
            let opLines = diffOps(d)
                |> List.map(op -> "  - ${op}")
                |> String.intercalate("\n");
            let lintSection = match diffLints(d) {
                case Nil => "\nSafety lints: none (all operations SAFE)."
                case ls  =>
                    let ll = ls |> List.map(l -> "  ! ${l}") |> String.intercalate("\n");
                    "\nSafety lints (${List.length(ls)}):\n${ll}"
            };
            "Schema diff (${List.length(diffOps(d))} operation(s)):\n${opLines}${lintSection}"
        }

}
