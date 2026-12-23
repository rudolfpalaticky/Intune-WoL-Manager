# Intune WoL Manager

A Windows desktop app (PowerShell + WPF) that loads devices with their Ethernet MAC addresses from Microsoft Intune and wakes selected machines with Wake-on-LAN.

![Intune WoL Manager device list](docs/screenshot.png)

## Features

- Certificate-based (app-only) sign-in to Microsoft Graph, with no client secret
- Built-in certificate generation with selectable validity, RSA key size, signature and private key exportability
- Device list with hostname, primary user (UPN), Ethernet MAC, wired IP, model, OS, OS version and last check-in
- MAC addresses shown in standard notation with dashes (`AA-BB-CC-DD-EE-FF`)
- Background search across all data columns that does not block typing, and sortable columns
- Copy any data cell, range of cells or the whole table to the clipboard
- Compact layout that gives most of the window to the device table, with a resizable execution log below it
- Large tick boxes, with ticked rows marked by a green bar and tint, and select all or clear in the table header
- Wake selected devices, with confirmation
- One **Check** button that tests ping, WinRM and RDP for the selected devices at the same time, shown as green or red dots in the device table. Each test can be switched on or off; only ping is on by default
- One **Cancel** button for every running operation
- Built-in magic packet sent to the Ethernet MAC, with selectable destinations and ports, and no external tool
- Network adapter selector for computers with several adapters, with the broadcast address calculated from the selected adapter
- Settings and last inventory saved between restarts, with an unsaved-changes indicator on the **Settings** tab
- Connection test on startup, when the Microsoft Graph authentication settings change, and on demand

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

