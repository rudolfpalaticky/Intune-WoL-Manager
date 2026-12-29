# Intune WoL Manager

**Version 1.2**

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph
- Device list from Intune, with a **Managed by** column (Intune or MDE)
- Optional inventory of MDE-managed devices, with details from Microsoft Defender
- Last logged-on user, as recorded by Intune
- Wake selected devices with a built-in magic packet
- **Check** button that tests ping, WinRM and RDP for the selected devices

## Requirements

| Item | Requirement |
|---|---|
| OS | Windows 10 or 11 |
| PowerShell | 7.2 or later |
| Module | `Microsoft.Graph.Authentication` (installed for the current user if missing) |
| Intune | Licensed tenant with managed devices |
| Defender (optional) | Defender for Business or Defender for Endpoint, for MDE-managed devices |
| Certificate | With private key in `CurrentUser\My` or `LocalMachine\My` |

## Setup

### 1. Register an app in Microsoft Entra ID

1. Go to **App registrations** > **New registration**.
2. Note the **Directory (tenant) ID** and **Application (client) ID**.
3. Under **API permissions**, add these Microsoft Graph **Application** permissions:

| Permission | Used for |
|---|---|
| `DeviceManagementManagedDevices.Read.All` | Devices, MAC and IP addresses, last logon |
| `User.Read.All` | Primary user and last logged-on user |

4. For MDE-managed devices only: **Add a permission** > **APIs my organization uses** > **WindowsDefenderATP**, and add this **Application** permission:

| Permission | Used for |
|---|---|
| `Machine.Read.All` | MAC, IP and other details from Defender |

5. Click **Grant admin consent**.

### 2. Start the app

```powershell
git clone https://github.com/rudolfpalaticky/Intune-WoL-Manager.git
cd Intune-WoL-Manager
pwsh -File .\Intune-WoL-Manager.ps1
```

If Windows blocks the downloaded script, review it and then run `Unblock-File .\Intune-WoL-Manager.ps1`.

### 3. Configure and connect

1. Open **Settings** (gear button) and enter your **Tenant ID** and **Application (client) ID** under **Authentication**.
2. Provide a certificate:
   - **Existing certificate:** Enter its thumbprint.
   - **New certificate:** Configure the options below, click **Generate certificate**, and confirm. The certificate is added to `CurrentUser\My`, the `.cer` file is exported, and the thumbprint is filled in automatically.

| Option | Default | Other choices |
|---|---|---|
| Name | Intune-WoL-Manager-GraphAuth | Up to 64 letters, digits, spaces, `.`, `-`, `_` |
| Validity | 2 years | Whole years, months or days, up to 10 years |
| RSA key size | 2048-bit | 3072-bit, 4096-bit |
| Signature | SHA-256 | SHA-384, SHA-512 |
| Exportable private key | Off | On |

3. Upload the `.cer` file to your app registration under **Certificates & secrets** > **Certificates**. (A tenant policy may restrict maximum validity; see [Configure restrictions on how applications can be configured](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-app-management-policies).)
4. Click **Authenticate**. Settings are saved automatically.
5. Optional: under **Inventory**, tick **Inventory devices managed by MDE**.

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

Enable or disable the tests under **Home page** > **Columns and device check** in **Settings** (gear button).

### Columns

Choose the columns under **Home page** > **Columns and device check** in **Settings**.

## Magic packet methods

Packets are sent to the Ethernet MAC address of the device, one for every enabled combination of destination and port.

| Item | Enabled by default | Optional |
|---|---|---|
| Destination | Subnet broadcast address | `255.255.255.255`, unicast to the wired IP |
| UDP port | 9 | 7, 0, one custom port (1 to 65535) |
| Payload | Standard (102 bytes) | SecureOn, added when a password is set |

**Unicast to the wired IP** uses the IP address reported in Intune, which may be out of date or incorrect.

## Network and device requirements for Wake-on-LAN

- Wake-on-LAN enabled in BIOS/UEFI and in the network adapter settings
- Device connected by Ethernet and powered
- Windows Fast Startup may prevent waking from shutdown
- The sender must reach the target subnet. The subnet broadcast reaches only the subnet of the automatically chosen adapter.

## Network adapter and broadcast address

The adapter is chosen automatically. Windows chooses the route for the packets, and the broadcast address is calculated before every wake from the best adapter with a default gateway: physical before VPN or virtual, wired before non-wired. The address is written to the log.

## Inventory options

| Option | Default | Note |
|---|---|---|
| Devices per Graph batch | 10 (maximum) | Lower it only if Graph throttles the requests (HTTP 429) |
| Limit inventory to Windows devices | On | |
| Inventory devices managed by MDE | Off | Only devices listed in Intune are shown. Also fills in details that Intune does not have |
| Check the connection automatically after startup | Off | |
| Refresh inventory automatically after startup | Off | |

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
| A device is missing | It needs an Ethernet MAC in Intune or, with the MDE option, in Defender. **Windows only** is enabled by default. |
| MDE device is missing | **Inventory devices managed by MDE** is ticked, and Defender has seen the device in the last 30 days. |
| Defender data could not be read | `Machine.Read.All` under **WindowsDefenderATP** with admin consent. The log shows the reason. |
| **Authenticate** stays active after clicking it | The connection test failed. Check the log. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| No **WinRM** or **RDP** column, or no **Check** button | Enable the test under **Columns and device check**. |
| Dot is red for a device that is on | Name resolution, the wired IP in Intune and the firewall on the device. |
| Certificate upload is refused | The tenant policy allows a shorter validity. Generate a certificate with a shorter validity. |
| Wrong broadcast address or network | Check which adapters are connected, for example disconnect a VPN, then wake again. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint, which can change without notice.
- One Ethernet MAC is kept per device, so docks, USB adapters and second network ports may be missing.
- Defender gives no adapter names, so its MAC can belong to a dock, USB or virtual adapter. Verify it if a device does not wake.
- **Wired IP** is what Intune last recorded. It can be empty or out of date.
- **Last logged-on user** is what Intune last recorded, not who is signed in now.
- Waking over Ethernet only is supported; other connection types are not.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json` or `inventory.json`.
- Grant only the permissions listed above, and `Machine.Read.All` only if you use the MDE option.
- Restrict who can use the computer and account that hold the certificate.
- Keep the private key non-exportable unless you need to move the certificate.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky
