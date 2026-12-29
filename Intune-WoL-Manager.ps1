#requires -Version 7.0
<#
.SYNOPSIS
    Intune Wake-on-LAN Manager - Dark WPF Edition

.DESCRIPTION
    Desktop application for Intune inventory, Ethernet MAC retrieval,
    Primary User retrieval, and Wake-on-LAN. Optionally fills in
    missing details from Microsoft Defender for Endpoint.

.REQUIREMENTS
    - Windows 10/11
    - PowerShell 7.2+
    - Microsoft.Graph.Authentication module
    - Entra ID app registration with DeviceManagementManagedDevices.Read.All
      and User.Read.All (Application permissions, admin consent granted)
    - Defender option only: Machine.Read.All (WindowsDefenderATP API, Application)
      and Defender for Business or Defender for Endpoint
    - Certificate with private key in CurrentUser\My or LocalMachine\My

.NOTES
    Version 1.2
    Copyright (c) 2026 Rudolf Palaticky. Released under the MIT License.
    https://github.com/rudolfpalaticky/Intune-WoL-Manager

    The Primary User relationship uses Microsoft Graph beta.
    Wake-on-LAN broadcast is limited to the broadcast domain of the network adapter used.
#>

# ============================== CONFIGURATION ==============================

# Shown in the window title, the footer and the execution log.
$script:AppVersion = "1.2"

$script:Config = [ordered]@{
    TenantId                = "YOUR-TENANT-ID"
    ClientId                = "YOUR-APPLICATION-CLIENT-ID"
    CertificateThumbprint   = "YOUR-CERTIFICATE-THUMBPRINT"

    # Not a setting: calculated from the best network adapter before every wake.
    BroadcastAddress        = ""

    WindowsOnly             = $true
    IncludeDefender         = $false   # inventory MDE-managed devices; details come from Defender
    TestOnStartup           = $false
    RefreshOnStartup        = $false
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
    SendPortCustom          = $false
    CustomPort              = ""       # 1 to 65535, used when SendPortCustom is enabled

    # Tests run by the Check button. Disabled tests are not shown on the Home page.
    CheckPing               = $true
    CheckWinRM              = $false
    CheckRDP                = $false

    # Columns on the Home page. Hostname is always shown.
    ShowPrimaryUser         = $true
    ShowLastUser            = $true
    ShowLastLogon           = $false
    ShowEthernetMAC         = $true
    ShowWiredIP             = $true
    ShowModel               = $true
    ShowOS                  = $false
    ShowOSVersion           = $false
    ShowLastCheckIn         = $true
    ShowManagedBy              = $true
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
# The module is loaded by the background workers that use it, not here, so the window opens sooner.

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
    <!-- Settings tab: every section sits in the same framed box -->
    <Style x:Key="SettingsBox" TargetType="Border">
      <Setter Property="Background" Value="#172033"/>
      <Setter Property="BorderBrush" Value="#374151"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="6"/>
      <Setter Property="Padding" Value="14,10,14,12"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
    <Style x:Key="BoxTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="GroupTitle" TargetType="TextBlock">
      <Setter Property="FontSize" Value="18"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="#38BDF8"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <!-- Settings tab actions are text links -->
    <Style x:Key="ResetButton" TargetType="Button">
      <Setter Property="Content" Value="Reset to default"/>
      <Setter Property="Foreground" Value="#38BDF8"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="HorizontalAlignment" Value="Right"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <TextBlock x:Name="Link" Text="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}"
                       Background="Transparent" TextDecorations="Underline"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Link" Property="Foreground" Value="#BAE6FD"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="Link" Property="Foreground" Value="#FBBF24"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Link" Property="Opacity" Value="0.4"/>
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
    <!-- Tick box, Ping/WinRM/RDP and filler cells: no data to copy, so they are never highlighted as selected -->
    <Style x:Key="PlainCell" TargetType="DataGridCell">
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="DataGridCell">
            <Border Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="DataGridRow">
      <Setter Property="Background" Value="#172033"/>
      <Setter Property="MinHeight" Value="36"/>
      <Style.Triggers>
        <Trigger Property="AlternationIndex" Value="1">
          <Setter Property="Background" Value="#1D2940"/>
        </Trigger>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="Background" Value="#2A3A58"/>
        </Trigger>
        <!-- ticked rows get a green tint (Tag is set in code); the green bar is in the Select cell -->
        <DataTrigger Binding="{Binding Tag, RelativeSource={RelativeSource Self}}" Value="Ticked">
          <Setter Property="Background" Value="#14432F"/>
        </DataTrigger>
      </Style.Triggers>
    </Style>
    <!-- Large tick box for the device table -->
    <Style x:Key="GridCheck" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="HorizontalAlignment" Value="Center"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="Box" Width="22" Height="22" CornerRadius="5" Background="#0F172A"
                    BorderBrush="#64748B" BorderThickness="2">
              <Grid>
                <Path x:Name="Tick" Data="M 3.5,9 L 7.5,13 L 14.5,5" Stroke="#FFFFFF" StrokeThickness="2.6"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed"/>
                <Rectangle x:Name="Dash" Width="10" Height="3" RadiusX="1.5" RadiusY="1.5" Fill="#FFFFFF"
                           HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Box" Property="BorderBrush" Value="#38BDF8"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="#10B981"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="#34D399"/>
                <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="{x:Null}">
                <Setter TargetName="Box" Property="Background" Value="#0E7490"/>
                <Setter TargetName="Box" Property="BorderBrush" Value="#38BDF8"/>
                <Setter TargetName="Dash" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <!-- Status dot: grey ring = not checked, green = reachable, red = not reachable -->
    <Style x:Key="StatusDot" TargetType="Ellipse">
      <Setter Property="Width" Value="12"/>
      <Setter Property="Height" Value="12"/>
      <Setter Property="HorizontalAlignment" Value="Center"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Fill" Value="Transparent"/>
      <Setter Property="Stroke" Value="#475569"/>
      <Setter Property="StrokeThickness" Value="1.5"/>
      <Style.Triggers>
        <Trigger Property="Tag" Value="Yes">
          <Setter Property="Fill" Value="#34D399"/>
          <Setter Property="Stroke" Value="#34D399"/>
        </Trigger>
        <Trigger Property="Tag" Value="No">
          <Setter Property="Fill" Value="#F87171"/>
          <Setter Property="Stroke" Value="#F87171"/>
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
      <Setter Property="Cursor" Value="Arrow"/>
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
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="9,6"/>
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="Cursor" Value="Arrow"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="Row" Background="Transparent" BorderBrush="Transparent" BorderThickness="3,0,0,0"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Row" Property="Background" Value="#273449"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="Row" Property="Background" Value="#1E4E79"/>
                <Setter TargetName="Row" Property="BorderBrush" Value="#38BDF8"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E5E7EB"/>
      <Setter Property="Margin" Value="5,5,16,5"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style TargetType="TabItem">
      <!-- TabItems are the Home and Settings navigation buttons. -->
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#CBD5E1"/>
      <Setter Property="Background" Value="#273449"/>
      <Setter Property="Padding" Value="11,7"/>
      <Setter Property="BorderBrush" Value="#475569"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Arrow"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="TabBorder" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="6" Margin="0,0,6,6" MinWidth="42" Padding="{TemplateBinding Padding}">
              <ContentPresenter x:Name="TabContent" ContentSource="Header"
                                HorizontalAlignment="Center" VerticalAlignment="Center"
                                RecognizesAccessKey="True" Cursor="Hand"
                                TextElement.Foreground="{TemplateBinding Foreground}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#334155"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="TabBorder" Property="Background" Value="#075985"/>
                <Setter TargetName="TabBorder" Property="BorderBrush" Value="#38BDF8"/>
                <Setter Property="Foreground" Value="#F9FAFB"/>
                <Setter Property="Panel.ZIndex" Value="1"/>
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
      <TabItem AutomationProperties.Name="Home">
        <TabItem.Header>
          <TextBlock Text="&#xE80F;" FontFamily="Segoe MDL2 Assets" FontSize="16" ToolTip="Home (devices)"/>
        </TabItem.Header>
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
              <TextBox x:Name="SearchBox" ToolTip="Search all columns" Padding="9,7,30,7"/>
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
              <!-- clear button: shown only while the box contains text -->
              <Button x:Name="ClearSearchButton" Content="✕" ToolTip="Clear search (Esc)" HorizontalAlignment="Right"
                      VerticalAlignment="Center" Margin="0,0,4,0" Padding="7,2" Background="Transparent" BorderThickness="0"
                      Foreground="#9CA3AF" FontWeight="Normal" Focusable="False">
                <Button.Style>
                  <Style TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
                    <Style.Triggers>
                      <DataTrigger Binding="{Binding Text, ElementName=SearchBox}" Value="">
                        <Setter Property="Visibility" Value="Collapsed"/>
                      </DataTrigger>
                    </Style.Triggers>
                  </Style>
                </Button.Style>
              </Button>
            </Grid>
            <Button x:Name="RefreshButton" Grid.Column="1" Content="↻ Refresh inventory" Margin="8,0,0,0"/>
            <StackPanel Grid.Column="2" Orientation="Horizontal">
              <TextBlock x:Name="DeviceCountText" Text="No inventory loaded" Foreground="#9CA3AF"
                       Margin="12,0,0,0" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"
                       ToolTip="{Binding Text, RelativeSource={RelativeSource Self}}"/>
              <TextBlock x:Name="SelectedCountText" Text="· 0 selected" Foreground="#9CA3AF" Margin="6,0,12,0" VerticalAlignment="Center"/>
            </StackPanel>
            <StackPanel Grid.Column="3" Orientation="Horizontal">
              <Button x:Name="WakeSelectedButton" Content="⚡ Wake selected" Margin="0" IsEnabled="False" ToolTipService.ShowOnDisabled="True" ToolTip="Tick at least one device first" Background="#047857" BorderBrush="#059669"/>
              <Button x:Name="CheckButton" Content="Check" Margin="8,0,0,0" IsEnabled="False" ToolTipService.ShowOnDisabled="True"
                      ToolTip="Tick at least one device first"/>
              <Button x:Name="CancelButton" Content="Cancel" Margin="8,0,0,0" ToolTip="Cancel the running operation" Background="#991B1B" BorderBrush="#DC2626" IsEnabled="False"/>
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
              <DataGridTemplateColumn Width="62" CanUserSort="False" CanUserReorder="False" CanUserResize="False"
                                      CellStyle="{StaticResource PlainCell}">
                <!-- header checkbox: ticks all rows currently shown, or clears every tick -->
                <DataGridTemplateColumn.Header>
                  <CheckBox x:Name="SelectAllBox" Style="{StaticResource GridCheck}" Margin="12,0,0,0"
                            ToolTip="Select all devices shown, or clear the selection"/>
                </DataGridTemplateColumn.Header>
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <Grid>
                      <!-- green bar at the left edge of a ticked row -->
                      <Rectangle x:Name="RowBar" Width="4" Margin="-8,-5,0,-5" HorizontalAlignment="Left"
                                 Fill="#34D399" Visibility="Collapsed"/>
                      <CheckBox x:Name="RowTick" IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                Style="{StaticResource GridCheck}"/>
                    </Grid>
                    <DataTemplate.Triggers>
                      <Trigger SourceName="RowTick" Property="IsChecked" Value="True">
                        <Setter TargetName="RowBar" Property="Visibility" Value="Visible"/>
                      </Trigger>
                    </DataTemplate.Triggers>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTextColumn Header="Hostname" Binding="{Binding DeviceName}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellHost}"/>
              <DataGridTextColumn Header="Primary user" Binding="{Binding PrimaryUser}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellUser}"/>
              <DataGridTextColumn Header="Last logged-on user" Binding="{Binding LastUser}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellUser}"/>
              <DataGridTextColumn Header="Last logon" Binding="{Binding LastLogon}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="Ethernet MAC" Binding="{Binding EthernetMAC}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMac}"/>
              <DataGridTextColumn Header="Wired IP" Binding="{Binding WiredIP}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellIp}"/>
              <DataGridTextColumn Header="Model" Binding="{Binding Model}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="OS" Binding="{Binding OperatingSystem}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="OS version" Binding="{Binding OSVersion}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="Last check-in" Binding="{Binding LastCheckIn}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <DataGridTextColumn Header="Managed by" Binding="{Binding ManagedBy}" Width="Auto" MinWidth="40" ElementStyle="{StaticResource CellMuted}"/>
              <!-- check results: last columns, right of the data -->
              <DataGridTemplateColumn Header="Ping" Width="64" CanUserResize="False" SortMemberPath="PingState"
                                      CellStyle="{StaticResource PlainCell}">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <Border Background="Transparent" ToolTip="{Binding PingInfo}">
                      <Ellipse Style="{StaticResource StatusDot}" Tag="{Binding PingState}"/>
                    </Border>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTemplateColumn Header="WinRM" Width="78" CanUserResize="False" SortMemberPath="WinRMState"
                                      CellStyle="{StaticResource PlainCell}">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <Border Background="Transparent" ToolTip="{Binding WinRMInfo}">
                      <Ellipse Style="{StaticResource StatusDot}" Tag="{Binding WinRMState}"/>
                    </Border>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTemplateColumn Header="RDP" Width="64" CanUserResize="False" SortMemberPath="RDPState"
                                      CellStyle="{StaticResource PlainCell}">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <Border Background="Transparent" ToolTip="{Binding RDPInfo}">
                      <Ellipse Style="{StaticResource StatusDot}" Tag="{Binding RDPState}"/>
                    </Border>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <!-- empty column that takes up the spare width, so no data column has to stretch -->
              <DataGridTemplateColumn Width="*" MinWidth="0" CanUserSort="False" CanUserReorder="False" CanUserResize="False"
                                      CellStyle="{StaticResource PlainCell}"/>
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

      <TabItem x:Name="SettingsTab" AutomationProperties.Name="Settings">
        <TabItem.Header>
          <StackPanel Orientation="Horizontal" Background="Transparent" ToolTip="Settings">
            <TextBlock Text="&#xE713;" FontFamily="Segoe MDL2 Assets" FontSize="16"/>
            <TextBlock x:Name="SettingsDot" Text="●" FontSize="9" Foreground="#FBBF24" Margin="4,0,0,0" Visibility="Collapsed"/>
          </StackPanel>
        </TabItem.Header>
        <Grid>
          <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
        <ScrollViewer Grid.Row="0" VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="18" MaxWidth="760" HorizontalAlignment="Left">
            <TextBlock Text="Microsoft Graph settings" Style="{StaticResource GroupTitle}" Margin="0,0,0,10"/>
            <Border Style="{StaticResource SettingsBox}">
              <StackPanel>
                <TextBlock Text="Authentication" Style="{StaticResource BoxTitle}" Margin="0,0,0,8"/>
                <TextBlock Text="Tenant ID" Foreground="#9CA3AF"/><TextBox x:Name="TenantBox" Margin="0,4,0,12"/>
                <TextBlock Text="Application (client) ID" Foreground="#9CA3AF"/><TextBox x:Name="ClientBox" Margin="0,4,0,12"/>
                <TextBlock Text="Certificate thumbprint" Foreground="#9CA3AF"/>
                <TextBox x:Name="ThumbBox" Margin="0,4,0,8"/>
                <TextBlock Text="App permissions required: DeviceManagementManagedDevices.Read.All and User.Read.All (Application), plus Machine.Read.All from the WindowsDefenderATP API if MDE inventory is enabled. Admin consent is required."
                           Foreground="#9CA3AF" TextWrapping="Wrap"/>
                <!-- Certificate generation: the link, then its options -->
                <StackPanel Margin="0,14,0,0">
                  <Button x:Name="GenerateCertificateButton" Content="Generate certificate" Style="{StaticResource ResetButton}"
                            HorizontalAlignment="Left" Margin="0,0,0,6" ToolTip="Create the certificate with these options and fill in its thumbprint"/>
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="Auto" MinWidth="110"/>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <Grid.RowDefinitions>
                      <RowDefinition Height="Auto"/>
                      <RowDefinition Height="Auto"/>
                      <RowDefinition Height="Auto"/>
                      <RowDefinition Height="Auto"/>
                      <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <TextBlock Text="Name" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                    <TextBox x:Name="CertificateNameBox" Grid.Column="1" Margin="5,3,0,3" MaxLength="64"
                             Text="Intune-WoL-Manager-GraphAuth" ToolTip="Certificate name: letters, digits, spaces, dots, hyphens and underscores"/>
                    <TextBlock Grid.Row="1" Text="Validity" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                    <StackPanel Grid.Row="1" Grid.Column="1" Orientation="Horizontal" Margin="5,3,0,3">
                      <TextBox x:Name="ValidityBox" Text="2" Width="60" Margin="0,0,10,0"/>
                      <RadioButton x:Name="ValidityYears" GroupName="CertificateValidity" Content="years" IsChecked="True"/>
                      <RadioButton x:Name="ValidityMonths" GroupName="CertificateValidity" Content="months"/>
                      <RadioButton x:Name="ValidityDays" GroupName="CertificateValidity" Content="days"/>
                    </StackPanel>
                    <TextBlock Grid.Row="2" Text="RSA key size" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                    <StackPanel Grid.Row="2" Grid.Column="1" Orientation="Horizontal">
                      <RadioButton x:Name="Key2048" Width="138" GroupName="CertificateKey" Content="2048-bit (default)" IsChecked="True"/>
                      <RadioButton x:Name="Key3072" Width="82" GroupName="CertificateKey" Content="3072-bit"/>
                      <RadioButton x:Name="Key4096" Width="82" GroupName="CertificateKey" Content="4096-bit"/>
                    </StackPanel>
                    <TextBlock Grid.Row="3" Text="Signature" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                    <StackPanel Grid.Row="3" Grid.Column="1" Orientation="Horizontal">
                      <RadioButton x:Name="Hash256" Width="138" GroupName="CertificateHash" Content="SHA-256 (default)" IsChecked="True"/>
                      <RadioButton x:Name="Hash384" Width="82" GroupName="CertificateHash" Content="SHA-384"/>
                      <RadioButton x:Name="Hash512" Width="82" GroupName="CertificateHash" Content="SHA-512"/>
                    </StackPanel>
                    <TextBlock Grid.Row="4" Text="Private key" Foreground="#9CA3AF" VerticalAlignment="Center"/>
                    <CheckBox x:Name="ExportableKeyBox" Grid.Row="4" Grid.Column="1" Content="Exportable" Margin="5,5,0,5" VerticalAlignment="Center"/>
                  </Grid>
                  <TextBlock Text="The certificate is added automatically to the My certificate store of the current user (CurrentUser\My), and its thumbprint is filled in above."
                             Foreground="#9CA3AF" TextWrapping="Wrap" Margin="0,8,0,0"/>
                </StackPanel>
              <Button x:Name="AuthenticateButton" Content="Authenticate" Style="{StaticResource ResetButton}" IsEnabled="False"
                      HorizontalAlignment="Right" Margin="0,12,0,0"/>
              </StackPanel>
            </Border>
            <TextBlock Text="Inventory settings" Style="{StaticResource GroupTitle}" Margin="0,12,0,10"/>
            <Border Style="{StaticResource SettingsBox}">
              <StackPanel>
                <DockPanel Margin="0,0,0,8">
                  <TextBlock x:Name="PendingInventoryText" DockPanel.Dock="Right" Foreground="#FBBF24" Margin="12,0,0,0" TextWrapping="Wrap" MaxWidth="460"
                             VerticalAlignment="Center" Visibility="Collapsed"/>
                  <TextBlock Text="Inventory" Style="{StaticResource BoxTitle}"/>
                </DockPanel>
            <TextBlock Text="Devices per Graph batch (1 to 10)" Foreground="#9CA3AF"/>
            <TextBox x:Name="BatchBox" Text="10" Width="100" HorizontalAlignment="Left" Margin="0,4,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="0,0,0,12"
                       Text="How many devices are read from Microsoft Graph in one batch request during Refresh inventory. Each device needs two requests (Ethernet MAC and primary user) and Graph accepts 20 requests per batch, so 10 is the maximum and the fastest. Lower it only if refreshes are slow or fail because Graph throttles the requests (HTTP 429)."/>
            <CheckBox x:Name="SettingsWindowsOnly" Content="Limit inventory to Windows devices" IsChecked="True"/>
            <CheckBox x:Name="IncludeDefenderBox" Content="Inventory devices managed by MDE"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="26,0,0,4"
                       Text="Gets their MAC and details from Defender. Needs Machine.Read.All (WindowsDefenderATP)."/>
            <CheckBox x:Name="TestOnStartupBox" Content="Check the connection automatically after startup"/>
            <CheckBox x:Name="RefreshOnStartupBox" Content="Refresh inventory automatically after startup"/>
                <DockPanel Margin="0,14,0,0">
                  <Button x:Name="ResetInventoryButton" Style="{StaticResource ResetButton}" ToolTip="Restore 10 devices per batch, Windows devices only, no MDE-managed devices, no connection check at startup and no refresh at startup"/>
                </DockPanel>
              </StackPanel>
            </Border>
            <TextBlock Text="WoL settings" Style="{StaticResource GroupTitle}" Margin="0,12,0,10"/>
            <Border Style="{StaticResource SettingsBox}">
              <StackPanel>
                <DockPanel>
                  <TextBlock x:Name="PendingWoLText" DockPanel.Dock="Right" Foreground="#FBBF24" Margin="12,0,0,0" TextWrapping="Wrap" MaxWidth="460"
                             VerticalAlignment="Center" Visibility="Collapsed"/>
                  <TextBlock Text="Magic packet methods" Style="{StaticResource BoxTitle}"/>
                </DockPanel>
            <TextBlock Text="Destinations" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <CheckBox x:Name="SendSubnetBroadcast" Content="Subnet broadcast (broadcast address of the network adapter)"/>
            <CheckBox x:Name="SendLimitedBroadcast" Content="Limited broadcast (255.255.255.255)"/>
            <CheckBox x:Name="SendUnicastWired" Content="Unicast to the wired IP"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="26,0,0,4"
                       Text="Uses the wired IP address reported in Intune. It may be out of date or incorrect."/>
            <TextBlock Text="UDP ports" Foreground="#9CA3AF" Margin="0,6,0,2"/>
            <CheckBox x:Name="SendPort9" Content="Port 9 (default): Discard protocol, the usual Wake-on-LAN port"/>
            <CheckBox x:Name="SendPort7" Content="Port 7: Echo protocol, used by some tools and firewall or relay rules"/>
            <CheckBox x:Name="SendPort0" Content="Port 0: reserved port, rarely needed and may be refused by the system"/>
            <StackPanel Orientation="Horizontal">
              <CheckBox x:Name="SendPortCustom" Content="Custom port (1 to 65535):" VerticalAlignment="Center"/>
              <TextBox x:Name="CustomPortBox" Width="80" MaxLength="5" Margin="8,2,0,2" VerticalAlignment="Center"/>
            </StackPanel>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="5,2,0,0"
                       Text="The network adapter looks for the magic pattern, not the port. The port matters mainly for firewalls and routers on the way, so change it only if yours expect another one."/>
            <TextBlock Text="SecureOn password" Foreground="#9CA3AF" Margin="0,10,0,2"/>
            <TextBlock Text="Optional; 8 or 12 hex digits" Foreground="#9CA3AF"/>
            <TextBox x:Name="SecureOnBox" Width="180" HorizontalAlignment="Left" Margin="0,4,0,4"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="0"
                       Text="SecureOn is an optional Wake-on-LAN password that some network adapters support. If it is set on a device (BIOS/UEFI or adapter settings), that device wakes only when the packet carries the same value. Leave empty if your devices do not use it. Format: AA-BB-CC-DD-EE-FF or 8 hex digits. It is stored and sent unencrypted."/>
                <DockPanel Margin="0,14,0,0">
                  <Button x:Name="ResetMethodsButton" Style="{StaticResource ResetButton}" ToolTip="Restore subnet broadcast, UDP port 9, no custom port and an empty SecureOn password"/>
                </DockPanel>
              </StackPanel>
            </Border>
            <TextBlock Text="Home page" Style="{StaticResource GroupTitle}" Margin="0,12,0,10"/>
            <Border Style="{StaticResource SettingsBox}" Margin="0">
              <StackPanel>
                <DockPanel Margin="0,0,0,6">
                  <TextBlock x:Name="PendingCheckText" DockPanel.Dock="Right" Foreground="#FBBF24" Margin="12,0,0,0" TextWrapping="Wrap" MaxWidth="460"
                             VerticalAlignment="Center" Visibility="Collapsed"/>
                  <TextBlock Text="Columns and device check" Style="{StaticResource BoxTitle}"/>
                </DockPanel>
            <TextBlock Text="Columns shown on the Home page. Hostname is always shown." Foreground="#9CA3AF" Margin="0,0,0,2"/>
            <WrapPanel>
              <CheckBox x:Name="ShowPrimaryUser" Content="Primary user" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowLastUser" Content="Last logged-on user" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowLastLogon" Content="Last logon" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowEthernetMAC" Content="Ethernet MAC" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowWiredIP" Content="Wired IP" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowModel" Content="Model" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowOS" Content="OS" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowOSVersion" Content="OS version" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowLastCheckIn" Content="Last check-in" MinWidth="180" Margin="0,2,12,2"/>
              <CheckBox x:Name="ShowManagedBy" Content="Managed by" MinWidth="180" Margin="0,2,12,2"/>
            </WrapPanel>
            <TextBlock Text="Tests run by the Check button on the Home page" Foreground="#9CA3AF" Margin="0,12,0,2"/>
            <CheckBox x:Name="CheckPing" Content="Ping (ICMP echo)" Margin="0,2,12,2" IsChecked="True"/>
            <CheckBox x:Name="CheckWinRM" Content="WinRM (TCP port 5985 or 5986)" Margin="0,2,12,2"/>
            <CheckBox x:Name="CheckRDP" Content="RDP (TCP port 3389)" Margin="0,2,12,2"/>
            <TextBlock TextWrapping="Wrap" Foreground="#9CA3AF" Margin="0,4,0,0"
                       Text="Only the tests you enable here are run and shown as columns on the Home page."/>
                <DockPanel Margin="0,14,0,0">
                  <Button x:Name="ResetChecksButton" Style="{StaticResource ResetButton}" ToolTip="Show all columns except OS, OS version and Last check-in, and enable the ping test only"/>
                </DockPanel>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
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
      <TextBlock x:Name="FooterText" Grid.Column="3" Text="Intune WoL Manager · © 2026 Rudolf Palaticky" Foreground="#64748B" VerticalAlignment="Center"/>
    </Grid>
  </Grid>
</Window>
'@

$reader = [System.Xml.XmlNodeReader]::new($xaml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)

# ============================== CONTROL REFERENCES ==============================

$controlNames = @(
    "ConnectionDot","ConnectionText","AuthenticateButton","CheckPing","CheckWinRM","CheckRDP",
    "SearchBox","ClearSearchButton","RefreshButton","DeviceCountText","SelectedCountText",
    "DeviceGrid","SelectAllBox","CopyCellsMenu","CopyWithHeadersMenu","WakeSelectedButton","CheckButton","LogRow",
    "SecureOnBox","ResetMethodsButton","SendSubnetBroadcast","SendLimitedBroadcast","SendUnicastWired","SendPort9","SendPort7","SendPort0","SendPortCustom","CustomPortBox",
    "LogBox","TenantBox","ClientBox","ThumbBox","BatchBox",
    "SettingsTab","SettingsDot","SettingsWindowsOnly","TestOnStartupBox","RefreshOnStartupBox","PendingInventoryText","PendingWoLText","PendingCheckText","GenerateCertificateButton","ValidityBox","ValidityYears","ValidityMonths","ValidityDays","Key2048","Key3072","Key4096","Hash256","Hash384","Hash512","ExportableKeyBox","CertificateNameBox",
    "StatusText","BusyProgress","CancelButton","FooterText",
    "ResetChecksButton","ShowPrimaryUser","ShowLastUser","ShowLastLogon","ShowEthernetMAC","ShowWiredIP","ShowModel","ShowOS","ShowOSVersion","ShowLastCheckIn","ShowManagedBy","IncludeDefenderBox","ResetInventoryButton"
)

foreach ($name in $controlNames) {
    Set-Variable -Name $name -Value $script:Window.FindName($name) -Scope Script
}

$script:Window.Title = "Intune WoL Manager $($script:AppVersion)"
$FooterText.Text = "Intune WoL Manager $($script:AppVersion) · © 2026 Rudolf Palaticky"

# ============================== APPLICATION STATE ==============================

$script:Inventory = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
$script:Worker = $null
$script:WorkerHandle = $null
$script:WorkerKind = $null
$script:WorkerTimer = [Windows.Threading.DispatcherTimer]::new()
$script:WorkerTimer.Interval = [TimeSpan]::FromMilliseconds(400)

# Local IPv4 adapters, best first. Uses .NET, so it needs no NetTCPIP cmdlets.
# Order: with a default gateway, physical before VPN/virtual, wired before Wi-Fi, then by name.
function Get-LocalAdapters {
    $virtual = 'VPN|Virtual|Hyper-V|VMware|VirtualBox|TAP-|Wintun|WireGuard|Fortinet|AnyConnect|PANGP'

    $candidates = foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ("$($nic.OperationalStatus)" -ne "Up") { continue }
        if ("$($nic.NetworkInterfaceType)" -in "Loopback","Tunnel","Ppp") { continue }

        $properties = $nic.GetIPProperties()
        $gateway = @($properties.GatewayAddresses | Where-Object {
            "$($_.Address.AddressFamily)" -eq "InterNetwork" -and "$($_.Address)" -ne "0.0.0.0"
        })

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
                Broadcast  = [System.Net.IPAddress]::new($broadcast).ToString()
                Address    = "$($unicast.Address)"
                Mask       = "$($unicast.IPv4Mask)"
                Adapter    = $nic.Name
                HasGateway = $gateway.Count -gt 0
                IsVirtual  = "$($nic.Name) $($nic.Description)" -match $virtual
                IsWired    = "$($nic.NetworkInterfaceType)" -like "*Ethernet*"
            }
        }
    }

    return @($candidates | Sort-Object @{Expression = { -not $_.HasGateway }}, @{Expression = { $_.IsVirtual }},
        @{Expression = { -not $_.IsWired }}, Adapter, Address)
}

# Automatic choice: the best adapter that has a default gateway.
function Get-LocalBroadcastInfo {
    $best = @(Get-LocalAdapters) | Where-Object { $_.HasGateway } | Select-Object -First 1
    if (-not $best) {
        throw "No active IPv4 adapter with a default gateway was found. Connect to a network and try again."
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

$script:MethodNames = "SendSubnetBroadcast","SendLimitedBroadcast","SendUnicastWired","SendPort9","SendPort7","SendPort0","SendPortCustom"
$script:CheckNames = "CheckPing","CheckWinRM","CheckRDP"
$script:ColumnNames = "ShowPrimaryUser","ShowLastUser","ShowLastLogon","ShowEthernetMAC","ShowWiredIP","ShowModel","ShowOS","ShowOSVersion","ShowLastCheckIn","ShowManagedBy"
$script:ColumnDefaults = @{}
foreach ($name in $script:ColumnNames) { $script:ColumnDefaults[$name] = $script:Config[$name] }
# subject of the certificates this app generates
$script:MethodDefaults = @{}
foreach ($name in $script:MethodNames) { $script:MethodDefaults[$name] = $script:Config[$name] }
$script:CheckDefaults = @{}
foreach ($name in $script:CheckNames) { $script:CheckDefaults[$name] = $script:Config[$name] }
$script:InventoryDefaults = @{ DevicesPerBatch = $script:Config.DevicesPerBatch; WindowsOnly = $script:Config.WindowsOnly; TestOnStartup = $script:Config.TestOnStartup; RefreshOnStartup = $script:Config.RefreshOnStartup; IncludeDefender = $script:Config.IncludeDefender }

function Test-UdpPort {
    param([string]$Text)
    $port = 0
    return [int]::TryParse($Text, [ref]$port) -and $port -ge 1 -and $port -le 65535
}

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
        if ($saved.DevicesPerBatch -as [int]) {
            $script:Config.DevicesPerBatch = [Math]::Min(10, [Math]::Max(1, [int]$saved.DevicesPerBatch))
        }
        if ($saved.SecureOn -and (Test-SecureOn $saved.SecureOn)) { $script:Config.SecureOn = [string]$saved.SecureOn }
        if (Test-UdpPort "$($saved.CustomPort)") { $script:Config.CustomPort = "$($saved.CustomPort)" }
        foreach ($name in @($script:MethodNames) + @($script:CheckNames) + @($script:ColumnNames)) {
            if ($saved.$name -is [bool]) { $script:Config[$name] = $saved.$name }
        }
        # earlier versions had a single unicast switch
        if ($saved.SendUnicast -eq $true) { $script:Config.SendUnicastWired = $true }
        # earlier versions could have only a Wi-Fi destination enabled, which no longer exists
        if (-not ($script:Config.SendSubnetBroadcast -or $script:Config.SendLimitedBroadcast -or $script:Config.SendUnicastWired)) {
            $script:Config.SendSubnetBroadcast = $true
        }
        if ($saved.WindowsOnly -is [bool]) { $script:Config.WindowsOnly = $saved.WindowsOnly }
        if ($saved.IncludeDefender -is [bool]) { $script:Config.IncludeDefender = $saved.IncludeDefender }
        if ($saved.TestOnStartup -is [bool]) { $script:Config.TestOnStartup = $saved.TestOnStartup }
        if ($saved.RefreshOnStartup -is [bool]) { $script:Config.RefreshOnStartup = $saved.RefreshOnStartup }
        if ($saved.LogHeight -as [int]) { $script:LogHeight = [Math]::Min(600, [Math]::Max(70, [int]$saved.LogHeight)) }
        $script:SettingsLoadMessage = "Saved settings loaded."
    }
    catch {
        $script:SettingsLoadFailed = $true
        $script:SettingsLoadMessage = "Could not read $($script:SettingsPath): $($_.Exception.Message)"
    }
}

function Write-SettingsFile {
    param([Parameter(Mandatory)]$data)

    New-Item -ItemType Directory -Path (Split-Path $script:SettingsPath -Parent) -Force | Out-Null
    $temp = "$($script:SettingsPath).tmp"
    $data | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding utf8
    Move-Item -LiteralPath $temp -Destination $script:SettingsPath -Force
}

# Writes the given values into the settings file and keeps everything else that was saved.
function Update-SettingsFile {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $data = [ordered]@{}
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $saved = Get-Content -LiteralPath $script:SettingsPath -Raw | ConvertFrom-Json
            foreach ($property in $saved.PSObject.Properties) { $data[$property.Name] = $property.Value }
        }
        catch {}    # an unreadable file is replaced
    }
    # names used by earlier versions
    if ($data["SendUnicast"] -eq $true) { $data["SendUnicastWired"] = $true }
    foreach ($key in "SendUnicast","AdapterId","AdapterName") { $data.Remove($key) }
    foreach ($key in $Values.Keys) { $data[$key] = $Values[$key] }
    Write-SettingsFile $data
}

function Save-ConnectionSettings {
    param([Parameter(Mandatory)]$Settings)

    foreach ($key in "TenantId","ClientId","CertificateThumbprint") { $script:SavedConnection[$key] = $Settings[$key] }
    Update-SettingsFile $script:SavedConnection
}

# Each category is saved as soon as it changes. Only the connection values wait for Authenticate.
$script:Categories = "Inventory","WoL","Check"

function Get-CategoryState {
    param([string]$Category)

    $values = switch ($Category) {
        "Inventory" { $BatchBox.Text.Trim(); [bool]$SettingsWindowsOnly.IsChecked; [bool]$TestOnStartupBox.IsChecked; [bool]$RefreshOnStartupBox.IsChecked; [bool]$IncludeDefenderBox.IsChecked }
        "WoL"       { $SecureOnBox.Text.Trim(); $CustomPortBox.Text.Trim(); foreach ($name in $script:MethodNames) { [bool](Get-Variable $name -ValueOnly).IsChecked } }
        "Check"     { foreach ($name in @($script:CheckNames) + @($script:ColumnNames)) { [bool](Get-Variable $name -ValueOnly).IsChecked } }
    }
    return $values -join "|"
}

function Get-ConnectionState {
    return @($TenantBox.Text.Trim(), $ClientBox.Text.Trim(), $ThumbBox.Text.Trim()) -join "|"
}

function Update-PendingState {
    $pending = (Get-ConnectionState) -ne $script:AppliedConnection
    # one button: Authenticate for new values, Test connection once the applied ones are complete
    $applied = @($script:AppliedConnection -split '\|' | Where-Object { $_ -and $_ -notlike "YOUR-*" }).Count -eq 3
    $test = $applied -and -not $pending
    $AuthenticateButton.Content = if ($test) { "Test connection" } else { "Authenticate" }
    $AuthenticateButton.ToolTip = if ($test) { "Test the connection with the saved values" } else { "Test the changed connection values, and save them if the connection works" }
    $AuthenticateButton.IsEnabled = ($test -or $pending) -and -not $script:Worker
    $SettingsDot.Visibility = if ($pending) { "Visible" } else { "Collapsed" }
}

# [ordered] dictionaries have no Clone() method
function Copy-Config {
    $copy = [ordered]@{}
    foreach ($key in $script:Config.Keys) { $copy[$key] = $script:Config[$key] }
    # the workers run separately and get the Defender functions as text
    $copy.DefenderHelpers = "$($script:DefenderHelpers)"
    return $copy
}

# Shows the Ping, WinRM and RDP columns and the Check button only for the enabled tests.
$script:CheckKinds = @()
# Wake and Check need ticked devices: greyed out without any. The toolbar shows how many are ticked.
function Update-ActionButtons {
    $count = @($script:Inventory | Where-Object { $_.Selected }).Count
    $ready = $count -gt 0 -and -not $script:Worker
    $SelectedCountText.Text = "· $count selected"
    $WakeSelectedButton.IsEnabled = $ready
    $WakeSelectedButton.ToolTip = if ($count) { "Wake the ticked devices" } else { "Tick at least one device first" }
    $CheckButton.IsEnabled = $ready
    $CheckButton.ToolTip = if ($count) { "Check the ticked devices: $($script:CheckKinds -join ', ')" } else { "Tick at least one device first" }
}

function Update-CheckColumns {
    $kinds = @(foreach ($kind in "Ping","WinRM","RDP") { if ($script:Config["Check$kind"]) { $kind } })
    foreach ($column in $DeviceGrid.Columns) {
        if ($column.Header -is [string] -and $column.Header -in "Ping","WinRM","RDP") {
            $column.Visibility = if ($column.Header -in $kinds) { "Visible" } else { "Collapsed" }
        }
    }
    $CheckButton.Visibility = if ($kinds.Count -gt 0) { "Visible" } else { "Collapsed" }
    $script:CheckKinds = $kinds
    Update-ActionButtons
}

