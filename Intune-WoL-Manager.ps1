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

    WindowsOnly             = $true
    DevicesPerBatch         = 10       # 2 requests/device; Graph max is 20
    SecureOn                = ""       # optional SecureOn password, 8 or 12 hex digits

    # Magic packet methods. Packets always target the Ethernet MAC.
    # Defaults: subnet broadcast, UDP port 9.
    SendSubnetBroadcast     = $true
    SendLimitedBroadcast    = $false
    SendUnicastWired        = $false
    SendPort9               = $true
    SendPort7               = $false
    SendPort0               = $false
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
    <Style x:Key="CellText" TargetType="TextBlock">
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
      <Setter Property="ToolTip" Value="{Binding Text, RelativeSource={RelativeSource Self}}"/>
    </Style>
    <Style x:Key="CellHost" TargetType="TextBlock" BasedOn="{StaticResource CellText}">
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
    </Style>
    <Style x:Key="CellUser" TargetType="TextBlock" BasedOn="{StaticResource CellText}">
      <Setter Property="Foreground" Value="#7DD3FC"/>
      <Style.Triggers>
        <Trigger Property="Text" Value="No primary user assigned">
          <Setter Property="Foreground" Value="#64748B"/>
          <Setter Property="FontStyle" Value="Italic"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="CellMac" TargetType="TextBlock" BasedOn="{StaticResource CellText}">
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Foreground" Value="#6EE7B7"/>
    </Style>
    <Style x:Key="CellIp" TargetType="TextBlock" BasedOn="{StaticResource CellText}">
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Foreground" Value="#FCD34D"/>
    </Style>
    <Style x:Key="CellMuted" TargetType="TextBlock" BasedOn="{StaticResource CellText}">
      <Setter Property="Foreground" Value="#94A3B8"/>
    </Style>
    <Style TargetType="DataGridRow">
      <Setter Property="Background" Value="#172033"/>
      <Setter Property="MinHeight" Value="34"/>
      <Style.Triggers>
        <Trigger Property="AlternationIndex" Value="1">
          <Setter Property="Background" Value="#1D2940"/>
        </Trigger>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="#2A3A58"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="#172033"/>
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="BorderBrush" Value="#374151"/>
      <Setter Property="GridLinesVisibility" Value="Vertical"/>
      <Setter Property="VerticalGridLinesBrush" Value="#2F3D5A"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#334155"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="SelectionMode" Value="Extended"/>
      <Setter Property="SelectionUnit" Value="Cell"/>
      <Setter Property="ClipboardCopyMode" Value="ExcludeHeader"/>
      <Setter Property="IsReadOnly" Value="True"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="#0F172A"/>
      <Setter Property="Foreground" Value="#CBD5E1"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="8,10"/>
      <Setter Property="BorderBrush" Value="#38BDF8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridColumnHeader">
            <Grid>
              <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                      BorderThickness="0,0,0,2" Padding="{TemplateBinding Padding}">
                <StackPanel Orientation="Horizontal">
                  <ContentPresenter VerticalAlignment="Center"/>
                  <TextBlock x:Name="Arrow" Foreground="#38BDF8" Margin="6,0,0,0"
                             VerticalAlignment="Center" Visibility="Collapsed"/>
                </StackPanel>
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
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#1E4E79"/>
          <Setter Property="Foreground" Value="#FFFFFF"/>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="Margin" Value="5"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="Margin" Value="5,5,16,5"/>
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

  <Grid Margin="12">
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- Main tabs -->
    <TabControl Grid.Row="0" Background="#111827" BorderBrush="#374151">
      <TabItem Header="Devices">
        <Grid Margin="8">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*" MinHeight="120"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition x:Name="LogRow" Height="170" MinHeight="70"/>
          </Grid.RowDefinitions>
          <!-- Single toolbar: search, refresh, device count and wake actions -->
          <Grid Grid.Row="0" Margin="0,0,0,8">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid Width="260">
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
            <Button x:Name="RefreshButton" Grid.Column="1" Content="Refresh inventory" Margin="8,0,0,0"/>
            <TextBlock x:Name="DeviceCountText" Grid.Column="2" Text="No inventory loaded" Foreground="#9CA3AF"
                       Margin="12,0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"
                       ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"/>
            <StackPanel Grid.Column="3" Orientation="Horizontal">
              <Button x:Name="WakeSelectedButton" Content="⚡ Wake selected" Margin="0" Background="#047857" BorderBrush="#059669"/>
              <Button x:Name="CancelButton" Content="Cancel wake" Margin="8,0,0,0" Background="#991B1B" BorderBrush="#DC2626" IsEnabled="False"/>
            </StackPanel>
          </Grid>
          <DataGrid x:Name="DeviceGrid" Grid.Row="1" AlternationCount="2"
                    ScrollViewer.VerticalScrollBarVisibility="Auto" ScrollViewer.HorizontalScrollBarVisibility="Auto"
                    ScrollViewer.CanContentScroll="True">
            <DataGrid.ContextMenu>
              <ContextMenu>
                <MenuItem x:Name="CopyCellsMenu" Header="Copy" InputGestureText="Ctrl+C"/>
                <MenuItem x:Name="CopyWithHeadersMenu" Header="Copy with headers"/>
              </ContextMenu>
            </DataGrid.ContextMenu>
            <DataGrid.Columns>
              <DataGridTemplateColumn Width="62" CanUserSort="False" CanUserReorder="False" CanUserResize="False">
                <!-- header checkbox: ticks all rows currently shown, or clears every tick -->
                <DataGridTemplateColumn.Header>
                  <CheckBox x:Name="SelectAllBox" Margin="15,0,0,0" Cursor="Arrow"
                            ToolTip="Select all devices shown, or clear the selection"/>
                </DataGridTemplateColumn.Header>
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                              HorizontalAlignment="Center"/>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTextColumn Header="Hostname" Binding="{Binding DeviceName}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellHost}"/>
              <DataGridTextColumn Header="Primary user" Binding="{Binding PrimaryUser}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellUser}"/>
              <DataGridTextColumn Header="Ethernet MAC" Binding="{Binding EthernetMAC}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMac}"/>
              <DataGridTextColumn Header="Wired IP" Binding="{Binding WiredIP}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellIp}"/>
              <DataGridTextColumn Header="Model" Binding="{Binding Model}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="OS" Binding="{Binding OperatingSystem}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="OS version" Binding="{Binding OSVersion}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="Last check-in" Binding="{Binding LastCheckIn}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
            </DataGrid.Columns>
          </DataGrid>
          <!-- Drag the gap between the table and the log to resize the log -->
          <GridSplitter Grid.Row="2" Height="8" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                        ResizeDirection="Rows" ResizeBehavior="PreviousAndNext" Background="Transparent"
                        Cursor="SizeNS" Focusable="False" ToolTip="Drag to resize the execution log"/>
          <Border Grid.Row="2" Width="44" Height="2" CornerRadius="1" Background="#64748B"
                  HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <!-- Execution log, framed like the device table -->
          <Border Grid.Row="3" BorderBrush="#374151" BorderThickness="1">
            <DockPanel>
              <Border DockPanel.Dock="Top" Background="#0F172A" BorderBrush="#38BDF8" BorderThickness="0,0,0,2" Padding="8,6">
                <TextBlock Text="Execution log" Foreground="#CBD5E1" FontWeight="SemiBold"/>
              </Border>
              <TextBox x:Name="LogBox" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap"
                       VerticalScrollBarVisibility="Auto" VerticalContentAlignment="Top" Background="#0B1220"
                       FontFamily="Consolas" FontSize="12" BorderThickness="0"/>
            </DockPanel>
          </Border>
        </Grid>
      </TabItem>

      <TabItem x:Name="SettingsTab" Header="Settings">
        <Grid>
          <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
        <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="18" MaxWidth="760" HorizontalAlignment="Left">
            <TextBlock Text="Microsoft Graph authentication" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Tenant ID" Foreground="#9CA3AF"/><TextBox x:Name="TenantBox" Margin="0,4,0,12"/>
            <TextBlock Text="Application (client) ID" Foreground="#9CA3AF"/><TextBox x:Name="ClientBox" Margin="0,4,0,12"/>
            <TextBlock Text="Certificate thumbprint" Foreground="#9CA3AF"/>
            <DockPanel LastChildFill="True" Margin="0,4,0,12">
              <Button x:Name="GenerateCertificateButton" Content="Generate certificate" DockPanel.Dock="Right" Margin="8,0,0,0" Background="#065F46"/>
              <TextBox x:Name="ThumbBox"/>
            </DockPanel>
            <TextBlock Text="New certificate" FontSize="15" FontWeight="SemiBold" Margin="0,2,0,0"/>
            <TextBlock Text="RSA key size" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <StackPanel Orientation="Horizontal">
              <RadioButton x:Name="Key2048" GroupName="CertificateKey" Content="2048-bit (default)" IsChecked="True"/>
              <RadioButton x:Name="Key3072" GroupName="CertificateKey" Content="3072-bit"/>
              <RadioButton x:Name="Key4096" GroupName="CertificateKey" Content="4096-bit"/>
            </StackPanel>
            <TextBlock Text="Signature" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <StackPanel Orientation="Horizontal">
              <RadioButton x:Name="Hash256" GroupName="CertificateHash" Content="SHA-256 (default)" IsChecked="True"/>
              <RadioButton x:Name="Hash384" GroupName="CertificateHash" Content="SHA-384"/>
              <RadioButton x:Name="Hash512" GroupName="CertificateHash" Content="SHA-512"/>
            </StackPanel>
            <TextBlock Text="Private key" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <CheckBox x:Name="ExportableKeyBox" Content="Exportable private key"/>
            <TextBlock Text="Generate certificate creates a 2-year self-signed RSA certificate in CurrentUser\My and saves only the public .cer file for upload to the Entra app registration. These options apply to the next certificate you generate. Microsoft Entra ID accepts RSA certificates only and recommends 2048-bit; larger keys take longer to generate. Leave the private key non-exportable unless the certificate must be moved to another computer: an exportable key can be copied out of this user profile together with the certificate." Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,6,0,10"/>
            <Separator Background="#475569" Margin="0,8,0,16"/>
            <TextBlock Text="Wake-on-LAN network" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Broadcast address" Foreground="#9CA3AF"/>
            <StackPanel Orientation="Horizontal" Margin="0,4,0,12">
              <TextBox x:Name="BroadcastBox" Width="180"/>
              <Button x:Name="DetectButton" Content="Detect" Margin="8,0,0,0"/>
            </StackPanel>
            <TextBlock Text="Magic packet methods" FontSize="15" FontWeight="SemiBold" Margin="0,6,0,0"/>
            <TextBlock Text="Packets are always sent to the Ethernet MAC address of the device." Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,6,0,2"/>
            <TextBlock Text="Destinations" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <CheckBox x:Name="SendSubnetBroadcast" Content="Subnet broadcast (the broadcast address above)"/>
            <CheckBox x:Name="SendLimitedBroadcast" Content="Limited broadcast (255.255.255.255)"/>
            <CheckBox x:Name="SendUnicastWired" Content="Unicast to the wired IP"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="26,0,0,4"
                       Text="Uses the wired IP address reported in Intune. It may be out of date or incorrect, for example after a new DHCP lease or a move to another network."/>
            <TextBlock Text="UDP ports" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <CheckBox x:Name="SendPort9" Content="Port 9 (default): Discard protocol, the usual Wake-on-LAN port"/>
            <CheckBox x:Name="SendPort7" Content="Port 7: Echo protocol, used by some tools and firewall or relay rules"/>
            <CheckBox x:Name="SendPort0" Content="Port 0: reserved port, rarely needed and may be refused by the system"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="5,2,0,0"
                       Text="The network adapter looks for the magic pattern, not the port. The port matters mainly for firewalls and routers on the way, so change it only if yours expect another one."/>
            <Button x:Name="ResetMethodsButton" Content="Reset methods to default" HorizontalAlignment="Left" Margin="0,8,0,14"/>
            <TextBlock Text="SecureOn password (optional; 8 or 12 hex digits)" Foreground="#9CA3AF"/>
            <TextBox x:Name="SecureOnBox" Width="180" HorizontalAlignment="Left" Margin="0,4,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="0,0,0,12"
                       Text="SecureOn is an optional Wake-on-LAN password that some network adapters support. If it is set on a device (BIOS/UEFI or adapter settings), that device wakes only when the packet carries the same value. Leave empty if your devices do not use it. Format: AA-BB-CC-DD-EE-FF or 8 hex digits. It is stored and sent unencrypted."/>
            <Separator Background="#475569" Margin="0,8,0,16"/>
            <TextBlock Text="Inventory" FontSize="18" FontWeight="SemiBold" Margin="0,0,0,14"/>
            <TextBlock Text="Devices per Graph batch (1 to 10)" Foreground="#9CA3AF"/>
            <TextBox x:Name="BatchBox" Text="10" Width="100" HorizontalAlignment="Left" Margin="0,4,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="0,0,0,12"
                       Text="How many devices are read from Microsoft Graph in one batch request during Refresh inventory. Each device needs two requests (Ethernet MAC and primary user) and Graph accepts 20 requests per batch, so 10 is the maximum and the fastest. Lower it only if refreshes are slow or fail because Graph throttles the requests (HTTP 429)."/>
            <CheckBox x:Name="SettingsWindowsOnly" Content="Limit inventory to Windows devices" IsChecked="True"/>
            <TextBlock Text="App permissions required: DeviceManagementManagedDevices.Read.All and User.Read.All (Application). Admin consent is required."
                       Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,20,0,0"/>
          </StackPanel>
        </ScrollViewer>
          <!-- Always visible, whatever the scroll position -->
          <Border Grid.Row="1" Background="#0F172A" BorderBrush="#374151" BorderThickness="0,1,0,0" Padding="18,8">
            <StackPanel Orientation="Horizontal">
              <Button x:Name="SaveSettingsButton" Content="Apply settings" Margin="0" Background="#075985"/>
              <TextBlock x:Name="PendingText" Text="● Unsaved changes. Click Apply settings to save them." Foreground="#FBBF24"
                         VerticalAlignment="Center" Margin="14,0,0,0" Visibility="Collapsed"/>
            </StackPanel>
          </Border>
        </Grid>
      </TabItem>
    </TabControl>

    <!-- Title and connection status share the line of the tab headers -->
    <StackPanel Grid.Row="0" Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Top"
                Height="38" Margin="0,0,4,0">
      <TextBlock Text="INTUNE WoL MANAGER" FontSize="15" FontWeight="Bold" Foreground="#F9FAFB"
                 VerticalAlignment="Center" Margin="0,0,20,0"/>
      <Ellipse x:Name="ConnectionDot" Width="9" Height="9" Fill="#FBBF24" Margin="0,0,8,0" VerticalAlignment="Center"/>
      <TextBlock x:Name="ConnectionText" Text="Not connected" Foreground="#9CA3AF" VerticalAlignment="Center"/>
    </StackPanel>

    <!-- Status footer -->
    <Grid Grid.Row="1" Margin="3,8,3,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <TextBlock x:Name="StatusText" Text="Ready" Foreground="#9CA3AF" VerticalAlignment="Center"/>
      <ProgressBar x:Name="BusyProgress" Grid.Column="1" Height="4" Width="200" VerticalAlignment="Center"
                   IsIndeterminate="False" Visibility="Collapsed" Margin="12,0,0,0"/>
      <TextBlock Grid.Column="3" Text="Intune WoL Manager · © 2026 Rudolf Palaticky" Foreground="#64748B" VerticalAlignment="Center"/>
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
    "DeviceGrid","SelectAllBox","CopyCellsMenu","CopyWithHeadersMenu","WakeSelectedButton","LogRow",
    "BroadcastBox","SecureOnBox","ResetMethodsButton","SendSubnetBroadcast","SendLimitedBroadcast","SendUnicastWired","SendPort9","SendPort7","SendPort0",
    "LogBox","TenantBox","ClientBox","ThumbBox","BatchBox",
    "SettingsTab","SettingsWindowsOnly","SaveSettingsButton","PendingText","GenerateCertificateButton","Key2048","Key3072","Key4096","Hash256","Hash384","Hash512","ExportableKeyBox",
    "StatusText","BusyProgress","CancelButton","DetectButton"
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

