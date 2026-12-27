function Get-Inventory($Config, [string]$Connection) {
    # Definitions are hashed, so a changed procedure or view is noticed as well.
    $s = $script:SystemSchemas
    $a = $script:SystemAccounts
    $global = ('Select Insert Update Delete Create Drop Reload Shutdown Process File Grant References Index Alter Show_db Super Create_tmp_table Lock_tables Execute Repl_slave Repl_client Create_view Show_view Create_routine Alter_routine Create_user Event Trigger Create_tablespace Create_role Drop_role' -split ' ' | ForEach-Object { "${_}_priv" }) -join ', '
    $schema = ('Select Insert Update Delete Create Drop Grant References Index Alter Create_tmp_table Lock_tables Create_view Show_view Create_routine Alter_routine Execute Event Trigger' -split ' ' | ForEach-Object { "${_}_priv" }) -join ', '
    return @(Invoke-Sql $Config $Connection @"
SET SESSION group_concat_max_len = 1000000;
SELECT CONCAT('view ', table_schema, '.', table_name, ' ', MD5(view_definition)) FROM information_schema.views WHERE table_schema NOT IN ($s)
UNION ALL SELECT CONCAT(LOWER(routine_type), ' ', routine_schema, '.', routine_name, ' ', MD5(routine_definition), ' ', definer) FROM information_schema.routines WHERE routine_schema NOT IN ($s)
UNION ALL SELECT CONCAT('trigger ', trigger_schema, '.', trigger_name, ' ', MD5(action_statement), ' ', definer) FROM information_schema.triggers WHERE trigger_schema NOT IN ($s)
UNION ALL SELECT CONCAT('event ', event_schema, '.', event_name, ' ', MD5(event_definition), ' ', definer) FROM information_schema.events WHERE event_schema NOT IN ($s)
    AND NOT (on_completion = 'NOT PRESERVE' AND (event_type = 'ONE TIME' OR ends IS NOT NULL))  -- MySQL deletes these by itself when they expire
UNION ALL SELECT CONCAT('index ', table_schema, '.', table_name, '.', index_name, ' ', GROUP_CONCAT(COALESCE(column_name, expression) ORDER BY seq_in_index))
    FROM information_schema.statistics WHERE table_schema NOT IN ($s) GROUP BY table_schema, table_name, index_name
UNION ALL SELECT CONCAT('foreign key ', constraint_schema, '.', table_name, '.', constraint_name) FROM information_schema.referential_constraints WHERE constraint_schema NOT IN ($s)
UNION ALL SELECT CONCAT('account ', user, '@', host) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('columns ', table_schema, '.', table_name, ' ', MD5(GROUP_CONCAT(CONCAT_WS('|', column_name,
        REGEXP_REPLACE(column_type, '^((tiny|small|medium|big)?int|year)[(][0-9]+[)]', '`$1'),  -- a display width from an old version is not kept
        is_nullable, COALESCE(column_default, '-'), extra, COALESCE(collation_name, '-')) ORDER BY ordinal_position SEPARATOR ',')))
    FROM information_schema.columns JOIN information_schema.tables USING (table_schema, table_name)
    WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ($s) GROUP BY table_schema, table_name
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' login ', MD5(CONCAT_WS('|', plugin, authentication_string, account_locked))) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' global ', MD5(CONCAT_WS('|', $global, COALESCE(user_attributes->>'$.Restrictions', '-')))) FROM mysql.user WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' ', priv, ' ', with_grant_option) FROM mysql.global_grants WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' on ', db, ' ', MD5(CONCAT_WS('|', $schema))) FROM mysql.db WHERE user NOT IN ($a)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', p.db, '.', p.table_name, ' ', p.table_priv, ' ', p.column_priv) FROM mysql.tables_priv p
    JOIN information_schema.tables t ON t.table_schema = p.db AND t.table_name = p.table_name WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', p.db, '.', p.table_name, '.', p.column_name, ' ', p.column_priv) FROM mysql.columns_priv p
    JOIN information_schema.columns c ON c.table_schema = p.db AND c.table_name = p.table_name AND c.column_name = p.column_name WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', p.user, '@', p.host, ' on ', LOWER(p.routine_type), ' ', p.db, '.', p.routine_name, ' ', p.proc_priv) FROM mysql.procs_priv p
    JOIN information_schema.routines r ON r.routine_schema = p.db AND r.routine_name = p.routine_name AND r.routine_type = p.routine_type WHERE p.user NOT IN ($a) AND p.db NOT IN ($s)