# Shows or hides the data columns as chosen in Settings.
function Update-DataColumns {
    foreach ($column in $DeviceGrid.Columns) {
        if ($column -isnot [System.Windows.Controls.DataGridTextColumn]) { continue }
        # the setting is named after the header: "Last check-in" is ShowLastCheckIn
        $key = "Show" + ([string]$column.Header -replace '[^A-Za-z]','')
        if ($script:Config.Contains($key)) {
            $column.Visibility = if ($script:Config[$key]) { "Visible" } else { "Collapsed" }
        }
    }
}

function Set-ConnectionStatus {
    param([string]$Text, [string]$Color)
    $ConnectionText.Text = $Text
    $ConnectionDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
}

# Populate settings. The broadcast address is not a setting: it is calculated from the
# best network adapter before every wake. Here it is only detected for the log.
$script:DetectionMessage = $null
try {
    $detected = Get-LocalBroadcastInfo
    $script:DetectionMessage = "Detected $($detected.Address) / $($detected.Mask) on '$($detected.Adapter)'; broadcast $($detected.Broadcast)."
}
catch {
    $script:DetectionMessage = "Broadcast detection failed: $($_.Exception.Message)"
}

$TenantBox.Text = $Config.TenantId
$ClientBox.Text = $Config.ClientId
$ThumbBox.Text = $Config.CertificateThumbprint
$BatchBox.Text = [string]$Config.DevicesPerBatch
$SecureOnBox.Text = [string]$Config.SecureOn
$CustomPortBox.Text = [string]$Config.CustomPort
foreach ($name in @($script:MethodNames) + @($script:CheckNames) + @($script:ColumnNames)) { (Get-Variable $name -ValueOnly).IsChecked = $Config[$name] }
$SettingsWindowsOnly.IsChecked = $Config.WindowsOnly
$IncludeDefenderBox.IsChecked = $Config.IncludeDefender
$TestOnStartupBox.IsChecked = $Config.TestOnStartup
$RefreshOnStartupBox.IsChecked = $Config.RefreshOnStartup
Update-CheckColumns
Update-DataColumns
$LogRow.Height = [System.Windows.GridLength]::new($script:LogHeight)

# what the Settings tab showed when it was last applied (or loaded)
$script:AppliedState = @{}
foreach ($category in $script:Categories) { $script:AppliedState[$category] = Get-CategoryState $category }
$script:AppliedConnection = Get-ConnectionState
Update-PendingState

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
    if ($Busy) { $WakeSelectedButton.IsEnabled = $false; $CheckButton.IsEnabled = $false } else { Update-ActionButtons }
    foreach ($control in $ResetInventoryButton, $ResetMethodsButton, $ResetChecksButton, $CheckPing, $CheckWinRM, $CheckRDP) { $control.IsEnabled = -not $Busy }
    if ($Busy) { $AuthenticateButton.IsEnabled = $false } else { Update-PendingState }
    $BusyProgress.Visibility = if ($Busy) { "Visible" } else { "Collapsed" }
    $BusyProgress.IsIndeterminate = $Busy
    # one Cancel button for every operation
    $CancelButton.IsEnabled = $Busy
    if ($Message) { $StatusText.Text = $Message }
}

function Update-DeviceCount {
    $DeviceCountText.Text = "$($script:Inventory.Count) devices"
}

# ---- Asynchronous search ----
# Typing never waits for the search. The search starts shortly after the last key press and the
# matching runs on a background runspace; only showing the result happens on the UI thread.
# A result for text that has changed in the meantime is discarded and the search runs again.

$script:SearchColumns = "DeviceName","PrimaryUser","LastUser","LastLogon","EthernetMAC","WiredIP","Model","OperatingSystem","OSVersion","LastCheckIn","ManagedBy"
$script:SearchTexts = [string[]]::new(0)     # one line of text per device, all data columns
$script:SearchMacs = [string[]]::new(0)      # MAC without separators
$script:SearchVersion = 0                    # changes whenever the inventory changes
$script:SearchHits = $null                   # row numbers that match; $null = no filter
$script:SearchJob = $null
$script:SearchAgain = $false
$script:SearchRunspace = [runspacefactory]::CreateRunspace()
$script:SearchRunspace.Open()
$script:SearchDelay = [Windows.Threading.DispatcherTimer]::new()
$script:SearchDelay.Interval = [TimeSpan]::FromMilliseconds(250)
$script:SearchPoll = [Windows.Threading.DispatcherTimer]::new()
$script:SearchPoll.Interval = [TimeSpan]::FromMilliseconds(40)

$script:SearchCode = {
    param([string[]]$texts, [string[]]$macs, [string]$term, [string]$hex)
    $hits = [System.Collections.Generic.List[int]]::new()
    $ignoreCase = [StringComparison]::OrdinalIgnoreCase
    for ($i = 0; $i -lt $texts.Length; $i++) {
        # plain text match (no wildcards) against every data column
        if ($texts[$i].IndexOf($term, $ignoreCase) -ge 0) { $hits.Add($i) }
        # also accept a MAC typed without separators or as AA:BB:CC
        elseif ($hex -and $macs[$i].IndexOf($hex, $ignoreCase) -ge 0) { $hits.Add($i) }
    }
    return ,$hits.ToArray()
}

$script:RowDefaults = [ordered]@{
    RowId = 0
    PingState = ""; PingInfo = "Not checked"; WinRMState = ""; WinRMInfo = "Not checked"; RDPState = ""; RDPInfo = "Not checked"
}

# Call after the inventory changes: numbers the rows and rebuilds the text that is searched.
function Update-SearchIndex {
    $count = $script:Inventory.Count
    $texts = [string[]]::new($count)
    $macs = [string[]]::new($count)
    $row = 0
    foreach ($item in $script:Inventory) {
        $texts[$row] = @(foreach ($name in $script:SearchColumns) { "$($item.$name)" }) -join "`n"
        $macs[$row] = "$($item.EthernetMAC)" -replace '-',''
        # RowId, and reachability, which is not kept between inventories
        $properties = $item.PSObject.Properties
        foreach ($name in $script:RowDefaults.Keys) {
            $value = if ($name -eq "RowId") { $row } else { $script:RowDefaults[$name] }
            if ($properties[$name]) { $item.$name = $value }
            else { $properties.Add([System.Management.Automation.PSNoteProperty]::new($name, $value)) }
        }
        $row++
    }
    $script:SearchTexts = $texts
    $script:SearchMacs = $macs
    $script:SearchVersion++
    # row numbers of an earlier inventory mean nothing now
    $script:SearchHits = $null
    Start-Search
}

function Start-Search {
    $script:SearchDelay.Stop()
    # one search at a time; the running one restarts when it finishes
    if ($script:SearchJob) { $script:SearchAgain = $true; return }

    $term = $SearchBox.Text.Trim()
    if (-not $term) {
        $script:SearchHits = $null
        Show-SearchResult
        return
    }
    $hex = $term -replace '[:\-\s]',''
    if ($hex -notmatch '^[0-9A-Fa-f]{2,12}$') { $hex = "" }

    $search = [powershell]::Create()
    $search.Runspace = $script:SearchRunspace
    [void]$search.AddScript($script:SearchCode.ToString())
    [void]$search.AddArgument($script:SearchTexts)
    [void]$search.AddArgument($script:SearchMacs)
    [void]$search.AddArgument($term)
    [void]$search.AddArgument($hex)
    $script:SearchJob = @{ Shell = $search; Handle = $search.BeginInvoke(); Term = $term; Version = $script:SearchVersion }
    $script:SearchPoll.Start()
}

function Show-SearchResult {
    $view = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:Inventory)
    $hits = $script:SearchHits
    if ($null -eq $hits) {
        $view.Filter = $null
    }
    else {
        $view.Filter = {
            param($item)
            return $hits.Contains([int]$item.RowId)
        }.GetNewClosure()
    }
    $view.Refresh()
    Update-SelectAllBox
}

$script:SearchDelay.Add_Tick({ Start-Search })

$script:SearchPoll.Add_Tick({
    $job = $script:SearchJob
    if (-not $job) { $script:SearchPoll.Stop(); return }
    if (-not $job.Handle.IsCompleted) { return }

    $script:SearchPoll.Stop()
    $script:SearchJob = $null
    $rows = $null
    try {
        $output = @($job.Shell.EndInvoke($job.Handle))
        if ($output.Count -gt 0) { $rows = [int[]]@($output[0]) } else { $rows = [int[]]::new(0) }
    }
    catch {
        Add-Log "Search failed: $($_.Exception.Message)" "WARN"
    }
    finally {
        $job.Shell.Dispose()
    }

    # the text or the inventory changed while searching: search again
    if ($script:SearchAgain -or $job.Term -cne $SearchBox.Text.Trim() -or $job.Version -ne $script:SearchVersion) {
        $script:SearchAgain = $false
        Start-Search
        return
    }
    if ($null -eq $rows) { return }
    $hits = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($row in $rows) { [void]$hits.Add($row) }
    $script:SearchHits = $hits
    Show-SearchResult
})

