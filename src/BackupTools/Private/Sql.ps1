function Format-Name([string]$Name) { return '`' + $Name.Replace('`', '``') + '`' }

function ConvertFrom-BatchText([string]$Text) {
    # mysql --batch writes a tab, newline or backslash inside a value as \t, \n or \\.
    return [regex]::Replace($Text, '\\(.)', { param($match)
        switch -CaseSensitive ($match.Groups[1].Value) { 't' { "`t" } 'n' { "`n" } '0' { "`0" } default { $_ } } })
}
