# Third-Party Licenses and Attribution

`webview_content_kit` itself is released under the [MIT License](LICENSE).

The published package (`lib/` and `runtime/`) has **no runtime third-party
dependencies**. The browser/Node runtime is dependency-free.

Development-only tooling resolved by `pubspec.lock` and `example/pubspec.lock`
is used to build and test the package and is not bundled with consumers:

- `test` / `test_api` / `test_core` and matcher stack (BSD-3-Clause)
- `lints` / `dart_style` and analyzer tooling (BSD-3-Clause)
- Node.js built-in test runner and `node:assert` (Node.js MIT license; not
  bundled)

Update this file whenever runtime dependencies or bundled assets change.
