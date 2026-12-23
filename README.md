# Intune WoL Manager

**Version 1.0**

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph with built-in certificate generation
- Intune device list with search, sort, and copy
- Wake selected devices with customizable destinations, UDP ports, and SecureOn support
- **Check** button to test ping, WinRM, and RDP reachability
- Persisted settings and last inventory

## Requirements

| Item | Requirement |
|---|---|
| OS | Windows 10 or 11 |
| PowerShell | 7.2 or later |
| Module | `Microsoft.Graph.Authentication` (auto-installed if missing) |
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

If Windows blocks the script, run `Unblock-File .\Intune-WoL-Manager.ps1`.

### 3. Create the certificate

1. On the **Settings** tab, open **Authentication**, configure **New certificate**, and click **Generate certificate**. The certificate is added to `CurrentUser\My`, the `.cer` file is saved, and the thumbprint is filled in.

   | Option | Default | Other choices |
   |---|---|---|
   | RSA key size | 2048-bit | 3072-bit, 4096-bit |
   | Signature | SHA-256 | SHA-384, SHA-512 |
   | Validity | 2 years | Whole years, months, or days (max 10 years) |
   | Exportable private key | Off | On |

2. Upload the `.cer` file in your app registration under **Certificates & secrets** > **Certificates**.

Note: Tenant policies can limit maximum certificate lifetime. See [Configure restrictions on how applications can be configured](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-app-management-policies).

### 4. Connect

Enter the tenant ID, client ID, and certificate thumbprint under **Settings** > **Microsoft Graph settings**, then click **Authenticate** to test and save. All other settings save automatically.

## Usage

1. Click **Refresh inventory**.
2. Tick the devices.
3. Click **Wake selected** and confirm.

### Check (ping, WinRM, and RDP)

Tick devices and click **Check** (green = reachable, red = unreachable). Configure tests under **Settings** > **Device tab** > **Device check**.

| Column | Test | Default |
|---|---|---|
| **Ping** | ICMP echo | On |
| **WinRM** | TCP port 5985 or 5986 | Off |
| **RDP** | TCP port 3389 | Off |

## Magic packet methods

One packet is sent to the Ethernet MAC address for every enabled destination and port combination.

| Item | Enabled by default | Optional |
|---|---|---|
| Destination | Subnet broadcast address | `255.255.255.255`, unicast to the wired IP |
| UDP port | 9 | 7, 0 |
| Payload | Standard (102 bytes) | SecureOn (when a password is set) |

The subnet broadcast address is calculated automatically from the best adapter with a default gateway (physical before VPN/virtual, wired before Wi-Fi).

## WoL requirements

- Wake-on-LAN enabled in BIOS/UEFI and network adapter settings
- Device connected via Ethernet and powered
- Windows Fast Startup disabled (may block waking from shutdown)
- Sender must reach the target subnet

## Inventory options

| Option | Default | Note |
|---|---|---|
| Devices per Graph batch | 10 (maximum) | Lower only if Graph returns HTTP 429 |
| Limit inventory to Windows devices | On | |

## Settings and data

Stored per user in `%APPDATA%\IntuneWoLManager`:

| File | Content |
|---|---|
| `settings.json` | Connection values, options, and SecureOn password (plain text) |
| `inventory.json` | Last inventory (includes usernames and Ethernet MAC addresses) |

## Troubleshooting

| Problem | Check |
|---|---|
| Connection failed | Tenant/client ID, uploaded certificate, admin consent (new certs take a few minutes). |
| Primary user error 403 | Ensure `User.Read.All` is an **Application** permission with admin consent, then restart. |
| Device is missing | Requires an Ethernet MAC in Intune; **Windows only** is enabled by default. |
| **Authenticate** stays active | Connection test failed; check the log. |
| Device does not wake | BIOS/adapter settings, broadcast address, VLAN routing. |
| Missing **WinRM**/**RDP** column or **Check** button | Enable the test under **Device check**. |
| Red dot for a powered-on device | Name resolution, Intune wired IP, device firewall. |
| Certificate upload refused | Shorten validity to match tenant policy. |
| Wrong broadcast address | Disconnect VPNs or check active network adapters. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint.
- Intune reports at most one Ethernet MAC per device (docks, USB adapters, and secondary ports may be missing).
- **Wired IP** reflects Intune's last record and may be empty or outdated.
- Wake over Wi-Fi is not supported.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json`, or `inventory.json`.
- Grant only the two required Graph permissions.
- Keep the private key non-exportable unless moving the certificate.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky