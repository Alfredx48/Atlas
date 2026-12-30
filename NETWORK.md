# Network in Atlas for iPhone

Open **Settings → Atlas Core → Network** with Tailscale connected. Use the HTTPS address of your own Pi-hole v6 dashboard. Atlas accepts a machine name under your tailnet’s ts.net domain or its /admin/ URL. Check the hostname against Safari before entering credentials.

In Pi-hole’s web interface, open **Settings → Web interface / API → Configure app password**. Check for an existing app password first. Replacing it disconnects other integrations that use it. Save the new password privately, enable it, and paste it into Atlas. Leave app sudo off. Do not use your admin password. Atlas stores the credential you enter in this iPhone’s unlocked-only Keychain. Pi-hole app credentials can change filtering. Only connect a trusted device.

The dashboard contacts Pi-hole directly through Tailscale. It uses no Core client roles, new ports or shared lighting keys. Only requests for API data and confirmed changes go through this connection. The iPhone’s DNS selection is independent. **Forget Pi-hole login** removes the local credential. Revoke a lost credential in Pi-hole as well.

The chart and totals cover all clients using this resolver, including service checks. The chart range only changes the chart. Recent blocks reflect the in-memory log. The dashboard refreshes each minute while open and on return to the foreground. Pull down for a manual refresh. If a change cannot be confirmed, refresh before retrying. Pausing affects everyone on this resolver for five minutes. New exact exceptions target the default group. Removing one deletes the rule across its assigned groups.

## Checks

Run the offline fixture from the project root with Swift 6.2.

```sh
cat App/PiHoleClient.swift Tests/PiHoleTests.swift | swift -
```

On a signed build, compare totals with Safari, change chart ranges, check background privacy, and verify offline recovery after reconnecting Tailscale. Use an isolated resolver for write tests. Confirm the pause expires, resume clears the timer, and adding then removing a test domain restores the original rules.