# Header checkbox: ticked when every row shown is ticked, a dash when only some devices are.
function Update-SelectAllBox {
    $shown = 0
    $ticked = 0
    foreach ($item in $DeviceGrid.Items) {
        $shown++
        if ($item.Selected) { $ticked++ }
    }
    $state = $false
    if ($shown -gt 0 -and $ticked -eq $shown) { $state = $true }
    elseif ($ticked -gt 0) { $state = $null }
    else {
        # ticked devices hidden by the search filter still count
        foreach ($item in $script:Inventory) { if ($item.Selected) { $state = $null; break } }
    }
    $SelectAllBox.IsChecked = $state
    Update-ActionButtons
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

# Text columns shrink with the window in proportion to their text and never grow wider than
# their longest text. The empty last column takes up whatever width is left.

function Measure-CellText {
    param([string]$Text, [string]$Font = "Segoe UI", [System.Windows.FontWeight]$Weight = [System.Windows.FontWeights]::Normal)
    $typeface = [System.Windows.Media.Typeface]::new([System.Windows.Media.FontFamily]::new($Font),
        [System.Windows.FontStyles]::Normal, $Weight, [System.Windows.FontStretches]::Normal)
    return [System.Windows.Media.FormattedText]::new($Text, [cultureinfo]::CurrentCulture,
        [System.Windows.FlowDirection]::LeftToRight, $typeface, $DeviceGrid.FontSize,
        [System.Windows.Media.Brushes]::Black, 1.0).WidthIncludingTrailingWhitespace
}

function Update-ColumnWidths {
    foreach ($column in $DeviceGrid.Columns) {
        # the tick box and the Ping, WinRM and RDP columns have a fixed width; the last column is the filler
        if ($column -isnot [System.Windows.Controls.DataGridTextColumn]) { continue }
        $name = $column.Binding.Path.Path

        # header needs extra room for the sort arrow
        $width = (Measure-CellText ([string]$column.Header) -Weight ([System.Windows.FontWeights]::SemiBold)) + 36
        $font = if ($name -match 'MAC$|IP$') { "Consolas" } else { "Segoe UI" }
        $weight = if ($name -eq "DeviceName") { [System.Windows.FontWeights]::SemiBold } else { [System.Windows.FontWeights]::Normal }
        # measuring every value is slow with a large inventory; the widest text is among the longest ones
        $unique = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($item in $script:Inventory) { [void]$unique.Add([string]$item.$name) }
        $values = @($unique | Sort-Object Length -Descending | Select-Object -First 25)
        foreach ($value in $values) {
            $width = [Math]::Max($width, (Measure-CellText $value -Font $font -Weight $weight) + 22)
        }
        $width = [Math]::Ceiling($width)
        $column.MinWidth = [Math]::Min($width, 90)
        $column.Width = [System.Windows.Controls.DataGridLength]::new(
            $width, [System.Windows.Controls.DataGridLengthUnitType]::Star)
        $column.MaxWidth = $width
    }
}

# Only the text columns hold data worth copying. The tick box column and the Ping, WinRM and RDP
# dot columns are never copied, and Copy is unavailable when nothing else is selected.
function Test-CopyableSelection {
    foreach ($cell in $DeviceGrid.SelectedCells) {
        if ($cell.Column -is [System.Windows.Controls.DataGridTextColumn]) { return $true }
    }
    return $false
}

# Copies the selected cells as tab-separated text (pastes into Excel as columns).
function Copy-GridCells {
    param([switch]$WithHeaders)

    if (-not (Test-CopyableSelection)) { return }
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
    return @(foreach ($item in $script:Inventory) { if ($item.Selected -and $item.EthernetMAC) { $item } })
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
            Devices  = @($script:Inventory | Select-Object * -ExcludeProperty Selected, RowId, PingState, PingInfo, WinRMState, WinRMInfo, RDPState, RDPInfo, WiFiMAC, WirelessIP)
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

        # filled into a list that is not shown yet, then handed to the table in one step
        $loaded = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
        foreach ($item in @($cache.Devices)) {
            if (-not $item -or -not $item.EthernetMAC) { continue }
            $properties = $item.PSObject.Properties
            # a column missing from an older cache is shown empty
            foreach ($name in $script:SearchColumns) {
                if (-not $properties[$name]) { $properties.Add([System.Management.Automation.PSNoteProperty]::new($name, "")) }
            }
            if ($properties["Selected"]) { $item.Selected = $false }
            else { $properties.Add([System.Management.Automation.PSNoteProperty]::new("Selected", $false)) }
            # inventories saved by earlier versions hold MAC addresses without dashes
            $item.EthernetMAC = Format-MacAddress "$($item.EthernetMAC)"
            $item.PrimaryUser = "$($item.PrimaryUser)" -replace '[^;<>]*<([^<>]*)>', '$1'
            $loaded.Add($item)
        }
        $script:Inventory = $loaded
        $DeviceGrid.ItemsSource = $script:Inventory
        Update-DeviceCount
        Update-SearchIndex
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

    $script:CancelRequested = $false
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

    # reachability results are shown while the check is still running
    if ($script:WorkerKind -eq "Check") { Receive-CheckResults }

    if (-not $script:WorkerHandle -or -not $script:WorkerHandle.IsCompleted) {
        return
    }

    $script:WorkerTimer.Stop()
    $verified = $false
    $status = "Ready"

    try {
        $output = @($script:Worker.EndInvoke($script:WorkerHandle))
        # a stopped inventory or connection test must not be treated as a result
        if ($script:CancelRequested -and $script:WorkerKind -in "Inventory","ConnectionTest") { throw "Cancelled." }
        $errors = @($script:Worker.Streams.Error)

        foreach ($warning in $script:Worker.Streams.Warning) { Add-Log $warning.Message "WARN" }

        if ($errors.Count -gt 0) {
            foreach ($err in $errors) { Add-Log $err.ToString() "ERROR" }
        }

        if ($script:WorkerKind -eq "Inventory") {
            $sort = @($DeviceGrid.Items.SortDescriptions)
            # The new inventory is filled into a list that is not shown yet and then handed to the
            # table in one step, so the table is built once instead of once per device.
            $loaded = [System.Collections.ObjectModel.ObservableCollection[object]]::new()
            foreach ($item in $output) {
                if ($item -and $item.PSObject.Properties["DeviceName"]) {
                    $item | Add-Member -NotePropertyName Selected -NotePropertyValue $false -Force
                    $loaded.Add($item)
                }
            }
            $script:Inventory = $loaded
            $DeviceGrid.ItemsSource = $script:Inventory
            Update-DeviceCount
            Update-SearchIndex
            Set-GridSort $sort
            Update-ColumnWidths
            Add-Log "Inventory loaded: $($script:Inventory.Count) devices." "SUCCESS"
            if ($script:Inventory.Count -gt 0) { Save-InventoryCache }
            # a successful refresh proves the connection; a result of the connection test is kept
            if ($ConnectionText.Text -notin "Connected","Connected, primary user unavailable") {
                Set-ConnectionStatus "Connected" "#34D399"
            }
        }
        elseif ($script:WorkerKind -eq "Wake") {
            $processed = 0
            foreach ($item in $output) {
                if ($item -and $item.PSObject.Properties["PacketStatus"]) {
                    $processed++
                    Add-Log "$($item.DeviceName): $($item.PacketStatus) $($item.ErrorMessage)"
                }
            }
            if ($processed -lt $script:WakeTotal) {
                Add-Log "Wake cancelled: $processed of $($script:WakeTotal) devices processed." "WARN"
            }
            else { Add-Log "Wake finished: $processed devices processed." "SUCCESS" }
        }

        elseif ($script:WorkerKind -eq "Check") {
            Receive-CheckResults
            $reachable = @($script:CheckKinds | ForEach-Object { "$_ $($script:CheckCounts[$_])" }) -join ", "
            $summary = "Check: $($script:CheckDone) of $($script:CheckTotal) devices checked. Reachable: $reachable."
            if ($script:CheckDone -lt $script:CheckTotal) {
                Add-Log "$summary Cancelled before $($script:CheckTotal - $script:CheckDone) devices were checked." "WARN"
            }
            else { Add-Log $summary "SUCCESS" }
        }
        elseif ($script:WorkerKind -eq "ConnectionTest") {
            $test = $output | Where-Object { $_ -and $_.PSObject.Properties["Success"] } | Select-Object -Last 1
            if ($test -and $test.Success) {
                $verified = $true
                Set-ConnectionStatus "Connected" "#34D399"
                Add-Log "Connection to Entra ID and Intune verified." "SUCCESS"
                if ($test.Warning) {
                    Set-ConnectionStatus "Connected, primary user unavailable" "#FBBF24"
                    Add-Log $test.Warning "WARN"
                }
                if ($test.DefenderWarning) { Add-Log $test.DefenderWarning "WARN" }
                if ($script:TestMode -eq "Manual") {
                    $text = "Connection successful."
                    if ($test.Warning) { $text += "`n`n$($test.Warning)" }
                    if ($test.DefenderWarning) { $text += "`n`n$($test.DefenderWarning)" }
                    if ((Get-ConnectionState) -ne $script:AppliedConnection) { $text += "`n`nThe connection values are not saved yet. Click Authenticate to save them." }
                    [System.Windows.MessageBox]::Show($text,"Connection test") | Out-Null
                }
                elseif ($script:TestMode -eq "Authenticate") {
                    try {
                        # only verified values are used for the inventory
                        foreach ($key in "TenantId","ClientId","CertificateThumbprint") { $script:Config[$key] = $test.Settings[$key] }
                        Save-ConnectionSettings $test.Settings
                        $script:AppliedConnection = @($test.Settings.TenantId, $test.Settings.ClientId, $test.Settings.CertificateThumbprint) -join "|"
                        Update-PendingState
                        Add-Log "Connection settings saved to $($script:SettingsPath)"
                        $text = "Connection successful. Settings saved."
                        if ($test.Warning) { $text += "`n`n$($test.Warning)" }
                        if ($test.DefenderWarning) { $text += "`n`n$($test.DefenderWarning)" }
                        [System.Windows.MessageBox]::Show($text,"Authentication") | Out-Null
                    }
                    catch {
                        Add-Log "Saving settings failed: $($_.Exception.Message)" "ERROR"
                        [System.Windows.MessageBox]::Show("Connection successful, but saving failed:`n$($_.Exception.Message)","Authentication") | Out-Null
                    }
                }
            }
            else {
                $reason = if ($test) { $test.Message } else { "The connection test returned no result." }
                Set-ConnectionStatus "Connection failed" "#F87171"
                Add-Log "Connection test failed: $reason" "ERROR"
                if ($script:TestMode -eq "Authenticate") {
                    [System.Windows.MessageBox]::Show("Connection failed. Connection settings were not saved.`n`n$reason","Authentication") | Out-Null
                }
                elseif ($script:TestMode -eq "Manual") {
                    [System.Windows.MessageBox]::Show("Connection failed.`n`n$reason","Connection test") | Out-Null
                }
            }
            $script:TestMode = "Silent"
        }
    }
    catch {
        if ($script:CancelRequested) {
            Add-Log "$($script:WorkerKind) cancelled." "WARN"
            if ($script:WorkerKind -eq "Inventory" -and $ConnectionText.Text -eq "Connecting...") {
                Set-ConnectionStatus "Refresh inventory to connect" "#9CA3AF"
            }
            if ($script:WorkerKind -eq "ConnectionTest") {
                Set-ConnectionStatus "Not verified" "#FBBF24"
                $script:TestMode = "Silent"
            }
        }
        else {
            Add-Log "Worker failed: $($_.Exception.Message)" "ERROR"
            $status = "Operation failed"
            if ($script:WorkerKind -eq "Inventory") { Set-ConnectionStatus "Not verified" "#FBBF24" }
            if ($script:WorkerKind -eq "ConnectionTest") {
                Set-ConnectionStatus "Not verified" "#FBBF24"
                $script:TestMode = "Silent"
            }
        }
    }
    finally {
        $startRefresh = $script:RefreshAfterTest -and $script:WorkerKind -eq "ConnectionTest"
        if ($script:Worker) { $script:Worker.Dispose() }
        $script:Worker = $null
        $script:WorkerHandle = $null
        $script:WorkerKind = $null
        $script:CancelRequested = $false
        Set-Busy $false $status
        if ($startRefresh) {
            $script:RefreshAfterTest = $false
            if ($verified) { Start-Worker -Kind "Inventory" -Code $script:InventoryWorkerCode -Arguments @(Copy-Config) }
        }
    }
})

# ============================== DEFENDER API ==============================

