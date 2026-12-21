#requires -Version 7.0
<#
.SYNOPSIS
    Intune Wake-on-LAN Manager - Dark WPF Edition

.DESCRIPTION
    Desktop application for Intune inventory, Ethernet MAC retrieval,
    Primary User retrieval, and Wake-on-LAN.

.REQUIREMENTS
    - Windows 10/11
    - PowerShell 7.2+
    - Microsoft.Graph.Authentication module
    - Entra ID app registration with DeviceManagementManagedDevices.Read.All
      and User.Read.All (Application permissions, admin consent granted)
    - Certificate with private key in CurrentUser\My or LocalMachine\My

.NOTES
    Copyright (c) 2026 Rudolf Palaticky. Released under the MIT License.
    https://github.com/rudolfpalaticky/Intune-WoL-Manager

    The Primary User relationship uses Microsoft Graph beta.
    Wake-on-LAN broadcast is limited to the configured broadcast domain.
#>

# ============================== CONFIGURATION ==============================

$script:Config = [ordered]@{
    TenantId                = "YOUR-TENANT-ID"
    ClientId                = "YOUR-APPLICATION-CLIENT-ID"
    CertificateThumbprint   = "YOUR-CERTIFICATE-THUMBPRINT"

    # Optional. Leave blank to calculate the broadcast for the first active
    # IPv4 adapter with a default gateway.
    BroadcastAddress        = ""
    UdpPort                 = 9

    WindowsOnly             = $true
    DevicesPerBatch         = 10       # 2 requests/device; Graph max is 20
}

# ============================== PRE-FLIGHT ==============================

$ErrorActionPreference = "Stop"

if ($PSVersionTable.PSVersion.Major -lt 7) {
    throw "PowerShell 7 or later is required."
}

if (-not $IsWindows) {
    throw "This WPF application must run on Windows."
}

