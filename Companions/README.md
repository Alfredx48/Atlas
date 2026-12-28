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
