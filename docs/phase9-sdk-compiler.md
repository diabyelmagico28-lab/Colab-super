# Version-aware factory compiler repair (9-SDK.2)

The factory targets pinned Flutter 3.44.0 / Dart 3.12.0. The worker checks
the exact framework revision and selected SDK source hashes before execution.

A trusted, administrator-provisioned Linux worker can propose a compiler
migration without a model inference. `tools.flutter_verify_runner.propose_dart_fix`
uses a new temporary project, offline package cache, outer user/network/PID/mount
namespace and inner bubblewrap with no capabilities, no privileges and no external
network. It previews `dart fix --dry-run --code=undefined_getter`, then applies the
same diagnostic only to the writable scratch `lib/` directory. Tests, pubspec,
README and SDK are not writable. It emits a literal source patch and checks that
the only changes are the version-catalogued TextTheme migration tokens outside
strings/comments. Unsupported or unsafe changes are rejected.

The returned string is a *candidate*, not a verification receipt. Both the
source-only repair controller and the external factory flow validate the narrow
migration and retain the exact original visible and independent test bytes.
A candidate must still pass the analyzer and both test suites. Failed or
unavailable compiler work falls back to the bounded model path; it does not
authorize publication or imply success.

An administrator may pass the trusted callable
`tools.flutter_verify_runner.compiler_adapter(sdk, pub, evidence_root)` as
`create_app(factory_compiler_fix=...)` on an SDK-equipped controlled worker.
The default Colab/Kaggle notebook server does not install or run Flutter and has
no compiler adapter enabled. No HTTP client, model response, or project file can
supply SDK paths or register an adapter. The normal GitHub workflow remains
the final build boundary; it is not automatically converted to a local SDK
execution environment. Device/managed-runtime deployment of an actual compiler
worker needs separate validation.
