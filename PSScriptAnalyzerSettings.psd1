@{
    # Rules that report Error severity fail CI. Warnings are reported but do not fail the build yet.
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # The app writes coloured console output on purpose.
        'PSAvoidUsingWriteHost',
        # Function names follow the project's existing UK-English naming (Initialise-, Optimise-).
        'PSUseApprovedVerbs',
        # Internal helpers (New-, Set-, Update- on in-memory objects and controls) do not need -WhatIf.
        'PSUseShouldProcessForStateChangingFunctions',
        # Names such as Read-TTSSettings and Receive-TTSStateMessages read better in the plural.
        'PSUseSingularNouns'
    )
}
