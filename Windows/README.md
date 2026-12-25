# Glowharp for Windows

This private desktop build runs on x64 Windows 11. It controls Hue bulbs over Bluetooth LE and other lights over your network. For Bluetooth bulbs no bridge, iPhone connection, administrator access or separate .NET installation is needed. The iPhone and PC maintain separate pairings, lamp names, saved scenes and favorites.

## First connection

1. Power the lights at the wall. Stay near them. Close Hue and let any active phone connection idle for at least 20 seconds.
2. Open Glowharp. Choose **Scan for bulbs** and wait 12 seconds. On the iPhone in Hue, use **Settings → Voice assistants → Amazon Alexa or Google Home → Make discoverable** for each new controller. Select a result under **My lights**. Confirm Windows pairing only for your own lamp. Add one lamp first and check **Turn off**, then **Turn on**.
3. Add more lamps and use **Edit** to name them. Selecting a lamp name targets it for color, brightness, refresh and scene changes. Choose **All lights** to return to group control.

## Experimental network lights

Use only a trusted network and add each physical lamp once. Physical compatibility is unverified. Choose **Add network light**. The light is read once and saved only if it answers. Network lights then join groups, scenes and refresh like Bluetooth bulbs.

- **Home Assistant** (Hue Bridge, Matter and anything else it exposes as a light): set the light up in Home Assistant first. Enter its `https://` address with a certificate Windows trusts, the `light.` entity ID and a long-lived access token from a dedicated non-admin Home Assistant profile. The token grants that account’s permissions. Revoke it in Home Assistant when finished. Redirects are not followed. The token is encrypted for your Windows user; to replace it, remove the light and add it again.
- **WiZ, LIFX, Govee**: enter the light’s private IPv4 address. Reserve it in your router so it doesn't change. Govee also needs LAN Control turned on in Govee Home.

## Everyday use

- Glowharp prepares paired bulbs when activated and reuses connections for up to 60 idle seconds. Minimize it to release unused links before switching devices.

- The power button names the command. Mixed groups show both commands. The slider and colors apply immediately. All state labels reflect last confirmed readings. Refresh after using another controller.
- **Save current** saves the last confirmed settings for the selection. Refresh first to capture external changes. Reuse a name to replace a scene or right-click a saved scene to delete it.
- Right-click a preset to pin or unpin it in the always-on-top **Mini panel**. Mini opens on all lamps. Closing the main window keeps Glowharp in the notification area. Right-click its icon for group power or **Quit**.
- For connection trouble, check Bluetooth and wall power, close other lighting apps, and try one bulb nearby. A bulb may need to be made discoverable in Hue. Do not reset the bulb or remove the iPhone pairing. **Debug log → Copy** copies this session's events. Stop cancels remaining work but cannot undo writes already issued.

## Distribution

GitHub Actions publishes a self-contained, unsigned x64 ZIP on the windows-desktop branch. Download the Glowharp-Windows-x64 artifact, extract the entire folder and run Glowharp.exe. For updates, quit through the tray and replace the application folder. Data lives separately in %LOCALAPPDATA%\Glowharp\lights.json. Removing a lamp from the app preserves the Windows pairing. This build has no purchases, cloud sync, voice assistant or Windows Widgets registration.
