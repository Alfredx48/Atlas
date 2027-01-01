# Signing from Windows with WSL

Check your password manager for SCI Club, Apple Distribution, .p12 and ASC_KEY_P8_BASE64, including file attachments. Check backups for the original files. An Apple .cer alone lacks the private key. Never revoke or replace anything used by SCI Club.

Use a private computer with clipboard history and sync disabled. From the repository root in WSL, run each command separately and paste directly into [GitHub environment secrets](https://github.com/Alfredx48/Atlas/settings/environments/32010437787/edit). The helper reads filenames relative to Windows Downloads or accepts absolute Linux paths. Clear the clipboard afterward.

## API key

Match the Key ID on [Team Keys](https://appstoreconnect.apple.com/access/integrations/api) with the downloaded filename. Push and Sign in with Apple keys have similar names and cannot be used. Apple allows one download. If the file is gone, create an additional team key called Light Switch CI with Admin access for provisioning and upload. This grants team-wide access. Keep a secure backup and leave other keys active.

Run `./scripts/signing copy AuthKey_EXAMPLE.p8` using the actual filename. Paste into ASC_KEY_P8_BASE64. Copy ASC_KEY_ID and ASC_ISSUER_ID directly from the Team Keys page.

## Distribution certificate

If you have the original, use `./scripts/signing copy "your file.p12"` for DIST_CERT_P12_BASE64 and enter its export password as DIST_CERT_PASSWORD. Otherwise follow these steps.

1. A request was prepared on Alfred’s PC. On a fresh PC only, run `./scripts/signing request`. Keep the matching private key in ~/.light-switch-signing on the original PC. Only upload the public request to Apple.
2. In [Certificates](https://developer.apple.com/account/resources/certificates/list), choose + and Apple Distribution. If Apple has no free slot, stop and recover the existing backup. Upload LightSwitch.certSigningRequest from Downloads. Download the new certificate there as distribution.cer.
3. Run `./scripts/signing certificate` in WSL. Choose a strong unique export password when prompted twice. Save it in your password manager. Paste the copied value into DIST_CERT_P12_BASE64 and use the password for DIST_CERT_PASSWORD. To copy again use `./scripts/signing copy`.
4. Securely back up ~/.light-switch-signing/distribution.p12 and the API key separately from the password. The helper stores the unencrypted private key with owner-only permissions outside Git. Once you have verified your encrypted backup, remove the loose private key from that folder.

## Climate weather

Before signing the first WeatherKit build, edit the Atlas iPhone App ID in
[Apple Developer](https://developer.apple.com/help/account/services/weatherkit/).
Enable WeatherKit in both App Services and Capabilities. The internal lane requests
a new distribution profile and checks for the WeatherKit entitlement. The widget
doesn't use WeatherKit.

On a device, check Climate with location access denied first. Home weather and
thermostat controls should work independently. Allow approximate location while
using Atlas and check that a second city appears away from home. Return to Climate
with access disabled and verify the local reading disappears. City detection uses
the locality of an approximate fix and can be inaccurate near a boundary.