if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
    Install-Module Microsoft.Graph.Authentication -Scope CurrentUser -Force
}
Import-Module Microsoft.Graph.Authentication

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# ============================== WPF XAML ==============================

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Intune WoL Manager" Height="820" Width="1320"
        MinHeight="680" MinWidth="1050" WindowStartupLocation="CenterScreen"
        Background="#111827" Foreground="#E5E7EB" FontFamily="Segoe UI">
  <Window.Resources>
    <SolidColorBrush x:Key="Panel" Color="#1F2937"/>
    <SolidColorBrush x:Key="Panel2" Color="#273449"/>
    <SolidColorBrush x:Key="Muted" Color="#9CA3AF"/>
    <SolidColorBrush x:Key="Accent" Color="#38BDF8"/>
    <SolidColorBrush x:Key="Green" Color="#34D399"/>
    <SolidColorBrush x:Key="Amber" Color="#FBBF24"/>
    <SolidColorBrush x:Key="Red" Color="#F87171"/>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#334155"/>
      <Setter Property="Foreground" Value="#F9FAFB"/>
      <Setter Property="BorderBrush" Value="#475569"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Margin" Value="4"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Face" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Face" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#111827"/>
      <Setter Property="Foreground" Value="#F9FAFB"/>
      <Setter Property="BorderBrush" Value="#475569"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="9,7"/>
      <Setter Property="CaretBrush" Value="White"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="#172033"/>
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="BorderBrush" Value="#374151"/>
      <Setter Property="RowBackground" Value="#1B2638"/>
      <Setter Property="AlternatingRowBackground" Value="#202D42"/>
      <Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#334155"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="SelectionMode" Value="Extended"/>
      <Setter Property="SelectionUnit" Value="FullRow"/>
      <Setter Property="IsReadOnly" Value="True"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="#334155"/>
      <Setter Property="Foreground" Value="#F9FAFB"/>
      <Setter Property="Padding" Value="8"/>
      <Setter Property="BorderBrush" Value="#475569"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridColumnHeader">
            <Grid>
              <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="0,0,1,1" Padding="{TemplateBinding Padding}">
                <DockPanel>
                  <TextBlock x:Name="Arrow" DockPanel.Dock="Right" Foreground="#38BDF8" Margin="6,0,0,0"
                             VerticalAlignment="Center" Visibility="Collapsed"/>
                  <ContentPresenter VerticalAlignment="Center"/>
                </DockPanel>
              </Border>
              <Thumb x:Name="PART_LeftHeaderGripper" HorizontalAlignment="Left" Width="6" Cursor="SizeWE" Opacity="0"/>
              <Thumb x:Name="PART_RightHeaderGripper" HorizontalAlignment="Right" Width="6" Cursor="SizeWE" Opacity="0"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="SortDirection" Value="Ascending">
                <Setter TargetName="Arrow" Property="Text" Value="▲"/>
                <Setter TargetName="Arrow" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="SortDirection" Value="Descending">
                <Setter TargetName="Arrow" Property="Text" Value="▼"/>
                <Setter TargetName="Arrow" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="Padding" Value="7,5"/>
      <Setter Property="BorderThickness" Value="0"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="Margin" Value="5"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#CBD5E1"/>
      <Setter Property="Background" Value="#273449"/>
      <Setter Property="Padding" Value="18,10"/>
      <Setter Property="BorderBrush" Value="#475569"/>
      <Setter Property="BorderThickness" Value="1,1,1,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="TabBorder" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="4,4,0,0" Padding="{TemplateBinding Padding}">
              <ContentPresenter x:Name="TabContent" ContentSource="Header"
                                HorizontalAlignment="Center" VerticalAlignment="Center"
                                RecognizesAccessKey="True" TextElement.Foreground="{TemplateBinding Foreground}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#111827"/>
                <Setter TargetName="TabBorder" Property="BorderBrush" Value="#38BDF8"/>
                <Setter TargetName="TabBorder" Property="BorderThickness" Value="1,1,1,0"/>
                <Setter Property="Foreground" Value="#F9FAFB"/>
                <Setter Property="Panel.ZIndex" Value="1"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#334155"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Foreground" Value="#64748B"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="18">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- Header -->
    <Grid Grid.Row="0" Margin="2,0,2,14">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="INTUNE WoL MANAGER" FontSize="23" FontWeight="Bold" Foreground="#F9FAFB"/>
        <TextBlock Text="Microsoft Intune · Certificate authentication · Wake-on-LAN" Foreground="#9CA3AF" Margin="0,3,0,0"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
        <Ellipse x:Name="ConnectionDot" Width="9" Height="9" Fill="#FBBF24" Margin="0,0,8,0"/>
        <TextBlock x:Name="ConnectionText" Text="Not connected" Foreground="#9CA3AF" VerticalAlignment="Center"/>
      </StackPanel>
    </Grid>

    <!-- Main tabs -->
    <TabControl Grid.Row="2" Background="#111827" BorderBrush="#374151">
      <TabItem Header="Devices">
        <Grid Margin="10">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="170"/>
          </Grid.RowDefinitions>
          <DockPanel Grid.Row="0" Margin="0,0,0,8" LastChildFill="False">
            <Grid Width="330">
              <TextBox x:Name="SearchBox" ToolTip="Search all columns"/>
              <!-- placeholder: shown while empty, clicks pass through to the box -->
              <TextBlock Text="🔍 Search all columns..." Foreground="#9CA3AF" Margin="12,0,0,0"
                         VerticalAlignment="Center" IsHitTestVisible="False">
                <TextBlock.Style>
                  <Style TargetType="TextBlock">
                    <Setter Property="Visibility" Value="Collapsed"/>
                    <Style.Triggers>
                      <DataTrigger Binding="{Binding Text, ElementName=SearchBox}" Value="">
                        <Setter Property="Visibility" Value="Visible"/>
                      </DataTrigger>
                    </Style.Triggers>
                  </Style>
                </TextBlock.Style>
              </TextBlock>
            </Grid>
            <Button x:Name="RefreshButton" Content="Refresh inventory" Width="160" Margin="10,0,0,0"/>
          </DockPanel>
          <TextBlock Grid.Row="1" x:Name="DeviceCountText" Text="No inventory loaded" Foreground="#9CA3AF" Margin="3,0,0,7"/>
          <DataGrid x:Name="DeviceGrid" Grid.Row="2" AlternationCount="2">
            <DataGrid.Columns>
              <DataGridTemplateColumn Header="Select" Width="70" CanUserSort="False">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                              HorizontalAlignment="Center"/>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTextColumn Header="Hostname" Binding="{Binding DeviceName}" Width="160"/>
              <DataGridTextColumn Header="Primary user" Binding="{Binding PrimaryUser}" Width="240"/>
              <DataGridTextColumn Header="Ethernet MAC" Binding="{Binding EthernetMAC}" Width="145"/>
              <DataGridTextColumn Header="Model" Binding="{Binding Model}" Width="180"/>
              <DataGridTextColumn Header="OS" Binding="{Binding OperatingSystem}" Width="90"/>
              <DataGridTextColumn Header="OS version" Binding="{Binding OSVersion}" Width="130"/>
              <DataGridTextColumn Header="Last check-in" Binding="{Binding LastCheckIn}" Width="*" MinWidth="130"/>
            </DataGrid.Columns>
          </DataGrid>
          <DockPanel Grid.Row="3" Margin="0,10,0,0">
            <StackPanel Orientation="Horizontal" DockPanel.Dock="Left">
              <Button x:Name="SelectAllButton" Content="Select all"/>
              <Button x:Name="ClearSelectionButton" Content="Clear selection"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
              <Button x:Name="WakeSelectedButton" Content="⚡ Wake selected" Background="#047857" BorderBrush="#059669"/>
              <Button x:Name="CancelButton" Content="Cancel wake" Background="#991B1B" BorderBrush="#DC2626" IsEnabled="False"/>
            </StackPanel>
          </DockPanel>
          <GroupBox Grid.Row="4" Header="Execution log" Foreground="#CBD5E1" BorderBrush="#475569" Margin="0,8,0,0">
            <TextBox x:Name="LogBox" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap"
                     VerticalScrollBarVisibility="Auto" VerticalContentAlignment="Top" Background="#0B1220"
                     FontFamily="Consolas" FontSize="12" BorderThickness="0"/>
          </GroupBox>
        </Grid>
      </TabItem>

      <TabItem Header="Settings">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="18" MaxWidth="760" HorizontalAlignment="Left">
            <TextBlock Text="Microsoft Graph authentication" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Tenant ID" Foreground="#9CA3AF"/><TextBox x:Name="TenantBox" Margin="0,4,0,12"/>
            <TextBlock Text="Application (client) ID" Foreground="#9CA3AF"/><TextBox x:Name="ClientBox" Margin="0,4,0,12"/>
            <TextBlock Text="Certificate thumbprint" Foreground="#9CA3AF"/>
            <DockPanel LastChildFill="True" Margin="0,4,0,12">
              <Button x:Name="GenerateCertificateButton" Content="Generate certificate" DockPanel.Dock="Right" Margin="8,0,0,0" Background="#065F46"/>
              <TextBox x:Name="ThumbBox"/>
            </DockPanel>
            <TextBlock Text="Generates a 2-year RSA-2048 self-signed certificate in CurrentUser\My and exports the public .cer file for upload to the Entra app registration." Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,0,0,10"/>
            <Separator Background="#475569" Margin="0,8,0,16"/>
            <TextBlock Text="Wake-on-LAN network" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Broadcast address" Foreground="#9CA3AF"/>
            <StackPanel Orientation="Horizontal" Margin="0,4,0,12">
              <TextBox x:Name="BroadcastBox" Width="180"/>
              <Button x:Name="DetectButton" Content="Detect" Margin="8,0,0,0"/>
            </StackPanel>
            <TextBlock Text="UDP port" Foreground="#9CA3AF"/>
            <TextBox x:Name="PortBox" Width="100" Text="9" HorizontalAlignment="Left" Margin="0,4,0,12"/>
            <Separator Background="#475569" Margin="0,8,0,16"/>
            <TextBlock Text="Inventory" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Devices per Graph batch (max 10; two requests per device)" Foreground="#9CA3AF"/>
            <TextBox x:Name="BatchBox" Text="10" Width="100" HorizontalAlignment="Left" Margin="0,4,0,12"/>
            <CheckBox x:Name="SettingsWindowsOnly" Content="Limit inventory to Windows devices" IsChecked="True"/>
            <Button x:Name="SaveSettingsButton" Content="Apply settings" HorizontalAlignment="Left" Margin="0,18,0,0" Background="#075985"/>
            <TextBlock Text="App permissions required: DeviceManagementManagedDevices.Read.All and User.Read.All (Application). Admin consent is required."
                       Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,20,0,0"/>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
    </TabControl>

    <!-- Status footer -->
    <Grid Grid.Row="3" Margin="3,12,3,0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock x:Name="StatusText" Text="Ready" Foreground="#9CA3AF"/>
        <ProgressBar x:Name="BusyProgress" Height="4" Width="260" HorizontalAlignment="Left"
                     IsIndeterminate="False" Visibility="Collapsed" Margin="0,5,0,0"/>
      </StackPanel>
      <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
        <TextBlock Text="Intune WoL Manager · © 2026 Rudolf Palaticky" Foreground="#64748B" VerticalAlignment="Center"/>
      </StackPanel>
    </Grid>
  </Grid>
</Window>
'@

$reader = [System.Xml.XmlNodeReader]::new($xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)

# ============================== CONTROL REFERENCES ==============================

$controlNames = @(
    "ConnectionDot","ConnectionText",
    "SearchBox","RefreshButton","DeviceCountText",
    "DeviceGrid","WakeSelectedButton",
    "BroadcastBox","PortBox",
    "LogBox","TenantBox","ClientBox","ThumbBox","BatchBox",
    "SettingsWindowsOnly","SaveSettingsButton","GenerateCertificateButton",
    "StatusText","BusyProgress","CancelButton","SelectAllButton","ClearSelectionButton","DetectButton"
)

foreach ($name in $controlNames) {
    Set-Variable -Name $name -Value $script:Window.FindName($name) -Scope Script
}

# ============================== APPLICATION STATE ==============================

$script:Inventory = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
$script:Worker = $null
$script:WorkerHandle = $null
$script:WorkerKind = $null
$script:WorkerTimer = [Windows.Threading.DispatcherTimer]::new()
$script:WorkerTimer.Interval = [TimeSpan]::FromMilliseconds(400)

# Directed broadcast of the best local adapter. Uses .NET, so it needs no NetTCPIP cmdlets.
# Adapters need a default gateway; physical adapters win over VPN/virtual ones, wired over Wi-Fi.
function Get-LocalBroadcastInfo {
    $virtual = 'VPN|Virtual|Hyper-V|VMware|VirtualBox|TAP-|Wintun|WireGuard|Fortinet|AnyConnect|PANGP'

    $candidates = foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ("$($nic.OperationalStatus)" -ne "Up") { continue }
        if ("$($nic.NetworkInterfaceType)" -in "Loopback","Tunnel","Ppp") { continue }

        $properties = $nic.GetIPProperties()
        $gateway = @($properties.GatewayAddresses | Where-Object {
            "$($_.Address.AddressFamily)" -eq "InterNetwork" -and "$($_.Address)" -ne "0.0.0.0"
        })
        if (-not $gateway) { continue }

        foreach ($unicast in $properties.UnicastAddresses) {
            if ("$($unicast.Address.AddressFamily)" -ne "InterNetwork") { continue }
            if ("$($unicast.Address)" -like "169.254.*") { continue }

            $ip = $unicast.Address.GetAddressBytes()
            $mask = $unicast.IPv4Mask.GetAddressBytes()
            # skip /0, /31 and /32, which have no usable broadcast address
            if ($mask[0] -eq 0 -or ($mask[0] -eq 255 -and $mask[1] -eq 255 -and $mask[2] -eq 255 -and $mask[3] -ge 254)) { continue }

            $broadcast = [byte[]]::new(4)
            for ($i = 0; $i -lt 4; $i++) { $broadcast[$i] = [byte]($ip[$i] -bor (255 -bxor $mask[$i])) }

            [PSCustomObject]@{
                Broadcast = [System.Net.IPAddress]::new($broadcast).ToString()
                Address   = "$($unicast.Address)"
                Mask      = "$($unicast.IPv4Mask)"
                Adapter   = $nic.Name
                IsVirtual = "$($nic.Name) $($nic.Description)" -match $virtual
                IsWired   = "$($nic.NetworkInterfaceType)" -like "*Ethernet*"
            }
        }
    }

    $best = $candidates |
        Sort-Object @{Expression = { $_.IsVirtual }}, @{Expression = { -not $_.IsWired }} |
        Select-Object -First 1
    if (-not $best) {
        throw "No active IPv4 adapter with a default gateway was found. Enter the broadcast address manually."
    }
    return $best
}

# ============================== PERSISTENT SETTINGS ==============================

# Per Windows user. Holds identifiers only; the private key stays in the certificate store.
$script:SettingsPath = Join-Path $env:APPDATA "IntuneWoLManager\settings.json"
$script:SettingsLoadMessage = $null

if (Test-Path -LiteralPath $script:SettingsPath) {
    try {
        $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
        foreach ($key in "TenantId","ClientId","CertificateThumbprint") {
            if ($saved.$key) { $script:Config[$key] = [string]$saved.$key }
        }
        $script:SettingsLoadMessage = "Saved connection settings loaded."
    }
    catch {
        $script:SettingsLoadMessage = "Could not read $($script:SettingsPath): $($_.Exception.Message)"
    }
}

