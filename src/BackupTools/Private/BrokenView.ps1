function Get-BrokenView($Config, [string]$Connection) {
    # Views on tables or columns that no longer exist. MySQL keeps them, but refuses to create them again.
    # It marks a view the same way when only its definer is missing. Such a view can be restored.
    return @(Invoke-Sql $Config $Connection @"
SELECT CONCAT_WS('|::|', v.table_schema, v.table_name, v.definer, v.view_definition) FROM information_schema.views v JOIN information_schema.tables t USING (table_schema, table_name)
WHERE t.table_schema NOT IN ($($script:SystemSchemas)) AND t.table_comment LIKE '%references invalid table%'
  AND (v.definer IN (SELECT CONCAT(user, '@', host) FROM mysql.user)
    OR EXISTS (SELECT 1 FROM information_schema.view_table_usage u LEFT JOIN information_schema.tables x ON x.table_schema = u.table_schema AND x.table_name = u.table_name
               WHERE u.view_schema = v.table_schema AND u.view_name = v.table_name AND x.table_name IS NULL))
"@ | ForEach-Object {
        $schema, $name, $definer, $definition = $_ -split '\|::\|', 4 | ForEach-Object { ConvertFrom-BatchText $_ }
        [pscustomobject]@{ Name = "$schema.$name"; Quoted = "$(Format-Name $schema).$(Format-Name $name)"; Definer = $definer; Definition = $definition }
    })
}
