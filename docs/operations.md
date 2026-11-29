# Agent Operations

This guide owns operator configuration and installed-runtime acceptance. Public
installation entry points are in the [README](../README.md); Windows installer,
portable archive, and WSL details are in the [Windows guide](../windows/README.md).

## Choose the input

Verify the selected Codex home contains `sessions` before setting `CODEX_HOME`.
The defaults are `~/.codex` on macOS and `%USERPROFILE%\.codex` on Windows.
On macOS, the agent also discovers Antigravity desktop/IDE and CLI logs under
`~/.gemini/antigravity/brain` and `~/.gemini/antigravity-cli/brain` by default,
and the menu-bar panel provides independent `Codex` and `Antigravity` switches.
Use `ANTIGRAVITY_HOME`, `ANTIGRAVITY_CLI_HOME`, and `OPL_FLEET_AGENT_SOURCES`
(`all`, `codex`, `antigravity`, comma-separated) to override CLI sources on macOS.
When `CODEX_HOME`, `ANTIGRAVITY_HOME`, or `ANTIGRAVITY_CLI_HOME` is set without
`OPL_FLEET_AGENT_SOURCES`, macOS CLI targets isolate to only the explicitly
configured source type(s).
Windows Settings can select another Codex home. Native Windows and WSL UNC roots
are separate sources; choose explicitly instead of silently merging or switching.

Inspect the selected source from a macOS source checkout:

```bash
CODEX_HOME=/path/to/codex-home swift run opl-fleet-agent-snapshot --json
# Or inspect combined / Antigravity sources
ANTIGRAVITY_HOME=/path/to/antigravity-home swift run opl-fleet-agent-snapshot --json
```

The optional Framework Package's read-only telemetry and doctor commands are
owned by its [Skill](../plugins/opl-fleet-agent/skills/opl-fleet-agent/SKILL.md).
Do not replace a missing native provider with direct log collection in the plugin.
The provider reads the native desktop's saved node ID; on macOS it also reads the
saved source toggles, and on Windows it reads the selected Codex home.
`OPL_FLEET_AGENT_MACHINE_ID`, `OPL_FLEET_AGENT_MACHINE_NAME`,
`OPL_FLEET_AGENT_PLATFORM`, `CODEX_HOME`, `ANTIGRAVITY_HOME`,
`ANTIGRAVITY_CLI_HOME`, and `OPL_FLEET_AGENT_SOURCES` remain explicit command
overrides. To inspect the same desktop, leave these unset unless the desktop is
deliberately configured with the same overrides.
Use `freshness.last_observed_at` for the sample time, not the later
`observed_at` response time. An unchanged sample time with `last_known: true`
is retained evidence, not renewed collection.

## Connect a desktop to Fleet Gateway

Desktop Gateway integration and discovery are enabled by default on both
desktops; signed pushes wait for visible device approval and can be disabled or
configured in Settings. For fleet mode, the desktop discovers
`_ambient-ops._tcp.local` over Bonjour/mDNS automatically. On first connection,
it creates a local per-device key and opens the approval page; after an operator
verifies the displayed six-digit code, signed pushes begin without copying a
shared token. Do not approve an unknown device or extract its private key.

On macOS, the Settings section displays the active node ID and offers a
one-click sync action whenever it differs from the current hostname, and
cross-hardware migrations (such as macOS Migration Assistant) automatically adapt
the node ID and rotate the per-device pairing key without editing plist files.
Separately, macOS publishes the established Direct protocol service name
`_opl-fleet-agent._tcp.local` and a read-only local status endpoint so OPL Fleet
Cockpit can display that Mac without enabling Gateway pushes. The Direct
provider exposes aggregate TPS, active sessions, host CPU and network throughput,
and the selected pet asset; Windows does not publish the Direct provider yet.
Protocol and read-only ownership boundaries live in [architecture](architecture.md).

For a manual connection, macOS accepts a hostname or IP without a scheme. Local
addresses default to HTTP on port `8787`; non-local hosts default to HTTPS.
Explicit HTTP(S) schemes are accepted. The macOS implementation retries a
manual local HTTPS endpoint over HTTP on `URLError.secureConnectionFailed`;
that error does not itself prove the server lacks HTTPS. Windows accepts an
absolute HTTP(S) Gateway URL.

The desktop bearer-token field remains implemented, while signed per-device
pairing is the default setup path. Private keys stay in Keychain on macOS or as
current-user DPAPI ciphertext on Windows (Windows settings persist
`ProtectedDevicePrivateKey`, never the plaintext key), and OPL Fleet Gateway
stores only the corresponding public key. An approved device can resume signed
pushes across application restarts.

Gateway telemetry includes only allowlisted aggregates:

- stable machine identity, machine name, and platform;
- collection time and status;
- aggregate `1m` and `5m` token counters;
- active-session count;
- optional pet definition and activity state; and
- available aggregate CPU and network observations.

Session identifiers, local paths, interface identities, addresses, prompts,
responses, credentials, raw logs, and tool content are excluded.

## Run the headless push command

The current headless implementation requires bearer authentication. Set
`OPL_FLEET_AGENT_AMBIENT_URL` for an explicit endpoint; otherwise it discovers
Gateway services. `OPL_FLEET_AGENT_AMBIENT_INSTANCE_ID` prefers one discovered
instance, and an explicit URL takes precedence.

Use a pre-provisioned generic-password Keychain item so the token is not present
in the command line or shell history:

```bash
OPL_FLEET_AGENT_AMBIENT_URL=http://opl-fleet-gateway.local:8787 \
OPL_FLEET_AGENT_AMBIENT_TOKEN_KEYCHAIN_SERVICE=opl-fleet-agent-push \
OPL_FLEET_AGENT_MACHINE_ID=primary-mac \
OPL_FLEET_AGENT_MACHINE_NAME='Primary Mac' \
swift run opl-fleet-agent-headless --once
```

`OPL_FLEET_AGENT_KEYCHAIN_ACCOUNT` overrides the default current-user account.
`OPL_FLEET_AGENT_AMBIENT_TOKEN` is also accepted by the executable, but secrets
must not enter task prompts, repository files, logs, or persistent shell history.
Use `swift run opl-fleet-agent-headless --help` for the remaining current options.

## Accept an installation

Prefer a published verified release for user installation. A source build is
a development artifact and does not establish release trust. After installation,
read back the actual path/version, macOS signature/notarization/Gatekeeper state
or Windows file version, access to the intended session root, and metrics after
a real refresh. With Gateway enabled, also read back the approved device and
the server's accepted machine identity.

Zero throughput can be valid when no request completed in the window; inspect
collection status before diagnosing a zero as failure. Last-known values with
an error or stale status are not fresh observations. Tests and discovery of a
release cannot substitute for installed-runtime acceptance.