function Save-ConnectionSettings {
    param([Parameter(Mandatory)]$Settings)

    $folder = Split-Path $script:SettingsPath -Parent
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $temp = "$($script:SettingsPath).tmp"
    [ordered]@{
        TenantId              = $Settings.TenantId
        ClientId              = $Settings.ClientId
        CertificateThumbprint = $Settings.CertificateThumbprint
    } | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding utf8
    Move-Item -LiteralPath $temp -Destination $script:SettingsPath -Force
}

# [ordered] dictionaries have no Clone() method
function Copy-Config {
    $copy = [ordered]@{}
    foreach ($key in $script:Config.Keys) { $copy[$key] = $script:Config[$key] }
    return $copy
}

function Set-ConnectionStatus {
    param([string]$Text, [string]$Color)
    $ConnectionText.Text = $Text
    $ConnectionDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
}

# Populate settings. If no broadcast address was explicitly configured,
# calculate it automatically from the active IPv4 address and subnet prefix.
$script:DetectionMessage = $null
if ([string]::IsNullOrWhiteSpace($Config.BroadcastAddress)) {
    try {
        $detected = Get-LocalBroadcastInfo
        $Config.BroadcastAddress = $detected.Broadcast
        $script:DetectionMessage = "Detected $($detected.Address) / $($detected.Mask) on '$($detected.Adapter)'; broadcast $($detected.Broadcast)."
    }
    catch {
        # Leave the field blank so the user can enter a value manually.
        $Config.BroadcastAddress = ""
        $script:DetectionMessage = "Broadcast detection failed: $($_.Exception.Message)"
    }
}

$TenantBox.Text = $Config.TenantId
$ClientBox.Text = $Config.ClientId
$ThumbBox.Text = $Config.CertificateThumbprint
$BroadcastBox.Text = $Config.BroadcastAddress
$PortBox.Text = [string]$Config.UdpPort
$BatchBox.Text = [string]$Config.DevicesPerBatch
$SettingsWindowsOnly.IsChecked = $Config.WindowsOnly

$DeviceGrid.ItemsSource = $script:Inventory

# ============================== UI HELPERS ==============================

function Add-Log {
    param([string]$Message, [string]$Level = "INFO")
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "HH:mm:ss"), $Level, $Message
    $LogBox.AppendText($line + [Environment]::NewLine)
    $LogBox.ScrollToEnd()
}

function Set-Busy {
    param([bool]$Busy, [string]$Message = "")
    $RefreshButton.IsEnabled = -not $Busy
    $WakeSelectedButton.IsEnabled = -not $Busy
    $SaveSettingsButton.IsEnabled = -not $Busy
    $BusyProgress.Visibility = if ($Busy) { "Visible" } else { "Collapsed" }
    $BusyProgress.IsIndeterminate = $Busy
    if (-not $Busy) { $CancelButton.IsEnabled = $false }
    if ($Message) { $StatusText.Text = $Message }
}

function Update-DeviceCount {
    $DeviceCountText.Text = "$($script:Inventory.Count) devices with Ethernet MAC"
}