1. Open the **Settings** tab and click **Generate certificate**. This creates a self-signed certificate, adds it automatically to the My certificate store of the current user (`CurrentUser\My`) and saves the public `.cer` file. The options and the button are together in the **New certificate** box; choose the options first if you do not want the defaults. The thumbprint of the new certificate is filled in automatically. If the thumbprint field is empty when the app starts, it is filled in from the newest valid certificate the app generated earlier. In both cases click **Apply settings** to test and save it.

   | Option | Default | Other choices |
   |---|---|---|
   | RSA key size | 2048-bit | 3072-bit, 4096-bit |
   | Signature | SHA-256 | SHA-384, SHA-512 |
   | Validity | 2 years | Any whole number of years, months or days, up to 10 years |
   | Exportable private key | Off | On |

   Microsoft Entra ID accepts RSA certificates only. It supports keys longer than 2048 bits and SHA-384 or SHA-512 signatures, and recommends 2048 bits as the best balance of security and performance. See [Create a self-signed public certificate to authenticate your application](https://learn.microsoft.com/en-us/entra/identity-platform/howto-create-self-signed-certificate). Larger keys take longer to generate. Nothing weaker than RSA 2048 with SHA-256 is offered.

   Microsoft documents no fixed maximum validity for an app registration certificate. A tenant can enforce one with the application policy **Restrict max certificate lifetime**, which is off by default; a certificate that is valid for longer is then refused on upload with "Credential lifetime exceeds the max value allowed as per assigned policy". Microsoft recommends a maximum of 180 days. See [Configure restrictions on how applications can be configured](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-app-management-policies). The 10-year limit is the app's own.

   Leave **Exportable private key** off unless the certificate must be moved to another computer. An exportable key can be copied out of the user profile together with the certificate. The app never exports the private key itself; it saves only the public `.cer` file.
2. Upload the `.cer` file in your app registration under **Certificates & secrets** > **Certificates**.

### 4. Connect

Enter the tenant ID, client ID and certificate thumbprint, then click **Apply settings**. The connection values are saved only if the connection test succeeds.

**Apply settings** tests the connection only when the tenant ID, client ID, certificate thumbprint differ from what was last applied. Other changes, including the network adapter, are saved without a test. To test at any time, click **Test connection** next to **Apply settings**. It tests the values currently entered and shows the result; nothing is saved.

**Apply settings** stays visible at the bottom of the **Settings** tab, whatever the scroll position. While something on the tab differs from what was last applied, **Unsaved changes** is shown next to the button and a dot is shown on the **Settings** tab header. If the connection test fails, the indicator stays, because the connection values were not saved.

### Settings tab layout and Reset to default

Each group of settings is in its own framed box: **Microsoft Graph authentication**, **New certificate**, **Network adapter**, **Magic packet methods**, **SecureOn password**, **Device check** and **Inventory**.

Every box except **Microsoft Graph authentication** and **SecureOn password** has a **Reset to default** button at its top right:

| Box | Reset to default restores |
|---|---|
| New certificate | 2048-bit, SHA-256, 2 years, private key not exportable |
| Network adapter | Automatic |
| Magic packet methods | Subnet broadcast, UDP port 9 |
| Device check | Ping only |
| Inventory | 10 devices per Graph batch, Windows devices only |

A reset only fills in the fields of its box. Like any other change, it is saved when you click **Apply settings**, and **Unsaved changes** is shown until then. The certificate options are not saved at all; they apply to the next **Generate certificate**.

## Usage

All actions are on the toolbar above the device table.

1. Click **Refresh inventory**.
2. Tick devices, or tick the box in the header of the first column to select all rows currently shown. Clear that box to clear the whole selection. It shows a dash when only some devices are ticked.
3. Click **Wake selected** and confirm.

Ticked rows have a filled green tick box, a green bar on the left and a green tint. This is separate from the blue highlight of cells selected for copying.

**Cancel** stops the running operation: wake, check, inventory refresh or connection test. Packets already sent cannot be recalled.

### Check (ping, WinRM and RDP)

Tick devices and click **Check**. One click runs every enabled test for every ticked device, all at the same time. The results appear in the **Ping**, **WinRM** and **RDP** columns while the check runs, and in the log.

Choose the tests under **Device check** on the **Settings** tab and click **Apply settings**. Only **Ping** is enabled by default. A disabled test is not run and its column is not shown on the **Devices** tab. With no test enabled, the **Check** button is hidden.

| Dot | Meaning |
|---|---|
| Green | Reachable |
| Red | Not reachable |
| Grey ring | Not checked |

| Column | Test |
|---|---|
| **Ping** | ICMP echo. A device that blocks ping in its firewall shows red even when it is on. |
| **WinRM** | TCP port 5985 (HTTP) or 5986 (HTTPS) accepts a connection. |
| **RDP** | TCP port 3389 accepts a connection. |

- The port tests do not sign in, so green means the port is open, not that you have access.
- Each device is tried by hostname first, then by the wired IP reported in Intune, which may be out of date.
- Point at a dot to see the detail and the time of the check. Click the column header to sort by result.
- Results are not saved. They are cleared when the inventory is refreshed or the app is restarted.
- A check after **Wake selected** is a quick way to see which devices came up. Allow a minute or two for them to start.

The connection status is shown at the top right, next to the tabs. The execution log is below the device table. Drag the gap between the table and the log to change the height of the log; the height is remembered.

A "Sent" entry in the log means the packets left your computer. It does not confirm that the device woke up.

### Search

Type in the search box to filter on any column. A MAC address can be typed with dashes, with colons or without separators. To clear the search, click the **✕** button at the right end of the box or press **Esc** while typing. The button is shown only while the box contains text.

The search is asynchronous. It starts a quarter of a second after you stop typing and the matching runs in the background, so typing stays responsive with a large inventory. If you keep typing while a search is running, its result is discarded and the search runs again with the new text.

### Copy

| Action | How |
|---|---|
| Select one value | Click the cell |
| Select a range | Drag, or use Shift+click and Ctrl+click |
| Select the whole table | Ctrl+A |
| Copy | Ctrl+C, or right-click > **Copy** |
| Copy with column names | Right-click > **Copy with headers** |

Several cells are copied as tab-separated text, so they paste into Excel as columns. The full value is copied even when the cell shows it shortened. The tick box column and the **Ping**, **WinRM** and **RDP** columns hold no data to copy, so they are always left out. When only cells of those columns are selected, **Copy** and **Copy with headers** are greyed out and Ctrl+C does nothing.

## Magic packet methods

Packets are always sent to the Ethernet MAC address of the device. Choose the destinations and ports on the **Settings** tab. One packet is sent for every enabled combination.

| Item | Enabled by default | Optional |
|---|---|---|
| MAC address | Ethernet (always) | None |
| Destination | Subnet broadcast address | `255.255.255.255`, unicast to the wired IP |
| UDP port | 9 | 7, 0 |
| Payload | Standard (102 bytes) | SecureOn, added when a password is set |

**Unicast to the wired IP** uses the wired IP address reported in Intune. It may be out of date or incorrect, for example after a new DHCP lease or a move to another network.

Raw Ethernet frames (EtherType `0x0842`) are not sent, because they need a packet capture driver on Windows.

Wi-Fi is not used. Wi-Fi MAC and wireless IP addresses are not read from Intune, and devices without an Ethernet MAC are not listed.

## Network and device requirements for Wake-on-LAN

- Wake-on-LAN enabled in BIOS/UEFI and in the network adapter settings
- Device connected by Ethernet and powered
- Windows Fast Startup may prevent waking from shutdown
- The sender must reach the target subnet. The subnet broadcast reaches only the subnet of the selected adapter. For a device in another VLAN, run the app on a computer in that VLAN or enable **Unicast to the wired IP**, which works only where the network forwards it.
- Default port is UDP 9. **Reset to default** in the **Magic packet methods** box on the **Settings** tab restores the default methods.

## Network adapter and broadcast address

On a computer with several network adapters, choose the one to send from under **Network adapter** on the **Settings** tab. The list shows every connected IPv4 adapter with its address, subnet mask and broadcast address.

| Selection | Packets leave through | Broadcast address |
|---|---|---|
| **Automatic** (default) | The route Windows chooses | That of the best adapter |
| A specific adapter | That adapter | That of the selected adapter |

The broadcast address is not a setting and cannot be typed in. It is calculated from the address and subnet mask of the adapter before every wake, and written to the log. The selection takes effect with **Apply settings** or the next wake. **Refresh adapters** reloads the list, for example after docking or connecting a VPN.

For **Automatic**, the best adapter is chosen as follows.

1. Only adapters that are up and have an IPv4 default gateway are considered. Loopback, tunnel and PPP adapters, `169.254.x.x` addresses and /31 or /32 subnets are ignored.
2. Physical adapters are preferred over VPN and virtual ones (recognised by name, for example Hyper-V, VMware, VirtualBox, WireGuard, AnyConnect).
3. Wired adapters are preferred over Wi-Fi.
4. If adapters still rank the same, the first by name is used.

An adapter without a default gateway, for example an isolated management network, is never chosen automatically, but you can select it in the list. The interface metric is not used. The log shows the adapter, address and mask that were used.

If the selected adapter is not connected, for example a dock that is unplugged, it stays in the list as **not connected** and packets use the automatic route until it is back. The log reports this when you wake devices.

## Inventory options

**Devices per Graph batch** (1 to 10) is the number of devices read from Microsoft Graph in one batch request during **Refresh inventory**. Each device needs two requests (Ethernet MAC and primary user) and Graph accepts 20 requests per batch, so 10 is the maximum and the fastest. Lower it only if refreshes are slow or fail because Graph throttles the requests (HTTP 429).

## Settings and data

Files are stored per user in `%APPDATA%\IntuneWoLManager`:

| File | Content |
|---|---|
| `settings.json` | Tenant ID, client ID, certificate thumbprint, enabled device checks, batch size, SecureOn password (plain text), magic packet methods, **Windows only** option, network adapter, execution log height |
| `inventory.json` | Last inventory, including user names and Ethernet MAC addresses |

Wi-Fi options and a broadcast address saved by an earlier version are ignored. A saved inventory from an earlier version is shown without its Wi-Fi data and without devices that have no Ethernet MAC, and with dashes in the MAC addresses.

Network, device check and inventory options are saved when you click **Apply settings** and when you close the app. On first start, the app uses the default methods. The broadcast address is never saved; it follows the selected adapter, so it stays correct when you move to another network.

## Troubleshooting

| Problem | Check |
|---|---|
| Connection failed | Tenant and client ID, uploaded certificate, admin consent. A new certificate can take a few minutes to work. |
| Primary user error 403 | `User.Read.All` added as **Application** permission with admin consent, then restart the app. |
| A device is missing | It needs an Ethernet MAC in Intune. **Windows only** is enabled by default. |
| **Unsaved changes** stays after **Apply settings** | The connection test failed, so the connection values were not saved. Check the log. |
| Device does not wake | BIOS and adapter settings, broadcast address, VLAN routing. |
| No **WinRM** or **RDP** column, or no **Check** button | Enable the test under **Device check** on the **Settings** tab and click **Apply settings**. |
| Ping, WinRM or RDP dot is red for a device that is on | Name resolution, the wired IP in Intune, and the firewall on the device (ICMP echo, TCP 5985 or 5986, TCP 3389). Remote Desktop and WinRM must also be enabled on the device. |
| Certificate upload is refused | The tenant policy **Restrict max certificate lifetime** allows a shorter validity. Generate a certificate with a shorter validity. |
| Wrong broadcast address | Select the right **Network adapter**. Click **Refresh adapters** if it is not listed. |
| Packets leave through the wrong network | Select the adapter under **Network adapter** instead of **Automatic**. |

## Limitations

- Uses the Microsoft Graph `beta` endpoint, which can change without notice.
- Intune provides at most one Ethernet MAC per device here, so docks, USB adapters and second network ports may be missing.
- **Wired IP** is what Intune last recorded. It can be empty or out of date.
- Magic packets are sent to Ethernet MAC addresses only. Waking over Wi-Fi is not supported.
- Inventory is only as current as the last refresh and device check-in.

## Security

- Never commit private keys (`.pfx`, `.pem`), `settings.json` or `inventory.json`.
- Grant only the two permissions listed above.
- Restrict who can use the computer and account that hold the certificate.
- Keep the private key non-exportable unless you need to move the certificate. Protect any exported `.pfx` file with a strong password and delete it after the import.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Rudolf Palaticky
