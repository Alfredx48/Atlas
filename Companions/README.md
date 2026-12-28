# Workstation companions

These files are source integrations, separate from the iPhone release. Running the phone build never installs anything on Windows or the Pi. Existing installations can still control lights and TV. PC actions and desktop chat require the matching updated Windows listener. Wake requires the updated Core listener.

Run `python3 Companions/prepare.py WINDOWS_SOURCE_DIRECTORY CORE_BRIDGE_DIRECTORY` against **copies** of the current Windows and Core sources. Inspect changes, run the bridge tests and build the Windows project. No dependency on a new listener or public port is introduced. The integrations use the existing paired phone key. The Windows media key cannot wake the PC. Anyone holding the phone key has remote control permissions. Revoke lost phones and rotate their pairing before enabling controls.

## Local settings

* Core reads desktop.mac next to phone.key. Put only the wired PC adapter MAC in colon-separated hexadecimal format there. Protect the file with the same ownership as phone.key. Enable Wake-on-LAN in firmware and Ethernet driver settings. Wake from full shutdown varies by hardware.
* On Windows use the signed-in account's Local App Data folder under Atlas/Station. Put the absolute T3 Code executable path in coding.txt. Start Coding launches it in the same user session as Atlas Desktop. It cannot unlock a PC or establish a new Windows login. A launched process does not guarantee a usable remote session.
* approved.json is a JSON object mapping friendly names to absolute local PowerShell script paths. Leave it absent to allow no scripts. Only approve scripts and directories controlled by the Windows user. Run Atlas Desktop without elevation. The phone supplies a name only. Scripts do not receive prompts, arguments or chat output.
* Desktop chat uses the loopback Ollama generate API with the existing Qwen model. Chat and note editing do not call the lighting command interpreter. Notes leave the phone only when the user explicitly chooses a remote operation or export. Local storage may be included in device backups.

## Checks

Compile StationTests.cs and Station.cs together in a separate .NET 10 console project with implicit usings enabled. Tests pass a simulated executor. Run `node --test Companions/wake.test.js` for a packet test without network traffic. Do not run StationTests.cs as part of the Windows app.

Windows execution policy still applies. If the local policy blocks a script, use an approved signed script. Atlas reports early failures, and a queued or launched action does not guarantee completion. Confirm the resulting PC state from the phone.

## Nearby controllers

On Windows enable phone sharing and choose the home Wi-Fi address. The desktop follows DHCP on that adapter, Windows network profile and IPv4 /24. Changing networks requires choosing a new trusted address. Restrict inbound TCP 43821 and 43822 to the desktop executable, trusted adapter and home subnet. Keep Tailscale connected for remote use.

In Atlas open More → Connection and choose Pair Atlas Desktop. Compare the number on both screens and approve on Windows only if they match. Deny unexpected requests. Approval grants the existing controller permissions. Stop sharing to revoke all phones. To enroll another controller manually, use its own private code. Bonjour supplies candidate addresses. The app verifies a paired controller with a read before sending a local command.

For a Core installation with wired eth0, Avahi, systemd and NetworkManager, the Avahi service definition advertises the phone listener. Install the core-lan executable as the service entry point from the existing Core working directory. Install core-network-change as a root-owned NetworkManager dispatcher hook. It restarts an active bridge only when the wired lease changes. Keep the existing LAN firewall restrictions. The Tailscale address is returned inside the authenticated list reply.
