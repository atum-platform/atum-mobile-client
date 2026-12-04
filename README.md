# Atum Mobile — source-visible code

Atum-owned code is all rights reserved. No licence is granted beyond the
viewing and forking rights required by GitHub's terms for public repositories.
Inherited Hermes code remains MIT-licensed, including inherited portions of
modified files. Every other third-party licence and its notices are preserved.
See LICENSE, NOTICE, LICENSES/ and THIRD-PARTY.json. This is source-visible,
not an open-source licence.
This repository contains the published source for Atum Mobile.

Inspect the Swift package with `cd ios && swift package dump-package`;
resolve it with `swift package resolve`. The native app project is
`ios/AtumMobile.xcodeproj`. Signing and releases remain private.
See the [iOS disposable realm proof](docs/ports/ios-realm-proof.md) for the
separate development configuration used to check combined sign-in.

Deployment configuration must be supplied
by the integrator. No production configuration is provided by this tree.