# Per Windows user. Holds no secrets; the private key stays in the certificate store.
$script:SettingsPath = Join-Path $env:APPDATA "IntuneWoLManager\settings.json"
$script:SettingsLoadMessage = $null
$script:SettingsLoadFailed = $false
$script:LogHeight = 170
# connection values are only written after a successful connection test
$script:SavedConnection = [ordered]@{}

$script:MethodNames = "SendSubnetBroadcast","SendLimitedBroadcast","SendUnicastWired","SendPort9","SendPort7","SendPort0"
$script:MethodDefaults = @{}
foreach ($name in $script:MethodNames) { $script:MethodDefaults[$name] = $script:Config[$name] }

function Test-SecureOn {
    param([string]$Text)
    return (-not $Text) -or (($Text -replace '[:\-\s]','') -match '^([0-9A-Fa-f]{8}|[0-9A-Fa-f]{12})$')
}

# Standard notation: AA-BB-CC-DD-EE-FF. Anything that is not 12 hex digits is returned unchanged.
function Format-MacAddress {
    param([string]$Mac)
    $hex = ($Mac -replace '[^0-9A-Fa-f]','').ToUpperInvariant()
    if ($hex.Length -ne 12) { return $Mac }
    return ($hex -replace '(..)(?!$)','$1-')
}

function Test-BroadcastAddress {
    param([string]$Text)
    $address = $null
    return ($Text -match '^\d{1,3}(\.\d{1,3}){3}$') -and [System.Net.IPAddress]::TryParse($Text, [ref]$address)
}

if (Test-Path -LiteralPath $script:SettingsPath) {
    try {
        $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
        foreach ($key in "TenantId","ClientId","CertificateThumbprint") {
            if ($saved.$key) {
                $script:Config[$key] = [string]$saved.$key
                $script:SavedConnection[$key] = [string]$saved.$key
            }
        }
        # missing or invalid options keep their defaults
        if (Test-BroadcastAddress $saved.BroadcastAddress) { $script:Config.BroadcastAddress = [string]$saved.BroadcastAddress }
        if ($saved.DevicesPerBatch -as [int]) {
            $script:Config.DevicesPerBatch = [Math]::Min(10, [Math]::Max(1, [int]$saved.DevicesPerBatch))
        }
        if ($saved.SecureOn -and (Test-SecureOn $saved.SecureOn)) { $script:Config.SecureOn = [string]$saved.SecureOn }
        foreach ($name in $script:MethodNames) {
            if ($saved.$name -is [bool]) { $script:Config[$name] = $saved.$name }
        }
        # earlier versions had a single unicast switch
        if ($saved.SendUnicast -eq $true) { $script:Config.SendUnicastWired = $true }
        # earlier versions could have only a Wi-Fi destination enabled, which no longer exists
        if (-not ($script:Config.SendSubnetBroadcast -or $script:Config.SendLimitedBroadcast -or $script:Config.SendUnicastWired)) {
            $script:Config.SendSubnetBroadcast = $true
        }
        if ($saved.WindowsOnly -is [bool]) { $script:Config.WindowsOnly = $saved.WindowsOnly }
        if ($saved.LogHeight -as [int]) { $script:LogHeight = [Math]::Min(600, [Math]::Max(70, [int]$saved.LogHeight)) }
        $script:SettingsLoadMessage = "Saved settings loaded."
    }
    catch {
        $script:SettingsLoadFailed = $true
        $script:SettingsLoadMessage = "Could not read $($script:SettingsPath): $($_.Exception.Message)"
    }
}