# Used by the inventory and connection test workers. Defender for Business has no advanced hunting,
# so the machines API is used. It is not part of Microsoft Graph and needs its own token.
$script:DefenderHelpers = {
    function ConvertTo-Base64Url {
        param([byte[]]$Bytes)
        return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
    }

    # App-only sign-in with the same certificate as Graph (signed client assertion)
    function Get-DefenderToken {
        param($cfg)
        $cert = $null
        foreach ($store in "CurrentUser","LocalMachine") {
            $cert = Get-Item -LiteralPath "Cert:\$store\My\$($cfg.CertificateThumbprint)" -ErrorAction SilentlyContinue
            if ($cert) { break }
        }
        if (-not $cert) { throw "Certificate not found in CurrentUser\My or LocalMachine\My." }

        $tokenUri = "https://login.microsoftonline.com/$($cfg.TenantId)/oauth2/v2.0/token"
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $header = @{ alg = "RS256"; typ = "JWT"; x5t = (ConvertTo-Base64Url $cert.GetCertHash()) }
        $claims = @{ aud = $tokenUri; iss = $cfg.ClientId; sub = $cfg.ClientId; jti = [guid]::NewGuid().ToString(); nbf = $now; exp = $now + 600 }
        $unsigned = @(foreach ($part in $header, $claims) {
            ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes(($part | ConvertTo-Json -Compress)))
        }) -join "."
        $key = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
        $signature = $key.SignData([Text.Encoding]::UTF8.GetBytes($unsigned),
            [System.Security.Cryptography.HashAlgorithmName]::SHA256,
            [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)

        $response = Invoke-RestMethod -Method POST -Uri $tokenUri -Body @{
            client_id             = $cfg.ClientId
            scope                 = "https://api.securitycenter.microsoft.com/.default"
            grant_type            = "client_credentials"
            client_assertion_type = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
            client_assertion      = "$unsigned.$(ConvertTo-Base64Url $signature)"
        }
        return $response.access_token
    }

    function Invoke-DefenderRequest {
        param([string]$Token, [string]$Uri)
        for ($attempt = 1; ; $attempt++) {
            try {
                return Invoke-RestMethod -Method GET -Uri $Uri -Headers @{ Authorization = "Bearer $Token" }
            }
            catch {
                # throttled (100 calls a minute): wait and try again
                if ([int]$_.Exception.Response.StatusCode -ne 429 -or $attempt -ge 4) { throw }
                Start-Sleep -Seconds 30
            }
        }
    }

    # the reason for a rejected request is in the response body, not in the exception message
    function Get-ErrorReason {
        param($Record)
        $text = "$($Record.ErrorDetails.Message)"
        if ($text -match '"(?:message|error_description)"\s*:\s*"((?:\\.|[^"\\])*)"') { $text = $Matches[1] }
        return "$($Record.Exception.Message) $text"
    }
}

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
        $uri = "https://graph.microsoft.com/beta/deviceManagement/managedDevices?`$select=id,managementAgent,deviceName,operatingSystem,userPrincipalName,userDisplayName,model,osVersion,lastSyncDateTime,azureADDeviceId"
        $devices = @(Get-AllPages $uri)
        if (-not $cfg.IncludeDefender) {
            $devices = @($devices | Where-Object { $_.managementAgent -ne "msSense" })
        }
        if ($cfg.WindowsOnly) {
            $devices = @($devices | Where-Object { $_.operatingSystem -like "Windows*" })
        }

        # Defender for Endpoint machines API. A failure here leaves the Intune inventory intact.
        $defender = @()
        if ($cfg.IncludeDefender) {
            . ([scriptblock]::Create($cfg.DefenderHelpers))
            try {
                $token = Get-DefenderToken $cfg
                $machines = [System.Collections.Generic.List[object]]::new()
                $uri = "https://api.security.microsoft.com/api/machines"
                do {
                    $page = Invoke-DefenderRequest -Token $token -Uri $uri
                    foreach ($machine in $page.value) { $machines.Add($machine) }
                    $uri = $page.'@odata.nextLink'
                } while ($uri)

                $defender = @(foreach ($machine in $machines) {
                    if ($machine.onboardingStatus -ne "Onboarded" -or $machine.mergedIntoMachineId -or $machine.isExcluded) { continue }
                    if ($cfg.WindowsOnly -and [string]$machine.osPlatform -notlike "Windows*") { continue }
                    if (-not $machine.lastSeen -or ([datetime]$machine.lastSeen) -lt (Get-Date).AddDays(-30)) { continue }

                    # one entry per Ethernet MAC, with its IPv4 addresses
                    $adapters = @(@($machine.ipAddresses) | Where-Object { $_.type -like "Ethernet*" -and $_.macAddress } |
                        Group-Object { ($_.macAddress -replace '[^0-9A-Fa-f]','').ToUpperInvariant() } |
                        Where-Object {
                            # not empty, and not a known VMware, Fortinet or AnyConnect virtual adapter
                            $_.Name.Length -eq 12 -and $_.Name -notin '000000000000','FFFFFFFFFFFF' -and
                            $_.Name -notmatch '^(005056C0|00090F|00059A3C78)'
                        } | ForEach-Object {
                            $ips = @($_.Group.ipAddress | Where-Object {
                                $_ -match '^\d{1,3}(\.\d{1,3}){3}$' -and $_ -ne "0.0.0.0" -and $_ -notlike "169.254.*" -and $_ -notlike "127.*"
                            } | Select-Object -Unique)
                            # the API gives no adapter name, so the best candidate is scored
                            $score = 0
                            if ($machine.lastIpAddress -and $machine.lastIpAddress -in $ips) { $score += 4 }
                            if ($ips.Count -gt 0) { $score += 2 }
                            if (@($_.Group | Where-Object { $_.operationalStatus -eq "Up" }).Count) { $score += 1 }
                            # Hyper-V virtual adapter: only if there is nothing else
                            if ($_.Name -like "00155D*") { $score -= 8 }
                            [PSCustomObject]@{ Mac = $_.Name; IPs = $ips; Score = $score }
                        } | Sort-Object Score -Descending)
                    if ($adapters.Count -eq 0) { continue }

                    [PSCustomObject]@{
                        # Defender reports the fully qualified name; Intune uses the short one
                        Name = ([string]$machine.computerDnsName -split '\.')[0].ToUpperInvariant()
                        AadId = [string]$machine.aadDeviceId
                        Mac = $adapters[0].Mac -replace '(..)(?!$)','$1-'
                        IP = $adapters[0].IPs -join ", "
                        Model = ""    # not provided by this API
                        OS = [string]$machine.osPlatform
                        OSVersion = if ($machine.osBuild) { "10.0.$($machine.osBuild)" } else { [string]$machine.version }
                        User = ""     # would need one extra request and permission per device
                        LastSeen = ([datetime]$machine.lastSeen).ToLocalTime().ToString("yyyy-MM-dd HH:mm")
                    }
                }) | Sort-Object LastSeen -Descending
            }
            catch {
                Write-Warning "Defender for Endpoint data could not be read; showing Intune data only. Check that Machine.Read.All (WindowsDefenderATP, Application) has admin consent. $(Get-ErrorReason $_)"
            }
        }

        # Defender records by Entra device ID and by hostname, newest first
        $byAadId = @{}
        $byName = @{}
        foreach ($m in $defender) {
            if ($m.AadId) {
                if (-not $byAadId.ContainsKey($m.AadId)) { $byAadId[$m.AadId] = [System.Collections.Generic.List[object]]::new() }
                $byAadId[$m.AadId].Add($m)
            }
            if (-not $byName.ContainsKey($m.Name)) { $byName[$m.Name] = [System.Collections.Generic.List[object]]::new() }
            $byName[$m.Name].Add($m)
        }

        $all = [System.Collections.Generic.List[object]]::new()
        $failed = 0
        $userErrors = @{}
        $batchSize = [Math]::Min(10, [Math]::Max(1, [int]$cfg.DevicesPerBatch))

        for ($offset = 0; $offset -lt $devices.Count; $offset += $batchSize) {
            $chunk = @($devices[$offset..([Math]::Min($offset + $batchSize, $devices.Count) - 1)])
            $reqs = [System.Collections.Generic.List[object]]::new()
            $map = @{}

            foreach ($d in $chunk) {
                $mid = "m$($d.id)"
                $uid = "u$($d.id)"
                $reqs.Add(@{id=$mid;method="GET";url="/deviceManagement/managedDevices/$($d.id)?`$select=id,ethernetMacAddress,hardwareInformation,usersLoggedOn"})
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
                $retryIds = [System.Collections.Generic.List[string]]::new()
                foreach ($r in $batch.responses) {
                    $responses[$r.id] = $r
                    if ([int]$r.status -in 429,500,502,503,504) {
                        $retryIds.Add($r.id)
                        $retryAfter = 5
                        if ($r.headers.'Retry-After' -and [int]::TryParse([string]$r.headers.'Retry-After', [ref]$retryAfter)) {
                            $retryAfter = [Math]::Max($retryAfter, 5)
                        }
                        else {
                            $retryAfter = 5
                        }
                        $wait = [Math]::Max($wait, $retryAfter)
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
                    if ($meta.kind -eq "user") { $k = "HTTP $($r.status)"; $userErrors[$k] = [int]$userErrors[$k] + 1 }
                }
            }

            foreach ($d in $chunk) {
                # the same device in Defender: by Entra device ID, otherwise by hostname
                $found = $null
                $aadId = [string]$d.azureADDeviceId
                $name = ([string]$d.deviceName).ToUpperInvariant()
                if ($aadId -and $aadId -ne [guid]::Empty.ToString() -and $byAadId.ContainsKey($aadId)) { $found = $byAadId[$aadId] }
                elseif ($byName.ContainsKey($name)) { $found = $byName[$name] }
                $mde = $null
                if ($found) {
                    $mde = $found[0]
                }

                # skip devices whose lookup failed (reported below), except MDE devices known to Defender
                if (-not $macs.ContainsKey($d.id) -and (-not $mde -or $d.managementAgent -ne "msSense")) { $failed++; continue }
                $detail = $macs[$d.id]

                # only devices with a usable Ethernet MAC are listed; standard notation AA-BB-CC-DD-EE-FF
                $hex = ([string]$detail.ethernetMacAddress -replace '[^0-9A-Fa-f]','').ToUpperInvariant()
                $usable = $hex.Length -eq 12 -and $hex -notin '000000000000','FFFFFFFFFFFF'
                if (-not $usable -and -not $mde) { continue }
                # Intune's MAC is preferred; Defender's is used when Intune has none
                $ethernet = if ($usable) { $hex -replace '(..)(?!$)','$1-' } else { $mde.Mac }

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

                # most recent sign-in Intune recorded; the name is looked up after all devices are read
                $last = @($detail.usersLoggedOn) | Where-Object { $_.userId } |
                    Sort-Object { [datetime]$_.lastLogOnDateTime } -Descending | Select-Object -First 1
                $lastLogon = ""
                if ($last.lastLogOnDateTime) {
                    $logon = [datetime]$last.lastLogOnDateTime
                    if ($logon.Year -gt 2000) { $lastLogon = $logon.ToLocalTime().ToString("yyyy-MM-dd HH:mm") }
                }

                # Defender only fills what Intune left empty
                $model = $d.model
                $osVersion = $d.osVersion
                if ($mde) {
                    if (-not $wired) { $wired = $mde.IP }
                    if (-not $model) { $model = $mde.Model }
                    if (-not $osVersion) { $osVersion = $mde.OSVersion }
                    if (-not $checkIn) { $checkIn = $mde.LastSeen }
                }

                $all.Add([PSCustomObject]@{
                    DeviceName = $d.deviceName
                    PrimaryUser = $primary
                    LastUser = [string]$last.userId
                    LastLogon = $lastLogon
                    EthernetMAC = $ethernet
                    WiredIP = $wired
                    Model = $model
                    OperatingSystem = $d.operatingSystem
                    OSVersion = $osVersion
                    LastCheckIn = $checkIn
                    ManagedBy = switch ([string]$d.managementAgent) {
                        "msSense" { "MDE" }
                        "mdm" { "Intune" }
                        "configurationManagerClientMdm" { "Co-managed" }
                        "configurationManagerClient" { "ConfigMgr" }
                        default { $_ }
                    }
                    IntuneDeviceId = $d.id
                    EnrolledBy = $d.userPrincipalName
                    DefenderUser = if ($mde) { $mde.User } else { "" }
                })
            }
        }

        # user IDs to sign-in names: each user once, up to 20 in a batch request
        $names = @{}
        $pending = @($all | ForEach-Object { $_.LastUser } | Where-Object { $_ } | Select-Object -Unique)
        for ($attempt = 1; $attempt -le 6 -and $pending.Count -gt 0; $attempt++) {
            $retry = [System.Collections.Generic.List[string]]::new()
            $wait = 0
            for ($offset = 0; $offset -lt $pending.Count; $offset += 20) {
                $ids = @($pending[$offset..([Math]::Min($offset + 20, $pending.Count) - 1)])
                $body = @{requests=@($ids | ForEach-Object {
                    @{id=$_;method="GET";url="/users/$($_)?`$select=userPrincipalName"}
                })} | ConvertTo-Json -Depth 5 -Compress
                $batch = Invoke-MgGraphRequest -Method POST -Uri "https://graph.microsoft.com/v1.0/`$batch" `
                    -Body $body -ContentType "application/json"
                foreach ($r in $batch.responses) {
                    if ([int]$r.status -eq 200) { $names[$r.id] = [string]$r.body.userPrincipalName }
                    elseif ([int]$r.status -eq 404) { $names[$r.id] = "Deleted user" }
                    elseif ([int]$r.status -in 429,500,502,503,504) {
                        $retry.Add($r.id)
                        $retryAfter = 5
                        if ($r.headers.'Retry-After' -and [int]::TryParse([string]$r.headers.'Retry-After', [ref]$retryAfter)) {
                            $retryAfter = [Math]::Max($retryAfter, 5)
                        }
                        else {
                            $retryAfter = 5
                        }
                        $wait = [Math]::Max($wait, $retryAfter)
                    }
                }
            }
            $pending = $retry
            if ($pending.Count -gt 0 -and $attempt -lt 6) { Start-Sleep -Seconds $wait }
        }
        $unresolved = 0
        foreach ($item in $all) {
            if (-not $item.LastUser) { continue }
            if ($names.ContainsKey($item.LastUser)) { $item.LastUser = $names[$item.LastUser] }
            else { $item.LastUser = "Unknown"; $unresolved++ }
        }
        # applied after the lookup above, because these are names, not user IDs
        foreach ($item in $all) {
            if (-not $item.LastUser) { $item.LastUser = $item.DefenderUser }
            $item.PSObject.Properties.Remove("DefenderUser")
        }

        if ($unresolved -gt 0) {
            Write-Warning "The last logged-on user's name could not be read for $unresolved devices."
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

        $defenderWarning = ""
        if ($cfg.IncludeDefender) {
            . ([scriptblock]::Create($cfg.DefenderHelpers))
            try {
                $token = Get-DefenderToken $cfg
                Invoke-DefenderRequest -Token $token -Uri "https://api.security.microsoft.com/api/machines?`$top=1" | Out-Null
            }
            catch {
                $defenderWarning = "Defender for Endpoint test failed. Check that Machine.Read.All (WindowsDefenderATP, Application) has admin consent. $(Get-ErrorReason $_)"
            }
        }

        [PSCustomObject]@{ Success = $true; Message = ""; Warning = $warning; DefenderWarning = $defenderWarning; Settings = $cfg }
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
        if ($cfg.SendPortCustom) { [int]$cfg.CustomPort }
    ) | Select-Object -Unique
    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($d in $devices) {
        # after a cancel the remaining devices are not touched
        if ($cancel.Requested) { break }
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

            # Windows chooses the route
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
            # short pause between devices, so a large run does not flood the network
            Start-Sleep -Milliseconds 20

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

# ============================== REACHABILITY CHECKS ==============================

# One check covers the tests enabled on the Settings tab, all running at the same time for every device:
#   Ping:  ICMP echo.
#   WinRM: a TCP connection to port 5985 (HTTP) or 5986 (HTTPS).
#   RDP:   a TCP connection to port 3389.
# The port tests do not sign in. Each device is tried by hostname first, then by the wired
# IP addresses from Intune. Results are put on a queue, so the table is updated while the
# check is still running.
$script:CheckWorkerCode = {
    param($kinds, $devices, $cancel, $queue)

    $timeout = 2000
    $ports = @{ WinRM = @(5985, 5986); RDP = @(3389) }
    $failed = @{
        Ping  = "no reply"
        WinRM = "ports 5985 and 5986 not reachable"
        RDP   = "port 3389 not reachable"
    }

    $entries = @(foreach ($d in $devices) {
        $targets = @(@("$($d.DeviceName)") + @("$($d.WiredIP)" -split ',\s*') | Where-Object { $_ } | Select-Object -Unique)
        $tracks = @(foreach ($kind in $kinds) {
            $candidates = @(foreach ($target in $targets) {
                if ($kind -eq "Ping") { @{ Target = $target; Port = 0 } }
                else { foreach ($port in $ports[$kind]) { @{ Target = $target; Port = $port } } }
            })
            @{ Kind = $kind; Candidates = $candidates; Done = $false; Detail = "" }
        })
        @{ Device = $d; Tracks = $tracks; Tried = "$($targets -join ', ')" }
    })

    # Devices are checked in groups of 40. Within a group every test, address and port is tried
    # at the same time, so a group never takes longer than one timeout. Cancel stops between groups.
    for ($offset = 0; $offset -lt $entries.Count -and -not $cancel.Requested; $offset += 40) {
        $chunk = @($entries[$offset..([Math]::Min($offset + 40, $entries.Count) - 1)])

        $jobs = @(foreach ($entry in $chunk) {
            foreach ($track in $entry.Tracks) {
                foreach ($candidate in $track.Candidates) {
                    $job = @{ Track = $track; Candidate = $candidate; Task = $null; Client = $null }
                    try {
                        if ($track.Kind -eq "Ping") {
                            $job.Client = [System.Net.NetworkInformation.Ping]::new()
                            $job.Task = $job.Client.SendPingAsync([string]$candidate.Target, [int]$timeout)
                        }
                        else {
                            $job.Client = [System.Net.Sockets.TcpClient]::new()
                            $job.Task = $job.Client.ConnectAsync([string]$candidate.Target, [int]$candidate.Port)
                        }
                    }
                    catch {}
                    $job
                }
            }
        })

        $tasks = [System.Threading.Tasks.Task[]]@(foreach ($job in $jobs) { if ($job.Task) { $job.Task } })
        if ($tasks.Count -gt 0) {
            # failed attempts (unknown name, refused connection) end up here; they are read per task below
            try { [void][System.Threading.Tasks.Task]::WaitAll($tasks, $timeout + 500) } catch {}
        }

        # jobs are in order of preference (hostname first), so the first success of a test is the one reported
        foreach ($job in $jobs) {
            try {
                if (-not $job.Track.Done -and $job.Task -and
                    $job.Task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
                    if ($job.Track.Kind -eq "Ping") {
                        $reply = $job.Task.Result
                        if ($reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                            $job.Track.Done = $true
                            $job.Track.Detail = "reply from $($reply.Address) in $($reply.RoundtripTime) ms"
                        }
                    }
                    elseif ($job.Client.Connected) {
                        $job.Track.Done = $true
                        $job.Track.Detail = "port $($job.Candidate.Port) open on $($job.Candidate.Target)"
                    }
                }
            }
            catch {}
            finally {
                if ($job.Client) { try { $job.Client.Dispose() } catch {} }
            }
        }

        foreach ($entry in $chunk) {
            $results = @{}
            foreach ($track in $entry.Tracks) {
                $results[$track.Kind] = if ($track.Done) { @{ Reachable = $true; Detail = $track.Detail } }
                    else { @{ Reachable = $false; Detail = "$($failed[$track.Kind]) (tried $($entry.Tried))" } }
            }
            $queue.Enqueue([PSCustomObject]@{
                RowId = $entry.Device.RowId
                DeviceName = $entry.Device.DeviceName
                Results = $results
                Complete = $true
            })
        }
    }
}

$script:CheckQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
$script:CheckTotal = 0
$script:CheckDone = 0
$script:CheckCounts = @{ Ping = 0; WinRM = 0; RDP = 0 }
$script:CancelRequested = $false
$script:WakeTotal = 0

# Shows the results that have arrived so far as dots in the Ping, WinRM and RDP columns.
function Receive-CheckResults {
    $time = Get-Date -Format "HH:mm"
    $changed = $false
    $result = $null
    while ($script:CheckQueue.TryDequeue([ref]$result)) {
        $row = [int]$result.RowId
        if ($row -lt 0 -or $row -ge $script:Inventory.Count) { continue }
        $item = $script:Inventory[$row]
        $parts = @()
        foreach ($kind in "Ping","WinRM","RDP") {
            $test = $result.Results[$kind]
            if (-not $test) { continue }
            $state = if ($test.Reachable) { "Yes" } else { "No" }
            $item."${kind}State" = $state
            $item."${kind}Info" = "$kind at ${time}: $($test.Detail)"
            if ($test.Reachable) { $script:CheckCounts[$kind]++ }
            $parts += "$kind $($state.ToLowerInvariant())"
        }
        if ($result.Complete) { $script:CheckDone++ }
        Add-Log "$($result.DeviceName): $($parts -join ', ')"
        $changed = $true
    }
    if ($changed) {
        $DeviceGrid.Items.Refresh()
        $StatusText.Text = "Check: $($script:CheckDone) of $($script:CheckTotal) devices checked"
    }
}

function Invoke-DeviceCheck {
    $kinds = @($script:CheckKinds)
    if ($kinds.Count -eq 0) { return }
    $devices = @(Get-SelectedDevices)
    if ($devices.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Tick at least one device first.","No devices selected") | Out-Null
        return
    }
    if ($script:Worker) {
        Add-Log "Another operation is already running." "WARN"
        return
    }

    # plain copies, so the background check never touches the objects shown in the table
    $list = @(foreach ($d in $devices) {
        [PSCustomObject]@{ RowId = [int]$d.RowId; DeviceName = "$($d.DeviceName)"; WiredIP = "$($d.WiredIP)" }
    })
    $script:CheckQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $script:CheckTotal = $list.Count
    $script:CheckDone = 0
    $script:CheckCounts = @{ Ping = 0; WinRM = 0; RDP = 0 }
    $script:CancelState = [hashtable]::Synchronized(@{ Requested = $false })
    Start-Worker -Kind "Check" -Code $script:CheckWorkerCode -Arguments @($kinds, $list, $script:CancelState, $script:CheckQueue)
}

# ============================== EVENTS ==============================

# restart the short delay on every key press; the search itself runs in the background
$SearchBox.Add_TextChanged({
    $script:SearchDelay.Stop()
    $script:SearchDelay.Start()
})

# Clear the search with the ✕ button in the box, or with Esc while typing.
$ClearSearchButton.Add_Click({
    $SearchBox.Clear()
    [void]$SearchBox.Focus()
})
$SearchBox.Add_PreviewKeyDown({
    param($source, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Escape -and $SearchBox.Text) {
        $SearchBox.Clear()
        $e.Handled = $true
    }
})

$RefreshButton.Add_Click({
    # the inventory uses the applied connection values, not what is being typed on the Settings tab
    foreach ($key in "TenantId","ClientId","CertificateThumbprint") {
        if (-not $script:Config[$key] -or $script:Config[$key] -match '^YOUR-') {
            [System.Windows.MessageBox]::Show("Enter the Tenant ID, Client ID and certificate thumbprint on the Settings tab and click Authenticate first.","Configuration required") | Out-Null
            return
        }
    }
    if (-not $script:Worker -and $ConnectionText.Text -eq "Refresh inventory to connect") {
        Set-ConnectionStatus "Connecting..." "#FBBF24"
    }
    Start-Worker -Kind "Inventory" -Code $script:InventoryWorkerCode -Arguments @(Copy-Config)
})

$GenerateCertificateButton.Add_Click({
    try {
        # Validity: Entra ID documents no fixed maximum; a tenant policy may enforce one. 10 years is this app's own limit.
        $amount = 0
        if (-not [int]::TryParse($ValidityBox.Text.Trim(), [ref]$amount) -or $amount -lt 1) {
            throw "Certificate validity must be a whole number of 1 or more."
        }
        $unit = if ($ValidityDays.IsChecked) { "days" } elseif ($ValidityMonths.IsChecked) { "months" } else { "years" }
        $limit = @{ days = 3653; months = 120; years = 10 }[$unit]
        if ($amount -gt $limit) { throw "Certificate validity cannot be longer than 10 years." }
        # letters, digits and a few separators only, so it is safe in a certificate subject and a file name
        $name = $CertificateNameBox.Text.Trim()
        if ($name -notmatch '^[\p{L}\p{Nd} ._-]{1,64}$') {
            throw "Certificate name must be 1 to 64 letters, digits, spaces, dots, hyphens or underscores."
        }
        $answer = [System.Windows.MessageBox]::Show(
            "Generate a new certificate named '$name', valid for $amount $unit`?`n`nIt is added to CurrentUser\My and replaces the thumbprint in the Certificate thumbprint field.",
            "Generate certificate",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Question,
            [System.Windows.MessageBoxResult]::No)
        if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $now = Get-Date
        $notAfter = if ($unit -eq "days") { $now.AddDays($amount) } elseif ($unit -eq "months") { $now.AddMonths($amount) } else { $now.AddYears($amount) }
        $validUntil = $notAfter.ToString("yyyy-MM-dd")

        $dialog = [Microsoft.Win32.SaveFileDialog]::new()
        $dialog.Title = "Export public certificate for Entra ID"
        $dialog.Filter = "X.509 certificate (*.cer)|*.cer"
        $dialog.FileName = "$name.cer"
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

        $subject = "CN=$name"
        $certificate = New-SelfSignedCertificate `
            -Subject $subject `
            -CertStoreLocation "Cert:\CurrentUser\My" `
            -KeyAlgorithm RSA `
            -KeyLength $keyLength `
            -HashAlgorithm $hash `
            -KeySpec Signature `
            -KeyExportPolicy $exportPolicy `
            -KeyUsage DigitalSignature `
            -NotAfter $notAfter `
            -FriendlyName $name

        [System.IO.File]::WriteAllBytes($dialog.FileName, $certificate.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
        # the new thumbprint is used after Authenticate, once the certificate is uploaded
        $ThumbBox.Text = $certificate.Thumbprint
        Add-Log "Created RSA $keyLength / $hash certificate ($keyText private key, valid until $validUntil) $($certificate.Thumbprint); public certificate exported to $($dialog.FileName)."

        [System.Windows.MessageBox]::Show(
            "Certificate generated successfully.`n`nKey: RSA $keyLength-bit, $hash signature, $keyText private key`nValid until: $validUntil ($amount $unit)`nThumbprint: $($certificate.Thumbprint)`nPublic certificate: $($dialog.FileName)`n`nNext steps:`n1. Upload the .cer file to Entra ID > App registrations > your app > Certificates & secrets > Certificates.`n2. Confirm DeviceManagementManagedDevices.Read.All and User.Read.All (Application) permissions and admin consent.`n3. Keep this Windows user profile intact; the private key is stored in CurrentUser\My and is not included in the .cer file.",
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

# Tests the connection with the values in the Settings fields.
#   Authenticate - started by Authenticate: the connection values are saved if the test succeeds
#   Manual - started by Test connection: the result is shown, nothing is saved
#   Silent - startup: result in the header and the log only
function Start-ConnectionTest {
    param([ValidateSet("Authenticate","Manual","Silent")][string]$Mode)

    if ($script:Worker) {
        Add-Log "Another operation is already running." "WARN"
        return
    }

    $cfg = Copy-Config
    $cfg.TenantId = $TenantBox.Text.Trim()
    $cfg.ClientId = $ClientBox.Text.Trim()
    $thumb = ($ThumbBox.Text -replace '[^0-9A-Fa-f]','').ToUpperInvariant()
    $cfg.CertificateThumbprint = $thumb

    $guid = [guid]::Empty
    if (-not $cfg.TenantId -or $cfg.TenantId -match '^YOUR-') { throw "Enter the Tenant ID." }
    if (-not [guid]::TryParse($cfg.ClientId, [ref]$guid)) { throw "Application (client) ID must be a GUID." }
    if ($thumb.Length -ne 40) { throw "Certificate thumbprint must be 40 hexadecimal characters." }
    $cert = $null
    foreach ($store in "CurrentUser","LocalMachine") {
        $cert = Get-Item -LiteralPath "Cert:\$store\My\$thumb" -ErrorAction SilentlyContinue
        if ($cert) { break }
    }
    if (-not $cert) { throw "Certificate not found in CurrentUser\My or LocalMachine\My." }
    if (-not $cert.HasPrivateKey) { throw "Certificate has no private key." }
    if ($cert.NotAfter -lt (Get-Date)) { throw "Certificate expired on $($cert.NotAfter)." }

    Set-ConnectionStatus "Testing connection..." "#FBBF24"
    $script:TestMode = $Mode
    Start-Worker -Kind "ConnectionTest" -Code $script:ConnectionTestCode -Arguments @($cfg)
}

# Saves one category as soon as it changes. An invalid value is not saved; the reason is shown in the box.
function Save-Category {
    param([ValidateSet("Inventory","WoL","Check")][string]$Category)

    $note = Get-Variable "Pending${Category}Text" -ValueOnly
    if ((Get-CategoryState $Category) -eq $script:AppliedState[$Category]) {
        $note.Visibility = "Collapsed"
        return
    }
    try {
        $values = [ordered]@{}
        switch ($Category) {
            "Inventory" {
                if (-not ($BatchBox.Text.Trim() -as [int])) { throw "Devices per Graph batch must be a number from 1 to 10." }
                $values.DevicesPerBatch = [Math]::Min(10,[Math]::Max(1,[int]$BatchBox.Text.Trim()))
                # show the value that is actually used, for example 10 when 15 was typed
                $BatchBox.Text = [string]$values.DevicesPerBatch
                $values.WindowsOnly = [bool]$SettingsWindowsOnly.IsChecked
                $values.IncludeDefender = [bool]$IncludeDefenderBox.IsChecked
                $values.TestOnStartup = [bool]$TestOnStartupBox.IsChecked
                $values.RefreshOnStartup = [bool]$RefreshOnStartupBox.IsChecked
            }
            "WoL" {
                if (-not (Test-SecureOn $SecureOnBox.Text.Trim())) { throw "SecureOn password must be 8 or 12 hex digits, or empty." }
                Read-MethodOptions
                foreach ($name in $script:MethodNames) { $values[$name] = $script:Config[$name] }
                $values.SecureOn = $SecureOnBox.Text.Trim()
                $values.CustomPort = $script:Config.CustomPort
            }
            "Check" {
                foreach ($name in @($script:CheckNames) + @($script:ColumnNames)) { $values[$name] = [bool](Get-Variable $name -ValueOnly).IsChecked }
            }
        }
        foreach ($key in $values.Keys) { $script:Config[$key] = $values[$key] }
        Update-SettingsFile $values
        $script:AppliedState[$Category] = Get-CategoryState $Category
        if ($Category -eq "Check") { Update-CheckColumns; Update-DataColumns; Update-ColumnWidths }
        $note.Visibility = "Collapsed"
        $label = @{ Inventory = "Inventory"; WoL = "WoL"; Check = "Home page" }[$Category]
        Add-Log "$label settings saved."
    }
    catch {
        $note.Text = "● Not saved: $($_.Exception.Message)"
        $note.Visibility = "Visible"
    }
}

$AuthenticateButton.Add_Click({
    if ((Get-ConnectionState) -eq $script:AppliedConnection) {
        try { Start-ConnectionTest -Mode Manual }
        catch { [System.Windows.MessageBox]::Show($_.Exception.Message,"Connection test") | Out-Null }
        return
    }
    try {
        # show the thumbprint the way it is saved (no spaces, upper case), so it compares equal afterwards
        $thumb = ($ThumbBox.Text -replace '[^0-9A-Fa-f]','').ToUpperInvariant()
        if ($thumb.Length -eq 40) { $ThumbBox.Text = $thumb }
        # the new values are taken over only when the test succeeds
        Start-ConnectionTest -Mode Authenticate
    }
    catch { [System.Windows.MessageBox]::Show($_.Exception.Message,"Authentication") | Out-Null }
})

# Checks the method tick boxes first, so an invalid combination changes nothing.
function Read-MethodOptions {
    if (-not ($SendSubnetBroadcast.IsChecked -or $SendLimitedBroadcast.IsChecked -or $SendUnicastWired.IsChecked)) {
        throw "Enable at least one packet destination."
    }
    if (-not ($SendPort9.IsChecked -or $SendPort7.IsChecked -or $SendPort0.IsChecked -or $SendPortCustom.IsChecked)) {
        throw "Enable at least one UDP port."
    }
    $customPort = $CustomPortBox.Text.Trim()
    $validPort = Test-UdpPort $customPort
    if ($SendPortCustom.IsChecked -and -not $validPort) {
        throw "Custom UDP port must be a number from 1 to 65535."
    }
    # an unused, invalid value is not kept
    $script:Config.CustomPort = if ($validPort) { $customPort } else { "" }
    foreach ($name in $script:MethodNames) { $script:Config[$name] = [bool](Get-Variable $name -ValueOnly).IsChecked }
}

$ResetMethodsButton.Add_Click({
    foreach ($name in $script:MethodNames) { (Get-Variable $name -ValueOnly).IsChecked = $script:MethodDefaults[$name] }
    $SecureOnBox.Text = ""
    $CustomPortBox.Text = ""
    Add-Log "Magic packet methods and SecureOn password reset to default."
    Save-Category -Category WoL
})

# The other "Reset to default" buttons, only on sections whose settings are saved.
# A reset is applied and saved at once.
$ResetChecksButton.Add_Click({
    foreach ($name in $script:CheckNames) { (Get-Variable $name -ValueOnly).IsChecked = $script:CheckDefaults[$name] }
    foreach ($name in $script:ColumnNames) { (Get-Variable $name -ValueOnly).IsChecked = $script:ColumnDefaults[$name] }
    Add-Log "Columns and device check reset to default."
    Save-Category -Category Check
})

$ResetInventoryButton.Add_Click({
    $BatchBox.Text = "$($script:InventoryDefaults.DevicesPerBatch)"
    $SettingsWindowsOnly.IsChecked = $script:InventoryDefaults.WindowsOnly
    $IncludeDefenderBox.IsChecked = $script:InventoryDefaults.IncludeDefender
    $TestOnStartupBox.IsChecked = $script:InventoryDefaults.TestOnStartup
    $RefreshOnStartupBox.IsChecked = $script:InventoryDefaults.RefreshOnStartup
    Add-Log "Inventory options reset to default."
    Save-Category -Category Inventory
})

function Invoke-WakeSelection {
    param([object[]]$Devices)

    if (-not $Devices -or $Devices.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Select at least one device with a MAC address.","No devices selected") | Out-Null
        return
    }

    try {
        if (-not (Test-SecureOn $SecureOnBox.Text.Trim())) { throw "SecureOn password must be 8 or 12 hex digits, or empty." }
        Read-MethodOptions
        $script:Config.SecureOn = $SecureOnBox.Text.Trim()
        # the broadcast address always comes from the best adapter, as it is right now
        $script:Config.BroadcastAddress = ""
        if ($script:Config.SendSubnetBroadcast) {
            $script:Config.BroadcastAddress = (Get-LocalBroadcastInfo).Broadcast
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

    $cfg = Copy-Config

    if ($script:Worker) {
        Add-Log "Another operation is already running." "WARN"
        return
    }
    if ($cfg.SendSubnetBroadcast) { Add-Log "Subnet broadcast address: $($cfg.BroadcastAddress)." }
    $script:CancelState = [hashtable]::Synchronized(@{ Requested = $false })
    $script:WakeTotal = @($Devices).Count
    Start-Worker -Kind "Wake" -Code $script:WakeWorkerCode -Arguments @($cfg,@($Devices),$script:CancelState)
}

# One Cancel button for every operation. Wake stops at the next device and a check after the current group of devices;
# an inventory refresh or connection test is stopped where it is.
$CancelButton.Add_Click({
    if (-not $script:Worker) { return }
    $script:CancelRequested = $true
    $CancelButton.IsEnabled = $false
    $StatusText.Text = "Cancelling..."

    if ($script:WorkerKind -in "Wake","Check") {
        $script:CancelState.Requested = $true
        if ($script:WorkerKind -eq "Wake") { Add-Log "Cancel requested. Packets already sent cannot be recalled." "WARN" }
        else { Add-Log "Cancel requested. Results received so far are kept." "WARN" }
    }
    else {
        Add-Log "Cancel requested." "WARN"
        try { [void]$script:Worker.BeginStop($null, $null) } catch {}
    }
})

$CheckButton.Add_Click({ Invoke-DeviceCheck })

# Ticked rows are marked with a green bar and tint (see the DataGridRow style).
$DeviceGrid.Add_LoadingRow({
    param($source, $e)
    $e.Row.Tag = if ($e.Row.Item.Selected) { "Ticked" } else { "" }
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
    else {
        # mark or unmark the row of the tick box that was clicked
        $node = $e.OriginalSource
        while ($node -and $node -isnot [System.Windows.Controls.DataGridRow]) {
            $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node)
        }
        if ($node) { $node.Tag = if ($e.OriginalSource.IsChecked) { "Ticked" } else { "" } }
    }
    Update-SelectAllBox
})

# Connection values only mark the tab until Authenticate. Everything else is saved as it changes.
foreach ($box in $TenantBox, $ClientBox, $ThumbBox) {
    $box.Add_TextChanged({ Update-PendingState })
}
$BatchBox.Add_LostFocus({ Save-Category -Category Inventory })
$BatchBox.Add_KeyDown({ param($source, $e) if ($e.Key -eq "Return") { Save-Category -Category Inventory } })
$CustomPortBox.Add_LostFocus({ Save-Category -Category WoL })
$CustomPortBox.Add_KeyDown({ param($source, $e) if ($e.Key -eq "Return") { Save-Category -Category WoL } })
$SecureOnBox.Add_LostFocus({ Save-Category -Category WoL })
$SecureOnBox.Add_KeyDown({ param($source, $e) if ($e.Key -eq "Return") { Save-Category -Category WoL } })
$SettingsWindowsOnly.Add_Click({ Save-Category -Category Inventory })
$IncludeDefenderBox.Add_Click({ Save-Category -Category Inventory })
$TestOnStartupBox.Add_Click({ Save-Category -Category Inventory })
$RefreshOnStartupBox.Add_Click({ Save-Category -Category Inventory })
foreach ($name in $script:MethodNames) { (Get-Variable $name -ValueOnly).Add_Click({ Save-Category -Category WoL }) }
foreach ($name in $script:CheckNames) { (Get-Variable $name -ValueOnly).Add_Click({ Save-Category -Category Check }) }
foreach ($name in $script:ColumnNames) { (Get-Variable $name -ValueOnly).Add_Click({ Save-Category -Category Check }) }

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
    # the tick box and dot cells hold no data and are never selected this way
    if ($node -and $node.Column -isnot [System.Windows.Controls.DataGridTextColumn]) { return }
    if ($node -and -not $node.IsSelected) {
        $cell = [System.Windows.Controls.DataGridCellInfo]::new($node)
        $DeviceGrid.UnselectAllCells()
        $DeviceGrid.CurrentCell = $cell
        $DeviceGrid.SelectedCells.Add($cell)
    }
})

# The tick box column and the Ping, WinRM and RDP dot columns are left out of copied data.
$DeviceGrid.Add_CopyingRowClipboardContent({
    param($source, $e)
    for ($i = $e.ClipboardRowContent.Count - 1; $i -ge 0; $i--) {
        $column = $e.ClipboardRowContent[$i].Column
        if ($column -isnot [System.Windows.Controls.DataGridTextColumn] -or $column.Visibility -ne "Visible") {
            $e.ClipboardRowContent.RemoveAt($i)
        }
    }
})

# Copy and Copy with headers are greyed out when the selection holds no data cell.
$DeviceGrid.Add_ContextMenuOpening({
    $copyable = Test-CopyableSelection
    $CopyCellsMenu.IsEnabled = $copyable
    $CopyWithHeadersMenu.IsEnabled = $copyable
})

$CopyCellsMenu.Add_Click({ Copy-GridCells })
$CopyWithHeadersMenu.Add_Click({ Copy-GridCells -WithHeaders })


# ============================== START ==============================

Add-Log "Intune WoL Manager $($script:AppVersion) started."
if ($script:SettingsLoadMessage) { Add-Log $script:SettingsLoadMessage }

if ($script:DetectionMessage) { Add-Log $script:DetectionMessage }
Import-InventoryCache
Set-GridSort
Add-Log "Configure the Entra app registration and certificate in Settings."
Add-Log "Graph application permissions required: DeviceManagementManagedDevices.Read.All, User.Read.All (plus WindowsDefenderATP Machine.Read.All for MDE devices)"

$Window.Add_Closing({
    # do not overwrite a settings file that could not be read
    if ($script:SettingsLoadFailed) { return }
    Save-Category -Category Inventory
    Save-Category -Category WoL
    try { Update-SettingsFile @{ LogHeight = [int][Math]::Round($LogRow.Height.Value) } } catch { Write-Warning "Could not save settings: $($_.Exception.Message)" }
})

$Window.Add_Closed({
    $script:SearchDelay.Stop()
    $script:SearchPoll.Stop()
    try { $script:SearchRunspace.Dispose() } catch {}
    if ($script:Worker) {
        # do not wait for a Graph request that is still running
        try { [void]$script:Worker.BeginStop($null, $null) } catch {}
    }
})

$Window.Add_ContentRendered({ Update-ColumnWidths })

# Test saved settings once the window is visible; results go to the header and log.
$script:TestMode = "Silent"
$script:RefreshAfterTest = $false
$Window.Add_ContentRendered({
    if ($Config.TestOnStartup -and $script:SavedConnection.Count -eq 3 -and -not $script:Worker) {
        $script:TestMode = "Silent"
        Set-ConnectionStatus "Testing connection..." "#FBBF24"
        $script:RefreshAfterTest = $Config.RefreshOnStartup
        Start-Worker -Kind "ConnectionTest" -Code $script:ConnectionTestCode -Arguments @(Copy-Config)
    }
    elseif (-not $script:Worker -and
            @($Config.TenantId, $Config.ClientId, $Config.CertificateThumbprint | Where-Object { $_ -and $_ -notlike "YOUR-*" }).Count -eq 3) {
        # no startup test: it is disabled, or the connection values are set in the script itself
        if ($Config.RefreshOnStartup) {
            Set-ConnectionStatus "Connecting..." "#FBBF24"
            Start-Worker -Kind "Inventory" -Code $script:InventoryWorkerCode -Arguments @(Copy-Config)
        }
        else { Set-ConnectionStatus "Refresh inventory to connect" "#9CA3AF" }
    }
})

[void]$Window.ShowDialog()
