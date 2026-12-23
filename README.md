# Intune WoL Manager

**Version 1.0**

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph, with no client secret
- Built-in certificate generation
- Device list with hostname, primary user, Ethernet MAC, wired IP, model, OS, OS version and last check-in
- Search, sort and copy of the device table
- Wake selected devices with a built-in magic packet, with selectable destinations and ports
- **Check** button that tests ping, WinRM and RDP for the selected devices
- Network adapter selector for computers with several adapters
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

1. On the **Settings** tab, choose the options in the **New certificate** box and click **Generate certificate**. The certificate is added to the My certificate store of the current user (`CurrentUser\My`), the public `.cer` file is saved and the thumbprint is filled in.

   | Option | Default | Other choices |
   |---|---|---|
   | RSA key size | 2048-bit | 3072-bit, 4096-bit |
   | Signature | SHA-256 | SHA-384, SHA-512 |
   | Validity | 2 years | Whole years, months or days, up to 10 years |
   | Exportable private key | Off | On |

2. Upload the `.cer` file in your app registration under **Certificates & secrets** > **Certificates**.

A tenant can limit the certificate validity with the application policy **Restrict max certificate lifetime**. See [Configure restrictions on how applications can be configured](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-app-management-policies).

### 4. Connect

Enter the tenant ID, client ID and certificate thumbprint, then click **Apply settings**. The connection is tested, and the values are saved and used for **Refresh inventory** only if the test succeeds.

- **Apply settings** tests the connection only when these three values change.
- **Test connection** tests the values entered without saving them.
- **Unsaved changes** is shown while something on the tab has not been applied.
- **Reset to default** restores the defaults of the **Network adapter**, **Magic packet methods**, **Device check** and **Inventory** boxes. Click **Apply settings** to save.

## Usage

1. Click **Refresh inventory**.
2. Tick devices, or tick the box in the header of the first column to select all rows shown.
3. Click **Wake selected** and confirm.

**Cancel** stops the running operation. Packets already sent cannot be recalled. A "Sent" entry in the log means the packets left your computer; it does not confirm that the device woke up.

Drag the gap between the table and the execution log to change the height of the log.

### Check (ping, WinRM and RDP)

Tick devices and click **Check**. The enabled tests run in parallel and the results appear as dots in the last columns of the table: green is reachable, red is not reachable, a grey ring is not checked.

| Column | Test | Default |
|---|---|---|
| **Ping** | ICMP echo | On |
| **WinRM** | TCP port 5985 or 5986 | Off |
| **RDP** | TCP port 3389 | Off |

Enable or disable the tests under **Device check** on the **Settings** tab. A disabled test has no column. The port tests do not sign in, so green means only that the port is open. Results are not saved.

### Search

Type in the search box to filter on any column. A MAC address can be typed with dashes, with colons or without separators. Click **✕** in the box or press **Esc** to clear the search.

### Copy

| Action | How |
|---|---|
| Select | Click a cell, drag for a range, or press Ctrl+A for the whole table |
| Copy | Ctrl+C, or right-click > **Copy** |
| Copy with column names | Right-click > **Copy with headers** |

Cells are copied as tab-separated text. The tick box, **Ping**, **WinRM** and **RDP** columns and the empty column at the right cannot be highlighted or copied.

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
- The sender must reach the target subnet. The subnet broadcast reaches only the subnet of the selected adapter.

## Network adapter and broadcast address

Choose the adapter to send from under **Network adapter** on the **Settings** tab. The broadcast address is calculated from the adapter before every wake and written to the log.

| Selection | Packets leave through | Broadcast address |
|---|---|---|
| **Automatic** (default) | The route Windows chooses | That of the best adapter |
| A specific adapter | That adapter | That of the selected adapter |

**Automatic** prefers an adapter with a default gateway, physical before VPN or virtual, wired before Wi-Fi. **Refresh adapters** reloads the list.

## Inventory options

| Option | Default | Note |
|---|---|---|
| Devices per Graph batch | 10 (maximum) | Lower it only if Graph throttles the requests (HTTP 429) |
| Limit inventory to Windows devices | On | |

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
| **Unsaved changes** stays after **Apply settings** | The connection test failed. Check the log. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| No **WinRM** or **RDP** column, or no **Check** button | Enable the test under **Device check** and click **Apply settings**. |
| Dot is red for a device that is on | Name resolution, the wired IP in Intune and the firewall on the device. |
| Certificate upload is refused | The tenant policy allows a shorter validity. Generate a certificate with a shorter validity. |
| Wrong broadcast address or network | Select the right **Network adapter** instead of **Automatic**. |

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