UNION ALL SELECT CONCAT('grants ', to_user, '@', to_host, ' role ', from_user, '@', from_host, ' ', with_admin_option) FROM mysql.role_edges
UNION ALL SELECT CONCAT('grants ', user, '@', host, ' default role ', default_role_user, '@', default_role_host) FROM mysql.default_roles
ORDER BY 1
"@)
}

function Get-TextComparedTable($Config, [string]$Connection) {
    # Two types never survive a text dump byte for byte, with mysqldump or MySQL Shell, so
    # CHECKSUM TABLE cannot match and these tables are compared by the text of each value:
    #   FLOAT keeps only about six digits.
    #   JSON holds dates and decimals in a typed form that returns as a string or a double.
    $sql = @'
SELECT CONCAT_WS('|::|', table_schema, table_name, data_type, column_name, (table_schema, table_name) IN (SELECT table_schema, table_name FROM information_schema.statistics WHERE index_name = 'PRIMARY'))
FROM information_schema.columns JOIN information_schema.tables USING (table_schema, table_name)
WHERE table_type = 'BASE TABLE' AND table_schema NOT IN (SYSTEM_SCHEMAS)
  AND (table_schema, table_name) IN (SELECT table_schema, table_name FROM information_schema.columns WHERE data_type IN ('float', 'json'))
ORDER BY table_schema, table_name, ordinal_position
'@
    $tables = @{}
    foreach ($row in @(Invoke-Sql $Config $Connection $sql.Replace('SYSTEM_SCHEMAS', $script:SystemSchemas))) {
        $schema, $table, $type, $column, $keyed = $row -split '\|::\|' | ForEach-Object { ConvertFrom-BatchText $_ }
        $name = "$(Format-Name $schema).$(Format-Name $table)"
        if (-not $tables.ContainsKey($name)) { $tables[$name] = [pscustomobject]@{ Columns = @(); Values = @(); Sql = ''; HasKey = $keyed -eq '1' } }
        $quoted = Format-Name $column
        if ($type -eq 'float') { $tables[$name].Columns += $column }
        $tables[$name].Values += if ($type -in 'float', 'double', 'decimal') { "COALESCE(CAST($quoted AS CHAR), '-')" }
            # Reading the text back as JSON gives both sides the same types.
            elseif ($type -eq 'json') { "COALESCE(SHA2(CAST(CAST($quoted AS CHAR) AS JSON), 256), '-')" }
            else { "COALESCE(SHA2($quoted, 256), '-')" }
    }
    foreach ($name in $tables.Keys) {
        # Each row becomes a 60-bit number. Adding them does not depend on row order, and the sum is exact.
        $tables[$name].Sql = "SELECT COALESCE(SUM(CAST(CONV(LEFT(SHA2(CONCAT_WS(',', $($tables[$name].Values -join ', ')), 256), 15), 16, 10) AS UNSIGNED)), 0) FROM $name"
    }
    return $tables
}

