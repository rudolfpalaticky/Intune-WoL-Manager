# Intune WoL Manager

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet and Wi-Fi MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshotr.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph, with no client secret
- Device list with hostname, primary user (UPN), Ethernet MAC, Wi-Fi MAC, wired IP, wireless IP, model, OS, OS version and last check-in
- Search across all data columns, and sortable columns
- Wake selected devices, with confirmation and cancel
- Built-in magic packet with selectable methods, and no external tool
- Automatic broadcast address detection
- Settings and last inventory saved between restarts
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
| `DeviceManagementManagedDevices.Read.All` | Devices, MAC and IP addresses |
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

Enter the tenant ID, client ID and certificate thumbprint, then click **Apply settings**. The connection values are saved only if the connection test succeeds.

## Usage

1. Click **Refresh inventory**.
2. Tick devices, or click **Select all** (ticks only the rows currently shown).
3. Click **Wake selected** and confirm.

**Cancel wake** stops further packets. Packets already sent cannot be recalled.

A "Sent" entry in the log means the packets left your computer. It does not confirm that the device woke up.

## Magic packet methods

Choose the methods on the **Settings** tab. One packet is sent for every enabled combination.

| Item | Enabled by default | Optional |
|---|---|---|
| MAC address | Ethernet | Wi-Fi |
| Destination | Subnet broadcast address | `255.255.255.255`, unicast to the wired IP, unicast to the wireless IP |
| UDP port | 9 | 7, 0 |
| Payload | Standard (102 bytes) | SecureOn, added when a password is set |

Raw Ethernet frames (EtherType `0x0842`) are not sent, because they need a packet capture driver on Windows.

## Network and device requirements for Wake-on-LAN

- Wake-on-LAN enabled in BIOS/UEFI and in the network adapter settings
- Device connected by Ethernet and powered
- Windows Fast Startup may prevent waking from shutdown
- The sender must reach the target subnet. For another VLAN, enter its broadcast address on the **Settings** tab. Routers usually block directed broadcasts unless configured to allow them.
- Default port is UDP 9. **Reset methods to default** on the **Settings** tab restores the default methods.

## Settings and data

Files are stored per user in `%APPDATA%\IntuneWoLManager`:

| File | Content |
|---|---|
| `settings.json` | Tenant ID, client ID, certificate thumbprint, broadcast address, batch size, SecureOn password (plain text), magic packet methods, **Windows only** option |
| `inventory.json` | Last inventory, including user names and MAC addresses |

Network and inventory options are saved when you click **Apply settings** and when you close the app. On first start, the app uses the default methods and detects the broadcast address. After that it uses the saved values, so click **Detect** if you move to another network.

## Troubleshooting

| Problem | Check |
|---|---|
| Connection failed | Tenant and client ID, uploaded certificate, admin consent. A new certificate can take a few minutes to work. |
| Primary user error 403 | `User.Read.All` added as **Application** permission with admin consent, then restart the app. |
| A device is missing | It needs an Ethernet or Wi-Fi MAC in Intune. **Windows only** is enabled by default. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| Wrong broadcast address | Click **Detect** or enter it manually. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint, which can change without notice.
- Intune provides at most one Ethernet and one Wi-Fi MAC per device here, so docks, USB adapters and second network ports may be missing.
- **Wired IP** and **Wireless IP** are what Intune last recorded. They can be empty or out of date.
- Waking over Wi-Fi usually does not work with magic packets.
- Inventory is only as current as the last refresh and device check-in.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json` or `inventory.json`.
- Grant only the two permissions listed above.
- Restrict who can use the computer and account that hold the certificate.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky
