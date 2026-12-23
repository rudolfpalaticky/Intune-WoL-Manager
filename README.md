# Intune WoL Manager

**Version 1.0**

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph, with no client secret
- Built-in certificate generation
- Device list from Intune
- Search, sort and copy of the device table
- Wake selected devices with a built-in magic packet, with selectable destinations and ports
- **Check** button that tests ping, WinRM and RDP for the selected devices
- Settings and last inventory saved between restarts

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

1. In **Settings** (gear button), under **Authentication**, enter a name and choose the certificate options, click **Generate certificate** above them and confirm. The certificate is added to the My certificate store of the current user (`CurrentUser\My`), the public `.cer` file is saved and the thumbprint is filled in.

   | Option | Default | Other choices |
   |---|---|---|
   | Name | Intune-WoL-Manager-GraphAuth | Up to 64 letters, digits, spaces, `.`, `-`, `_` |
   | Validity | 2 years | Whole years, months or days, up to 10 years |
   | RSA key size | 2048-bit | 3072-bit, 4096-bit |
   | Signature | SHA-256 | SHA-384, SHA-512 |
   | Exportable private key | Off | On |

2. Upload the `.cer` file in your app registration under **Certificates & secrets** > **Certificates**.

A tenant can limit the certificate validity with the application policy **Restrict max certificate lifetime**. See [Configure restrictions on how applications can be configured](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-app-management-policies).

### 4. Connect

Enter the tenant ID, client ID and certificate thumbprint under **Microsoft Graph settings** in **Settings** (gear button), then click **Authenticate**, which tests these values and saves them if the connection works. After a successful authentication the same button reads **Test connection**; it turns back into **Authenticate** when you change a value.  All other settings are saved automatically and never contact Microsoft Graph: tick boxes at once, text fields when you leave them or press Enter. An invalid value is not saved, and the reason is shown in its box.

The inventory options are under **Inventory settings**. The remaining options are under **WoL settings**. **Reset to default** under **Magic packet methods** also clears the SecureOn password. Every **Reset to default** link saves its box at once.

## Usage

1. Click **Refresh inventory**.
2. Tick the devices.
3. Click **Wake selected** and confirm.

A "Sent" entry in the log means the packets left your computer; it does not confirm that the device woke up.

### Check (ping, WinRM and RDP)

Tick devices and click **Check**. Green is reachable, red is not reachable.

| Column | Test | Default |
|---|---|---|
| **Ping** | ICMP echo | On |
| **WinRM** | TCP port 5985 or 5986 | Off |
| **RDP** | TCP port 3389 | Off |

Enable or disable the tests under **Home page** > **Device check** in **Settings** (gear button).

## Magic packet methods

Packets are sent to the Ethernet MAC address of the device, one for every enabled combination of destination and port.

| Item | Enabled by default | Optional |
|---|---|---|
| Destination | Subnet broadcast address | `255.255.255.255`, unicast to the wired IP |
| UDP port | 9 | 7, 0 |
| Payload | Standard (102 bytes) | SecureOn, added when a password is set |

**Unicast to the wired IP** uses the IP address reported in Intune, which may be out of date or incorrect.

## Network and device requirements for Wake-on-LAN

- Wake-on-LAN enabled in BIOS/UEFI and in the network adapter settings
- Device connected by Ethernet and powered
- Windows Fast Startup may prevent waking from shutdown
- The sender must reach the target subnet. The subnet broadcast reaches only the subnet of the automatically chosen adapter.

## Network adapter and broadcast address

The adapter is chosen automatically. Windows chooses the route for the packets, and the broadcast address is calculated before every wake from the best adapter with a default gateway: physical before VPN or virtual, wired before Wi-Fi. The address is written to the log.

## Inventory options

| Option | Default | Note |
|---|---|---|
| Devices per Graph batch | 10 (maximum) | Lower it only if Graph throttles the requests (HTTP 429) |
| Limit inventory to Windows devices | On | |
| Refresh inventory automatically after startup | Off | Runs after the saved connection is verified |

## Settings and data

Files are stored per user in `%APPDATA%\IntuneWoLManager`:

| File | Content |
|---|---|
| `settings.json` | Connection values, options and SecureOn password (plain text) |
| `inventory.json` | Last inventory, including user names and Ethernet MAC addresses |

## Troubleshooting

| Problem | Check |
|---|---|
| Connection failed | Tenant and client ID, uploaded certificate, admin consent. A new certificate can take a few minutes to work. |
| Primary user error 403 | `User.Read.All` added as **Application** permission with admin consent, then restart the app. |
| A device is missing | It needs an Ethernet MAC in Intune. **Windows only** is enabled by default. |
| **Authenticate** stays active after clicking it | The connection test failed. Check the log. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| No **WinRM** or **RDP** column, or no **Check** button | Enable the test under **Device check**. |
| Dot is red for a device that is on | Name resolution, the wired IP in Intune and the firewall on the device. |
| Certificate upload is refused | The tenant policy allows a shorter validity. Generate a certificate with a shorter validity. |
| Wrong broadcast address or network | Check which adapters are connected, for example disconnect a VPN, then wake again. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint, which can change without notice.
- Intune provides at most one Ethernet MAC per device here, so docks, USB adapters and second network ports may be missing.
- **Wired IP** is what Intune last recorded. It can be empty or out of date.
- Waking over Wi-Fi is not supported.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json` or `inventory.json`.
- Grant only the two permissions listed above.
- Restrict who can use the computer and account that hold the certificate.
- Keep the private key non-exportable unless you need to move the certificate.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky
