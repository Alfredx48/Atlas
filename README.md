# Light Switch

Personal SwiftUI app for iPhone. The current test controls one bulb inside the app. The widget tests a single Toggle button.

## One-time setup

1. On the same [Apple Developer team](https://developer.apple.com/account/resources/identifiers/list) as SCI Club, register App Group `group.com.alfredx48.lightswitch`. Register explicit App IDs `com.alfredx48.lightswitch` and `com.alfredx48.lightswitch.widget`. Enable App Groups on both, configure the group on each and save.
2. In [App Store Connect](https://appstoreconnect.apple.com/apps), create one iOS app using the first ID, a unique name and SKU `LightSwitch-001`. Under TestFlight create an internal group, enable automatic distribution and add yourself.
3. Add these five environment secrets under [Settings → Environments → app-store](https://github.com/Alfredx48/LightSwitch/settings/environments/32010437787/edit). Only main can use this environment. No separate Team ID is needed.

| Secret | Source |
|---|---|
| ASC_ISSUER_ID | [Users and Access → Integrations → App Store Connect API → Team Keys](https://appstoreconnect.apple.com/access/integrations/api), Issuer ID |
| ASC_KEY_ID | Key ID from the same page for a team key with signing and upload access |
| ASC_KEY_P8_BASE64 | Base64 of that key’s original AuthKey_…p8 download |
| DIST_CERT_P12_BASE64 | Base64 of the Apple Distribution .p12 containing its private key |
| DIST_CERT_PASSWORD | Password chosen when exporting that .p12 |

GitHub cannot show existing secret values. Use the originals from secure storage. See [Windows signing setup](SIGNING.md) if missing. Never paste keys in chat or commit them.

## Install and release

Push to main or use [Actions → iPhone → Run workflow](https://github.com/Alfredx48/LightSwitch/actions/workflows/ios.yml) on main. XcodeGen and Xcode 26.6 run on macOS. Fastlane takes the latest TestFlight number plus one and requests internal-only export. It can create matching profiles for these two IDs. Never force profile renewal. Check both the Actions result and Apple processing. Install from TestFlight and repeat before 90 days elapse.

Open once, add the small or medium widget and tap Toggle with the app in the background. Return to the app and open Debug log. Look for “Intent started in app” and “confirmed=true”. If missing, remove and re-add the widget, check App Groups on both IDs and copy the debug log. If no build appears, check processing and assign it to your internal group.

## Pairing and testing

Tap **Scan for bulbs**, select one device and try **Off**, then **On**. Use **Check power** after reopening the app to verify reconnection. **Remove bulb** clears the local record only. Keep the bulb powered, close Hue and stay nearby. Allow Bluetooth and accept iOS pairing if prompted. If pairing fails, check Bluetooth permissions and disconnect competing controllers before retrying. Avoid resetting the bulb.

[HueBLE](https://github.com/flip-dots/HueBLE/tree/main/HueBLE) and [hue-ble-ctl](https://github.com/Mic92/hue-ble-ctl) are protocol references only. Verify FE0F, the 932c32bd-0000 service and 0002 power characteristic on hardware before relying on them.
