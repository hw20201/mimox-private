# Capsule popup adaptation

Source: `prism_ui` 0.1.3, `lib/popup.dart`, GPL-3.0. The adjacent LICENSE is the unmodified package license.

- Upstream: <https://github.com/chen08209/prism_ui>
- Original file SHA-256: `69ce5b8a84b5470af703105f87f1ff8ca9134cb205c9816fdeb7356d21c83de1`
- The package lock remains unchanged. This scoped copy uses the installed package's glass renderer, shapes, gesture helpers and menu descriptors. It does not patch the pub cache or vendor the whole package.

## Motion reference

The requested reference is Yumehub's repository toolbar at `62f8f890889aab673d96c83bfbc33f008b010a30`:

- [RepositoryPage.kt](https://github.com/YumeYuka/Yumehub/blob/62f8f890889aab673d96c83bfbc33f008b010a30/feature/repository/src/RepositoryPage.kt): independent source anchors for the plus and overflow buttons.
- Its actual menu implementation is the Glasmio submodule pinned to `f6e062ed44f181b934a900ba225f8e6488698088`, rather than the declared Maven version alone.
- [LiquidMenuMorphMotion.kt](https://github.com/YumeYuka/Glasmio/blob/f6e062ed44f181b934a900ba225f8e6488698088/glasmio-glass/src/main/java/io/github/neoruaa/glasmio/glass/LiquidMenuMorphMotion.kt): physical source bounds, preservation of motion on retarget, and an exact resting pose before handoff.
- [IosMenus.kt](https://github.com/YumeYuka/Glasmio/blob/f6e062ed44f181b934a900ba225f8e6488698088/glasmio-ui/src/main/java/io/github/neoruaa/glasmio/ui/IosMenus.kt): keep the source connected until collapse completes; follow live source geometry.

These mechanisms informed the Flutter implementation. No Yumehub Kotlin code, native shaders or toolbar spring constants are copied here. In particular, this does not claim a complete port of Glasmio's multiple spring channels or its grouped toolbar controls.

## Local changes

- Measure the visible glass background separately from the padded touch target; crop the foreground snapshot to exactly those bounds. Keep the larger accessible hit target.
- Preserve the opening pose and initial velocity when dismissed during expansion. A short Hermite correction joins the existing return spring without resetting its position or velocity.
- Drive content, source glyph and glass material continuously from the captured opening state, including dismissal of a fully opened panel. Settle spring residuals with zero endpoint velocity before transferring rendering ownership.
- Paint the exact regular capsule once the returning lobe is contained; avoid changing from an approximate goo contour on the last frame. When the source control uses a smaller rounded-rectangle radius (such as home tiles), ease the contained capsule's corners to that exact `BorderRadius` before handoff.
- Track source bounds on existing frames. A hidden source still repaints offscreen; only changed source pixels/crop require a refreshed image. Dispose replaced images and stop tracking when the route ends.
- If an open menu loses its source, dismiss it in place rather than recreating the removed button.
- `PopupPanelSurface` shares the route's material-ownership signal with custom content; menus and custom panels do not independently guess the handoff from animation status.
- Resting capsules, the morph, and open panels share the recipes in `../glass_style.dart`: warm neutral tint, lower saturation/highlights, softer grey-violet action text via `../prism_bridge.dart`. The dock and mode controls reuse those glass colours.

## Upgrade checks

When upgrading Prism, rebase this file against the original and keep menu descriptor identity compatible. Verify source capture/layout, popup positioning and safe areas, pointer-down/drag selection, keyboard access, disabled controls, delayed actions, submenu dismissal, and image/layer disposal. Keep source and menu glass recipes identical across moving and resting renderers.

Targeted application tests:

```sh
flutter analyze --no-pub lib/ui/capsule lib/ui/glass_style.dart lib/ui/prism_bridge.dart
flutter test --no-pub test/ui/capsule_transition_test.dart test/ui/profile_import_button_test.dart test/ui/profile_panels_test.dart test/ui/glass_controls_test.dart
```

Pixel tests are Flutter renderer evidence, not Android Impeller device or performance acceptance. The final delivery records the actual checks run.