function Refresh-GridFilter {
    $term = $SearchBox.Text
    $view = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:Inventory)
    if ([string]::IsNullOrWhiteSpace($term)) {
        $view.Filter = $null
    }
    else {
        $view.Filter = {
            param($item)
            # plain text match (no wildcards) against every data column
            foreach ($name in "DeviceName","PrimaryUser","EthernetMAC","Model","OperatingSystem","OSVersion","LastCheckIn") {
                if ("$($item.$name)".IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
            # also accept a MAC typed as AA:BB:CC or AA-BB-CC
            if ($term -match '^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{0,2})+$') {
                return "$($item.EthernetMAC)" -like "*$($term -replace '[:-]','')*"
            }
            return $false
        }.GetNewClosure()
    }
    $view.Refresh()
}

# Applies a sort to the grid and shows its direction in the column headers.
function Set-GridSort {
    param([object[]]$Sort)

    if (-not $Sort) {
        $Sort = @([System.ComponentModel.SortDescription]::new("DeviceName", [System.ComponentModel.ListSortDirection]::Ascending))
    }
    $DeviceGrid.Items.SortDescriptions.Clear()
    foreach ($column in $DeviceGrid.Columns) { $column.SortDirection = $null }

    foreach ($description in $Sort) {
        $DeviceGrid.Items.SortDescriptions.Add($description)
        foreach ($column in $DeviceGrid.Columns) {
            if ($column.SortMemberPath -eq $description.PropertyName) { $column.SortDirection = $description.Direction }
        }
    }
}

function Get-SelectedDevices {
    return @($script:Inventory | Where-Object { $_.Selected -and $_.EthernetMAC -match '^[0-9A-Fa-f]{12}$' })
}

# ============================== INVENTORY CACHE ==============================

$script:CachePath = Join-Path (Split-Path $script:SettingsPath -Parent) "inventory.json"

function Save-InventoryCache {
    try {
        New-Item -ItemType Directory -Path (Split-Path $script:CachePath -Parent) -Force | Out-Null
        $temp = "$($script:CachePath).tmp"
        [ordered]@{
            TenantId = $script:Config.TenantId
            SavedAt  = (Get-Date).ToString("o")
            Devices  = @($script:Inventory | Select-Object * -ExcludeProperty Selected)
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $temp -Encoding utf8
        Move-Item -LiteralPath $temp -Destination $script:CachePath -Force
    }
    catch {
        Add-Log "Could not save the inventory cache: $($_.Exception.Message)" "WARN"
    }
}

function Import-InventoryCache {
    if (-not (Test-Path -LiteralPath $script:CachePath)) { return }
    try {
        $cache = Get-Content -LiteralPath $script:CachePath -Raw | ConvertFrom-Json
        # never show devices that belong to another tenant
        if ($cache.TenantId -ne $script:Config.TenantId) { return }

        foreach ($item in @($cache.Devices | Where-Object EthernetMAC)) {
            $item | Add-Member -NotePropertyName Selected -NotePropertyValue $false -Force
            $item.PrimaryUser = "$($item.PrimaryUser)" -replace '[^;<>]*<([^<>]*)>', '$1'
            $script:Inventory.Add($item)
        }
        Update-DeviceCount
        $when = ([datetime]$cache.SavedAt).ToString("g")
        $DeviceCountText.Text += " (saved inventory from $when)"
        Add-Log "Loaded $($script:Inventory.Count) devices from the inventory saved $when."
    }
    catch {
        Add-Log "Could not load the saved inventory: $($_.Exception.Message)" "WARN"
    }
}

# ============================== BACKGROUND WORKER ==============================

function Start-Worker {
    param(
        [Parameter(Mandatory)][string]$Kind,
        [Parameter(Mandatory)][scriptblock]$Code,
        [object[]]$Arguments = @()
    )

    if ($script:Worker) {
        Add-Log "Another operation is already running." "WARN"
        return
    }

    Set-Busy $true "Running $Kind..."
    Add-Log "Starting $Kind."

    $script:Worker = [powershell]::Create()
    [void]$script:Worker.AddScript($Code.ToString())
    foreach ($arg in $Arguments) {
        [void]$script:Worker.AddArgument($arg)
    }

    $script:WorkerHandle = $script:Worker.BeginInvoke()
    $script:WorkerKind = $Kind
    $script:WorkerTimer.Start()
}

$script:WorkerTimer.Add_Tick({

    if (-not $script:WorkerHandle -or -not $script:WorkerHandle.IsCompleted) {
        return
    }

    $script:WorkerTimer.Stop()

    try {
        $output = @($script:Worker.EndInvoke($script:WorkerHandle))
        $errors = @($script:Worker.Streams.Error)

        foreach ($warning in $script:Worker.Streams.Warning) { Add-Log $warning.Message "WARN" }

        if ($errors.Count -gt 0) {
            foreach ($err in $errors) { Add-Log $err.ToString() "ERROR" }
        }

        if ($script:WorkerKind -eq "Inventory") {
            $sort = @($DeviceGrid.Items.SortDescriptions)
            $script:Inventory.Clear()
            foreach ($item in $output) {
                if ($item -and $item.PSObject.Properties["DeviceName"]) {
                    $item | Add-Member -NotePropertyName Selected -NotePropertyValue $false -Force
                    $script:Inventory.Add($item)
                }
            }
            Update-DeviceCount
            Refresh-GridFilter
            Set-GridSort $sort
            Add-Log "Inventory loaded: $($script:Inventory.Count) devices." "SUCCESS"
            if ($script:Inventory.Count -gt 0) { Save-InventoryCache }
        }
        elseif ($script:WorkerKind -eq "Wake") {
            foreach ($item in $output) {
                if ($item -and $item.PSObject.Properties["PacketStatus"]) {
                    Add-Log "$($item.DeviceName): $($item.PacketStatus) $($item.ErrorMessage)"
                }
            }
        }

        elseif ($script:WorkerKind -eq "ConnectionTest") {
            $test = $output | Where-Object { $_ -and $_.PSObject.Properties["Success"] } | Select-Object -Last 1
            if ($test -and $test.Success) {
                Set-ConnectionStatus "Connection verified" "#34D399"
                Add-Log "Connection to Entra ID and Intune verified." "SUCCESS"
                if ($test.Warning) {
                    Set-ConnectionStatus "Connected, primary user unavailable" "#FBBF24"
                    Add-Log $test.Warning "WARN"
                }
                if (-not $script:StartupTest) {
                    try {
                        Save-ConnectionSettings $test.Settings
                        Add-Log "Connection settings saved to $($script:SettingsPath)"
                        $text = "Connection successful. Settings saved."
                        if ($test.Warning) { $text += "`n`n$($test.Warning)" }
                        [System.Windows.MessageBox]::Show($text,"Settings") | Out-Null
                    }
                    catch {
                        Add-Log "Saving settings failed: $($_.Exception.Message)" "ERROR"
                        [System.Windows.MessageBox]::Show("Connection successful, but saving failed:`n$($_.Exception.Message)","Settings") | Out-Null
                    }
                }
            }
            else {
                $reason = if ($test) { $test.Message } else { "The connection test returned no result." }
                Set-ConnectionStatus "Connection failed" "#F87171"
                Add-Log "Connection test failed: $reason" "ERROR"
                if (-not $script:StartupTest) {
                    [System.Windows.MessageBox]::Show("Connection failed. Settings were not saved.`n`n$reason","Settings") | Out-Null
                }
            }
            $script:StartupTest = $false
        }

        $StatusText.Text = "Ready"
    }
    catch {
        Add-Log "Worker failed: $($_.Exception.Message)" "ERROR"
        $StatusText.Text = "Operation failed"
    }
    finally {
        if ($script:Worker) { $script:Worker.Dispose() }
        $script:Worker = $null
        $script:WorkerHandle = $null
        $script:WorkerKind = $null
        Set-Busy $false "Ready"
    }
})

# ============================== INVENTORY WORKER ==============================

$script:InventoryWorkerCode = {
    param($cfg)

    $ErrorActionPreference = "Stop"
    Import-Module Microsoft.Graph.Authentication

    Connect-MgGraph -TenantId $cfg.TenantId -ClientId $cfg.ClientId `
        -CertificateThumbprint $cfg.CertificateThumbprint -ContextScope Process -NoWelcome

    function Get-AllPages {
        param([string]$Uri)
        $items = [System.Collections.Generic.List[object]]::new()
        do {
            $r = Invoke-MgGraphRequest -Method GET -Uri $Uri
            foreach ($v in $r.value) { $items.Add($v) }
            $Uri = $r.'@odata.nextLink'
        } while ($Uri)
        return $items.ToArray()
    }

    try {
        $uri = "https://graph.microsoft.com/v1.0/deviceManagement/managedDevices?`$select=id,deviceName,operatingSystem,userPrincipalName,userDisplayName,model,osVersion,lastSyncDateTime"
        $devices = @(Get-AllPages $uri)
        if ($cfg.WindowsOnly) {
            $devices = @($devices | Where-Object operatingSystem -eq "Windows")
        }

        $all = [System.Collections.Generic.List[object]]::new()
        $failed = 0
        $batchSize = [Math]::Min(10, [Math]::Max(1, [int]$cfg.DevicesPerBatch))

        for ($offset = 0; $offset -lt $devices.Count; $offset += $batchSize) {
            $chunk = @($devices | Select-Object -Skip $offset -First $batchSize)
            $reqs = [System.Collections.Generic.List[object]]::new()
            $map = @{}

            foreach ($d in $chunk) {
                $mid = "m$($d.id)"
                $uid = "u$($d.id)"
                $reqs.Add(@{id=$mid;method="GET";url="/deviceManagement/managedDevices/$($d.id)?`$select=ethernetMacAddress"})
                $reqs.Add(@{id=$uid;method="GET";url="/deviceManagement/managedDevices/$($d.id)/users?`$select=id,userPrincipalName"})
                $map[$mid] = @{id=$d.id;kind="mac"}
                $map[$uid] = @{id=$d.id;kind="user"}
            }

            # Use beta batch endpoint so both the Ethernet MAC and /users
            # relationship are addressed consistently through the beta API.
            $pending = @($reqs)
            $responses = @{}
            for ($attempt = 1; $attempt -le 6 -and $pending.Count -gt 0; $attempt++) {
                $body = @{requests=$pending} | ConvertTo-Json -Depth 12 -Compress
                $batch = Invoke-MgGraphRequest -Method POST `
                    -Uri "https://graph.microsoft.com/beta/`$batch" `
                    -Body $body -ContentType "application/json"

                $wait = 0
                $retryIds = @()
                foreach ($r in $batch.responses) {
                    $responses[$r.id] = $r
                    if ([int]$r.status -in 429,500,502,503,504) {
                        $retryIds += $r.id
                        $wait = [Math]::Max($wait, [Math]::Max([int]$r.headers.'Retry-After', 5))
                    }
                }
                $pending = @($pending | Where-Object { $_.id -in $retryIds })
                if ($pending.Count -gt 0 -and $attempt -lt 6) { Start-Sleep -Seconds $wait }
            }

            $macs = @{}
            $users = @{}
            foreach ($r in $responses.Values) {
                $meta = $map[$r.id]
                if (-not $meta) { continue }

                if ($r.status -ge 200 -and $r.status -lt 300) {
                    if ($meta.kind -eq "mac") { $macs[$meta.id] = $r.body.ethernetMacAddress }
                    else {
                        $users[$meta.id] = @($r.body.value | ForEach-Object {
                            $_.userPrincipalName
                        })
                    }
                }
                else {
                    if ($meta.kind -eq "mac") { $failed++ }
                    else { $users[$meta.id] = @("Unavailable (HTTP $($r.status))") }
                }
            }

            foreach ($d in $chunk) {
                $mac = [string]$macs[$d.id]
                $mac = $mac -replace '[:-]',''
                $userList = @($users[$d.id])
                $primary = if ($userList.Count -eq 0) { "No primary user assigned" } else { $userList -join "; " }
                if ($mac -notmatch '^[0-9A-Fa-f]{12}$') { continue }

                # local time as sortable text; Intune uses year 1 for "never"
                $checkIn = ""
                if ($d.lastSyncDateTime) {
                    $synced = [datetime]$d.lastSyncDateTime
                    if ($synced.Year -gt 2000) { $checkIn = $synced.ToLocalTime().ToString("yyyy-MM-dd HH:mm") }
                }

                $all.Add([PSCustomObject]@{
                    DeviceName = $d.deviceName
                    PrimaryUser = $primary
                    EthernetMAC = $mac.ToUpperInvariant()
                    Model = $d.model
                    OperatingSystem = $d.operatingSystem
                    OSVersion = $d.osVersion
                    LastCheckIn = $checkIn
                    IntuneDeviceId = $d.id
                    EnrolledBy = $d.userPrincipalName
                })
            }
        }

        if ($failed -gt 0) {
            Write-Warning "$failed devices could not be read from Intune and are not listed. Refresh again."
        }
        return $all.ToArray()
    }
    finally {
        Disconnect-MgGraph -ErrorAction SilentlyContinue
    }
}

# ============================== CONNECTION TEST WORKER ==============================

$script:ConnectionTestCode = {
    param($cfg)

    $ErrorActionPreference = "Stop"
    try {
        Import-Module Microsoft.Graph.Authentication
        Connect-MgGraph -TenantId $cfg.TenantId -ClientId $cfg.ClientId `
            -CertificateThumbprint $cfg.CertificateThumbprint -ContextScope Process -NoWelcome

        # A real request proves that sign-in, permission and admin consent work.
        $first = Invoke-MgGraphRequest -Method GET `
            -Uri "https://graph.microsoft.com/v1.0/deviceManagement/managedDevices?`$top=1&`$select=id"

        # Reading the primary user needs access to user objects as well.
        $warning = ""
        $device = @($first.value) | Select-Object -First 1
        if ($device) {
            try {
                Invoke-MgGraphRequest -Method GET `
                    -Uri "https://graph.microsoft.com/beta/deviceManagement/managedDevices/$($device.id)/users?`$select=id" | Out-Null
            }
            catch {
                $warning = "Primary user lookup failed. Check that User.Read.All (Application) has admin consent. $($_.Exception.Message)"
            }
        }

        [PSCustomObject]@{ Success = $true; Message = ""; Warning = $warning; Settings = $cfg }
    }
    catch {
        [PSCustomObject]@{ Success = $false; Message = $_.Exception.Message; Settings = $cfg }
    }
    finally {
        try { Disconnect-MgGraph | Out-Null } catch {}
    }
}

# ============================== WAKE WORKER ==============================

$script:WakeWorkerCode = {
    param($cfg, $devices, $cancel)

    $ErrorActionPreference = "Stop"

    function Send-MagicPacket {
        param([string]$Mac,[string]$Broadcast,[int]$Port)

        $clean = $Mac -replace '[^0-9A-Fa-f]',''
        if ($clean -notmatch '^[0-9A-Fa-f]{12}$') { throw "Invalid Ethernet MAC: $Mac" }

        $mb = [byte[]]::new(6)
        for ($i=0; $i -lt 6; $i++) {
            $mb[$i] = [Convert]::ToByte($clean.Substring($i*2,2),16)
        }

        $packet = [byte[]]::new(102)
        for ($i=0; $i -lt 6; $i++) { $packet[$i] = 255 }
        for ($i=6; $i -lt 102; $i++) { $packet[$i] = $mb[($i-6)%6] }

        $udp = [System.Net.Sockets.UdpClient]::new()
        try {
            $udp.EnableBroadcast = $true
            [void]$udp.Send($packet,$packet.Length,$Broadcast,$Port)
        }
        finally { $udp.Dispose() }
    }

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($d in $devices) {
        $errorMessage = ""
        if ($cancel.Requested) {
            $packetStatus = "Cancelled"
        }
        else {
            try {
                Send-MagicPacket -Mac $d.EthernetMAC -Broadcast $cfg.BroadcastAddress -Port $cfg.UdpPort
                $packetStatus = "Packet Sent"
            }
            catch {
                $packetStatus = "Failed"
                $errorMessage = $_.Exception.Message
            }
            # short pacing avoids a burst and leaves time to cancel large runs
            Start-Sleep -Milliseconds 100
        }

        $results.Add([PSCustomObject]@{
            IntuneDeviceId = $d.IntuneDeviceId
            DeviceName = $d.DeviceName
            PrimaryUser = $d.PrimaryUser
            EthernetMAC = $d.EthernetMAC
            PacketStatus = $packetStatus
            ErrorMessage = $errorMessage
            ExecutionTime = Get-Date
        })
    }

    return $results.ToArray()
}

# ============================== EVENTS ==============================

$SearchBox.Add_TextChanged({ Refresh-GridFilter })

$RefreshButton.Add_Click({
    if ($TenantBox.Text -match '^YOUR-' -or $ClientBox.Text -match '^YOUR-' -or $ThumbBox.Text -match '^YOUR-') {
        [System.Windows.MessageBox]::Show("Complete Tenant ID, Client ID and certificate thumbprint in Settings first.","Configuration required") | Out-Null
        return
    }
    Start-Worker -Kind "Inventory" -Code $script:InventoryWorkerCode -Arguments @(Copy-Config)
})

$GenerateCertificateButton.Add_Click({
    try {
        $dialog = [Microsoft.Win32.SaveFileDialog]::new()
        $dialog.Title = "Export public certificate for Entra ID"
        $dialog.Filter = "X.509 certificate (*.cer)|*.cer"
        $dialog.FileName = "Intune-WoL-Manager.cer"
        $dialog.DefaultExt = ".cer"
        $dialog.AddExtension = $true
        if ($dialog.ShowDialog($script:Window) -ne $true) { return }

        $subject = "CN=Intune-WoL-Manager-GraphAuth"
        $certificate = New-SelfSignedCertificate `
            -Subject $subject `
            -CertStoreLocation "Cert:\CurrentUser\My" `
            -KeyAlgorithm RSA `
            -KeyLength 2048 `
            -HashAlgorithm SHA256 `
            -KeySpec Signature `
            -KeyExportPolicy NonExportable `
            -KeyUsage DigitalSignature `
            -NotAfter (Get-Date).AddYears(2) `
            -FriendlyName "Intune WoL Manager - Microsoft Graph app authentication"

        [System.IO.File]::WriteAllBytes($dialog.FileName, $certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        $ThumbBox.Text = $certificate.Thumbprint
        $script:Config.CertificateThumbprint = $certificate.Thumbprint
        Add-Log "Created certificate $($certificate.Thumbprint); public certificate exported to $($dialog.FileName)."

        [System.Windows.MessageBox]::Show(
            "Certificate generated successfully.`n`nThumbprint: $($certificate.Thumbprint)`nPublic certificate: $($dialog.FileName)`n`nNext steps:`n1. Upload the .cer file to Entra ID > App registrations > your app > Certificates & secrets > Certificates.`n2. Confirm DeviceManagementManagedDevices.Read.All and User.Read.All (Application) permissions and admin consent.`n3. Keep this Windows user profile intact; the private key is stored in CurrentUser\My and is not included in the .cer file.",
            "Certificate generated",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        ) | Out-Null
    }
    catch {
        Add-Log "Certificate generation failed: $($_.Exception.Message)" "ERROR"
        [System.Windows.MessageBox]::Show($_.Exception.Message,"Certificate generation failed") | Out-Null
    }
})

$SaveSettingsButton.Add_Click({
    try {
        $script:Config.TenantId = $TenantBox.Text.Trim()
        $script:Config.ClientId = $ClientBox.Text.Trim()
        $script:Config.CertificateThumbprint = $ThumbBox.Text.Trim()
        $script:Config.BroadcastAddress = $BroadcastBox.Text.Trim()
        $script:Config.UdpPort = [int]$PortBox.Text
        $script:Config.DevicesPerBatch = [Math]::Min(10,[Math]::Max(1,[int]$BatchBox.Text))
        $script:Config.WindowsOnly = [bool]$SettingsWindowsOnly.IsChecked
        Add-Log "Settings applied."

        Set-ConnectionStatus "Not verified" "#FBBF24"
        $thumb = $script:Config.CertificateThumbprint -replace '[^0-9A-Fa-f]',''
        $script:Config.CertificateThumbprint = $thumb.ToUpperInvariant()
        $ThumbBox.Text = $script:Config.CertificateThumbprint

        $guid = [guid]::Empty
        if (-not $script:Config.TenantId -or $script:Config.TenantId -match '^YOUR-') { throw "Enter the Tenant ID." }
        if (-not [guid]::TryParse($script:Config.ClientId, [ref]$guid)) { throw "Application (client) ID must be a GUID." }
        if ($thumb.Length -ne 40) { throw "Certificate thumbprint must be 40 hexadecimal characters." }
        $cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My |
            Where-Object Thumbprint -eq $thumb | Select-Object -First 1
        if (-not $cert) { throw "Certificate not found in CurrentUser\My or LocalMachine\My." }
        if (-not $cert.HasPrivateKey) { throw "Certificate has no private key." }
        if ($cert.NotAfter -lt (Get-Date)) { throw "Certificate expired on $($cert.NotAfter)." }

        Set-ConnectionStatus "Testing connection..." "#FBBF24"
        $script:StartupTest = $false
        Start-Worker -Kind "ConnectionTest" -Code $script:ConnectionTestCode -Arguments @(Copy-Config)
    }
    catch {
        [System.Windows.MessageBox]::Show($_.Exception.Message,"Invalid settings") | Out-Null
    }
})

$SettingsWindowsOnly.Add_Click({
    $script:Config.WindowsOnly = [bool]$SettingsWindowsOnly.IsChecked
})

function Invoke-WakeSelection {
    param([object[]]$Devices)

    if (-not $Devices -or $Devices.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Select at least one device with a valid Ethernet MAC.","No devices selected") | Out-Null
        return
    }

    try {
        $script:Config.UdpPort = [int]$PortBox.Text
        $script:Config.BroadcastAddress = $BroadcastBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($script:Config.BroadcastAddress)) {
            $script:Config.BroadcastAddress = (Get-LocalBroadcastInfo).Broadcast
            $BroadcastBox.Text = $script:Config.BroadcastAddress
        }
    }
    catch {
        [System.Windows.MessageBox]::Show($_.Exception.Message,"Invalid settings") | Out-Null
        return
    }

    $answer = [System.Windows.MessageBox]::Show(
        "Send Wake-on-LAN packets to $($Devices.Count) device(s)?",
        "Confirm Wake-on-LAN",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )
    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }

    $cfg = [ordered]@{}
    foreach ($key in $script:Config.Keys) { $cfg[$key] = $script:Config[$key] }

    if ($script:Worker) {
        Add-Log "Another operation is already running." "WARN"
        return
    }
    $script:CancelState = [hashtable]::Synchronized(@{ Requested = $false })
    Start-Worker -Kind "Wake" -Code $script:WakeWorkerCode -Arguments @($cfg,@($Devices),$script:CancelState)
    $CancelButton.IsEnabled = $true
}