# Writes the verified connection values plus the options currently on the Settings tab.
function Save-Settings {
    $data = [ordered]@{}
    foreach ($key in $script:SavedConnection.Keys) { $data[$key] = $script:SavedConnection[$key] }

    $broadcast = $BroadcastBox.Text.Trim()
    $data.BroadcastAddress = if (Test-BroadcastAddress $broadcast) { $broadcast } else { "" }
    $batch = $BatchBox.Text.Trim() -as [int]
    $data.DevicesPerBatch = if ($batch) { [Math]::Min(10, [Math]::Max(1, $batch)) } else { $script:Config.DevicesPerBatch }
    $data.WindowsOnly = [bool]$SettingsWindowsOnly.IsChecked
    foreach ($name in $script:MethodNames) { $data[$name] = [bool](Get-Variable $name -ValueOnly).IsChecked }
    $secureOn = $SecureOnBox.Text.Trim()
    $data.SecureOn = if (Test-SecureOn $secureOn) { $secureOn } else { $script:Config.SecureOn }
    $data.LogHeight = [int][Math]::Round($LogRow.Height.Value)

    New-Item -ItemType Directory -Path (Split-Path $script:SettingsPath -Parent) -Force | Out-Null
    $temp = "$($script:SettingsPath).tmp"
    $data | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding utf8
    Move-Item -LiteralPath $temp -Destination $script:SettingsPath -Force
}

function Save-ConnectionSettings {
    param([Parameter(Mandatory)]$Settings)

    foreach ($key in "TenantId","ClientId","CertificateThumbprint") { $script:SavedConnection[$key] = $Settings[$key] }
    Save-Settings
}

# Unsaved-changes indicator. The options and the connection values are tracked separately,
# because the connection values are only saved after a successful connection test.
function Get-OptionState {
    $values = @($BroadcastBox.Text.Trim(), $SecureOnBox.Text.Trim(), $BatchBox.Text.Trim(), [bool]$SettingsWindowsOnly.IsChecked)
    foreach ($name in $script:MethodNames) { $values += [bool](Get-Variable $name -ValueOnly).IsChecked }
    return $values -join "|"
}