function Get-Fingerprint {
    # Row counts and checksums of every table, all from one moment. With -AtPosition
    # it also returns the binary log position of that moment.
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Connection, [switch]$AtPosition)
    $listSql = "SELECT CONCAT(table_schema, CHAR(9), table_name) FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ($($script:SystemSchemas)) ORDER BY table_schema, table_name;"
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $list = @(Invoke-Sql $Config $Connection $listSql.Replace('CHAR(9)', "'|::|'"))
        $names = @($list | ForEach-Object { $parts = @($_ -split '\|::\|' | ForEach-Object { ConvertFrom-BatchText $_ }); "$(Format-Name $parts[0]).$(Format-Name $parts[1])" })
        $before = Get-Inventory $Config $Connection
        $sql = New-Object Text.StringBuilder
        if ($AtPosition) {
            $status = (Get-LogPosition $Config $Connection).Statement
            # A short global lock ties the snapshot to a position. Giving up after 30 s
            # stops one long query from making every writer wait behind this lock.
            $null = $sql.AppendLine("SET SESSION lock_wait_timeout = 30; FLUSH TABLES WITH READ LOCK; START TRANSACTION WITH CONSISTENT SNAPSHOT; $status; UNLOCK TABLES;")
        }
        $byText = Get-TextComparedTable $Config $Connection
        foreach ($name in $names) {
            $checksum = if ($byText.ContainsKey($name)) { $byText[$name].Sql } else { "CHECKSUM TABLE $name" }
            $null = $sql.AppendLine("$checksum; SELECT COUNT(*) FROM $name;")
        }
        $null = $sql.AppendLine('COMMIT;')
        $lines = @(Invoke-Sql $Config $Connection $sql.ToString())
        $offset = [int][bool]$AtPosition
        $inventory = Get-Inventory $Config $Connection
        $tables = @(for ($i = 0; $i -lt $names.Count; $i++) {
            [pscustomobject]@{ name = $names[$i]; checksum = $lines[$offset + 2 * $i].Split("`t")[-1]; rows = [long]$lines[$offset + 2 * $i + 1] }
        })
        $changed = Compare-Object $list @(Invoke-Sql $Config $Connection $listSql.Replace('CHAR(9)', "'|::|'")) -SyncWindow 0
        # The snapshot does not cover definitions and accounts. The same list before and after means it fits the snapshot.
        if (-not $changed) { $changed = Compare-Object $before $inventory }
        if (-not $changed -and -not ($tables | Where-Object checksum -EQ 'NULL')) {
            $position = if ($AtPosition) { $f = $lines[0].Split("`t"); [pscustomobject]@{ file = $f[0]; position = [long]$f[1] } }
            return [pscustomobject]@{ position = $position; tables = $tables; objects = $inventory }
        }
    }
    throw 'Tables, accounts or other definitions were being changed during three attempts to record checksums. Run the backup when no deployment is active.'
}

function Compare-Fingerprint($Expected, $Actual) {
    $problems = New-Object Collections.Generic.List[string]
    $found = @{}
    foreach ($table in @($Actual.tables)) { $found[$table.name] = $table }
    foreach ($table in @($Expected.tables)) {
        $other = $found[$table.name]
        if (-not $other) { $problems.Add("Table $($table.name) is missing"); continue }
        $found.Remove($table.name)
        if ([long]$table.rows -ne $other.rows) { $problems.Add("Table $($table.name) has $($other.rows) rows instead of $($table.rows)") }
        elseif ("$($table.checksum)" -ne "$($other.checksum)") { $problems.Add("Table $($table.name) has different contents") }
    }
    foreach ($name in $found.Keys) { $problems.Add("Table $name was not in the source") }
    $objects = @($Actual.objects)
    # Backups in the first format did not record columns and grants.
    if ($Expected.format -lt 2) { $objects = @($objects -notmatch '^(columns|grants) ') }
    foreach ($difference in @(Compare-Object @($Expected.objects) $objects)) {
        $text = if ($difference.SideIndicator -eq '<=') { 'Missing or different' } else { 'Unexpected' }
        $problems.Add("${text}: $($difference.InputObject)")
    }
    return @($problems)
}
