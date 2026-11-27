# Build 55 device and TestFlight checks

Install version 1.0 (55) through TestFlight when Apple has processed it and it is assigned to your tester group. Keep the existing bundle ID and installation to exercise saved-design compatibility.

The signed simulator suite passed 125 tests with zero failures; three unrelated optional live fixtures were skipped. Live sign-in continuity, saved-step restoration and toolbar/accessibility layouts passed locally. These results do not establish a completed paid purchase or physical-device verification.

## Verify the reported workflows

1. While signed out, start a design and advance to Review. Sign in from that screen. Confirm that the same design, artwork and Review step remain visible in the correct account.
2. Close at Card, reopen the saved design, and confirm that Card is restored. Older complete designs should open at Review. Move forward and back and confirm the flow stops at Review.
3. Open Photo magnet packs and check Done, Cancel and Save controls. Repeat with the largest accessibility text setting; Choose file and My photos should stack with readable labels.
4. Cancel payment and retry; it should retain the existing unpaid checkout. Completing an authorized test purchase should show completion and order status, remove further payment actions, and keep completion after closing and reopening. Check saved checkout lists as well.
5. Choose upload later and approve its price. Payment should open after one continuation. Cancel, return and retry; changing the package should invalidate the previous quote.
6. From ordering with no selected photos, choose Take a photo instead and confirm Capture is visible.
7. Sign out or switch accounts and confirm another account’s designs and payment state are never shown. Starting another order should create a fresh order identity while preserving archived completed artwork.

8. From Capture, open the shared event and choose Take or import photos. Confirm the photo sheet has no event or studio navigation link. Repeatedly tap its event label, open/cancel the photo picker, and close with Done; one Done should always return to the original event. Repeat several times, then Back should return to Capture once.

The automated UI suite covers six repeats of this event path and canceling photo import.

Use an explicitly authorized test purchase and stop before paying if authorization is missing. A local checkout completion follows Shopify CheckoutSheet’s callback; verified payment and production status remain server-owned. Record the device, iOS version, build number and outcome of each check.
