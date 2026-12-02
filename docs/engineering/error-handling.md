# Error handling

- Domain operations return typed results/errors — not silent catches
- Native failures surface as engine error state + diagnostics detail
- Permission denials → PermissionRequired UX, not crash
- Persist enough context for recovery without losing user trust
- User-facing copy: clear, non-blaming, actionable
- The root startup zone, Flutter errors, and platform dispatcher report sanitized
  diagnostics and replace a failed app with a provider-free error screen. Release
  build errors use the same fallback, not an empty window. See
  [macOS startup diagnostics](../setup/macos-future-setup.md#startup-diagnostics).
