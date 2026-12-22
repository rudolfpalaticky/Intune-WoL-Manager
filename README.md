# Intune WoL Manager

A Windows desktop app (PowerShell + WPF) that loads devices with an Ethernet MAC address from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph, with no client secret
- Device list with hostname, primary user (UPN), Ethernet MAC, model, OS, OS version and last check-in
- Search across all data columns, sortable columns, and sort order kept after refresh
- Wake selected devices, with confirmation and cancel
- Built-in magic packet, no external Wake-on-LAN tool
- Automatic broadcast address detection
- Last inventory loaded at startup
- Connection test on startup and when applying settings

## Requirements

| Item | Requirement |
|---|---|
| OS | Windows 10 or 11 |
| PowerShell | 7.2 or later |
| Module | `Microsoft.Graph.Authentication` (installed for the current user if missing) |
| Intune | Licensed tenant with managed devices |
| Certificate | With private key in `CurrentUser\My` or `LocalMachine\My` |

## Setup

### 1. Register an app in Microsoft Entra ID

1. Go to **App registrations** > **New registration**.
2. Note the **Directory (tenant) ID** and **Application (client) ID**.
3. Under **API permissions**, add these Microsoft Graph **Application** permissions:

| Permission | Used for |
|---|---|
| `DeviceManagementManagedDevices.Read.All` | Devices and Ethernet MAC addresses |
| `User.Read.All` | Primary user |

4. Click **Grant admin consent**.

### 2. Start the app

```powershell
git clone https://github.com/rudolfpalaticky/Intune-WoL-Manager.git
cd Intune-WoL-Manager
pwsh -File .\Intune-WoL-Manager.ps1
```

If Windows blocks the downloaded script, review it and then run `Unblock-File .\Intune-WoL-Manager.ps1`.

### 3. Create the certificate

1. Open the **Settings** tab and click **Generate certificate**. This creates a 2-year, non-exportable certificate in `CurrentUser\My` and saves the public `.cer` file.
2. Upload the `.cer` file in your app registration under **Certificates & secrets** > **Certificates**.

### 4. Connect

Enter the tenant ID, client ID and certificate thumbprint, then click **Apply settings**. The values are saved only if the connection test succeeds.

## Usage

1. Click **Refresh inventory**.
2. Tick devices, or click **Select all** (ticks only the rows currently shown).
3. Click **Wake selected** and confirm.

**Cancel wake** stops further packets. Packets already sent cannot be recalled.

"Packet Sent" in the log means the packet left your computer. It does not confirm that the device woke up.

## Network and device requirements for Wake-on-LAN

- Wake-on-LAN enabled in BIOS/UEFI and in the network adapter settings
- Device connected by Ethernet and powered
- Windows Fast Startup may prevent waking from shutdown
- The sender must reach the target subnet. For another VLAN, enter its broadcast address on the **Settings** tab. Routers usually block directed broadcasts unless configured to allow them.
- Default port is UDP 9

## Settings and data

Files are stored per user in `%APPDATA%\IntuneWoLManager`:

| File | Content |
|---|---|
| `settings.json` | Tenant ID, client ID, certificate thumbprint |
| `inventory.json` | Last inventory, including user names and MAC addresses |

Broadcast address, port, batch size and the **Windows only** option are not saved between restarts.

## Troubleshooting

| Problem | Check |
|---|---|
| Connection failed | Tenant and client ID, uploaded certificate, admin consent. A new certificate can take a few minutes to work. |
| Primary user error 403 | `User.Read.All` added as **Application** permission with admin consent, then restart the app. |
| A device is missing | It needs an Ethernet MAC in Intune. **Windows only** is enabled by default. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| Wrong broadcast address | Click **Detect** or enter it manually. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint, which can change without notice.
- Intune may not list every network adapter, such as docks or USB adapters.
- Inventory is only as current as the last refresh and device check-in.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json` or `inventory.json`.
- Grant only the two permissions listed above.
- Restrict who can use the computer and account that hold the certificate.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky
