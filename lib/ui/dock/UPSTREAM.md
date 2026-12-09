# Shared navigation and mode control

Source: `prism_ui` 0.1.3, `lib/navigation_dock.dart`, GPL-3.0.

The app's navigation dock and `GlassSegments` both call this one
`FloatingNavigationBar`. The published API only supports an icon above a
label, so this scoped adaptation adds inline text destinations and a label
size option, plus vertical-scroll cancellation for inline setting controls.
Default navigation dimensions, glass layers, shadows, lift/release, pointer
handling and spring constants are unchanged. Standard-quality lifted label
brightness now follows the lift continuously, matching the resting label at
release instead of dropping its full light boost on the last frame.

The shared pill now uses `../glass_style.dart` for a warmer neutral tint and
reduced saturation/highlights. Selected labels inherit the softer accent from
`PrismBridge`; press, drag and return still use the same renderer and timing.

Upstream source SHA-256: `acafc3ed461f46fd81d0cd72f3f09fd9d86480ba37924fd2cab7e9baa3768cec`.

When upgrading `prism_ui`, rebase this file and verify navigation defaults
against upstream, plus mode-control press, drag, cancellation and disabled
input tests. Do not create a separate lens or motion implementation for mode
controls. The accompanying LICENSE is copied from the same package.