function Get-ConnectionState {
    return @($TenantBox.Text.Trim(), $ClientBox.Text.Trim(), $ThumbBox.Text.Trim()) -join "|"
}

function Update-PendingState {
    $pending = ((Get-OptionState) -ne $script:AppliedOptions) -or ((Get-ConnectionState) -ne $script:AppliedConnection)
    $PendingText.Visibility = if ($pending) { "Visible" } else { "Collapsed" }
    $SettingsTab.Header = if ($pending) { "Settings ●" } else { "Settings" }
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
$BatchBox.Text = [string]$Config.DevicesPerBatch
$SecureOnBox.Text = [string]$Config.SecureOn
foreach ($name in $script:MethodNames) { (Get-Variable $name -ValueOnly).IsChecked = $Config[$name] }
$SettingsWindowsOnly.IsChecked = $Config.WindowsOnly
$LogRow.Height = [System.Windows.GridLength]::new($script:LogHeight)

# what the Settings tab showed when it was last applied (or loaded)
$script:AppliedOptions = Get-OptionState
$script:AppliedConnection = Get-ConnectionState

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
    $DeviceCountText.Text = "$($script:Inventory.Count) devices with an Ethernet MAC address"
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
            foreach ($name in "DeviceName","PrimaryUser","EthernetMAC","WiredIP","Model","OperatingSystem","OSVersion","LastCheckIn") {
                if ("$($item.$name)".IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
            # also accept a MAC typed without separators or as AA:BB:CC
            $hex = $term -replace '[:\-\s]',''
            if ($hex -match '^[0-9A-Fa-f]{2,12}$') {
                return ("$($item.EthernetMAC)" -replace '-','') -like "*$hex*"
            }
            return $false
        }.GetNewClosure()
    }
    $view.Refresh()
    Update-SelectAllBox
}

