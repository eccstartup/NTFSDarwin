// SPDX-License-Identifier: GPL-2.0-or-later
#include "AuthorizationBridge.h"

OSStatus ntfsdarwin_execute_authorized(AuthorizationRef authorization, const char *helper,
                                       char *const *arguments, FILE **output)
{
    // macOS still provides the C API for one-shot privileged execution.
    // The caller supplies the fixed helper from its own application bundle.
    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return AuthorizationExecuteWithPrivileges(authorization, helper, kAuthorizationFlagDefaults,
                                              arguments, output);
    #pragma clang diagnostic pop
}
