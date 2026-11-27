# Atelier Elunora iPhone app

Version 1.0, build 55. Source updated November 27, 2026 from the final signed release archive’s source manifest. Open `ElunoraCustomer.xcodeproj` and select the `ElunoraCustomer` scheme. The minimum iOS version is 17. Keep bundle ID `com.atelierelunora.ios` to preserve installed photos and drafts; select the authorized signing team.

The app preserves the active guest design across sign-in, restores saved workflow steps, fixes toolbar and larger-text button layouts, records checkout completion, prevents completed checkouts reopening from history, and opens upload-later payment immediately after price verification. It also provides order status and explicit new-order actions.

Build 55 closes the recursive Event sharing → Take or import photos → Sharing with the same event path. Its event capture sheet contains only photo capture/import and one Done action back to the current event. Root Capture retains normal event navigation.

Validation: both event-navigation UI tests passed, including six consecutive visits and photo-picker cancellation. The suite was verified to fail against the old event flow. In addition, 125 native tests passed, none failed, and three older optional live fixtures were skipped. Live customer sign-in and cached session restoration passed. Simulator checks covered resume navigation, toolbar labels and the largest accessibility text setting. Paid-checkout and physical-iPhone checks remain; see [DEVICE-TESTING.md](DEVICE-TESTING.md).

Restore licensed font files privately into `ElunoraCustomer/BrandedFonts`. Font binaries are excluded from this public repository and the app has system-font fallbacks. Credentials, signing materials, customer data and compiled archives are excluded. The package versions are pinned in the Xcode workspace’s `Package.resolved`.

The current app uses the Azure production gallery/native-shop API. The repository’s older `supabase/functions` snapshot and build 4 setup notes are historical for this app; do not deploy those as its current backend. The separate production booking service remains in `booking-app/`.

The exact tracked source hashes and validation record are in [ios-build55-source-manifest.json](../../docs/ios-build55-source-manifest.json). `START-HERE.md` retains historical build 4 notes and is superseded by this README for the current app.