$DetectButton.Add_Click({
    try {
        $detected = Get-LocalBroadcastInfo
        $BroadcastBox.Text = $detected.Broadcast
        $script:Config.BroadcastAddress = $detected.Broadcast
        Add-Log "Detected $($detected.Address) / $($detected.Mask) on '$($detected.Adapter)'; broadcast $($detected.Broadcast)."
    }
    catch {
        Add-Log $_.Exception.Message "ERROR"
        [System.Windows.MessageBox]::Show($_.Exception.Message,"Detection failed") | Out-Null
    }
})

$CancelButton.Add_Click({
    if ($script:WorkerKind -ne "Wake") { return }
    $script:CancelState.Requested = $true
    $CancelButton.IsEnabled = $false
    $StatusText.Text = "Cancelling..."
    Add-Log "Cancel requested. Packets already sent cannot be recalled." "WARN"
})

# Select all ticks only the rows currently shown, so a search filter is respected.
$SelectAllButton.Add_Click({
    foreach ($d in $DeviceGrid.Items) { $d.Selected = $true }
    $DeviceGrid.Items.Refresh()
})

$ClearSelectionButton.Add_Click({
    foreach ($d in $script:Inventory) { $d.Selected = $false }
    $DeviceGrid.Items.Refresh()
})

$WakeSelectedButton.Add_Click({ Invoke-WakeSelection -Devices @(Get-SelectedDevices) })


# ============================== START ==============================

Add-Log "Application started."
if ($script:SettingsLoadMessage) { Add-Log $script:SettingsLoadMessage }
if ($script:DetectionMessage) { Add-Log $script:DetectionMessage }
Import-InventoryCache
Set-GridSort
Add-Log "Configure the Entra app registration and certificate in Settings."
Add-Log "Graph application permissions required: DeviceManagementManagedDevices.Read.All, User.Read.All"

$Window.Add_Closed({
    if ($script:Worker) {
        try { $script:Worker.Stop() } catch {}
        try { $script:Worker.Dispose() } catch {}
    }
})

# Test saved settings once the window is visible; results go to the header and log.
$script:StartupTest = $false
$Window.Add_ContentRendered({
    if ($script:SettingsLoadMessage -eq "Saved connection settings loaded." -and -not $script:Worker) {
        $script:StartupTest = $true
        Set-ConnectionStatus "Testing connection..." "#FBBF24"
        Start-Worker -Kind "ConnectionTest" -Code $script:ConnectionTestCode -Arguments @(Copy-Config)
    }
})

[void]$Window.ShowDialog()
