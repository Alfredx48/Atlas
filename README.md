# Light Switch

SwiftUI remote for Bluetooth Hue bulbs on iPhone, without a bridge. Requires iOS 18 or later. Use the internal **My Light Switch** listing in TestFlight.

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

## Pair and use

Keep wall power on, close Hue and stand near the bulbs. Tap **Scan for bulbs**, allow Bluetooth and choose a device. Tap **Pair** if iOS asks. Use **Off** and **On** to identify it, then **… → Rename**. Repeat for other bulbs. **Remove** only clears the local record.

- **All** reaches every saved bulb. **Toggle** turns the group off if any responding lamp is on, otherwise it turns the group on. A late lamp follows the same decision. The app saves only power readings confirmed by the bulb. Use **… → Check power** after another controller changes it.
- Add the Light Switch widget. Choose **Edit Widget → Where** for one bulb, a room or all lights.
- In Shortcuts, find Light Switch and choose **Turn On**, **Turn Off** or **Toggle**. Leave Light empty for all or select a bulb. Say “Siri, Light Switch glow” (on), “Light Switch blackout” (off) or “Light Switch flip” (toggle). If Siri chooses Apple Home, try “Run glow in Light Switch” or save a personal shortcut with a distinctive name like “Firefly time”. See **Siri & Shortcuts** in the app.
- In Control Center, tap **+ → Add a Control** and search for **Toggle All Lights**.

## Troubleshooting

Check Bluetooth in Settings and allow Light Switch under Privacy & Security → Bluetooth. Move closer, close competing controllers and retry before considering a reset. An unreachable bulb and a busy bulb can look identical. For stale widgets, open the app once and remove and re-add the widget. Use **Debug log → Copy** to report issues. Look for “Intent started in app” and “confirmed=true”. If a build is missing, check Apple processing and the internal group assignment.

Bluetooth protocol references include [HueBLE](https://github.com/flip-dots/HueBLE/tree/main/HueBLE) and [hue-ble-ctl](https://github.com/Mic92/hue-ble-ctl). The app uses CoreBluetooth directly.

## Group timing

Group commands prepare connections in parallel and send writes together when ready. The first ready bulb waits up to 1.5 seconds for stragglers. Late bulbs switch separately. Successful connections can be reused for 20 seconds. The debug log measures how long the app takes to send the writes, not when the lamps physically change.

## Color and brightness

Tap a lamp name for individual adjustments. Use **Color** in All lights for the whole room. Choosing a color, dragging the wheel or adjusting a slider turns the selected bulbs on and updates them live. Brightness preserves each lamp’s color. **Done** closes the editor while the last change finishes. Displayed colors approximate the last confirmed app settings. Generated XY colors use the common [Gamut C triangle](https://github.com/benknight/hue-python-rgb-converter/blob/master/rgbxy/__init__.py) as an approximation. A lamp can have different limits. Captured coordinates are preserved. **Check power** only refreshes on/off state.

Choose a color in **Widget layout** for a one-tap preset. If a setting fails, copy the debug log after testing a single bulb. Power, color and brightness are separate Bluetooth operations and a bulb may have applied only some of them.

## Scenes

Set each lamp using the live editor, then choose **Scenes → + → Create scene** to capture the last confirmed values. Or start with Sunset, Lagoon or Cinema. Adjust the individual lamps, name the scene and save. Editing a scene does not operate the bulbs. Tap its card to run it. **Edit** lets you rename it, replace its settings, mark it as a favorite or delete it.

Try “Siri, Light Switch scene Sunset” after saving Sunset, or use **Run Scene** in Shortcuts. Scenes live in the app group on this phone. Missing bulbs are skipped and newly paired bulbs are left alone unless included. A scene only recalls settings that were known or explicitly chosen.

### Capture a Hue scene

Activate a scene in Hue, let the bulbs settle, then close Hue. In Light Switch tap **Scenes → + → Capture Hue Scene**. The app reads each saved bulb over Bluetooth without switching it. Review the draft, give it a name and save. This copies a static snapshot, including off states. It cannot copy a moving effect, the Hue gallery or the original scene name. **Scenes → + → Create scene** uses previously confirmed values instead.

If power is unconfirmed, close Hue and retry near the lamps. The app checks the combined Hue status when a direct power reply is malformed. Copy the debug log if the warning persists.

### Scene gallery

Open **Scenes → Gallery** to search 23 looks from the supplied Hue recording and Arise screenshot. **Set once** applies a look to every saved bulb. Shuffle rotates the palette without changing the room until you tap Set once. **Edit copy** opens an editable draft. Save it to use it with Run Scene or add the saved version to your widget.

The gallery uses video thumbnails, sampled swatches and estimated slider positions. Read uses warm white at 2700 K. Three lamps use the first, middle and last swatches. For an exact static reading from your bulbs use Capture Hue Scene.

### Actions widget

Add **Light Switch** in small (4 actions), medium (8) or large (16). Replace retired Light colors, Scenes or Actions widgets with this one. In the app, open **Widget layout**, choose a size, remove unwanted actions, add scenes and drag to reorder. Changes save automatically. To override a single widget, hold it and choose **Edit Widget → Actions**. Clear that list to resume using the app layout. Try **On/Off**, **Arise** (Preset), **Sunday Morning** and **Orange**. Arise uses gold, warm white and cream at 100% with no animation. The static presets approximate the images, including extra looks estimated from small picker icons.

To group bulbs, use **… → Rename or set room** on each lamp and enter the same room name. Rooms are local. Where defaults to all lights and limits every tile, including saved scenes and individual power actions. Choose **Selected location** for power actions that should follow Where. Edit unavailable tiles after removing a scene or renaming a room.


### Home

Use the power symbol to toggle the group. Drag brightness to turn on all lamps at the same level while keeping each color. Tap Color for the wheel and white temperature. Tap a scene to apply it, the pencil to edit a saved scene, or Gallery to edit a preset copy. Favorites come first. Tap a lamp name to adjust it, its power symbol to toggle it, or its menu for more controls. The gear opens Settings for pairing, widget layout, Siri and diagnostics.

### Refresh and compatibility

Tap the circular arrow or pull down on Home to read the lamps after using Hue. This reconnects and reads power plus available settings for lit lamps without writing. The time shown is the last power confirmation. A failed command can leave individual fields at their last confirmed values. Check **Settings → Detected controls** after connecting or refreshing.

Check the Bluetooth logo or product specifications first. Zigbee-only bulbs require other hardware. Matter commissioning alone does not establish support for Hue Bluetooth commands. In Light Switch, use **Settings → Scan for bulbs**, select a nearby lamp and accept the iOS pairing request if shown. Do not reset a paired light just to test this app.

The app checks each connected lamp's readable and writable characteristics for power, dimming, white temperature and XY color. A brightness-only lamp can still dim. A color command skips an unsupported lamp and reports the limitation. Actual behavior varies by hardware and firmware. Only the owner's three color lamps have been exercised on hardware so far. No firmware compatibility table has been verified.

References include [Philips Hue bridge-free setup](https://www.philips-hue.com/en-us/explore-hue/faq/controls/how-to-connect-philips-hue-without-a-bridge), [HueBLE](https://github.com/flip-dots/HueBLE) and [hue_ble_python](https://github.com/walter5138/hue_ble_python).
