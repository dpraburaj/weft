pub mod Weft.Sql.Schema {
    use Weft.Db
    use Weft.DbError
    use Weft.Migration
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Schema.AlterTable
    use Weft.Sql.Schema.ColumnDef
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Schema.IndexDef
    use Weft.Sql.Schema.TableDef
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

    pub def references(refTable: String, refCol: String, c: ColumnDef): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ foreignKey = Some((refTable, refCol, None, None)) | r })
    }

    pub def referencesOnDelete(
        refTable: String,
        refCol: String,
        onDelete: ForeignKeyAction,
        c: ColumnDef
    ): ColumnDef = {
        let ColumnDef.ColumnDef(r) = c;
        ColumnDef.ColumnDef({ foreignKey = Some((refTable, refCol, Some(onDelete), None)) | r })
    }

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

    def renderColumnDef(dialect: Dialect, c: ColumnDef): String = {
        let ColumnDef.ColumnDef(r) = c;
        let baseType = match (dialect, r#sqlType, r#isPrimaryKey, r#autoIncrement) {
            case (Dialect.Sqlite, _, true, true) =>
                "INTEGER PRIMARY KEY AUTOINCREMENT"
            case (Dialect.Postgres, SqlType.BigInt, true, true) =>
                "BIGSERIAL PRIMARY KEY"
            case (Dialect.Postgres, SqlType.Int, true, true) =>
                "SERIAL PRIMARY KEY"
            case (Dialect.Postgres, _, true, true) =>
                "${Dialect.renderType(dialect, r#sqlType)} GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY"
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
                let delSql = match onDel {
                    case Some(a) => " ON DELETE ${a}"
                    case None    => ""
                };
                let updSql = match onUpd {
                    case Some(a) => " ON UPDATE ${a}"
                    case None    => ""
                };
                List.append(parts4, "REFERENCES ${refTbl} (${refCol})${delSql}${updSql}" :: Nil)
        };
        String.intercalate(" ", parts5)
    }

    def renderTableConstraint(tc: TableConstraint): String = match tc {
        case TableConstraint.PrimaryKey(cols) =>
            "PRIMARY KEY (${String.intercalate(", ", cols)})"
        case TableConstraint.Unique(nameOpt, cols) =>
            let pfx = match nameOpt {
                case Some(n) => "CONSTRAINT ${n} "
                case None    => ""
            };
            "${pfx}UNIQUE (${String.intercalate(", ", cols)})"
        case TableConstraint.Check(nameOpt, chSql) =>
            let pfx = match nameOpt {
                case Some(n) => "CONSTRAINT ${n} "
                case None    => ""
            };
            "${pfx}CHECK (${chSql})"
        case TableConstraint.ForeignKey(nameOpt, cols, refTbl, refCols, onDel, onUpd) =>
            let pfx = match nameOpt {
                case Some(n) => "CONSTRAINT ${n} "
                case None    => ""
            };
            let delSql = match onDel {
                case Some(a) => " ON DELETE ${a}"
                case None    => ""
            };
            let updSql = match onUpd {
                case Some(a) => " ON UPDATE ${a}"
                case None    => ""
            };
            "${pfx}FOREIGN KEY (${String.intercalate(", ", cols)}) REFERENCES ${refTbl} (${String.intercalate(", ", refCols)})${delSql}${updSql}"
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

    // --- Direct Execution & Reversible Migration Bridge ---

    pub def execCreateTable(dialect: Dialect, t: TableDef): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderCreateTable(dialect, t));
        ()
    }

    pub def execDropTable(ifExists: Bool, name: String): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderDropTable(ifExists, name));
        ()
    }

    pub def execCreateIndex(dialect: Dialect, idx: IndexDef): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderCreateIndex(dialect, idx));
        ()
    }

    pub def execDropIndex(ifExists: Bool, name: String): Unit \ {Db, DbError} = {
        let _ = Db.executeSql(renderDropIndex(ifExists, name));
        ()
    }

    pub def execAlterTable(dialect: Dialect, a: AlterTable): Unit \ {Db, DbError} =
        List.forEach(sql -> {
            let _ = Db.executeSql(sql);
            ()
        }, renderAlterTable(dialect, a))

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

}
