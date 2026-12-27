@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Write-Host is meant here: progress for the person watching. Results use the pipeline.
        'PSAvoidUsingWriteHost'
        # Internal functions that act on their own temporary files. Register-BackupTasks.ps1, which changes the system, supports -WhatIf.
        'PSUseShouldProcessForStateChangingFunctions'
        # The start blocks take their values as parameters, which the rule does not see.
        'PSUseUsingScopeModifierInNewRunspaces'
        # Does not see parameters that are used in a nested script block.
        'PSReviewUnusedParameter'
    )
}
