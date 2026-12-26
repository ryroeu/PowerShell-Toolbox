@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # The toolbox owns risk prompts. Direct functions deliberately run without simulation switches.
        'PSUseShouldProcessForStateChangingFunctions'
        'PSUseSupportsShouldProcess'
        # Terminal prompts and status lines are kept separate from structured results.
        'PSAvoidUsingWriteHost'
    )
}
