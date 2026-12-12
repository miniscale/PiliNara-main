# Lottery assistant release readiness

Status: not ready for a verified Windows/Android release.

The assistant includes room monitoring, conservative free-entry controls,
configuration migration, bounded records/logs, and notification bridge sources.
Model tests and static analysis do not establish that the complete application
runs correctly on either target platform.

## Remaining acceptance work

- Run the real Flutter page and HTTP suites with the project's locked dependencies.
  The latest local attempt stopped before loading tests because the cnativeapi
  native asset hook could not find a Windows x64 C compiler. Provide a complete
  MSVC C++ toolchain and Windows SDK; do not bypass the native hook.
- Validate Windows notification registration/unregistration, startup activation,
  actual notification submission and cleanup with the complete SDK. The Dart
  Windows notification route remains unsupported.
- Validate Android permissions, notification channels, MethodChannel round trips
  and device presentation with an Android device or emulator.
- Complete page coverage for account changes, imports and in-flight notification
  delivery. Added Widget test source has not yet passed runtime acceptance.
- Obtain authoritative eligibility, payment currency/debit and relationship
  continuity contracts before enabling currently rejected operations. Unknown
  evidence must not be treated as authorization.

## Repository scope

Retain application source, assets, tests, verification tools, dependency lockfiles,
license and upstream attribution. Exclude downloaded validation SDKs, caches,
build outputs, local runtime data, private environment/signing files and agent
session/coordination material. Local validation reports are retained on disk but
excluded from the repository. This file is the portable status summary.

Do not describe the project as fully adapted, verified for installation, or ready
for release until the remaining acceptance work is complete. The user explicitly
authorized repository creation and a first source push on 2026-12-12 despite the
remaining acceptance work. This repository is a development source snapshot,
not an installation package or a claim of platform readiness.