# Header checkbox: ticked when every row shown is ticked, a dash when only some devices are.
function Update-SelectAllBox {
    $shown = @($DeviceGrid.Items)
    $ticked = @($shown | Where-Object { $_.Selected }).Count
    $SelectAllBox.IsChecked = if ($shown.Count -gt 0 -and $ticked -eq $shown.Count) { $true }
        elseif (@($script:Inventory | Where-Object { $_.Selected }).Count -gt 0) { $null }
        else { $false }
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

# Columns shrink with the window in proportion to their text. Apart from the last
# one, they never grow wider than their longest text; the last fills the window.

function Measure-CellText {
    param([string]$Text, [string]$Font = "Segoe UI", [System.Windows.FontWeight]$Weight = [System.Windows.FontWeights]::Normal)
    $typeface = [System.Windows.Media.Typeface]::new([System.Windows.Media.FontFamily]::new($Font),
        [System.Windows.FontStyles]::Normal, $Weight, [System.Windows.FontStretches]::Normal)
    return [System.Windows.Media.FormattedText]::new($Text, [cultureinfo]::CurrentCulture,
        [System.Windows.FlowDirection]::LeftToRight, $typeface, $DeviceGrid.FontSize,
        [System.Windows.Media.Brushes]::Black, 1.0).WidthIncludingTrailingWhitespace
}

function Update-ColumnWidths {
    $last = $DeviceGrid.Columns.Count - 1
    for ($index = 1; $index -le $last; $index++) {
        $column = $DeviceGrid.Columns[$index]
        $name = $column.Binding.Path.Path

        # header needs extra room for the sort arrow
        $width = (Measure-CellText ([string]$column.Header) -Weight ([System.Windows.FontWeights]::SemiBold)) + 36
        $font = if ($name -match 'MAC$|IP$') { "Consolas" } else { "Segoe UI" }
        $weight = if ($name -eq "DeviceName") { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
        $values = @($script:Inventory | ForEach-Object { [string]$_.$name } | Sort-Object -Unique)
        foreach ($value in $values) {
            $width = [Math]::Max($width, (Measure-CellText $value -Font $font -Weight $weight) + 22)
        }
        $width = [Math]::Ceiling($width)
        $column.MinWidth = [Math]::Min($width, 90)
        $column.Width = [System.Windows.Controls.DataGridLength]::new(
            $width, [System.Windows.Controls.DataGridLengthUnitType]::Star)
        # the last column is uncapped so the table always reaches the window edge
        $column.MaxWidth = if ($index -lt $last) { $width } else { [double]::PositiveInfinity }
    }
}

# Copies the selected cells as tab-separated text (pastes into Excel as columns).
function Copy-GridCells {
    param([switch]$WithHeaders)

    if ($DeviceGrid.SelectedCells.Count -eq 0) { return }
    try {
        $DeviceGrid.ClipboardCopyMode = if ($WithHeaders) { "IncludeHeader" } else { "ExcludeHeader" }
        [System.Windows.Input.ApplicationCommands]::Copy.Execute($null, $DeviceGrid)
    }
    catch {
        Add-Log "Copy failed: $($_.Exception.Message)" "WARN"
        return
    }
    finally {
        $DeviceGrid.ClipboardCopyMode = "ExcludeHeader"
    }
    # drop the trailing line break, so a single value pastes cleanly into a text field
    try {
        $text = [System.Windows.Clipboard]::GetText()
        if ($text) { [System.Windows.Clipboard]::SetText(($text -replace '[\r\n]+$','')) }
    }
    catch {}
}

function Get-SelectedDevices {
    return @($script:Inventory | Where-Object { $_.Selected -and $_.EthernetMAC })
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
            Devices  = @($script:Inventory | Select-Object * -ExcludeProperty Selected, WiFiMAC, WirelessIP)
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

        foreach ($item in @($cache.Devices | Where-Object { $_.EthernetMAC })) {
            $item | Add-Member -NotePropertyName Selected -NotePropertyValue $false -Force
            # inventories saved by earlier versions hold MAC addresses without dashes
            $item.EthernetMAC = Format-MacAddress "$($item.EthernetMAC)"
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
            Update-ColumnWidths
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
                        $script:AppliedConnection = @($test.Settings.TenantId, $test.Settings.ClientId, $test.Settings.CertificateThumbprint) -join "|"
                        Update-PendingState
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
                    [System.Windows.MessageBox]::Show("Connection failed. Connection settings were not saved.`n`n$reason","Settings") | Out-Null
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
        $userErrors = @{}
        $batchSize = [Math]::Min(10, [Math]::Max(1, [int]$cfg.DevicesPerBatch))

        for ($offset = 0; $offset -lt $devices.Count; $offset += $batchSize) {
            $chunk = @($devices | Select-Object -Skip $offset -First $batchSize)
            $reqs = [System.Collections.Generic.List[object]]::new()
            $map = @{}

            foreach ($d in $chunk) {
                $mid = "m$($d.id)"
                $uid = "u$($d.id)"
                $reqs.Add(@{id=$mid;method="GET";url="/deviceManagement/managedDevices/$($d.id)?`$select=id,ethernetMacAddress,hardwareInformation"})
                $reqs.Add(@{id=$uid;method="GET";url="/deviceManagement/managedDevices/$($d.id)/users"})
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
                    if ($meta.kind -eq "mac") { $macs[$meta.id] = $r.body }
                    else {
                        $users[$meta.id] = @($r.body.value | ForEach-Object {
                            $_.userPrincipalName
                        })
                    }
                }
                else {
                    if ($meta.kind -eq "mac") { $failed++ }
                    else { $userErrors["HTTP $($r.status)"]++ }
                }
            }

            foreach ($d in $chunk) {
                # skip devices whose lookup failed (reported below)
                if (-not $macs.ContainsKey($d.id)) { continue }
                $detail = $macs[$d.id]

                # only devices with a usable Ethernet MAC are listed; standard notation AA-BB-CC-DD-EE-FF
                $hex = ([string]$detail.ethernetMacAddress -replace '[^0-9A-Fa-f]','').ToUpperInvariant()
                if ($hex.Length -ne 12 -or $hex -in '000000000000','FFFFFFFFFFFF') { continue }
                $ethernet = $hex -replace '(..)(?!$)','$1-'

                # last wired addresses Intune recorded
                $wired = @(@($detail.hardwareInformation.wiredIPv4Addresses) | Where-Object {
                    $_ -and $_ -ne "0.0.0.0" -and $_ -notlike "169.254.*"
                } | Select-Object -Unique) -join ", "

                # relationship first; the UPN on the device record if that returns nothing
                $userList = @($users[$d.id] | Where-Object { $_ })
                $primary = if ($userList.Count -gt 0) { $userList -join "; " }
                    elseif ($d.userPrincipalName) { [string]$d.userPrincipalName }
                    else { "No primary user assigned" }

                # local time as sortable text; Intune uses year 1 for "never"
                $checkIn = ""
                if ($d.lastSyncDateTime) {
                    $synced = [datetime]$d.lastSyncDateTime
                    if ($synced.Year -gt 2000) { $checkIn = $synced.ToLocalTime().ToString("yyyy-MM-dd HH:mm") }
                }

                $all.Add([PSCustomObject]@{
                    DeviceName = $d.deviceName
                    PrimaryUser = $primary
                    EthernetMAC = $ethernet
                    WiredIP = $wired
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
        foreach ($status in $userErrors.Keys) {
            Write-Warning "Primary user lookup returned $status for $($userErrors[$status]) devices; showing the UPN from the device record."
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

    function ConvertFrom-Hex {
        param([string]$Text)
        $clean = $Text -replace '[^0-9A-Fa-f]',''
        $bytes = [byte[]]::new($clean.Length / 2)
        for ($i=0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($clean.Substring($i*2,2),16) }
        return ,$bytes
    }

    # Standard packet: 6 x FF + MAC x 16 (102 bytes). With SecureOn: the password is appended.
    function New-MagicPackets {
        param([string]$Mac,[string]$SecureOn)

        $mb = ConvertFrom-Hex $Mac
        if ($mb.Length -ne 6) { throw "Invalid MAC address: $Mac" }
        [byte[]]$standard = @([byte]255) * 6 + $mb * 16
        ,$standard
        if ($SecureOn) {
            [byte[]]$secured = $standard + (ConvertFrom-Hex $SecureOn)
            ,$secured
        }
    }

    $ports = @(
        if ($cfg.SendPort9) { 9 }
        if ($cfg.SendPort7) { 7 }
        if ($cfg.SendPort0) { 0 }
    ) | Select-Object -Unique
    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($d in $devices) {
        $errorMessage = ""
        $sent = 0
        $rejected = 0
        $udp = $null
        try {
            # only the Ethernet MAC is targeted
            $macList = @($d.EthernetMAC | Where-Object { $_ })
            $packets = @(foreach ($mac in $macList) { New-MagicPackets -Mac $mac -SecureOn $cfg.SecureOn })

            $targets = @(@(
                if ($cfg.SendSubnetBroadcast) { $cfg.BroadcastAddress }
                if ($cfg.SendLimitedBroadcast) { "255.255.255.255" }
                if ($cfg.SendUnicastWired) { "$($d.WiredIP)" -split ',\s*' }
            ) | Where-Object { $_ } | Select-Object -Unique)
            $endpoints = @(foreach ($target in $targets) {
                $address = $null
                if ([System.Net.IPAddress]::TryParse($target, [ref]$address)) {
                    foreach ($port in $ports) { [System.Net.IPEndPoint]::new($address, $port) }
                }
            })

            $udp = [System.Net.Sockets.UdpClient]::new()
            $udp.EnableBroadcast = $true
            # each packet variant is sent once
            foreach ($packet in $packets) {
                foreach ($endpoint in $endpoints) {
                    if ($cancel.Requested) { break }
                    # one refused combination (port 0 on some systems) must not stop the rest
                    try {
                        [void]$udp.Send($packet, $packet.Length, $endpoint)
                        $sent++
                    }
                    catch {
                        $rejected++
                        $errorMessage = $_.Exception.Message
                    }
                }
            }
            # short pause between devices, so large runs can still be cancelled
            Start-Sleep -Milliseconds 100

            $packetStatus = if ($cancel.Requested) { "Cancelled after $sent packets" }
                elseif ($macList.Count -eq 0) { "Skipped: no Ethernet MAC" }
                elseif ($sent -eq 0) { "Failed: nothing sent" }
                else { "Sent $sent packets to $($macList[0])" }
            if ($rejected -gt 0) { $errorMessage = "($rejected refused by the system: $errorMessage)" }
        }
        catch {
            $packetStatus = "Failed"
            $errorMessage = $_.Exception.Message
        }
        finally {
            if ($udp) { $udp.Dispose() }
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

        # Entra ID accepts RSA keys only; keys longer than 2048 bits and SHA-384/SHA-512 signatures are supported.
        # Nothing weaker than RSA 2048 / SHA-256 is offered.
        $keyLength = if ($Key4096.IsChecked) { 4096 } elseif ($Key3072.IsChecked) { 3072 } else { 2048 }
        $hash = if ($Hash512.IsChecked) { "SHA512" } elseif ($Hash384.IsChecked) { "SHA384" } else { "SHA256" }
        $exportable = [bool]$ExportableKeyBox.IsChecked
        $exportPolicy = if ($exportable) { "Exportable" } else { "NonExportable" }
        $keyText = if ($exportable) { "exportable" } else { "non-exportable" }

        $subject = "CN=Intune-WoL-Manager-GraphAuth"
        $certificate = New-SelfSignedCertificate `
            -Subject $subject `
            -CertStoreLocation "Cert:\CurrentUser\My" `
            -KeyAlgorithm RSA `
            -KeyLength $keyLength `
            -HashAlgorithm $hash `
            -KeySpec Signature `
            -KeyExportPolicy $exportPolicy `
            -KeyUsage DigitalSignature `
            -NotAfter (Get-Date).AddYears(2) `
            -FriendlyName "Intune WoL Manager - Microsoft Graph app authentication"

        [System.IO.File]::WriteAllBytes($dialog.FileName, $certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        $ThumbBox.Text = $certificate.Thumbprint
        $script:Config.CertificateThumbprint = $certificate.Thumbprint
        Add-Log "Created RSA $keyLength / $hash certificate ($keyText private key) $($certificate.Thumbprint); public certificate exported to $($dialog.FileName)."

        [System.Windows.MessageBox]::Show(
            "Certificate generated successfully.`n`nKey: RSA $keyLength-bit, $hash signature, $keyText private key`nThumbprint: $($certificate.Thumbprint)`nPublic certificate: $($dialog.FileName)`n`nNext steps:`n1. Upload the .cer file to Entra ID > App registrations > your app > Certificates & secrets > Certificates.`n2. Confirm DeviceManagementManagedDevices.Read.All and User.Read.All (Application) permissions and admin consent.`n3. Keep this Windows user profile intact; the private key is stored in CurrentUser\My and is not included in the .cer file.",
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
        if ($script:Config.BroadcastAddress -and -not (Test-BroadcastAddress $script:Config.BroadcastAddress)) {
            throw "Broadcast address must be an IPv4 address, for example 192.168.1.255."
        }
        if (-not (Test-SecureOn $SecureOnBox.Text.Trim())) { throw "SecureOn password must be 8 or 12 hex digits, or empty." }
        $script:Config.SecureOn = $SecureOnBox.Text.Trim()
        Read-MethodOptions
        $script:Config.DevicesPerBatch = [Math]::Min(10,[Math]::Max(1,[int]$BatchBox.Text))
        $script:Config.WindowsOnly = [bool]$SettingsWindowsOnly.IsChecked
        Save-Settings
        $script:AppliedOptions = Get-OptionState
        Update-PendingState
        Add-Log "Settings applied. Network and inventory options saved."

        Set-ConnectionStatus "Not verified" "#FBBF24"
        $thumb = $script:Config.CertificateThumbprint -replace '[^0-9A-Fa-f]',''
        $script:Config.CertificateThumbprint = $thumb.ToUpperInvariant()
        $ThumbBox.Text = $script:Config.CertificateThumbprint
        Update-PendingState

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

function Read-MethodOptions {
    foreach ($name in $script:MethodNames) { $script:Config[$name] = [bool](Get-Variable $name -ValueOnly).IsChecked }
    if (-not ($script:Config.SendSubnetBroadcast -or $script:Config.SendLimitedBroadcast -or
        $script:Config.SendUnicastWired)) {
        throw "Enable at least one packet destination."
    }
    if (-not ($script:Config.SendPort9 -or $script:Config.SendPort7 -or $script:Config.SendPort0)) {
        throw "Enable at least one UDP port."
    }
}

$ResetMethodsButton.Add_Click({
    foreach ($name in $script:MethodNames) { (Get-Variable $name -ValueOnly).IsChecked = $script:MethodDefaults[$name] }
    Add-Log "Magic packet methods reset to default."
})

function Invoke-WakeSelection {
    param([object[]]$Devices)

    if (-not $Devices -or $Devices.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Select at least one device with a MAC address.","No devices selected") | Out-Null
        return
    }

    try {
        $script:Config.BroadcastAddress = $BroadcastBox.Text.Trim()
        if (-not (Test-SecureOn $SecureOnBox.Text.Trim())) { throw "SecureOn password must be 8 or 12 hex digits, or empty." }
        $script:Config.SecureOn = $SecureOnBox.Text.Trim()
        Read-MethodOptions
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

# Tick boxes in the Select column. The header box ticks only the rows currently shown,
# so a search filter is respected; clearing it clears every tick.
$DeviceGrid.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($source, $e)
    if ($e.OriginalSource -isnot [System.Windows.Controls.CheckBox]) { return }
    if ([object]::ReferenceEquals($e.OriginalSource, $SelectAllBox)) {
        if ($SelectAllBox.IsChecked) { foreach ($d in $DeviceGrid.Items) { $d.Selected = $true } }
        else { foreach ($d in $script:Inventory) { $d.Selected = $false } }
        $DeviceGrid.Items.Refresh()
    }
    Update-SelectAllBox
})

# Show "unsaved changes" as soon as anything on the Settings tab differs from what was applied.
foreach ($box in $TenantBox, $ClientBox, $ThumbBox, $BroadcastBox, $SecureOnBox, $BatchBox) {
    $box.Add_TextChanged({ Update-PendingState })
}
foreach ($check in @($SettingsWindowsOnly) + @($script:MethodNames | ForEach-Object { Get-Variable $_ -ValueOnly })) {
    $check.Add_Checked({ Update-PendingState })
    $check.Add_Unchecked({ Update-PendingState })
}

$WakeSelectedButton.Add_Click({ Invoke-WakeSelection -Devices @(Get-SelectedDevices) })

# Copy: Ctrl+C or the right-click menu. Click a cell, drag or Shift/Ctrl+click for a range, Ctrl+A for all.
$DeviceGrid.Add_PreviewKeyDown({
    param($source, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::C -and
        [System.Windows.Input.Keyboard]::Modifiers -eq [System.Windows.Input.ModifierKeys]::Control) {
        Copy-GridCells
        $e.Handled = $true
    }
})

# A right-click on a cell outside the selection selects that cell first.
$DeviceGrid.Add_PreviewMouseRightButtonDown({
    param($source, $e)
    $node = $e.OriginalSource
    while ($node -and $node -isnot [System.Windows.Controls.DataGridCell]) {
        $node = if ($node -is [System.Windows.Media.Visual]) { [System.Windows.Media.VisualTreeHelper]::GetParent($node) }
            else { [System.Windows.LogicalTreeHelper]::GetParent($node) }
    }
    if ($node -and -not $node.IsSelected) {
        $cell = [System.Windows.Controls.DataGridCellInfo]::new($node)
        $DeviceGrid.UnselectAllCells()
        $DeviceGrid.CurrentCell = $cell
        $DeviceGrid.SelectedCells.Add($cell)
    }
})

# The Select column holds tick boxes, not text, so it is left out of copied data.
$DeviceGrid.Add_CopyingRowClipboardContent({
    param($source, $e)
    for ($i = $e.ClipboardRowContent.Count - 1; $i -ge 0; $i--) {
        if ($e.ClipboardRowContent[$i].Column -is [System.Windows.Controls.DataGridTemplateColumn]) {
            $e.ClipboardRowContent.RemoveAt($i)
        }
    }
})

$CopyCellsMenu.Add_Click({ Copy-GridCells })
$CopyWithHeadersMenu.Add_Click({ Copy-GridCells -WithHeaders })


# ============================== START ==============================

Add-Log "Application started."
if ($script:SettingsLoadMessage) { Add-Log $script:SettingsLoadMessage }
if ($script:DetectionMessage) { Add-Log $script:DetectionMessage }
Import-InventoryCache
Set-GridSort
Add-Log "Configure the Entra app registration and certificate in Settings."
Add-Log "Graph application permissions required: DeviceManagementManagedDevices.Read.All, User.Read.All"

$Window.Add_Closing({
    # do not overwrite a settings file that could not be read
    if ($script:SettingsLoadFailed) { return }
    try { Save-Settings } catch { Write-Warning "Could not save settings: $($_.Exception.Message)" }
})

$Window.Add_Closed({
    if ($script:Worker) {
        try { $script:Worker.Stop() } catch {}
        try { $script:Worker.Dispose() } catch {}
    }
})

$Window.Add_ContentRendered({ Update-ColumnWidths })

# Test saved settings once the window is visible; results go to the header and log.
$script:StartupTest = $false
$Window.Add_ContentRendered({
    if ($script:SavedConnection.Count -eq 3 -and -not $script:Worker) {
        $script:StartupTest = $true
        Set-ConnectionStatus "Testing connection..." "#FBBF24"
        Start-Worker -Kind "ConnectionTest" -Code $script:ConnectionTestCode -Arguments @(Copy-Config)
    }
})

[void]$Window.ShowDialog()
